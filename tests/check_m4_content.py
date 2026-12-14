"""Check imported content. Keep the engine log and a machine-readable inventory."""

import argparse
import fnmatch
import hashlib
import json
import re
import subprocess
from pathlib import Path

from run_pressure import GODOT, ROOT


# Direct accesses on these known effect target names bypass the pose store.
# This lint supplements runtime coverage and cannot recognize arbitrary aliases.
STALE_TARGET = re.compile(
    r'\b(?:enemy|target|tgt_u|origin_unit|target_unit|u)(?:\s+as\s+\w+\s*\))?\s*\.\s*'
    r'(?:global_(?:position|transform)\b|add_child\s*\(|get\s*\(\s*&?"global_(?:position|transform)")'
)


def pose_violations(root):
    errors = []
    for path in sorted((root / "System/combat").rglob("*.gd")):
        for line_no, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if STALE_TARGET.search(line.partition("#")[0]):
                errors.append(f"{path.relative_to(root)}:{line_no} use WorldPose for enemy targets")
    return errors


def uid_violations(root, lines):
    """A cold UID cache may fall back to a path. Verify the on-disk identity."""
    errors = []
    for line in lines:
        if not line.startswith("WARNING:") or "invalid UID" not in line:
            continue
        match = re.search(r"invalid UID: (uid://\w+) - using text path instead: res://(.+)$", line)
        if not match:
            errors.append(line)
            continue
        uid, relative = match.groups()
        asset = (root / relative).resolve()
        if not asset.is_relative_to(root.resolve()) or not asset.is_file():
            errors.append(line)
            continue
        sidecar = Path(str(asset) + ".uid")
        metadata = Path(str(asset) + ".import")
        if sidecar.is_file():
            actual = sidecar.read_text(encoding="utf8").strip()
        elif metadata.is_file():
            remap = metadata.read_text(encoding="utf8").partition("[deps]")[0]
            entry = re.search(r'^uid="([^"]+)"$', remap, re.MULTILINE)
            actual = entry[1] if entry else None
        else:
            actual = None
            if asset.suffix in (".tscn", ".tres"):
                with asset.open(encoding="utf8") as stream:
                    entry = re.search(r' uid="([^"]+)"', stream.readline())
                    actual = entry[1] if entry else None
        if actual != uid:
            errors.append(line)
    return errors


def runtime_inputs(root):
    # The Godot dependency walk stops at scripts. Include the runtime code
    # and build inputs that can change dispatch or hot paths independently.
    directories = ("Components", "Content", "Levels", "Player", "Scripts", "System",
                   "UI", "Unit", "VFX", "Waves", "RayPickerCamera", "addons", "render_v10")
    paths = set(root.glob("*.gd"))
    paths.update(root.glob("*.tscn"))
    paths.add(root / "project.godot")
    if (root / "export_presets.cfg").exists():
        paths.add(root / "export_presets.cfg")
    for directory in directories:
        paths.update(p for p in (root / directory).rglob("*") if p.suffix.lower() in {
            ".gd", ".cs", ".gdshader", ".gdshaderinc", ".gdextension", ".gdignore"})
    # Mirror editor discovery for disabled addons. Explicit resource dependencies
    # are still checked separately even when their folder is ignored.
    ignored = {p.parent for p in (root / "addons").rglob(".gdignore")}
    paths = {p for p in paths if p.name == ".gdignore" or ignored.isdisjoint(p.parents)}
    paths.update(p for p in (root / "native/flight_step").rglob("*") if p.is_file()
                 and (p.suffix.lower() in {".cpp", ".hpp", ".h", ".in", ".ps1", ".json"}
                      or p.name == "SConstruct"))
    return sorted("res://" + p.relative_to(root).as_posix() for p in paths)


def excluded_dependencies(root, paths):
    # Windows Desktop is the preset used by the standalone benchmark.
    presets = (root / "export_presets.cfg").read_text("utf8")
    sections = re.split(r"(?m)^\[preset\.\d+\]\s*$", presets)
    desktop = next((s for s in sections if 'name="Windows Desktop"' in s), None)
    if desktop is None:
        return ["missing Windows Desktop export preset"]
    match = re.search(r'(?m)^exclude_filter="([^"]*)"', desktop)
    patterns = [p.strip().removeprefix("res://") for p in match[1].split(",") if p.strip()] if match else []
    return sorted(p for p in paths if any(fnmatch.fnmatchcase(p.removeprefix("res://"), pattern)
                                           for pattern in patterns))


def fingerprint_assets(root, paths):
    root = root.resolve()
    hashes, errors, entries = {}, [], {}
    for uri in paths:
        parts = uri.removeprefix("res://").split("/")
        if not uri.startswith("res://") or any(p in {"", ".", ".."} or ":" in p or "\\" in p for p in parts):
            errors.append(uri)
            continue
        path = root
        for part in parts:
            if path not in entries:
                entries[path] = {child.name for child in path.iterdir()} if path.is_dir() else set()
            if part not in entries[path] or not (path / part).resolve().is_relative_to(root):
                errors.append(uri)
                break
            path /= part
        else:
            if not path.is_file():
                errors.append(uri)
                continue
            for suffix in ("", ".import", ".uid"):
                asset = Path(str(path) + suffix)
                if not asset.is_file():
                    continue
                if not asset.resolve().is_relative_to(root):
                    errors.append(uri + suffix)
                    continue
                digest = hashlib.sha256()
                with asset.open("rb") as stream:
                    for chunk in iter(lambda: stream.read(1048576), b""):
                        digest.update(chunk)
                hashes[uri + suffix] = digest.hexdigest()
    return hashes, errors


