"""Run the fixed-tick Forward+ pressure scenarios and aggregate matched pairs."""

import argparse
import json
import math
import os
from pathlib import Path
import re
import statistics
import subprocess
import time


ROOT = Path(__file__).resolve().parents[1]
GODOT = Path(r"H:\Godot\Godot_v4.7.2-stable_mono_win64\Godot_v4.7.2-stable_mono_win64_console.exe")
SCENARIOS = ("20-towers-autocast", "200-live-combat", "extreme-combat")
METRICS = (
    "render_p50_ms", "render_p95_ms", "render_p99_ms", "physics_p95_ms",
    "draw_calls_p50", "draw_calls_p95", "vp_cpu_p50_ms", "vp_gpu_p50_ms",
    "vp_cpu_p95_ms", "vp_gpu_p95_ms", "primitives_p50",
)
WORKLOAD = (
    "seed", "sampled_ticks", "warmup_ticks", "physics_hz", "quality", "resolution",
    "renderer", "vsync", "configured_towers", "configured_enemies",
    "configured_statuses", "auto_cast_skill_count", "active_buff_leases",
    "tower_rounds", "input_rounds_per_tower", "damage_events",
    "workload", "one_tick_per_frame",
)


def marker(log, prefix):
    return next((json.loads(line[len(prefix):]) for line in log.splitlines()
                 if line.startswith(prefix)), {})


def run_sample(args, name, scenario, variant=(), remote_debug=None):
    engine_flags = ["--remote-debug", remote_debug] if remote_debug else []
    if "--one-tick-per-frame" in variant:
        engine_flags += ["--fixed-fps", "60"]
    cmd = [
        str(args.godot), "--path", str(ROOT), "--rendering-method", "forward_plus",
        "--resolution", "1920x1080", "--disable-vsync", *engine_flags,
        "--log-file", str(args.output / f"{name}.engine.log"),
        "--script", "res://tests/prototype_pressure.gd", "--", "--fixed-ticks",
        "--quality=high", "--res=1920x1080", f"--timeout-seconds={args.timeout}",
        f"--{scenario}", *variant,
    ]
    log_path = args.output / f"{name}.log"
    timed_out = False
    with log_path.open("wb") as log:
        try:
            result = subprocess.run(
                cmd, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                timeout=args.timeout + 45,
                creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
                check=False,
            )
            exit_code = result.returncode
        except subprocess.TimeoutExpired:
            timed_out = True
            exit_code = None
    log = log_path.read_text(encoding="utf-8", errors="replace")
    pressure = marker(log, "COMBAT_PRESSURE ")
    steps = marker(log, "COMBAT_STEP_MS ")
    assertion = marker(log, "COMBAT_PRESSURE_PASS ")
    script_errors = re.findall(r"^SCRIPT ERROR:.*$", log, re.MULTILINE)
    invalid = []
    if timed_out or pressure.get("timed_out"):
        invalid.append("timeout")
    if script_errors:
        invalid.append("script error")
    if (not pressure.get("valid") or pressure.get("sampled_ticks") != 600
            or steps.get("sampled_physics_steps") != 600):
        invalid.append("incomplete tick sample")
    if (pressure.get("renderer") != "forward_plus" or pressure.get("quality") != "high"
            or pressure.get("resolution") != "(1920, 1080)" or pressure.get("vsync") is not False):
        invalid.append("render configuration mismatch")
    if not assertion or exit_code not in (0, 1):
        invalid.append("unclean exit")
    sample = {
        "command": cmd, "exit_code": exit_code, "valid": not invalid,
        "invalid_reasons": invalid, "script_errors": script_errors,
        "pressure": pressure, "steps": steps, "budget_passed": assertion.get("passed"),
    }
    (args.output / f"{name}.json").write_text(json.dumps(sample, indent=2), encoding="utf-8")
    print(f"{name} valid={sample['valid']} budget={sample['budget_passed']} {invalid}", flush=True)
    return sample


