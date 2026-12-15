"""Run the campaign from Main in development or from an exported Windows console."""

import argparse
import json
import subprocess
from pathlib import Path

from m4_pack import verify_pack
from export_m4_windows import sha256
from m4_trace import (WORK, REGULAR, EXTREME, analyze_steps, read_trace, summarize,
                      inspect_campaign_proof, compare_campaign_proofs, startup_failures,
                      migration_diagnostics)
from run_pressure import GODOT, ROOT
from compare_m4_campaigns import ROSTER

ROSTERS = {
    REGULAR: dict.fromkeys(ROSTER, 5),
    EXTREME: dict.fromkeys(["zhu_xian_crossbow", "zhen_yue_cannon", "flame_sovereign",
                            "frost_empress", "jiu_xiao_thunder", "ba_gua_aura", "tide_emperor",
                            "gravity_pylon", "storm_spirit", "starfall_oracle"], 3),
}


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


def capture_profile(flags):
    """Test instrumentation may be present even on a default-profile capture."""
    if "--combat-profile=production" in flags:
        return "production"
    if "--combat-profile=candidate" in flags:
        return "candidate"
    if all(arg == "--" or arg.startswith("--m4-") for arg in flags):
        return "default"
    return "diagnostic"


def unique_report_fields(pairs):
    # json.loads normally keeps the last value, hiding duplicate ledger keys.
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("duplicate campaign field")
    return fields


def coverage_breakdown(report, detail, delta):
    """Independent events, measured after warmup. Never replace admission totals."""
    totals = dict(hits=report["workload"]["damaging_hits"], kills=report["kills"],
                  expirations=report["workload"]["buff_expirations"])
    result = {}
    for name, total in totals.items():
        parts = detail["coverage"][name]
        if any(type(n) is not int or n < 0 for n in parts.values()):
            raise ValueError("invalid coverage count")
        residual = total - sum(parts.values())
        observed = parts.get("numeric" if name == "expirations" else "native", 0)
        world_residual = delta[name] - observed
        proxy_match = name != "hits" or parts.get("proxy", 0) == delta["script_hits"]
        result[name] = dict(parts=parts, counted=sum(parts.values()), total=total,
                            world=delta[name], gap=total - delta[name], residual=residual,
                            world_residual=world_residual, proxy_match=proxy_match,
                            passed=not (residual or world_residual or parts.get("unknown")) and proxy_match)
    return result


