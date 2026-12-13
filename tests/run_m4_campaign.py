"""Run the campaign from Main in development or from an exported Windows console."""

import argparse
import json
import subprocess
from pathlib import Path

from m4_pack import verify_pack
from export_m4_windows import sha256
from m4_trace import WORK, analyze_steps, read_trace, summarize
from run_pressure import GODOT, ROOT


def verify_export(console):
    """Read the adjacent build manifest after capture to avoid disk I/O during play."""
    game = console.resolve().parent
    path = game.parent / "manifest.json"
    evidence = {"manifest": str(path)}
    failures = []
    try:
        data = json.loads(path.read_text(encoding="utf8"))
        if not isinstance(data, dict) or not isinstance(data.get("sha256"), dict):
            raise ValueError("missing file hashes")
        evidence.update(manifest_sha256=sha256(path), engine=data.get("engine"),
                        export_errors=data.get("export_errors"), clean_export=data.get("clean_export"))
        if data.get("clean_export") is not True or data.get("export_errors") != []:
            failures.append("unclean Windows export")
        required = {console.name, "TD-Demo.exe", "TD-Demo.pck",
                    "native-flight/flight_step.dll", "native-flight/flight_step.gdextension"}
        files = {}
        for file in sorted(game.rglob("*")):
            if file.is_file():
                if not file.resolve().is_relative_to(game):
                    raise ValueError("file outside build directory")
                files[file.relative_to(game).as_posix()] = sha256(file)
        evidence["sha256"] = files
        if not required.issubset(files) or files != data["sha256"]:
            failures.append("Windows build contents differ from expected package")
        else:
            inventory = game.parent / "content" / "inventory.json"
            coverage = verify_pack(game / "TD-Demo.pck", inventory)
            evidence.update(coverage=coverage, inventory_sha256=sha256(inventory))
            if (coverage["missing"] or coverage != data.get("coverage")
                    or evidence["inventory_sha256"] != data.get("inventory_sha256")):
                failures.append("invalid Windows pack coverage")
    except (OSError, ValueError) as exc:
        failures.append(f"invalid Windows export evidence {exc}")
    return evidence, failures


def native_failures(report, flags):
    required = {"--native-corridor": "TDCorridor", "--pose-authority": "TDEnemyPoses",
                "--native-crowd-buffer": "TDCrowdBuffer", "--native-spatial": "TDSpatialQuery",
                "--native-hud": "TDHudGeometry", "--native-buff-timeline": "TDBuffTimeline",
                "--native-vitals": "TDCombatVitals"}
    errors = [f"missing {name}" for flag, name in required.items()
              if flag in flags and name not in report.get("native_classes", [])]
    if "--native-buff-timeline" in flags and not report.get("native_timeline"):
        errors.append("native buff timeline inactive")
    if "--native-vitals" in flags:
        if not report.get("vitals_expected") or report.get("native_vitals") != report["vitals_expected"]:
            errors.append("native health bindings incomplete")
    if "--native-magic" in flags and report.get("workload", {}).get("native_magic_hits", 0) <= 0:
        errors.append("no native magic hits")
    if "--spell-prefix" in flags and report.get("workload", {}).get("native_spell_span_hits", 0) <= 0:
        errors.append("no native spell spans")
    if "--native-spell" in flags and report.get("workload", {}).get("native_spell_hits", 0) <= 0:
        errors.append("no native spell hits")
    if "--native-bursts" in flags and report.get("workload", {}).get("native_burst_candidates", 0) <= 0:
        errors.append("no native burst candidates")
    if "--native-ranges" in flags and report.get("peaks", {}).get("native_range_rows", 0) <= 0:
        errors.append("no native movement ranges")
    return errors


