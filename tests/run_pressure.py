"""Run the fixed-tick Forward+ pressure scenarios and aggregate matched pairs."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
import time

from m4_trace import startup_failures

# Godot 4.8 Mono embeds CoreCLR. Some launchers pin DOTNET_ROOT to a private .NET 8.
if os.name == "nt":
    system_dotnet = Path(os.environ["ProgramFiles"]) / "dotnet"
    def has_core10(root):
        return any(
            p.name.split(".")[-1].isdigit() for p in (root / "shared/Microsoft.NETCore.App").glob("10.0.*"))
    if not has_core10(Path(os.environ.get("DOTNET_ROOT", "."))) and has_core10(system_dotnet):
        os.environ["DOTNET_ROOT"] = str(system_dotnet)

ROOT = Path(__file__).resolve().parents[1]
GODOT = Path(r"H:\Godot\Godot_v4.8-stable_mono_win64\Godot_v4.8-stable_mono_win64_console.exe")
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
    "workload", "one_tick_per_frame", "replay_combat_inputs",
)
PROJECTILE_EXPERIMENTS = {
    "missile-multimesh": ("200-live-combat", "extreme-combat"),
    "managed-skill-projectiles": ("extreme-combat",),
}
REFERENCE_EXPERIMENTS = {
    "automatic-skills": ("extreme-combat", "automatic_skills"),
    "rule-event-shortcut": ("extreme-combat", "damage_resolution"),
    "attack-heap": ("200-live-combat", "attack_schedule"),
    "flight-packed": ("extreme-combat", "projectile_advance"),
}
CPU_EXPERIMENTS = {
    "reuse-hit-traits": ("damage_resolution", ("20-towers-autocast",), (), ("--reuse-hit-traits",)),
    "expiry-shared-display": (
        "buff_expiry", ("extreme-combat",), ("--no-expiry-shared-display",), ("--expiry-shared-display",),
    ),
    "expiry-strongest-index": (
        "buff_expiry", ("extreme-combat",), ("--no-expiry-strongest-index",), ("--expiry-strongest-index",),
    ),
    "dispatch-grace": ("turret_physics_total", ("200-live-combat",), ("--strict-attack-dispatch",), ()),
    "rule-event-shortcut": (
        "damage_resolution", ("20-towers-autocast", "extreme-combat"),
        ("--no-rule-event-shortcut", "--no-packed-flight-step"), ("--rule-event-shortcut", "--no-packed-flight-step"),
    ),
    "flight-packed": (
        "projectile_advance", ("20-towers-autocast", "extreme-combat"),
        ("--no-rule-event-shortcut", "--no-packed-flight-step"), ("--no-rule-event-shortcut", "--packed-flight-step"),
    ),
    "accepted-defaults": (
        "damage_resolution", SCENARIOS,
        ("--no-rule-event-shortcut", "--no-packed-flight-step"), ("--rule-event-shortcut", "--packed-flight-step"),
    ),
}
STAGE_SEGMENTS = {
    "A": {"200-live-combat": "enemy_effects_tick"},
    "B": {"20-towers-autocast": "damage_resolution", "extreme-combat": "damage_resolution"},
    "C": {"20-towers-autocast": "buff_periodic", "extreme-combat": "buff_expiry"},
    "D": {"20-towers-autocast": "skills", "extreme-combat": "skills"},
}


def marker(log, prefix):
    return next((json.loads(line[len(prefix):]) for line in log.splitlines()
                 if line.startswith(prefix)), {})


def strike_failures(visual, pressure, variant):
    invalid = []
    casts = 4 if "--repeat-interval=120" in variant else 1
    expected = casts * pressure.get("configured_enemies", 0)
    if not expected or visual.get("enqueued_total") != expected or visual.get("started_total") != expected:
        invalid.append(f"expected {expected} strikes to be queued and played")
    if visual.get("recycled_total") != expected or not 0 < visual.get("max_per_frame", 0) <= 12:
        invalid.append("incomplete strike playback or more than 12 starts per frame")
    if "--stream-strikes" in variant:
        contacts = "--stream-strike-contacts" in variant
        if (visual.get("stream_bursts") != expected * (3 if contacts else 2)
                or visual.get("stream_particles") != expected * (66 if contacts else 56)):
            invalid.append("incomplete streamed strike particles")
        if "--native-stream" in variant and visual.get("native_particles") != visual.get("stream_particles"):
            invalid.append("missing native particle submissions")
    if visual.get("post_drain_queue_depth") != 0:
        invalid.append("strike queue did not drain")
    return invalid


def joint_profile_flags(base, profile):
    # The two VAT flags construct the same prototype scene as A. Neither
    # selects a combat implementation. No feature overrides on B.
    fixture = ("--ghost-vat-probe", "--dynamic-vat", "--vat-tier-diagnostics")
    return base + fixture + (("--combat-profile=candidate",) if profile == "candidate" else ())


def joint_profile_failures(sample, profile, scenario):
    pressure = sample.get("pressure", {})
    failures = startup_failures(pressure, profile)
    if failures:
        return failures
    if pressure.get("configured_enemies") != 1000 or pressure.get("physics_hz") != 60:
        failures.append("incorrect M3 joint load or physics rate")
    variants = pressure.get("phase2_variants", {})
    if not variants.get("native_vat_peak"):
        failures.append("native crowd buffer not exercised")
    if scenario == "scale-fullscreen-skill":
        flags = list(sample.get("command", ()))
        # Preserve all existing playback checks without enabling the
        # production code paths through command-line experiment flags.
        flags.extend("--" + name for name in pressure["runtime"].get("features", []))
        visual = sample.get("steps", {}).get("scale", {}).get("staggered_vfx", {})
        failures.extend(strike_failures(visual, pressure, flags))
    return failures


def run_sample(args, name, scenario, variant=(), remote_debug=None, project=ROOT):
    engine_flags = ["--remote-debug", remote_debug] if remote_debug else []
    if getattr(args, "frame_trace", False):
        variant += (f"--m4-trace={args.output / (name + '.bin')}",)
    if args.profile_phase2 and "--profile-phase2" not in variant:
        variant += ("--profile-phase2",)
    if "--one-tick-per-frame" in variant:
        engine_flags += ["--fixed-fps", "60"]
    cmd = [
        str(args.godot), "--path", str(project), "--rendering-method", "forward_plus",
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
                cmd, cwd=project, stdout=log, stderr=subprocess.STDOUT,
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
    cleanup = re.search(r"^COMBAT_PRESSURE_CLEANUP projectiles=(\d+)\s*$", log, re.MULTILINE)
    if cleanup is None or int(cleanup.group(1)) != 0:
        invalid.append("projectiles did not clear")
    for name_flag in (*PROJECTILE_EXPERIMENTS, "packed-flight-step", "rule-event-shortcut",
                      "expiry-strongest-index", "expiry-shared-display"):
        enabled = pressure.get(name_flag.replace("-", "_"))
        if f"--{name_flag}" in variant and enabled is not True:
            invalid.append(f"{name_flag} did not activate")
        if f"--no-{name_flag}" in variant and enabled is not False:
            invalid.append(f"{name_flag} did not deactivate")
    workload = pressure.get("workload", {})
    if "--cast-scratch" in variant and pressure.get("pressure_peaks", {}).get("scratch_hits_per_cast", 0) < 2:
        invalid.append("no cast scratch reuse")
    variants = pressure.get("phase2_variants", {})
    if "--native-crowd-buffer" in variant and not variants.get("native_vat_peak"):
        invalid.append("native crowd buffer was not exercised")
    if "--native-vat-tiers" in variant and not variants.get("native_scores"):
        invalid.append("no native distance samples")
    if "--vat-cache-order" in variant and not variants.get("optimized_indices"):
        invalid.append("no VAT triangle cache reorder")
    if "--native-first" in variant and not pressure.get("pressure_peaks", {}).get("native_first_candidates"):
        invalid.append("native first-target reduction inactive")
    if "--packed-vat-tiers" in variant and not variants.get("vat_tiers"):
        invalid.append("no VAT tier timing")
    if "--native-spatial" in variant and not variants.get("native_spatial_buckets"):
        invalid.append("no native spatial queries")
    if "--native-shadows" in variant and not variants.get("native_shadow_count"):
        invalid.append("no native shadow rows")
    if "--pose-shadow" in variant and (not variants.get("shadow_checks") or variants.get("shadow_mismatches") != 0):
        invalid.append("missing or divergent shadow poses")
    if "--ghost-vat-probe" in variant:
        phase_marker = f"GHOST_VAT_READY {pressure.get('configured_enemies', 0) - 96}"
        if phase_marker not in log or "SHADER ERROR" in log or "ERROR:" in log:
            invalid.append("Ghost VAT bake or rendering failed")
    for option, counter in (("--compact-stuns", "compact_stun_slots"), ("--batch-simple-hits", "simple_skill_hit")):
        # Scratch consumes eligible hits before the standard resolver runs.
        if option == "--batch-simple-hits" and "--cast-scratch" in variant:
            continue
        if option in variant and not pressure.get("pressure_peaks", {}).get(counter):
            invalid.append(f"{option} did not execute")
    for option, counter in (("--native-ranges", "native_range_rows"),
                            ("--pose-authority", "native_quiet_rows"),
                            ("--timed-control-store", "timed_control_slots"),
                            ("--cohort-stuns", "cohort_stuns"),
                            ("--quiet-strikes", "quiet_strikes"),
                            ("--native-stun-insert", "native_stun_inserts"),
                            ("--native-stun-resume", "native_stun_prefix"),
                            ("--combat-batch", "batch_damage_commits")):
        if option in variant and not pressure.get("pressure_peaks", {}).get(counter):
            invalid.append(f"{option} did not execute")
    if "--native-corridor" in variant and not pressure.get("pressure_peaks", {}).get("native_corridor_rows"):
        invalid.append("native corridor not exercised")
    if "--movement-kernel" in variant and not pressure.get("pressure_peaks", {}).get("kernel_moved"):
        invalid.append("movement kernel not exercised")
    phase3 = None
    if scenario == "scale-runtime-churn":
        if workload.get("churn_replacements") != 120:
            invalid.append("expected 120 live replacements")
        if "--incremental-corridor" in variant and (
            workload.get("corridor_configure", 0) or workload.get("corridor_append") != 120
            or workload.get("corridor_remove") != 120
        ):
            invalid.append("incomplete incremental corridor coverage")
    if scenario in ("scale-move", "scale-combat", "scale-runtime-churn"):
        phase3 = (pressure.get("render_p95_ms", math.inf) <= 16.67
                  and pressure.get("render_p99_ms", math.inf) <= 22
                  and pressure.get("avg_physics_steps", math.inf) <= 1.15)
        if scenario == "scale-combat":
            phase3 = phase3 and pressure.get("firing_towers") == 30 and pressure.get("total_damage_dealt", 0) > 0
    if scenario == "scale-fullscreen-skill":
        visual = steps.get("scale", {}).get("staggered_vfx", {})
        invalid.extend(strike_failures(visual, pressure, variant))
        segments = steps.get("segments", {})
        cast = segments.get("fullscreen_cast", {}).get("peak", math.inf)
        control = segments.get("control_callbacks", {}).get("peak", math.inf)
        phase3 = 0 < cast <= 25 and 0 < control <= 5 and pressure.get("render_p95_ms", math.inf) <= 16.67
    if "--missile-multimesh" in variant and (
        not workload.get("missile_visual_launches")
        or not pressure.get("pressure_peaks", {}).get("missile_instances_per_bucket")
    ):
        invalid.append("no batched missile exercised")
    if "--managed-skill-projectiles" in variant and (
        not workload.get("skill_projectile_steps")
        or not pressure.get("pressure_peaks", {}).get("skill_projectile_phase_size")
    ):
        invalid.append("no managed skill projectile exercised")
    sample = {
        "phase3_passed": None if phase3 is None or any(v.startswith("--ablate-") for v in variant) else phase3 and not invalid,
        "command": cmd, "exit_code": exit_code, "valid": not invalid,
        "invalid_reasons": invalid, "script_errors": script_errors,
        "pressure": pressure, "steps": steps, "budget_passed": assertion.get("passed"),
    }
    if "--native-physics-profile" in variant:
        sample["callback_usec_by_frame"] = marker(log, "COMBAT_CALLBACK_TIMES ")
    (args.output / f"{name}.json").write_text(json.dumps(sample, indent=2), encoding="utf-8")
    print(f"{name} valid={sample['valid']} budget={sample['budget_passed']} {invalid}", flush=True)
    return sample


def stats(values):
    return {"median": statistics.median(values), "range": [min(values), max(values)],
            "sample_count": len(values)} if values else {"sample_count": 0}


def tick_stats(values):
    summary = stats(values)
    if values:
        summary["p95"] = sorted(values)[math.ceil(0.95 * len(values)) - 1]
    return summary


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
            flags = ("--native-physics-profile",)
            if args.one_tick_per_frame:
                flags += ("--one-tick-per-frame",)
            sample = run_sample(args, name, "200-live-combat", flags, address)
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
        callback_times = sample.get("callback_usec_by_frame", {})
        if callback_times:
            paired = [(frame[3] * 1000, callback_times[str(frame[0])] / 1000)
                      for frame in frames if str(frame[0]) in callback_times and frame[3] > 0]
            sample["paired_tick_timing_ms"] = {
                "engine_physics_step": tick_stats([total for total, _ in paired]),
                "scene_physics_callbacks": tick_stats([callbacks for _, callbacks in paired]),
                "outside_scene_physics_callbacks": tick_stats([total - callbacks for total, callbacks in paired]),
            }
    (args.output / f"{name}.json").write_text(json.dumps(sample, indent=2), encoding="utf-8")
    return sample


def pair_differences(scenario, records, intentional_damage_change=False):
    a, b = (records[arm]["pressure"] for arm in "AB")
    differences = [field for field in WORKLOAD if a.get(field) != b.get(field)]
    if scenario == "scale-runtime-churn" and "workload" in differences:
        counters = {"corridor_append", "corridor_remove", "corridor_configure"}
        workloads = [{k: v for k, v in p.get("workload", {}).items() if k not in counters}
                     for p in (a, b)]
        if workloads[0] == workloads[1]:
            differences.remove("workload")
    if scenario == "scale-fullscreen-skill":
        # Start timing depends on the render clock. Verify every cue after
        # drain. The number of emit calls is internal to the batching strategy.
        if "workload" in differences:
            gameplay_counts = [
                {key: value for key, value in pressure["workload"].items() if key not in ("staggered_cues_started", "damage_batch_flushes")}
                for pressure in (a, b)
            ]
            if gameplay_counts[0] == gameplay_counts[1]:
                differences.remove("workload")
        for arm in "AB":
            visual = records[arm]["steps"].get("scale", {}).get("staggered_vfx", {})
            expected = a.get("configured_enemies")
            if (not visual.get("all_cues_played") or not expected or visual.get("enqueued_total") != expected
                    or visual.get("started_total") != expected or visual.get("post_drain_queue_depth") != 0):
                differences.append(f"{arm} did not play all configured strikes")
        if records["A"]["steps"].get("scale", {}).get("event_state_sha256") != records["B"]["steps"].get("scale", {}).get("event_state_sha256"):
            differences.append("event_state_sha256")
    if intentional_damage_change:
        outcome_fields = {"active_buff_leases", "tower_rounds", "damage_events", "workload"}
        differences = [field for field in differences if field not in outcome_fields]
    elif not math.isclose(a.get("total_damage_dealt", 0.0), b.get("total_damage_dealt", 0.0), rel_tol=1e-10):
        differences.append("total_damage_dealt")
    return differences


def compare(args, scenario, label, variant, baseline=(), baseline_project=ROOT, segment=None,
            variant_project=ROOT, callback_gate=False, intentional_damage_change=False,
            required_gain=0.05, gate_on_peak=False, peak_budget_ms=None):
    matched = []
    pairs = []
    for pair in range(1, args.pairs + 1):
        order = "AB" if pair % 2 else "BA"
        records = {}
        for arm in order:
            name = f"{scenario}-{label}-{pair}-{arm}"
            flags = ("--one-tick-per-frame",) if args.one_tick_per_frame else ()
            records[arm] = run_sample(args, name, scenario, flags + (variant if arm == "B" else baseline),
                                      project=variant_project if arm == "B" else baseline_project)
        a, b = (records[arm]["pressure"] for arm in "AB")
        differences = pair_differences(scenario, records, intentional_damage_change)
        comparable = all(record["valid"] for record in records.values()) and not differences
        pairs.append({"pair": pair, "order": order, "comparable": comparable,
                      "different_workload": differences})
        if comparable:
            for arm, pressure in zip("AB", (a, b)):
                if segment is not None:
                    if segment in ("crowd_director", "healthbars"):
                        process = pressure["phase2_process"][segment]
                        measured = {"p95": process["p95_ms"], "peak": process["peak_ms"]}
                    else:
                        measured = records[arm]["steps"]["segments"][segment]
                    pressure["segment_p95_ms"] = measured["p95"]
                    pressure["segment_peak_ms"] = measured["peak"]
                if callback_gate:
                    callbacks = records[arm]["steps"]["segments"]["physics_callbacks"]
                    pressure["physics_callbacks_p50_ms"] = callbacks["p50"]
                    pressure["physics_callbacks_p95_ms"] = callbacks["p95"]
            matched.append((a, b))
    keys = METRICS + (("segment_p95_ms", "segment_peak_ms") if segment is not None else ())
    if callback_gate:
        keys += ("physics_callbacks_p50_ms", "physics_callbacks_p95_ms")
    gate = None
    if intentional_damage_change:
        gate = {
            "passed": len(matched) == args.pairs and all(
                a["firing_towers"] <= b["firing_towers"] == b["configured_towers"] for a, b in matched
            ),
            "baseline_firing_towers": [a["firing_towers"] for a, _ in matched],
            "variant_firing_towers": [b["firing_towers"] for _, b in matched],
        }
    elif segment is not None:
        reasons = []
        if len(matched) != args.pairs:
            reasons.append(f"requires {args.pairs} comparable pairs")
        else:
            segment_key = "segment_peak_ms" if gate_on_peak else "segment_p95_ms"
            segment_improvement = statistics.median(
                (a[segment_key] - b[segment_key]) / max(a[segment_key], 1e-9)
                for a, b in matched
            )
            if required_gain is not None and segment_improvement < required_gain:
                reasons.append(f"segment improvement below {required_gain:.0%}")
            if peak_budget_ms is not None and statistics.median(b["segment_peak_ms"] for _, b in matched) > peak_budget_ms:
                reasons.append(f"variant peak did not meet {peak_budget_ms:g} ms budget")
            regression_keys = ("render_p95_ms", "physics_p95_ms")
            if callback_gate:
                regression_keys = ("render_p95_ms", "physics_callbacks_p50_ms", "physics_callbacks_p95_ms")
            for key in regression_keys:
                if statistics.median(b[key] - a[key] - max(0.5, a[key] * 0.03) for a, b in matched) > 0:
                    reasons.append(f"{key} exceeded regression allowance")
        gate = {"passed": not reasons, "reasons": reasons, "segment": segment}
    return {
        "pairs": pairs,
        "gate": gate,
        "metrics": {key: {
            "baseline": stats([a[key] for a, b in matched]),
            "variant": stats([b[key] for a, b in matched]),
            "paired_savings": stats([a[key] - b[key] for a, b in matched]),
        } for key in keys},
    }


def m3_failures(pairs, checks, fullscreen):
    failures = [f"pair {p['pair']} differs or is invalid" for p in pairs if not p["comparable"]]
    for index, sample in enumerate(checks, 1):
        if not sample["phase3_passed"]:
            failures.append(f"sample {index} failed the scenario budget or validation")
        pressure = sample["pressure"]
        if pressure.get("render_p99_ms", math.inf) > 22 or pressure.get("avg_physics_steps", math.inf) > 1.15:
            failures.append(f"sample {index} failed frame stability")
        segments = sample["steps"].get("segments", {})
        if fullscreen:
            digest = sample["steps"].get("scale", {}).get("event_state_sha256")
            if not digest or digest == hashlib.sha256().hexdigest():
                failures.append(f"sample {index} missing lightning event history")
            limits = {"damage_resolution": 8, "fullscreen_buff_acquire": 8, "control_callbacks": 5,
                      "fullscreen_cast": 25, "buff_expiry": 5}
            for label, limit in limits.items():
                if not 0 < segments.get(label, {}).get("peak", 0) <= limit:
                    failures.append(f"sample {index} failed {label} budget of {limit} ms")
        else:
            if segments.get("enemy_simulation", {}).get("mean", math.inf) > 2:
                failures.append(f"sample {index} exceeded enemy_simulation 2 ms")
            if segments.get("enemy_effects_tick", {}).get("mean", math.inf) > 0.15:
                failures.append(f"sample {index} exceeded enemy_effects_tick 0.15 ms")
    return failures


def main():
    ladder = sys.argv[1:2] == ["scale-ladder"]
    if ladder:
        del sys.argv[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", type=Path, default=GODOT)
    parser.add_argument("--output", type=Path, default=ROOT / ".godot" / "pressure")
    parser.add_argument("--timeout", type=int, default=300)
    parser.add_argument("--scale-mode", action="append",
                        choices=("scale-move", "scale-combat", "scale-fullscreen-skill"))
    parser.add_argument("--enemy-count", action="append", type=int, choices=(0, 200, 500, 1000))
    parser.add_argument("--scale-clock", choices=("free", "single-step"))
    parser.add_argument("--m4-cohorts", action="store_true", help="exercise packed tiers, FIRST and batched lightning in M4 joint B")
    parser.add_argument("--m4-candidate", action="store_true", help="apply campaign candidate to M3 joint B samples")
    parser.add_argument("--m4-profile", choices=("candidate", "default"),
                        help="M3 joint B uses the same runtime as the M4 campaign")
    parser.add_argument("--m3-ab", choices=("poses", "effects", "ranges", "control", "damage", "vat", "joint"))
    parser.add_argument("--pose-shadow-ab", action="store_true")
    parser.add_argument("--frame-trace", action="store_true")
    parser.add_argument("--m4-ab", choices=("churn", "shadows", "spatial", "joint", "first", "cache"))
    parser.add_argument("--scale-ab", action="store_true", help="Compare legacy and batched full-screen lightning.")
    parser.add_argument("--crowd-control-ab", action="store_true")
    parser.add_argument("--packed-control-ab", action="store_true")
    parser.add_argument("--flat-control-ab", action="store_true")
    parser.add_argument("--combined-control-ab", action="store_true")
    parser.add_argument("--prepared-strikes-ab", action="store_true")
    parser.add_argument("--combat-kernel-ab", action="store_true")
    parser.add_argument("--cast-scratch-ab", action="store_true")
    parser.add_argument("--joint-ablation", action="store_true")
    parser.add_argument("--movement-kernel-ab", action="store_true")
    parser.add_argument("--native-corridor-ab", action="store_true")
    parser.add_argument("--ghost-vat-ab", action="store_true")
    parser.add_argument("--vat-flash-ab", action="store_true")
    parser.add_argument("--native-crowd-ab", action="store_true")
    parser.add_argument("--mover-sample-ab", action="store_true")
    parser.add_argument("--crowd-walk-lod-ab", action="store_true")
    parser.add_argument("--unit-hud-ab", action="store_true")
    parser.add_argument("--aoe-buff-source-ab", action="store_true")
    parser.add_argument("--guaranteed-skill-ab", action="store_true")
    parser.add_argument("--profile-phase2", action="store_true")
    parser.add_argument("--scale-ablations", action="store_true", help="Run isolated rendering ablations for scale-move.")
    parser.add_argument("--scenario", choices=SCENARIOS, action="append")
    parser.add_argument("--pairs", type=int, choices=(3, 5), default=3)
    parser.add_argument("--cpu-ab", action="append", choices=CPU_EXPERIMENTS)
    parser.add_argument("--stage-ab", action="append", metavar="STAGE=BASELINE_PROJECT")
    parser.add_argument("--stage-variant-project", type=Path, default=ROOT)
    parser.add_argument("--hide-vfx", action="append",
                        help="Run a matched A/B series for a category or VFX resource key.")
    parser.add_argument("--baseline-vfx-dir", type=Path,
                        help="Compare saved VFX scenes under the project against the current scenes.")
    parser.add_argument("--lightning-buffer-ab", action="store_true",
                        help="Compare the streaming buffer against the current lightning mesh path.")
    parser.add_argument("--replay-inputs", action="store_true",
                        help="Run the 20-tower fixture with fixed tick-stamped inputs.")
    parser.add_argument("--projectile-ab", action="append", choices=PROJECTILE_EXPERIMENTS)
    parser.add_argument("--reference-ab", action="append", metavar="EXPERIMENT=PROJECT")
    parser.add_argument("--reference-variant-project", type=Path,
                        help="Run the B arm against the archived runtime once production has reverted an experiment.")
    parser.add_argument("--no-auto-diagnostic", action="store_true")
    parser.add_argument("--uncapped-auto-diagnostic", action="store_true")
    parser.add_argument("--native-physics-profile", action="store_true")
    parser.add_argument("--one-tick-per-frame", action="store_true",
                        help="Lock the simulation to one tick per rendered frame for comparisons or native profiling.")
    parser.add_argument("--comparisons-only", action="store_true")
    args = parser.parse_args()
    args.output = args.output.resolve()
    if args.m4_cohorts and not args.m4_candidate:
        parser.error("--m4-cohorts requires --m4-candidate")
    if args.m4_candidate and (not ladder or args.m3_ab != "joint"):
        parser.error("--m4-candidate requires scale-ladder --m3-ab joint")
    if args.m4_profile and (not ladder or args.m3_ab != "joint" or args.m4_candidate or args.m4_ab):
        parser.error("--m4-profile requires scale-ladder --m3-ab joint without manual M4 switches")
    args.output.mkdir(parents=True, exist_ok=True)
    if ladder:
        results = {}
        scenarios = ("scale-move", "scale-combat", "scale-fullscreen-skill")
        if args.m4_ab:
            if args.m3_ab or args.pose_shadow_ab or args.scale_mode or args.enemy_count not in (None, [1000]):
                parser.error("M4 comparisons select their own 1000-unit scenarios")
            args.enemy_count = [1000]
            scenarios = ("scale-runtime-churn",) if args.m4_ab == "churn" else ("scale-combat",)
        if args.m3_ab or args.pose_shadow_ab:
            if args.enemy_count is None:
                args.enemy_count = [1000]
            if args.m3_ab in ("control", "damage", "vat"):
                scenarios = ("scale-fullscreen-skill",)
        for scenario in args.scale_mode or scenarios:
            counts = args.enemy_count or ((0, 200, 500, 1000) if scenario == "scale-move" else (200, 500, 1000))
            for count in counts:
                if count == 0 and scenario != "scale-move":
                    parser.error("only scale-move accepts zero enemies")
                base = (f"--enemy-count={count}",)
                for clock, flags in (("free", ()), ("single-step", ("--one-tick-per-frame",))):
                    if args.scale_clock and clock != args.scale_clock:
                        continue
                    name = f"{scenario}-{count}-{clock}"
                    if args.m4_ab:
                        args.one_tick_per_frame = clock == "single-step"
                        common = base + ("--movement-kernel", "--native-corridor", "--ghost-vat-probe",
                                         "--dynamic-vat", "--native-crowd-buffer", "--pose-authority",
                                         "--sparse-effects", "--native-ranges")
                        options = {"churn": ("--incremental-corridor",), "shadows": ("--native-shadows",),
                                   "spatial": ("--native-spatial",),
                                   "joint": ("--native-spatial", "--native-shadows", "--incremental-corridor")}
                        if args.m4_ab in ("first", "cache"):
                            common += options["joint"] + ("--native-holds", "--native-buff-timeline",
                                "--direct-movement-control", "--sparse-hud", "--native-hud", "--range-effects",
                                "--regen-ranges", "--compact-damage-tags", "--preserve-ranges", "--indexed-loot",
                                "--cache-enemy-layout", "--merge-vat-surfaces", "--vat-tier-diagnostics")
                            options["first"] = ("--native-first", "--packed-vat-tiers")
                            if args.m4_ab == "cache":
                                common += options["first"]
                                options["cache"] = ("--native-vat-tiers", "--vat-cache-order")
                        name += "-" + args.m4_ab
                        results[name] = compare(args, scenario, name, common + options[args.m4_ab], baseline=common,
                                                callback_gate=True, segment="tower_targeting" if args.m4_ab in ("spatial", "joint", "first", "cache") else "enemy_simulation")
                        checks = [json.loads((args.output / f"{scenario}-{name}-{i}-B.json").read_text(encoding="utf-8"))
                                  for i in range(1, args.pairs + 1)]
                        failures = m3_failures(results[name]["pairs"], checks, False)
                        results[name].update(release_failures=failures, release_passed=not failures)
                    elif args.m3_ab:
                        if count != 1000:
                            parser.error("M3 comparisons require 1000 units")
                        args.one_tick_per_frame = clock == "single-step"
                        common = base + ("--movement-kernel", "--native-corridor", "--ghost-vat-probe",
                                         "--dynamic-vat", "--native-crowd-buffer")
                        parts = {"poses": ("--pose-authority",), "effects": ("--sparse-effects",)}
                        fullscreen = scenario == "scale-fullscreen-skill"
                        if fullscreen:
                            common += ("--batch-sky-lightning", "--prepare-strike-hits", "--flat-unit-control",
                                       "--cast-scratch", "--batch-simple-hits")
                            parts.update(control=("--timed-control-store",), damage=("--combat-batch",),
                                         vat=("--vat-controls",))
                        parts["ranges"] = ("--native-ranges",)
                        if args.m3_ab == "ranges":
                            common += parts["poses"] + parts["effects"]
                        if args.m3_ab != "joint" and args.m3_ab not in parts:
                            parser.error("control, damage and vat require scale-fullscreen-skill")
                        variant = common + (sum(parts.values(), ()) if args.m3_ab == "joint" else parts[args.m3_ab])
                        if args.m4_candidate:
                            if scenario == "scale-combat":
                                variant += ("--native-spatial",)
                            variant += ("--native-shadows", "--incremental-corridor",
                                        "--native-holds", "--native-buff-timeline", "--direct-movement-control",
                                        "--sparse-hud", "--native-hud", "--range-effects", "--regen-ranges",
                                        "--compact-damage-tags", "--preserve-ranges", "--indexed-loot",
                                        "--cache-enemy-layout", "--merge-vat-surfaces")
                        if args.m4_cohorts:
                            variant += ("--packed-vat-tiers", "--vat-tier-diagnostics", "--split-vitals", "--unit-pool", "--native-vitals")
                            if scenario == "scale-combat":
                                variant += ("--native-first",)
                            if fullscreen:
                                variant += ("--cohort-stuns", "--quiet-strikes", "--quiet-near-strikes",
                                            "--native-stun-resume", "--native-stun-insert", "--watch-vfx-lights",
                                            "--sleep-cold-bolts", "--stream-strikes", "--stream-strike-contacts",
                                            "--mesh-strikes", "--packed-holds", "--group-deadlines", "--packed-strike-cues",
                                            "--joined-holds", "--native-stream", "--timed-scorch")
                        common += ("--combat-profile=manual",)
                        variant = (joint_profile_flags(base, args.m4_profile) if args.m4_profile
                                   else variant + ("--combat-profile=manual",))
                        name += "-" + args.m3_ab
                        results[name] = compare(args, scenario, name, variant, baseline=common, callback_gate=True,
                                                segment="fullscreen_cast" if fullscreen else "enemy_simulation",
                                                gate_on_peak=fullscreen, peak_budget_ms=25 if fullscreen else None)
                        checks = [json.loads((args.output / f"{scenario}-{name}-{i}-B.json").read_text(encoding="utf-8"))
                                  for i in range(1, args.pairs + 1)]
                        if fullscreen and args.m3_ab == "joint":
                            repeated = name + "-repeat"
                            results[repeated] = run_sample(args, repeated, scenario, flags + variant + ("--repeat-interval=120",))
                            checks.append(results[repeated])
                        results[name]["release_failures"] = m3_failures(results[name]["pairs"], checks, fullscreen)
                        if args.m4_profile:
                            results[name]["profile"] = args.m4_profile
                            for i, sample in enumerate(checks, 1):
                                for reason in joint_profile_failures(sample, args.m4_profile, scenario):
                                    results[name]["release_failures"].append(f"sample {i} {reason}")
                        results[name]["release_passed"] = not results[name]["release_failures"]
                    elif args.pose_shadow_ab:
                        if count != 1000:
                            parser.error("pose shadow requires 1000 enemies")
                        args.one_tick_per_frame = clock == "single-step"
                        common = base + ("--movement-kernel", "--native-corridor", "--ghost-vat-probe",
                                         "--dynamic-vat", "--native-crowd-buffer")
                        if scenario == "scale-fullscreen-skill":
                            common += ("--batch-sky-lightning", "--prepare-strike-hits", "--compact-stuns",
                                       "--batch-simple-hits", "--flat-unit-control", "--cast-scratch")
                        results[name] = compare(args, scenario, name, common + ("--pose-shadow",),
                                                baseline=common, callback_gate=True)
                    elif args.native_crowd_ab:
                        if scenario not in ("scale-move", "scale-combat") or count != 1000:
                            parser.error("native crowd comparison requires 1000 units")
                        args.one_tick_per_frame = clock == "single-step"
                        common = base + ("--movement-kernel", "--native-corridor", "--ghost-vat-probe", "--dynamic-vat")
                        results[name] = compare(args, scenario, name, common + ("--native-crowd-buffer",),
                                                baseline=common, callback_gate=True)
                    elif args.vat_flash_ab:
                        if scenario != "scale-combat" or count != 1000:
                            parser.error("flash comparison requires scale-combat with 1000 units")
                        args.one_tick_per_frame = clock == "single-step"
                        common = base + ("--movement-kernel", "--native-corridor", "--ghost-vat-probe", "--dynamic-vat")
                        results[name] = compare(args, scenario, name, common,
                                                baseline=common + ("--legacy-vat-flash",), callback_gate=True)
                    elif args.ghost_vat_ab:
                        if scenario not in ("scale-move", "scale-combat") or count != 1000:
                            parser.error("Ghost VAT probe requires scale-move or scale-combat with 1000 units")
                        args.one_tick_per_frame = clock == "single-step"
                        common = base + ("--movement-kernel", "--native-corridor")
                        results[name] = compare(args, scenario, name, common + ("--ghost-vat-probe", "--dynamic-vat"),
                                                baseline=common, callback_gate=True)
                    elif args.native_corridor_ab:
                        args.one_tick_per_frame = clock == "single-step"
                        results[name] = compare(args, scenario, name, base + ("--movement-kernel", "--native-corridor"),
                                                baseline=base, segment="enemy_simulation", callback_gate=True)
                    elif args.movement_kernel_ab:
                        args.one_tick_per_frame = clock == "single-step"
                        results[name] = compare(args, scenario, name, base + ("--movement-kernel",),
                                                baseline=base, segment="enemy_simulation", callback_gate=True)
                    elif args.joint_ablation:
                        if scenario != "scale-move" or count != 1000 or clock != "single-step":
                            parser.error("joint ablation requires scale-move, 1000 enemies and single-step")
                        args.one_tick_per_frame = True
                        diag = base + ("--profile-phase2",)
                        for key, modes in {
                            "visual": ("strip-visual",),
                            "physics": ("strip-physics-children",),
                            "freeze": ("freeze-animation",),
                            "hidden": ("freeze-animation", "hide-visual"),
                            "proxy": ("proxy-multimesh",),
                            "joint": ("strip-visual", "strip-physics-children"),
                        }.items():
                            results[key] = compare(args, scenario, key, diag + tuple("--ablate-" + m for m in modes),
                                                   baseline=diag, callback_gate=True)
                            (args.output / "summary.json").write_text(json.dumps(results, indent=2), encoding="utf-8")
                    elif args.unit_hud_ab or args.crowd_walk_lod_ab:
                        if scenario == "scale-fullscreen-skill" and not args.unit_hud_ab:
                            parser.error("Crowd comparisons require scale-move or scale-combat")
                        args.one_tick_per_frame = clock == "single-step"
                        diagnostics = base + ("--profile-phase2",)
                        fullscreen_hud = args.unit_hud_ab and scenario == "scale-fullscreen-skill"
                        if args.unit_hud_ab:
                            option = "--coalesce-unit-hud"
                            segment = "damage_resolution" if fullscreen_hud else "healthbars"
                        else:
                            option = "--crowd-walk-lod-five"
                            segment = "crowd_director"
                        baseline_diagnostics = diagnostics + (
                            "--legacy-unit-hud" if args.unit_hud_ab else "--legacy-crowd-walk-lod",)
                        results[name] = compare(args, scenario, name, diagnostics + (option,),
                                                baseline=baseline_diagnostics, segment=segment, callback_gate=True,
                                                gate_on_peak=fullscreen_hud)
                    elif args.mover_sample_ab:
                        if scenario == "scale-fullscreen-skill":
                            parser.error("--mover-sample-ab requires scale-move or scale-combat")
                        args.one_tick_per_frame = clock == "single-step"
                        results[name] = compare(args, scenario, name, base + ("--reuse-mover-sample",),
                                                baseline=base + ("--legacy-mover-sample",),
                                                segment="enemy_mover_step", callback_gate=True)
                    elif args.guaranteed_skill_ab:
                        if scenario != "scale-fullscreen-skill":
                            parser.error("--guaranteed-skill-ab requires --scale-mode scale-fullscreen-skill")
                        args.one_tick_per_frame = clock == "single-step"
                        results[name] = compare(args, scenario, name, base + ("--skip-guaranteed-skill-evasion",),
                                                baseline=base, segment="damage_resolution",
                                                callback_gate=True, gate_on_peak=True, peak_budget_ms=20)
                    elif args.aoe_buff_source_ab:
                        if scenario != "scale-fullscreen-skill":
                            parser.error("--aoe-buff-source-ab requires --scale-mode scale-fullscreen-skill")
                        args.one_tick_per_frame = clock == "single-step"
                        results[name] = compare(args, scenario, name, base + ("--prepare-aoe-buff-source",),
                                                baseline=base, segment="fullscreen_buff_acquire",
                                                callback_gate=True, gate_on_peak=True, peak_budget_ms=20)
                    elif args.crowd_control_ab or args.packed_control_ab or args.flat_control_ab or args.combined_control_ab:
                        if scenario != "scale-fullscreen-skill":
                            parser.error("--crowd-control-ab requires --scale-mode scale-fullscreen-skill")
                        args.one_tick_per_frame = clock == "single-step"
                        control_flag = "--packed-control-leases" if args.packed_control_ab else "--stagger-crowd-control-poses"
                        if args.combined_control_ab:
                            flags = ("--flat-unit-control", "--stagger-crowd-control-poses")
                        elif args.flat_control_ab:
                            flags = ("--flat-unit-control",)
                        else:
                            flags = (control_flag,)
                        results[name] = compare(args, scenario, name, base + flags,
                                                baseline=base, segment="control_callbacks",
                                                callback_gate=True, gate_on_peak=True, peak_budget_ms=5)
                    elif args.cast_scratch_ab:
                        if scenario != "scale-fullscreen-skill":
                            parser.error("cast scratch requires scale-fullscreen-skill")
                        args.one_tick_per_frame = clock == "single-step"
                        common = base + ("--batch-sky-lightning", "--prepare-strike-hits", "--compact-stuns",
                                         "--batch-simple-hits", "--flat-unit-control", "--stagger-crowd-control-poses")
                        results[name] = compare(args, scenario, name, common + ("--cast-scratch",),
                                                baseline=common, segment="fullscreen_cast", callback_gate=True,
                                                gate_on_peak=True, peak_budget_ms=25)
                        if count == 1000:
                            repeated = name + "-repeat"
                            results[repeated] = run_sample(args, repeated, scenario, flags + common + (
                                "--cast-scratch", "--repeat-interval=120"))
                            if not results[repeated]["phase3_passed"]:
                                results[name]["gate"]["passed"] = False
                                results[name]["gate"]["reasons"].append("repeat exceeded Phase 3 budget")
                    elif args.prepared_strikes_ab or args.combat_kernel_ab:
                        if scenario != "scale-fullscreen-skill":
                            parser.error("--prepared-strikes-ab requires --scale-mode scale-fullscreen-skill")
                        args.one_tick_per_frame = clock == "single-step"
                        candidate = ("--batch-sky-lightning", "--prepare-strike-hits")
                        if args.combat_kernel_ab:
                            candidate += ("--compact-stuns", "--batch-simple-hits", "--flat-unit-control",
                                          "--stagger-crowd-control-poses")
                        results[name] = compare(args, scenario, name,
                                                base + candidate,
                                                baseline=base + ("--legacy-sky-lightning",),
                                                segment="fullscreen_cast", callback_gate=True,
                                                gate_on_peak=True, peak_budget_ms=25 if args.combat_kernel_ab else 50)
                        if count == 1000:
                            repeated = name + "-repeat"
                            results[repeated] = run_sample(args, repeated, scenario, base + flags + candidate + (
                                "--repeat-interval=120",))
                            if not results[repeated]["valid"] or (args.combat_kernel_ab and not results[repeated]["phase3_passed"]):
                                gate = results[name]["gate"]
                                gate["passed"] = False
                                gate["reasons"].append("repeated strikes failed validation")
                            if args.combat_kernel_ab:
                                for pair in range(1, args.pairs + 1):
                                    path = args.output / f"{scenario}-{name}-{pair}-B.json"
                                    if not json.loads(path.read_text(encoding="utf-8"))["phase3_passed"]:
                                        gate = results[name]["gate"]
                                        gate["passed"] = False
                                        gate["reasons"].append(f"pair {pair} exceeded cast or control budget")
                    elif args.scale_ab:
                        if scenario != "scale-fullscreen-skill":
                            parser.error("--scale-ab requires --scale-mode scale-fullscreen-skill")
                        args.one_tick_per_frame = clock == "single-step"
                        results[name] = compare(args, scenario, name, base + ("--batch-sky-lightning",),
                                                baseline=base + ("--legacy-sky-lightning",),
                                                segment="fullscreen_cast", callback_gate=True, gate_on_peak=True)
                    else:
                        results[name] = run_sample(args, name, scenario, base + flags)
                        if scenario == "scale-move" and count > 0 and args.scale_ablations:
                            for ablation in ("hide-enemies", "no-anim", "no-healthbars", "no-map-shadows"):
                                entry = name + "-" + ablation
                                results[entry] = run_sample(args, entry, scenario, base + flags + ("--ablate-" + ablation,))
                        if scenario == "scale-fullscreen-skill" and count == 1000:
                            repeated = name + "-repeat"
                            results[repeated] = run_sample(args, repeated, scenario, base + flags + ("--repeat-interval=120",))
                    (args.output / "summary.json").write_text(json.dumps(results, indent=2), encoding="utf-8")
        return
    summary = {"baselines": {}, "vfx_comparisons": {}}
    references = {}
    stages = {}
    for reference in args.stage_ab or ():
        stage, separator, path = reference.partition("=")
        project = Path(path).resolve()
        if not separator or stage not in STAGE_SEGMENTS or not (project / "project.godot").is_file():
            parser.error("--stage-ab requires a stage from A to D and an alternate Godot project")
        stages[stage] = project
    for reference in args.reference_ab or ():
        label, separator, path = reference.partition("=")
        reference_project = Path(path).resolve()
        if not separator or label not in REFERENCE_EXPERIMENTS or not (reference_project / "project.godot").is_file():
            parser.error("--reference-ab requires a known experiment and an alternate Godot project")
        references[label] = reference_project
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
    if args.replay_inputs and not args.lightning_buffer_ab and not (args.cpu_ab or stages):
        summary["replay_inputs"] = run_sample(
            args, "20-towers-replay", "20-towers-autocast", ("--replay-combat-inputs",),
        )
        save_summary()
    if args.lightning_buffer_ab:
        replay = ("--replay-combat-inputs",) if args.replay_inputs else ()
        summary["lightning_buffer_comparison"] = compare(
            args, "20-towers-autocast", "lightning-buffer", replay + ("--lightning-buffer",),
            baseline=replay,
        )
        save_summary()
    if args.projectile_ab or references:
        summary["projectile_comparisons"] = {}
        segments = {
            "missile-multimesh": "missile_visual_submit",
            "managed-skill-projectiles": "skill_projectile_advance",
        }
        for label in args.projectile_ab or ():
            for scenario in PROJECTILE_EXPERIMENTS[label]:
                if args.scenario and scenario not in args.scenario:
                    continue
                result = compare(args, scenario, label, (f"--{label}",), segment=segments[label])
                summary["projectile_comparisons"][f"{label}/{scenario}"] = result
                save_summary()
        for label, project in references.items():
            scenario, segment = REFERENCE_EXPERIMENTS[label]
            variant_project = args.reference_variant_project.resolve() if args.reference_variant_project else ROOT
            if label != "flight-packed" and args.reference_variant_project is None:
                parser.error("retesting a reverted runtime requires --reference-variant-project")
            variant = ("--packed-flight-step",) if label == "flight-packed" and variant_project == ROOT else ()
            result = compare(args, scenario, label, variant, baseline_project=project,
                             variant_project=variant_project, segment=segment)
            result["baseline_project"] = str(project)
            result["variant_project"] = str(variant_project)
            result["baseline_fixture_sha256"] = hashlib.sha256(
                (project / "tests/prototype_pressure.gd").read_bytes()
            ).hexdigest()
            summary["projectile_comparisons"][label] = result
            save_summary()
    if args.cpu_ab or stages:
        summary["cpu_comparisons"] = {}
        for label in args.cpu_ab or ():
            segment, scenarios, baseline, variant = CPU_EXPERIMENTS[label]
            for scenario in scenarios:
                if args.scenario and scenario not in args.scenario:
                    continue
                replay = ("--replay-combat-inputs",) if args.replay_inputs and scenario == "20-towers-autocast" else ()
                summary["cpu_comparisons"][f"{label}/{scenario}"] = compare(
                    args, scenario, label,
                    replay + variant,
                    baseline=replay + baseline,
                    segment=segment, callback_gate=True,
                    intentional_damage_change=label == "dispatch-grace",
                    required_gain=None if label == "accepted-defaults" and scenario == "200-live-combat" else 0.05,
                )
                save_summary()
        for stage, baseline_project in stages.items():
            for scenario, segment in STAGE_SEGMENTS[stage].items():
                if args.scenario and scenario not in args.scenario:
                    continue
                replay = ("--replay-combat-inputs",) if args.replay_inputs and scenario == "20-towers-autocast" else ()
                result = compare(
                    args, scenario, f"stage-{stage}", replay, baseline=replay, segment=segment, callback_gate=True,
                    baseline_project=baseline_project, variant_project=args.stage_variant_project.resolve(),
                    required_gain=0.15 if stage == "B" else 0.05,
                    gate_on_peak=stage == "C" and scenario == "20-towers-autocast",
                )
                if result["gate"]["passed"]:
                    if stage == "C" and scenario == "extreme-combat" and result["metrics"]["segment_peak_ms"]["variant"]["median"] >= 60:
                        result["gate"]["reasons"].append("median expiry peak exceeded 60 ms")
                    if stage == "D" and result["metrics"]["render_p95_ms"]["paired_savings"]["median"] <= 0:
                        result["gate"]["reasons"].append("render P95 did not improve")
                    result["gate"]["passed"] = not result["gate"]["reasons"]
                summary["cpu_comparisons"][f"stage-{stage}/{scenario}"] = result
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
