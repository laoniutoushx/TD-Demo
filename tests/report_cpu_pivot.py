"""Compare fixed-draft, fixed-clock Release captures, never issue an M4 verdict."""
import argparse
import json
from statistics import median
from pathlib import Path


def read_trial(path, scenario):
    data = json.loads((path / "summary.json").read_bytes())
    campaign = data["campaign"]
    trace = data["trace"]
    workload = campaign["workload"]
    if (data["errors"] or data["exit_code"] != 0 or not data["build"]["clean_export"]
            or data["scenario"] != f"campaign_{scenario}_1000"
            or campaign["ticks"] != 600 or trace["ticks"] != 600
            or "--m4-fixed-draft" not in data["command"] or not campaign.get("draft_sequence")
            or "--fixed-fps" not in data["command"]):
        raise ValueError(f"{path}: not a complete fixed-draft Release capture")
    fingerprint = (campaign["seed"], campaign["draft_sequence"], workload["damaging_hits"], campaign["kills"])
    times = trace["inclusive_segments"]
    cost = {key: times[key]["amortized_ms_per_tick"] for key in
            ("level", "projectile_resolution", "area_overlap", "skills")}
    cost["level+projectile"] = cost["level"] + cost["projectile_resolution"]
    rows = workload["native_batch_rows"]
    singles = [workload.get(k, 0) for k in ("single_input", "single_tail", "single_prefix")]
    if sum(singles) != workload["native_batch_single"] or not rows:
        raise ValueError(f"{path}: incomplete batch accounting")
    counters = {k: workload.get(k, 0) for k in (
        "damaging_hits", "batch_stop_view", "single_input", "single_tail", "single_prefix",
        "owned_zone_scans", "native_projectile_emission", "projectile_template_reuse", "native_projectile_landing")}
    counters["rows_in_large_batches_pct"] = round(100 * workload.get("native_rows_8_plus", 0) / rows, 2)
    return fingerprint, data["build"]["manifest_sha256"], {**{k: round(v, 3) for k, v in cost.items()}, **counters}


def compare(prefixes, repeats=1):
    baseline = {}
    for prefix in prefixes:
        manifest = None
        for scenario in ("regular", "extreme"):
            trials = []
            for i in range(1, repeats + 1):
                name = prefix if i == 1 else f"{prefix}-{i}"
                key, digest, stats = read_trial(Path(f"{name}-{scenario}"), scenario)
                if baseline.setdefault(scenario, key) != key:
                    raise ValueError(f"{name}-{scenario}: different cards, hit count, kills or seed")
                if manifest is not None and digest != manifest:
                    raise ValueError(f"{name}: different builds")
                manifest = digest
                trials.append(stats)
            result = {k: median(t[k] for t in trials) for k in trials[0]}
            print(prefix, scenario, json.dumps(result))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prefix", nargs="+", help="Trial prefixes such as .godot/b0 .godot/b1")
    parser.add_argument("--repeats", type=int, default=1, help="Use medians over prefix, prefix-2, ...")
    args = parser.parse_args()
    if args.repeats < 1:
        parser.error("repeats must be positive")
    compare(args.prefix, args.repeats)
