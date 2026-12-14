"""One immutable M4 candidate per directory. Run sequentially on an idle GPU."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time

from export_m4_windows import sha256
from run_pressure import ROOT, GODOT


from m4_trace import REGULAR, EXTREME

FLAGS = ["--combat-profile=candidate", "--m4-tick-trace"]


def proof_references(baseline, regular=None, extreme=None):
    """Accept any frozen proof names. Never guess between multiple captures."""
    protected = {(ROOT / path).resolve() for path in baseline}
    refs = {}
    for name, explicit in (("regular", regular), ("extreme", extreme)):
        choices = [explicit.resolve()] if explicit else [
            path.with_suffix("") for path in protected
            if path.suffix == ".proof" and name in path.relative_to(ROOT).as_posix().lower()]
        if len(choices) != 1:
            raise ValueError(f"Select a unique --{name}-reference .bin in the baseline manifest")
        binary = choices[0]
        for suffix in (".proof", ".events", ".events.jsonl"):
            if Path(str(binary) + suffix) not in protected:
                raise ValueError(f"Missing frozen {name} proof lane {binary}{suffix}")
        refs[name] = binary
    if refs["regular"] == refs["extreme"]:
        raise ValueError("Each density needs its own frozen proof")
    return refs


def commands(root, production=False, references=None):
    pack = root / "pack"
    console = pack / "game/TD-Demo.console.exe"
    profile = [] if production else FLAGS[:1]
    yield "contracts", ["run_m4_contracts.py", "--output", root / "contracts",
                        *(["--production"] if production else [])]
    yield "export", ["export_m4_windows.py", "--output", pack, "--recovery-mode"]
    if references:
        for scenario, prefix in ((REGULAR, "regular"), (EXTREME, "extreme")):
            name = prefix + "-parity"
            yield name, ["run_m4_campaign.py", "--output", root / name, "--scenario", scenario,
                         "--parity-reference", references[prefix], "--", *profile]
    for soak in (False, True):
        for scenario, prefix in ((REGULAR, "regular"), (EXTREME, "extreme")):
            for runtime in ("release", "development"):
                name = prefix + "-" + runtime + ("-soak" if soak else "")
                yield name, ["run_m4_campaign.py", "--output", root / name, "--scenario", scenario,
                             *(["--release-console", console] if runtime == "release" else []),
                             *(["--soak"] if soak else []), "--", *profile, "--m4-tick-trace"]
        if not soak:
            yield "original", ["compare_m4_campaigns.py", "--godot", GODOT, "--output",
                               root / "original", "--", *profile]
            for stage in (1, 2):
                for runtime in ("release", "development"):
                    name = f"story{stage}-{runtime}"
                    yield name, ["run_m4_campaign.py", "--output", root / name, "--story", str(stage),
                                 *(["--release-console", console] if runtime == "release" else []), "--", *profile]
            yield "joint", ["run_pressure.py", "scale-ladder", "--output", root / "joint",
                            "--m3-ab", "joint", "--m4-profile", "default" if production else "candidate",
                            "--pairs", "3"]


def eligible(name, results):
    if name.endswith("-soak"):
        return results.get(name.removesuffix("-soak"), {}).get("passed") is True
    return True


def joint_mode_passed(data, mode, profile=None):
    for clock in ("free", "single-step"):
        name = f"scale-{mode}-1000-{clock}-joint"
        arm = data.get(name, {})
        pairs = arm.get("pairs", [])
        if (arm.get("release_passed") is not True or arm.get("release_failures")
                or (profile is not None and arm.get("profile") != profile)
                or len(pairs) != 3 or any(
                    pair.get("pair") != i or pair.get("comparable") is not True
                    or pair.get("order") != ("BA" if i == 2 else "AB")
                    for i, pair in enumerate(pairs, 1))):
            return False
        if mode == "fullscreen-skill":
            repeat = data.get(name + "-repeat", {})
            if repeat.get("valid") is not True or repeat.get("phase3_passed") is not True:
                return False
    return True


def gates(results, joint, profile=None):
    def passed(*names):
        return all(results.get(n, {}).get("passed") is True for n in names)

    def both(prefix, suffix=""):
        return passed(*(f"{prefix}-{env}{suffix}" for env in ("release", "development")))

    compatible = passed("contracts", "export", "original")
    motion = compatible and all(joint_mode_passed(joint, mode, profile) for mode in ("move", "combat"))
    lightning = compatible and joint_mode_passed(joint, "fullscreen-skill", profile)
    story = compatible and both("story1") and both("story2")
    regular = compatible and passed("regular-parity") and both("regular") and both("regular", "-soak")
    extreme = compatible and passed("extreme-parity") and both("extreme") and both("extreme", "-soak")
    content = motion and lightning and passed("joint") and story and regular
    return dict(motion=motion, campaign=story, regular=regular, extreme=extreme,
                lightning=lightning, content_ready=content, all_tiers=content and extreme)


def joint_passed(data, profile=None):
    return all(joint_mode_passed(data, mode, profile) for mode in ("move", "combat", "fullscreen-skill"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--regular-reference", type=Path, help="Frozen fixed-clock regular .bin path")
    parser.add_argument("--extreme-reference", type=Path, help="Frozen fixed-clock extreme .bin path")
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--core-only", action="store_true",
                        help="Export and run both Release probes only. Never certify the round.")
    parser.add_argument("--production", action="store_true", help="Measure actual startup defaults")
    args = parser.parse_args()
    out = args.output.resolve()
    cache = (ROOT / ".godot").resolve()
    if out.exists() or not out.is_relative_to(cache):
        parser.error("choose a fresh directory under .godot")
    baseline = json.loads(args.baseline.read_text("utf-8-sig"))
    if not isinstance(baseline, dict) or not baseline:
        parser.error("empty baseline")
    for raw, digest in baseline.items():
        path = (ROOT / raw).resolve()
        if not path.is_relative_to(cache) or sha256(path) != digest:
            parser.error(f"invalid baseline {raw}")
    try:
        refs = None if args.core_only else proof_references(baseline, args.regular_reference, args.extreme_reference)
    except ValueError as exc:
        parser.error(str(exc))
    profile = "default" if args.production else "candidate"
    plan = {name: [sys.executable, str(ROOT / "tests" / script), *map(str, argv)]
            for name, (script, *argv) in commands(out, args.production, refs)
            if not args.core_only or name in ("export", "regular-release", "extreme-release")}
    if args.dry_run:
        print(json.dumps(plan, indent=2))
        return 0
    out.mkdir(parents=True)
    results = {}
    report = dict(baseline=baseline, commands=plan, results=results, core_only=args.core_only,
                  production=args.production, profile=profile, passed=False)
    def save():
        temp = out / "round.tmp"
        temp.write_text(json.dumps(report, indent=2), "utf8")
        temp.replace(out / "round.json")
    save()
    joint = {}
    for name, cmd in plan.items():
        if not eligible(name, results):
            results[name] = dict(skipped="own runtime probe failed")
            continue
        start = time.monotonic()
        print(name, flush=True)
        with (out / (name + ".log")).open("wb") as log:
            code = subprocess.run(cmd, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT).returncode
        passed = code == 0
        if name == "joint":
            summary = out / name / "summary.json"
            if summary.is_file():
                joint = json.loads(summary.read_text("utf8"))
            passed = passed and joint_passed(joint, profile)
        results[name] = dict(passed=passed, seconds=time.monotonic()-start, exit_code=code)
        report["gates"] = gates(results, joint, profile)
        save()
        if name in ("contracts", "export") and not passed:
            break
    report["gates"] = gates(results, joint, profile)
    report["passed"] = report["gates"]["content_ready"] and not args.core_only
    report["production_ready"] = args.production and report["passed"]
    save()
    print(json.dumps(report["gates"]))
    if args.core_only:
        return int(len(results) != len(plan) or not all(row.get("passed") for row in results.values()))
    return int(not report["passed"])


if __name__ == "__main__":
    raise SystemExit(main())