def asset_changes(previous, current):
    old, new = previous.get("sha256", {}), current["sha256"]
    return {key: "added" if key not in old else "removed" if key not in new else "changed"
            for key in sorted(old.keys() | new.keys()) if old.get(key) != new.get(key)}


def model_changes(previous, current):
    """Inventory changes require a new review even when polygon counts drop."""
    if not previous.get("passed") or previous.get("negative_test") or not previous.get("models"):
        raise ValueError("baseline must be a passing positive inventory")
    old, new = previous["models"], current["models"]
    changes = {}
    for key in sorted(old.keys() | new.keys()):
        if key not in old or key not in new:
            changes[key] = "added" if key in new else "removed"
            continue
        delta = {}
        for field in sorted(old[key].keys() | new[key].keys()):
            before, after = old[key].get(field), new[key].get(field)
            if before != after:
                delta[field] = {"before": before, "after": after}
        if delta:
            changes[key] = delta
    return changes


def spec_violations(root, report):
    """Include unused effect scripts so adding an unclassified one fails before release."""
    catalog = report.get("combat_specs", {})
    if catalog.get("schema") != 1 or not all(catalog.get(k, 0) > 0 for k in ("enemies", "buffs", "groups", "modifiers")):
        return ["missing or incomplete combat spec catalog"]
    actual = {"res://" + p.relative_to(root).as_posix()
              for p in (root / "System/combat/effects").rglob("*.gd")}
    families = catalog.get("effect_families", {})
    if not actual or not isinstance(families, dict):
        return ["missing effect registry or effect directory"]
    errors = [f"{path} missing execution family" for path in sorted(actual - families.keys())]
    errors.extend(f"{path} registered effect missing" for path in sorted(families.keys() - actual))
    errors.extend(f"{path} invalid execution family" for path, family in families.items()
                  if family not in {"hit", "pulse", "sequence", "status", "area", "motion", "script"})
    instances = catalog.get("effect_instances", {})
    if not instances:
        errors.append("no static effect instances found")
    errors.extend(f"{path} unknown or empty effect instance" for path, count in instances.items()
                  if path not in families or count <= 0)
    script_paths = set(catalog.get("script_buffs", []))
    errors.extend(f"{path} legacy shield lacks script ownership" for path in catalog.get("legacy_shields", [])
                  if path not in script_paths)
    return errors


def check(godot, directory, negative, baseline=None):
    directory.mkdir(parents=True, exist_ok=False)
    command = [str(godot), "--headless", "--path", str(ROOT), "--log-file",
               str(directory / "engine.log"), "--quit-after", "600", "--script",
               "res://tests/m4_resource_gate.gd", "--"]
    if negative:
        command.append("--inject-invalid-clip")
    log = directory / "console.log"
    with log.open("wb") as stream:
        result = subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT, timeout=300)
    lines = log.read_text(encoding="utf8", errors="replace").splitlines()
    markers = [json.loads(line.removeprefix("M4_RESOURCE_GATE ")) for line in lines
               if line.startswith("M4_RESOURCE_GATE ")]
    report = markers[0] if len(markers) == 1 else {}
    errors = report.get("errors", [])
    runtime = [s for s in lines if s.startswith(("SCRIPT ERROR:", "ERROR:", "SHADER ERROR:"))]
    pose_errors = pose_violations(ROOT)
    spec_errors = spec_violations(ROOT, report)
    report["spec_errors"] = spec_errors
    uid_errors = uid_violations(ROOT, lines)
    passed = (not uid_errors and not pose_errors and not spec_errors and result.returncode == int(negative) and not runtime and bool(report.get("models"))
              and report.get("references", 0) > 0 and report.get("waves", 0) > 0
              and "errors" in report and len(errors) == 2 * int(negative)
              and (not negative or (
                  any(e["message"] == "anim_walk missing __invalid_walk__" for e in errors)
                  and any(e["message"].startswith("death must finish once: ") for e in errors))))
    dependencies = report.get("dependencies", [])
    inputs = runtime_inputs(ROOT)
    report["runtime_inputs"] = inputs
    passed = passed and bool(dependencies)
    hashes, asset_errors = fingerprint_assets(ROOT, sorted(set(dependencies).union(inputs)))
    excluded = excluded_dependencies(ROOT, set(dependencies).union(inputs))
    report.update(sha256=hashes, asset_errors=asset_errors, excluded_dependencies=excluded)
    passed = passed and not excluded
    passed = passed and bool(hashes) and not asset_errors
    if baseline is not None:
        previous = json.loads(baseline.read_text(encoding="utf8"))
        changes = model_changes(previous, report) if report.get("models") else {}
        assets = asset_changes(previous, report)
        report.update(baseline=str(baseline), model_changes=changes, asset_changes=assets)
        if assets:
            print(len(assets), "changed dependency files require review")
            passed = False
        if changes:
            print(len(changes), "changed model records require review")
            passed = False
    report.update(passed=passed, negative_test=negative, uid_errors=uid_errors, runtime_errors=runtime, pose_errors=pose_errors,
                  warnings=[s for s in lines if s.startswith("WARNING:")], exit_code=result.returncode)
    (directory / "inventory.json").write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding="utf8")
    print(directory, "PASS" if passed else "FAIL", len(report["warnings"]), "warnings")
    return passed


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, default=GODOT)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--baseline", type=Path, help="fail on dependency or model changes against a reviewed inventory.json")
    parser.add_argument("--negative-test", action="store_true")
    args = parser.parse_args()
    out = args.output.resolve()
    ok = check(args.godot, out, False, args.baseline)
    if args.negative_test:
        negative_ok = check(args.godot, out / "negative", True)
        ok = ok and negative_ok
    raise SystemExit(0 if ok else 1)