def world_coverage(report, story=False):
    """Compare independent campaign and World counters, excluding warmup work.

    'live' includes all enemies (also Boss/elite bindings), never towers.
    'node_free' excludes permanently resident ordinary enemies. Temporary
    render/selection proxies do not change the logical row's residency.
    """
    evidence = migration_diagnostics(report, story)
    errors, delta = evidence["failures"], evidence["delta"]
    if not delta:
        return evidence
    if not story and "TDCombatWorld" not in report.get("native_classes", []):
        errors.append("missing TDCombatWorld")
    snapshots = [("finish", report["world"], report.get("live"))]
    if not story:
        snapshots.append(("start", report["world_start"], report.get("initial_live")))
    for label, sample, observed in snapshots:
        if not story and sample["live"] != observed:
            errors.append(f"World {label} population differs from campaign")
        if sample["fallbacks"]:
            errors.append(f"permanent ordinary enemy nodes at {label}")
        if label == "start" and sample["ordinary"] == 0:
            errors.append("no ordinary enemies in World")
    if evidence["roster"]["ordinary_actor_admissions"]:
        errors.append("ordinary enemies admitted as permanent actors")
    if delta["script_hits"]:
        errors.append("damage resolved through script proxies")
    if delta["rejected"]:
        errors.append("World rejected commands")
    if not story and delta.get("growths"):
        errors.append("World capacity grew during the measured window")
    for key in ("spawned", "retired", "hits", "leases", "kills", "reused"):
        if delta.get(key) == 0:
            errors.append(f"no measured World {key}")
    expected = {"kills": report.get("battle_kills" if story else "kills")}
    if not story:
        expected.update(hits=report.get("workload", {}).get("damaging_hits"),
                        expirations=report.get("workload", {}).get("buff_expirations"))
        if delta.get("spawned", 0) < report.get("reinforcements", 0):
            errors.append("World missed reinforcements")
    ledger = report.get("combat_coverage")
    schema = {"kills": {"native", "elite", "boss"}}
    if not story:
        schema.update(hits={"native", "elite", "boss", "proxy"},
                      expirations={"numeric", "actor", "alias", "control", "script",
                                   "retired_during_expiry", "retained_slot"})
    evidence["raw_gap"] = {k: v - delta[k] for k, v in expected.items()
                           if type(v) is int and k in delta}
    if (not isinstance(ledger, dict) or set(ledger) != {"version", "pending", "parts"}
            or type(ledger["version"]) is not int or ledger["version"] != 1
            or type(ledger["pending"]) is not int or ledger["pending"] != 0
            or not isinstance(ledger["parts"], dict) or ledger["parts"].keys() != schema.keys()):
        errors.append("missing or invalid combat coverage ledger")
        return evidence
    evidence["ledger_version"] = ledger["version"]
    for key, total in expected.items():
        parts = ledger["parts"][key]
        if (not isinstance(parts, dict) or parts.keys() != schema[key]
                or any(type(n) is not int or n < 0 for n in parts.values())
                or type(total) is not int or total < 0):
            errors.append(f"invalid {key} classification")
            continue
        residual = total - sum(parts.values())
        evidence["unexplained_" + key] = residual
        if residual:
            errors.append(f"unexplained {key}")
        if parts["numeric" if key == "expirations" else "native"] != delta.get(key):
            errors.append(f"World {key} differs from native ledger")
        if key == "hits" and parts["proxy"] != delta["script_hits"]:
            errors.append("proxy hit ledger mismatch")
    return evidence


def native_failures(report, flags):
    profile = capture_profile(flags)
    if profile != "diagnostic":
        return startup_failures(report, profile) + world_coverage(report)["failures"]
    # Preserve the explicit micro-switch diagnostics for historical A/B runs.
    # These can never certify a production campaign.
    required = {"--native-corridor": "TDCorridor", "--pose-authority": "TDEnemyPoses",
                "--native-crowd-buffer": "TDCrowdBuffer", "--native-spatial": "TDSpatialQuery",
                "--native-hud": "TDHudGeometry", "--native-buff-timeline": "TDBuffTimeline",
                "--native-vitals": "TDCombatWorld"}
    errors = [f"missing {name}" for flag, name in required.items()
              if flag in flags and name not in report.get("native_classes", [])]
    if "--native-buff-timeline" in flags and not report.get("native_timeline"):
        errors.append("native buff timeline inactive")
    if "--native-vitals" in flags:
        if not report.get("vitals_expected") or report.get("native_vitals") != report["vitals_expected"]:
            errors.append("native health bindings incomplete")
    if "--unit-pool" in flags:
        checks = ["movement_pool_growths", "vital_pool_growths", "cleanup_pool_growths",
                  "control_pool_growths", "roster_growths", "visual_roster_growths", "movement_row_delta"]
        if "--native-spatial" in flags:
            checks.append("spatial_pool_growths")
        if "--native-buff-timeline" in flags:
            checks.append("event_pool_growths")
        for name in checks:
            if report.get(name) != 0:
                errors.append(f"missing or nonzero {name}")
    if "--native-magic" in flags and report.get("workload", {}).get("native_magic_hits", 0) <= 0:
        errors.append("no native magic hits")
    if "--spell-prefix" in flags and report.get("scenario") != REGULAR and report.get("workload", {}).get("native_spell_span_hits", 0) <= 0:
        errors.append("no native spell spans")
    for switch, key in (("--area-span", "native_area_span_hits"), ("--quiet-regen", "native_regen_ticks"),
                        ("--vat-deaths", "vat_deaths"), ("--direct-aura", "passive_aura_leases"),
                        ("--unit-pool", "unit_rig_reuses"), ("--pure-span", "native_pure_span_hits"),
                        ("--initial-aura", "initial_aura_scans"), ("--aura-roster", "roster_scans")):
        if report.get("scenario") == REGULAR and switch in ("--area-span", "--pure-span"):
            continue
        if switch in flags and report.get("workload", {}).get(key, 0) <= 0:
            errors.append(f"uncovered campaign path {switch}")
    if "--native-spell" in flags and report.get("workload", {}).get("native_spell_hits", 0) <= 0:
        errors.append("no native spell hits")
    if "--native-bursts" in flags and report.get("workload", {}).get("native_burst_candidates", 0) <= 0:
        errors.append("no native burst candidates")
    if "--native-ranges" in flags and report.get("peaks", {}).get("native_range_rows", 0) <= 0:
        errors.append("no native movement ranges")
    return errors