def stats(values):
    return {"median": statistics.median(values), "range": [min(values), max(values)],
            "sample_count": len(values)} if values else {"sample_count": 0}


def profile_native_physics(args):
    name = "200-live-combat-native-profile"
    capture = args.output / f"{name}-{os.getpid()}.frames.json"
    port_path = Path(str(capture) + ".port")
    with (args.output / f"{name}.peer.log").open("wb") as log:
        peer = subprocess.Popen(
            [str(args.godot), "--headless", "--max-fps", "60", "--path", str(ROOT),
             "--log-file", str(args.output / f"{name}.peer.engine.log"),
             "--script", "res://tests/pressure_profiler_peer.gd", "--", str(capture)],
            cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
        )
        try:
            deadline = time.monotonic() + 30
            while (not port_path.exists() or not port_path.stat().st_size) and peer.poll() is None:
                if time.monotonic() >= deadline:
                    break
                time.sleep(0.05)
            if not port_path.exists() or not port_path.stat().st_size:
                return {"valid": False, "invalid_reasons": ["engine profiler peer failed to start"]}
            address = f"tcp://127.0.0.1:{port_path.read_text().strip()}"
            sample = run_sample(args, name, "200-live-combat", ("--native-physics-profile",), address)
            try:
                peer.wait(timeout=5)
            except subprocess.TimeoutExpired:
                pass
        finally:
            if peer.poll() is None:
                peer.terminate()
                peer.wait(timeout=10)
    if not capture.exists() or not sample["pressure"].get("native_engine_profiler"):
        sample["valid"] = False
        sample["invalid_reasons"].append("missing engine profiler frames")
    else:
        captured = json.loads(capture.read_text(encoding="utf-8"))
        frames = captured["frames"]
        signatures = captured["functions"]
        physics = {}
        animation = {}
        for frame in frames:
            offset = 7
            for _ in range(frame[6]):
                server, size = frame[offset:offset + 2]
                offset += 2
                if server == "physics_3d":
                    for index in range(offset, offset + size, 2):
                        physics.setdefault(frame[index], []).append(frame[index + 1] * 1000)
                offset += size
            for index in range(offset + 1, offset + 1 + frame[offset], 5):
                signature = signatures.get(str(frame[index]), "")
                if "AnimationMixer" in signature or "AnimationPlayer" in signature:
                    animation.setdefault(signature, []).append(frame[index + 2] * 1000)
        sample["native_profile_frames"] = len(frames)
        sample["native_physics_ms"] = {key: stats(values) for key, values in physics.items()}
        sample["profiled_animation_calls_ms"] = {key: stats(values) for key, values in animation.items()}
    (args.output / f"{name}.json").write_text(json.dumps(sample, indent=2), encoding="utf-8")
    return sample


