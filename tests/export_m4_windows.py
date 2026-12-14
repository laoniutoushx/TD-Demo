"""Export the Windows x64 test build with a relocatable native extension."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from check_m4_content import check
from m4_pack import complete_uid_cache, verify_pack
from run_pressure import GODOT, ROOT


def sha256(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def restore_terrain_cache(path, expected):
    """Recovery export skips the terrain importer. Retain unrelated editor edits."""
    observed = path.read_bytes()
    repaired, added = complete_uid_cache(observed, expected)
    if not added:
        return []
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as stream:
        temporary = Path(stream.name)
        stream.write(repaired)
    try:
        if path.read_bytes() != observed:
            raise RuntimeError("editor updated the UID cache during recovery")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)
    return added


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, default=GODOT)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--verbose", action="store_true")
    parser.add_argument("--recovery-mode", action="store_true", help="diagnose editor-only plugin retention")
    args = parser.parse_args()
    version = subprocess.check_output([args.godot, "--version"], text=True).strip()
    templates = Path(os.environ["APPDATA"]) / "Godot/export_templates" / version.split(".official")[0]
    if not version.startswith("4.8.stable.mono.") or not (templates / "windows_release_x86_64.exe").is_file():
        parser.error(f"Godot 4.8 Mono and matching Windows templates required ({version}, {templates})")
    src = ROOT / ".godot/native-flight"
    dll = src / "flight_step.dll"
    for source in (ROOT / "native/flight_step").iterdir():
        if source.suffix in {".cpp", ".hpp"} and source.stat().st_mtime_ns > dll.stat().st_mtime_ns:
            parser.error("rebuild native/flight_step before export")
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=False)
    audit = out / "content"
    if not check(args.godot, audit, False):
        raise SystemExit("Content audit failed before export")
    build = out / "game"
    build.mkdir()
    exe = build / "TD-Demo.exe"
    console = build / "TD-Demo.console.exe"
    expected = json.loads((audit / "inventory.json").read_text("utf8"))["terrain_uids"]
    restored = []
    try:
        with (out / "export.log").open("wb") as stream:
            subprocess.run([args.godot, "--headless", *(["--recovery-mode"] if args.recovery_mode else []), *(["--verbose"] if args.verbose else []), "--lsp-port", "16475", "--dap-port", "16476", "--path", ROOT, "--log-file", out / "engine.log",
                        "--export-release", "Windows Desktop", exe], cwd=ROOT,
                       stdout=stream, stderr=subprocess.STDOUT, timeout=1800, check=True)
    finally:
        if args.recovery_mode:
            restored = restore_terrain_cache(ROOT / ".godot/uid_cache.bin", expected)
    if not console.exists():
        shutil.copyfile(templates / "windows_release_x86_64_console.exe", console)
    native = build / "native-flight"
    native.mkdir()
    shutil.copyfile(dll, native / dll.name)
    descriptor = (src / "flight_step.gdextension").read_text(encoding="utf8")
    lib = "res://.godot/native-flight/flight_step.dll"
    if lib not in descriptor:
        raise ValueError("unexpected native descriptor")
    (native / "flight_step.gdextension").write_text(descriptor.replace(lib, "flight_step.dll"), encoding="utf8")
    if not exe.is_file() or not exe.with_suffix(".pck").is_file():
        raise ValueError("missing standalone executable or pack")
    inventory = audit / "inventory.json"
    coverage = verify_pack(exe.with_suffix(".pck"), inventory, build_recovery=args.recovery_mode)
    files = {p.relative_to(build).as_posix(): sha256(p) for p in sorted(build.rglob("*")) if p.is_file()}
    errors = []
    for name in ("export.log", "engine.log"):
        with (out / name).open(encoding="utf8", errors="replace") as stream:
            errors.extend(line.strip() for line in stream if line.startswith(("ERROR:", "SHADER ERROR:", "SCRIPT ERROR:")))
    if coverage["missing"]:
        errors.append("missing Windows pack dependencies")
    manifest = dict(restored_editor_uids=restored, engine=version, recovery_mode=args.recovery_mode, coverage=coverage, inventory_sha256=sha256(inventory), sha256=files, export_errors=list(dict.fromkeys(errors)), clean_export=not errors)
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf8")
    print(console)
    if errors:
        raise SystemExit("Export log contains errors. Keep this build for diagnosis only.")


if __name__ == "__main__":
    main()