def runtime_errors(report, release):
    failures = []
    if report.get("release") != release or report.get("display") != "windows":
        failures.append("wrong runtime")
    if (report.get("renderer") != "forward_plus" or report.get("quality") != "high"
            or report.get("size") != "(1920, 1080)" or report.get("vsync") is not False):
        failures.append("render configuration")
    if (report.get("physics_hz") != 60 or report.get("arch") != "x86_64"
            or "RTX 3060" not in report.get("adapter", "")):
        failures.append("wrong hardware or physics rate")
    return failures


def evaluate_story(report, trace, stage, release):
    failures = runtime_errors(report, release)
    if (report.get("trace_error") != 0 or report.get("stage") != stage or report.get("seed") != 42
            or not report.get("won") or not report.get("rewards_saved")
            or report.get("waves") != list(range(1, 41 if stage == 1 else 21))):
        failures.append("missing complete campaign victory, rewards or frame evidence")
    actions = report.get("actions", [])
    if (not report.get("kills") or not report.get("built") or not any("card" in row for row in actions)
            or sum("built" in row for row in actions) != report.get("built")):
        failures.append("missing campaign actions")
    if trace.get("seconds", 0) < report.get("seconds", 0) - 10 or not trace.get("frame_peaks", {}).get("draws"):
        failures.append("incomplete story frames")
    failures.extend(item for item in trace["timing_failures"] if item != "incomplete_soak")
    return failures