def compare(args, scenario, label, variant, baseline=()):
    matched = []
    pairs = []
    for pair, order in enumerate(("AB", "BA", "AB"), 1):
        records = {}
        for arm in order:
            name = f"{scenario}-{label}-{pair}-{arm}"
            flags = ("--one-tick-per-frame",) if args.one_tick_per_frame else ()
            records[arm] = run_sample(args, name, scenario, flags + (variant if arm == "B" else baseline))
        a, b = (records[arm]["pressure"] for arm in "AB")
        differences = [field for field in WORKLOAD if a.get(field) != b.get(field)]
        if not math.isclose(a.get("total_damage_dealt", 0.0), b.get("total_damage_dealt", 0.0), rel_tol=1e-10):
            differences.append("total_damage_dealt")
        comparable = all(record["valid"] for record in records.values()) and not differences
        pairs.append({"pair": pair, "order": order, "comparable": comparable,
                      "different_workload": differences})
        if comparable:
            matched.append((a, b))
    return {
        "pairs": pairs,
        "metrics": {key: {
            "baseline": stats([a[key] for a, b in matched]),
            "variant": stats([b[key] for a, b in matched]),
            "paired_savings": stats([a[key] - b[key] for a, b in matched]),
        } for key in METRICS},
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, default=GODOT)
    parser.add_argument("--output", type=Path, default=ROOT / ".godot" / "pressure")
    parser.add_argument("--timeout", type=int, default=300)
    parser.add_argument("--scenario", choices=SCENARIOS, action="append")
    parser.add_argument("--hide-vfx", action="append",
                        help="Run a matched A/B series for a category or VFX resource key.")
    parser.add_argument("--baseline-vfx-dir", type=Path,
                        help="Compare saved VFX scenes under the project against the current scenes.")
    parser.add_argument("--lightning-buffer-ab", action="store_true",
                        help="Compare the streaming buffer against the current lightning mesh path.")
    parser.add_argument("--no-auto-diagnostic", action="store_true")
    parser.add_argument("--uncapped-auto-diagnostic", action="store_true")
    parser.add_argument("--native-physics-profile", action="store_true")
    parser.add_argument("--one-tick-per-frame", action="store_true",
                        help="Lock the simulation step per rendered frame in VFX comparisons only.")
    parser.add_argument("--comparisons-only", action="store_true")
    args = parser.parse_args()
    args.output = args.output.resolve()
    args.output.mkdir(parents=True, exist_ok=True)
    summary = {"baselines": {}, "vfx_comparisons": {}}
    summary_path = args.output / "summary.json"

    def save_summary():
        summary_path.write_text(json.dumps(summary, indent=2), encoding="utf-8")

    if args.baseline_vfx_dir:
        try:
            relative = args.baseline_vfx_dir.resolve().relative_to(ROOT).as_posix()
        except ValueError:
            parser.error("--baseline-vfx-dir must be inside the project")
        if not args.baseline_vfx_dir.is_dir():
            parser.error("--baseline-vfx-dir must be a directory")
        summary["vfx_scene_comparison"] = compare(
            args, "20-towers-autocast", "vfx-scenes", (),
            baseline=(f"--vfx-scenes-from=res://{relative}",),
        )
        save_summary()
    if not args.comparisons_only and not args.baseline_vfx_dir:
        for scenario in args.scenario or SCENARIOS:
            summary["baselines"][scenario] = run_sample(args, f"{scenario}-baseline", scenario)
            save_summary()
    if args.native_physics_profile:
        summary["native_physics_profile"] = profile_native_physics(args)
        save_summary()
    if args.lightning_buffer_ab:
        summary["lightning_buffer_comparison"] = compare(
            args, "20-towers-autocast", "lightning-buffer", ("--lightning-buffer",),
        )
        save_summary()
    if args.no_auto_diagnostic:
        summary["no_auto_diagnostic"] = run_sample(
            args, "extreme-combat-no-auto", "extreme-combat", ("--no-auto",),
        )
        summary["no_auto_diagnostic"]["attribution_eligible"] = False
        save_summary()
    if args.uncapped_auto_diagnostic:
        summary["uncapped_auto_diagnostic"] = run_sample(
            args, "extreme-combat-uncapped-auto", "extreme-combat", ("--uncapped-auto",),
        )
        summary["uncapped_auto_diagnostic"]["attribution_eligible"] = False
        save_summary()
    for label in args.hide_vfx or ():
        safe_label = re.sub(r"[^a-zA-Z0-9._-]", "_", label)
        summary["vfx_comparisons"][label] = compare(
            args, "20-towers-autocast", safe_label, (f"--hide-vfx={label}",),
        )
        save_summary()
    summary["render_candidates"] = sorted(
        (name for name, comparison in summary["vfx_comparisons"].items()
         if comparison["metrics"]["vp_gpu_p50_ms"]["paired_savings"].get("median", 0) > 0),
        key=lambda name: summary["vfx_comparisons"][name]["metrics"]["vp_gpu_p50_ms"]["paired_savings"]["median"],
        reverse=True,
    )[:3]
    save_summary()


if __name__ == "__main__":
    main()
