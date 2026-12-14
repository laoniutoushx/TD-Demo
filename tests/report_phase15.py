"""Summarize sequential M4 CPU trials without changing the M4 verdict."""
import argparse
import json
from pathlib import Path
from statistics import median


def measure(report, scene):
    scenario = f"campaign_{scene}_1000"
    if report["scenario"] != scenario or report["errors"] or report["exit_code"]:
        raise ValueError(f"invalid run for {scenario}")
    trace, campaign = report["trace"], report["campaign"]
    work = campaign["workload"]
    native = report["world_coverage"]["delta"]
    start, finish = (campaign[k]["proxies"] for k in ("world_start", "world"))
    segments = trace["inclusive_segments"]
    costs = ("level", "projectile_resolution") if scene == "regular" else ("skills",)
    total = sum(segments[key]["total_ms"] for key in costs)
    positive = sum(work.get("native_batch_" + key, 0) for key in ("single", "2_7", "8_plus"))
    hits = work["damaging_hits"]
    if not positive or not hits or trace["ticks"] < 600:
        raise ValueError("incomplete CPU evidence")
    result = {
        "cpu_ms_per_tick": total / trace["ticks"],
        "projectile_ms_per_tick": segments["projectile_resolution"]["amortized_ms_per_tick"],
        "area_ms_per_tick": segments["area_overlap"]["amortized_ms_per_tick"],
        "aura_span_pct": 100 * work.get("world_aura_capped_in_span", 0) / max(1, work.get("world_aura_capped", 0)),
        "aura_native_pct": 100 * (work.get("world_aura_capped_in_span", 0) + work.get("world_aura_batch_caps", 0)) / max(1, work.get("world_aura_capped", 0)),
        "p95_ms": trace["interval_ms"]["p95"],
        "created": finish["created"] - start["created"],
        "single_pct": 100 * work.get("native_batch_single", 0) / positive,
        "boundaries": work.get("native_batch_boundary", 0),
        "cpu_ms_per_1000_campaign_hits": 1000 * total / hits,
        "world_hits_pct": 100 * native["hits"] / hits,
        "script_hits": native["script_hits"],
        "hits": hits,
    }
    for reason in ("projectile_splash", "radius", "expiry", "burst_status", "impact_observer"):
        result[reason] = finish["acquire_reasons"].get(reason, 0) - start["acquire_reasons"].get(reason, 0)
    for key in ("batch_stop_view", "view_clean", "batch_stop_crit", "handle_expiry_damage", "batch_visual_rows", "batch_compile", "batch_observer_scan", "world_aura_capped_in_span"):
        result[key] = work.get(key, 0)
    return result


def summarize(prefix, scene):
    rows = []
    for i in range(1, 4):
        path = Path(f"{prefix}-{i}-{scene}") / "summary.json"
        rows.append(measure(json.loads(path.read_bytes()), scene))
    return {key: [row[key] for row in rows] + [median(row[key] for row in rows),
                (min if key in ("world_hits_pct", "aura_span_pct", "aura_native_pct") else max)(row[key] for row in rows)]
            for key in rows[0]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prefix", type=Path, help="Trial prefix such as .godot/p15")
    args = parser.parse_args()
    for scene in ("regular", "extreme"):
        print(scene, "trial_1 trial_2 trial_3 median max_or_min_coverage")
        for key, values in summarize(args.prefix, scene).items():
            print(key, *(round(x, 3) for x in values))