def evaluate(report, trace, soak, release, scenario=EXTREME):
    failures = runtime_errors(report, release)
    expected = {key: report.get("workload", {}).get(key, 0) for key in WORK.values()}
    for key in ("kills", "reinforcements"):
        expected[key] = report.get(key)
    if trace.get("work_totals") != expected:
        failures.append("frame counters disagree with battle totals")
    if report.get("reason") != "finished" or report.get("trace_error") != 0:
        failures.append("campaign did not finish")
    if report.get("target") != 1000 or report.get("towers") != 30 or report.get("tower_types") != len(ROSTERS[scenario]):
        failures.append("population or roster")
    if (report.get("scenario") != scenario or report.get("roster") != ROSTERS[scenario]
            or report.get("refill_limit") != (8 if scenario == REGULAR else 64)
            or report.get("seed") != 20260401):
        failures.append("unexpected scenario, roster, admission or seed")
    activity = report.get("tower_activity", [])
    if (len(activity) != 30 or any(row.get("tower") != name for row, name in
                                  zip(activity, list(ROSTERS[scenario]) * (30 // len(ROSTERS[scenario]))))):
        failures.append("missing or reordered tower activity")
    elif soak and any(not row["actions"].get("scheduled") for row in activity):
        failures.append("inactive tower during soak")
    if report.get("ticks", 0) < (36000 if soak else 600):
        failures.append("incomplete tick window")
    if trace["live_in_band_fraction"] < 0.95:
        failures.append("fewer than 95% of frames in the 950-1050 band")
    if not report.get("kills") or not report.get("peak_leases") or report.get("selection_updates", 0) < report.get("ticks", 0) // 60:
        failures.append("missing kills, buffs or interactions")
    for key in ("damaging_hits", "skill_releases", "buff_expirations", "completed_attacks"):
        if report.get("workload", {}).get(key, 0) <= 0:
            failures.append(f"missing {key}")
    if report.get("reinforcements", 0) <= 0:
        failures.append("no reinforcements")
    if scenario == REGULAR and any(report.get("workload", {}).get(k, 0) <= 0
                                   for k in ("splash_queries", "splash_candidates", "area_entries")):
        failures.append("no regular splash or aura work")
    if soak and report.get("wave", 0) <= report.get("start_wave", 0):
        failures.append("no reinforcement wave")
    if soak:
        required = ["draws", "gpu_ms", "hits", "expirations", "reinforcements", "kills"]
        if scenario == EXTREME:
            required.extend(["area_queries", "area_candidates"])
        if any(trace["frame_peaks"].get(name, 0) <= 0 for name in required):
            failures.append("missing render or combat samples")
    failures.extend(name for name in trace["timing_failures"] if soak or name != "incomplete_soak")
    return failures


def parity_failures(report, trace, scenario, profile):
    """Fixed-clock replay proves behavior only. Never treat it as a timed run."""
    errors = startup_failures(report, profile)
    if (report.get("scenario") != scenario or report.get("roster") != ROSTERS[scenario]
            or report.get("target") != 1000 or report.get("towers") != 30
            or report.get("seed") != 20260401 or report.get("physics_hz") != 60
            or report.get("reason") != "finished" or report.get("display") != "headless"
            or report.get("trace_error") != 0 or report.get("ticks") != 600
            or trace.get("ticks") != 600 or trace.get("physics", {}).get("ticks") != 600):
        errors.append("incomplete or different fixed-clock replay")
    if not trace.get("parity", {}).get("passed"):
        errors.append("ordered state or event replay diverged")
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--release-console", type=Path)
    parser.add_argument("--soak", action="store_true")
    parser.add_argument("--scenario", choices=ROSTERS, default=REGULAR)
    parser.add_argument("--story", type=int, choices=(1, 2))
    parser.add_argument("--parity-reference", type=Path,
                        help="Compare a fixed 600-step replay with the three sidecars of this reference .bin")
    parser.add_argument("--godot", type=Path, default=GODOT)
    parser.add_argument("flags", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    if args.story and (args.soak or args.scenario != REGULAR):
        parser.error("a story is a complete standard campaign")
    profile = capture_profile(args.flags)
    if args.parity_reference:
        if args.story or args.soak or args.release_console or profile == "diagnostic":
            parser.error("parity compares a named or default development replay only")
        for item in ("--m4-tick-trace", "--m4-state-proof", "--m4-diagnostics", "--profile-pulse"):
            if item not in args.flags:
                args.flags.append(item)
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=True)
    release = args.release_console is not None
    command = ([str(args.release_console.resolve())] if release else
               [str(args.godot), "--path", str(ROOT)])
    binary = out / "frames.bin"
    log = out / "engine.log"
    if binary.exists() or log.exists():
        parser.error("use a new output folder for each capture")
    fixture = ([f"--m4-story={args.story}"] if args.story else
               ["--scale-real-soak" if args.soak else "--scale-real-combat", f"--m4-scenario={args.scenario}"])
    if args.parity_reference or (not release and "--m4-dual-curse" in args.flags):
        command.extend(["--headless", "--fixed-fps", "60", "--quit-after", "5100"])
    else:
        command.extend(["--rendering-method", "forward_plus", "--resolution", "1920x1080", "--disable-vsync"])
    if release and ("--m4-dual-curse" in args.flags or "--m4-fixed-draft" in args.flags):
        command.extend(["--fixed-fps", "60"])
    command.extend(["--log-file", str(log), "--", *fixture, f"--m4-trace={binary.as_posix()}"])
    command.extend(arg for arg in args.flags if arg != "--")
    status = None
    failures = []
    try:
        with (out / "console.log").open("wb") as stream:
            status = subprocess.run(command, cwd=args.release_console.resolve().parent if release else ROOT,
                                    stdout=stream, stderr=subprocess.STDOUT, timeout=2400 if args.soak or args.story else 600).returncode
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
        marker = "M4_STORY " if args.story else "M4_CAMPAIGN "
        markers = [line.removeprefix(marker) for line in lines if line.startswith(marker)]
        try:
            if len(markers) == 1 and isinstance(parsed := json.loads(markers[0], object_pairs_hook=unique_report_fields), dict):
                report = parsed
            else:
                failures.append("missing or duplicate campaign report")
        except ValueError:
            failures.append("malformed campaign report")
    coverage = None
    try:
        frames = read_trace(binary)
        trace = summarize(frames, args.scenario)
        if profile != "diagnostic" or report.get("world"):
            coverage = world_coverage(report, story=bool(args.story))
        if not args.story and trace["ticks"] != report.get("ticks"):
            failures.append("frame trace does not cover the campaign sample")
        if "--m4-tick-trace" in args.flags and not args.story:
            if report.get("step_trace_error") != 0:
                failures.append("physics trace write failed")
            trace["physics"] = analyze_steps(Path(str(binary) + ".ticks"), frames)
        if "--m4-state-proof" in args.flags:
            ticks = report.get("state_proof_ticks", 0)
            if args.parity_reference:
                trace["parity"] = compare_campaign_proofs(args.parity_reference, binary, 600)
                proof = trace["parity"]["candidate"]
            else:
                proof = trace["proof"] = inspect_campaign_proof(binary, ticks)
            if (ticks != report.get("ticks") or report.get("event_proof_error") != 0
                    or proof["count"] != report.get("event_proof_count")
                    or proof["counts"].get("hit") != report.get("workload", {}).get("damaging_hits")
                    or proof["counts"].get("on_unit_killed") != report.get("kills")):
                failures.append("incomplete campaign state or event proof")
            if args.soak:
                failures.append("diagnostic state capture enabled during soak")
        if args.parity_reference:
            failures.extend(parity_failures(report, trace, args.scenario, profile))
            failures.extend(coverage["failures"])
        elif args.story:
            failures.extend(evaluate_story(report, trace, args.story, release))
            if profile != "diagnostic":
                failures.extend(startup_failures(report, profile))
                failures.extend(coverage["failures"])
        else:
            failures.extend(evaluate(report, trace, args.soak, release, args.scenario))
            failures.extend(native_failures(report, args.flags))
    except (OSError, ValueError, TypeError, KeyError, IndexError, AttributeError) as exc:
        failures.append(f"invalid campaign evidence {exc}")
    if errors or status != 0:
        failures.append("runtime errors or abnormal exit")
    build = None
    if release:
        build, export_failures = verify_export(args.release_console)
        failures.extend(export_failures)
    scenario = f"story_{args.story}" if args.story else args.scenario
    certifiable = profile != "diagnostic" and set(args.flags).issubset(
        {"--", f"--combat-profile={profile}", "--m4-tick-trace"})
    if args.soak and not certifiable:
        failures.append("diagnostic arguments cannot certify a soak")
    summary = dict(command=command, scenario=scenario, build=build, campaign=report, trace=trace, errors=errors[:25], soak=args.soak,
                   profile=profile, world_coverage=coverage, exit_code=status, failures=failures)
    if "--m4-profile-cpu-detail" in command:
        detail_path = Path(str(binary) + ".cpu.json")
        if detail_path.exists() and not status:
            detail = summary["cpu_detail"] = json.loads(detail_path.read_bytes())
            if "coverage" in detail and coverage.get("delta") and not args.story:
                rows = coverage_breakdown(report, detail, coverage["delta"])
                summary["coverage_breakdown"] = rows
                failures.extend("unexplained " + k for k, v in rows.items() if not v["passed"])
                from report_cpu_detail import proxy_summary
                try:
                    summary["proxy_summary"] = proxy_summary(detail, coverage["delta"]["script_hits"],
                                                             report["workload"].get("handle_script_skill_hits", 0))
                except ValueError as exc:
                    failures.append(str(exc))
        else:
            failures.append("missing cpu detail")
    summary["parity_passed"] = args.parity_reference is not None and not failures
    summary["release_soak_passed"] = release and args.soak and not failures
    (out / "summary.json").write_text(json.dumps(summary, indent=2), encoding="utf-8")
    print(json.dumps({"failures": failures, "campaign": report, "interval_ms": trace and trace["interval_ms"]}))
    return int(bool(failures))


if __name__ == "__main__":
    raise SystemExit(main())