def evaluate(report, trace, soak, release):
    failures = []
    expected = {key: report.get("workload", {}).get(key, 0) for key in WORK.values()}
    for key in ("kills", "reinforcements"):
        expected[key] = report.get(key)
    if trace.get("work_totals") != expected:
        failures.append("frame counters disagree with battle totals")
    if report.get("reason") != "finished" or report.get("trace_error") != 0:
        failures.append("campaign did not finish")
    if report.get("release") != release or report.get("display") != "windows":
        failures.append("wrong runtime")
    if (report.get("renderer") != "forward_plus" or report.get("quality") != "high"
            or report.get("size") != "(1920, 1080)" or report.get("vsync") is not False):
        failures.append("render configuration")
    if (report.get("physics_hz") != 60 or report.get("arch") != "x86_64"
            or "RTX 3060" not in report.get("adapter", "")):
        failures.append("wrong hardware or physics rate")
    if report.get("target") != 1000 or report.get("towers") != 30 or report.get("tower_types", 0) < 10:
        failures.append("population or roster")
    if report.get("ticks", 0) < (36000 if soak else 600):
        failures.append("incomplete tick window")
    if trace["live_in_band_fraction"] < 0.95:
        failures.append("fewer than 95% of frames in the 950-1050 band")
    if not report.get("kills") or not report.get("peak_leases") or not report.get("selection_updates"):
        failures.append("missing kills, buffs or interactions")
    for key in ("damaging_hits", "skill_releases", "buff_expirations", "completed_attacks"):
        if report.get("workload", {}).get(key, 0) <= 0:
            failures.append(f"missing {key}")
    if report.get("reinforcements", 0) <= 0:
        failures.append("no reinforcements")
    if soak and report.get("wave", 0) <= report.get("start_wave", 0):
        failures.append("no reinforcement wave")
    if soak:
        if any(trace["frame_peaks"].get(name, 0) <= 0 for name in
               ("draws", "gpu_ms", "hits", "area_queries", "area_candidates", "expirations", "reinforcements", "kills")):
            failures.append("missing render or combat samples")
    failures.extend(name for name in trace["timing_failures"] if soak or name != "incomplete_soak")
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--release-console", type=Path)
    parser.add_argument("--soak", action="store_true")
    parser.add_argument("--godot", type=Path, default=GODOT)
    parser.add_argument("flags", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    release = args.release_console is not None
    command = ([str(args.release_console.resolve())] if release else
               [str(args.godot), "--path", str(ROOT)])
    binary = out / "frames.bin"
    log = out / "engine.log"
    if binary.exists() or log.exists():
        parser.error("use a new output folder for each capture")
    command.extend(["--rendering-method", "forward_plus", "--resolution", "1920x1080",
                    "--disable-vsync", "--log-file", str(log), "--",
                    "--scale-real-soak" if args.soak else "--scale-real-combat",
                    f"--m4-trace={binary.as_posix()}"])
    command.extend(arg for arg in args.flags if arg != "--")
    status = None
    failures = []
    try:
        with (out / "console.log").open("wb") as stream:
            status = subprocess.run(command, cwd=args.release_console.resolve().parent if release else ROOT,
                                    stdout=stream, stderr=subprocess.STDOUT, timeout=2400 if args.soak else 600).returncode
    except subprocess.TimeoutExpired:
        failures.append("campaign timeout")
    except OSError as exc:
        failures.append(f"campaign launch failed {exc}")
    report, trace, errors = {}, None, []
    if not log.is_file():
        failures.append("missing engine log")
    else:
        lines = log.read_text(encoding="utf-8", errors="replace").splitlines()
        console = (out / "console.log").read_text(encoding="utf-8", errors="replace").splitlines()
        errors = [line for line in dict.fromkeys(lines + console)
                  if line.startswith(("SCRIPT ERROR:", "ERROR:", "SHADER ERROR:"))]
        if release and any("invalid UID:" in line for line in lines + console):
            failures.append("Windows runtime used a fallback resource path")
        markers = [line.removeprefix("M4_CAMPAIGN ") for line in lines if line.startswith("M4_CAMPAIGN ")]
        try:
            if len(markers) == 1 and isinstance(parsed := json.loads(markers[0]), dict):
                report = parsed
            else:
                failures.append("missing or duplicate campaign report")
        except ValueError:
            failures.append("malformed campaign report")
    try:
        frames = read_trace(binary)
        trace = summarize(frames)
        if "--m4-tick-trace" in args.flags:
            if report.get("step_trace_error") != 0:
                failures.append("physics trace write failed")
            trace["physics"] = analyze_steps(Path(str(binary) + ".ticks"), frames)
        if "--m4-state-proof" in args.flags:
            proof = Path(str(binary) + ".proof")
            ticks = report.get("state_proof_ticks", 0)
            if not ticks or ticks != report.get("ticks") or proof.stat().st_size != ticks * 32:
                failures.append("incomplete campaign state proof")
            if args.soak:
                failures.append("diagnostic state capture enabled during soak")
        failures.extend(evaluate(report, trace, args.soak, release))
        failures.extend(native_failures(report, args.flags))
    except (OSError, ValueError, TypeError, KeyError, IndexError) as exc:
        failures.append(f"invalid campaign evidence {exc}")
    if errors or status != 0:
        failures.append("runtime errors or abnormal exit")
    build = None
    if release:
        build, export_failures = verify_export(args.release_console)
        failures.extend(export_failures)
    summary = dict(command=command, build=build, campaign=report, trace=trace, errors=errors[:25], soak=args.soak,
                   exit_code=status, failures=failures, release_soak_passed=release and args.soak and not failures)
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps({"failures": failures, "campaign": report, "interval_ms": trace and trace["interval_ms"]}))
    return int(bool(failures))


if __name__ == "__main__":
    raise SystemExit(main())
