"""Inspect M4 frame records. Timing alone cannot certify a game workload."""

import argparse
import hashlib
import json
import math
import struct
from collections import Counter
from pathlib import Path


WORK = dict(hits="damaging_hits", area_queries="skill_area_queries",
            area_candidates="skill_area_candidates", expirations="buff_expirations",
            reinforcements="reinforcements", kills="kills")
REGULAR = "campaign_regular_1000"
EXTREME = "campaign_extreme_1000"
WORLD_ABI = 14
# Values are in microseconds. Both profiles require real-time 60 Hz simulation.
FRAME_LIMITS = {REGULAR: (16670, 22000, 33300, 50000, 1.15),
                EXTREME: (33300, 50000, 66700, 100000, 2.1)}

WORLD_COUNTERS = ("spawned", "retired", "hits", "script_hits", "leases", "expirations",
                  "kills", "reused", "growths", "rejected")
WORLD_GAUGES = ("live", "ordinary", "node_free", "fallbacks", "slot_count", "free_rows")
ROSTER_COUNTERS = ("actor_admissions", "actor_retirements", "ordinary_actor_admissions",
                   "handle_admissions", "handle_retirements")
PROXY_COUNTERS = ("created", "released", "released_vat", "observed_vat", "weak_vat")


def migration_diagnostics(report, story=False):
    """Cross-check World, mixed roster and temporary script adapters.

    Lifetime totals and sample peaks are distinct. In particular, 'fallbacks'
    is a population gauge, whereas fallback_counts records admission attempts.
    """
    start = {} if story else report.get("world_start")
    end = report.get("world")
    errors = []
    result = {"failures": errors, "delta": {}}
    if not isinstance(start, dict) or not isinstance(end, dict):
        errors.append("missing World snapshots")
        return result

    def valid(sample, names, label):
        if not isinstance(sample, dict):
            errors.append(f"missing {label}")
            return False
        missing = [name for name in names if type(sample.get(name)) is not int or sample[name] < 0]
        if missing:
            errors.append(f"missing or invalid {label} counters: {', '.join(missing)}")
        return not missing

    snapshots = [("finish", end)]
    if not story:
        snapshots.append(("start", start))
    complete = True
    for label, sample in snapshots:
        roster, proxies = sample.get("roster"), sample.get("proxies")
        valid_world = valid(sample, WORLD_COUNTERS + WORLD_GAUGES, f"World {label}")
        valid_roster = valid(roster, ROSTER_COUNTERS + ("members", "actors_live", "handles_live"), f"roster {label}")
        valid_proxies = valid(proxies, PROXY_COUNTERS + ("active", "nodes", "parked", "same_life_reuses", "peak_active", "peak_nodes",
                                                         "held_by_script", "retained", "orphan_control_targets"),
                              f"proxies {label}")
        reasons = sample.get("fallback_counts")
        valid_reasons = valid(reasons, reasons if isinstance(reasons, dict) else (), f"fallback_counts {label}")
        if valid_proxies:
            pending = proxies.get("pending")
            if not valid(pending, ("vat", "grace", "queued", "unknown", "other"), f"detached proxies {label}"):
                valid_proxies = False
            elif (pending["unknown"] or sum(pending.values()) != proxies["nodes"] - proxies["active"]
                  or proxies["released_vat"] + proxies["observed_vat"] + proxies["weak_vat"] > proxies["released"]):
                errors.append(f"unaccounted detached proxies at {label}")
            if valid_proxies:
                for key, expected in (("vat_observers", proxies["observed_vat"]), ("other_children", pending["other"]),
                                      ("acquire_reasons", proxies["created"])):
                    detail = proxies.get(key)
                    if not valid(detail, detail if isinstance(detail, dict) else (), f"{key} {label}"):
                        valid_proxies = False
                    elif sum(detail.values()) != expected:
                        errors.append(f"inconsistent proxy {key} at {label}")
            for key, limit in (("owners", "active"), ("retained_owners", "retained")):
                owners = proxies.get(key)
                if not valid(owners, owners if isinstance(owners, dict) else (), f"{key} {label}"):
                    valid_proxies = False
                elif any(count > proxies[limit] for count in owners.values()):
                    errors.append(f"inconsistent {label} proxy {key}")
        complete &= valid_world and valid_roster and valid_proxies and valid_reasons
        if valid_world:
            if (sample["slot_count"] != sample["spawned"] - sample["reused"]
                    or sample["free_rows"] != sample["retired"] - sample["reused"]
                    or sample["live"] + sample["free_rows"] != sample["slot_count"]):
                errors.append(f"inconsistent World {label} freelist")
            if not (sample["node_free"] + sample["fallbacks"] == sample["ordinary"] <= sample["live"]):
                errors.append(f"inconsistent World {label} residency")
        if valid_roster and valid_world:
            if (roster["actor_admissions"] - roster["actor_retirements"] != roster["actors_live"]
                    or roster["handle_admissions"] - roster["handle_retirements"] != roster["handles_live"]
                    or roster["ordinary_actor_admissions"] > roster["actor_admissions"]
                    or roster["members"] != roster["actors_live"] + roster["handles_live"]
                    or roster["members"] != sample["live"] or roster["handles_live"] != sample["node_free"]
                    or roster["actor_admissions"] + roster["handle_admissions"] != sample["spawned"]
                    or roster["actor_retirements"] + roster["handle_retirements"] != sample["retired"]):
                errors.append(f"roster and World {label} lifecycles differ")
        if valid_proxies:
            if (proxies["created"] - proxies["released"] != proxies["active"] + proxies.get("parked", 0)
                    or not proxies["held_by_script"] <= proxies["active"] <= proxies["nodes"] <= proxies["peak_nodes"]
                    or proxies["retained"] > proxies["active"]
                    or proxies["held_by_script"] + proxies["owners"].get("no_script_state", 0) != proxies["active"]
                    or not proxies["active"] <= proxies["peak_active"] <= proxies["peak_nodes"]):
                errors.append(f"inconsistent {label} proxy lifecycle")
            if valid_roster and proxies["active"] + proxies.get("parked", 0) > roster["handles_live"]:
                errors.append(f"more mapped proxies than live handles at {label}")
            if proxies["orphan_control_targets"]:
                errors.append(f"unreleased control tokens on destroyed targets at {label}")
    if not complete:
        return result

    def delta(before, after, keys):
        change = {key: after.get(key, 0) - before.get(key, 0) for key in keys}
        for key, value in change.items():
            if value < 0:
                errors.append(f"migration counter went backwards: {key}")
        return change

    measured = result["delta"] = delta(start, end, WORLD_COUNTERS)
    result["roster"] = delta(start.get("roster", {}), end["roster"], ROSTER_COUNTERS)
    result["proxies"] = delta(start.get("proxies", {}), end["proxies"], PROXY_COUNTERS)
    proxies = end["proxies"]
    result["proxies"].update({k: proxies[k] for k in ("active", "nodes", "held_by_script", "peak_active",
                                                       "peak_nodes", "retained", "orphan_control_targets", "pending",
                                                       "other_children")})
    result["proxies"]["parked"] = proxies.get("parked", 0)
    result["proxies"]["same_life_reuses"] = proxies.get("same_life_reuses", 0) - start.get("proxies", {}).get("same_life_reuses", 0)
    prior = start.get("proxies", {}).get("acquire_reasons", {})
    reasons = proxies["acquire_reasons"]
    result["proxies"]["acquire_reasons"] = delta(prior, reasons, sorted(prior.keys() | reasons.keys()))
    prior = start.get("proxies", {}).get("vat_observers", {})
    result["proxies"]["vat_observers"] = delta(prior, proxies["vat_observers"],
                                               sorted(prior.keys() | proxies["vat_observers"].keys()))
    if not story and (proxies["retained"] > start["proxies"]["active"]
                      or proxies["peak_active"] < start["proxies"]["active"]
                      or proxies["peak_nodes"] < start["proxies"]["nodes"]):
        errors.append("inconsistent retained or peak proxy count")
    if proxies["peak_active"] > end["slot_count"]:
        errors.append("peak active proxies exceeded slots")
    # Owner categories overlap. Count the distinct proxies per group, not
    # lease entries. A retained proxy has the same handle AND ObjectID.
    for key in ("owners", "retained_owners"):
        entries = sorted(proxies[key].items(), key=lambda pair: (-pair[1], pair[0]))
        result["proxies"][key] = {tag: count for tag, count in entries
                                  if not tag.startswith(("target/", "source/", "passive/"))}
        groups = [(tag, count) for tag, count in entries if tag.startswith(("target/", "source/"))]
        result["proxies"][f"{key}_top_groups"] = dict(groups[:10])
        result["proxies"][f"{key}_passive"] = {tag: count for tag, count in entries if tag.startswith("passive/")}
    before, after = start.get("fallback_counts", {}), end["fallback_counts"]
    result["fallback_counts"] = delta(before, after, sorted(before.keys() | after.keys()))
    result["freelist"] = dict(slots=end["slot_count"], free=end["free_rows"], reused=measured["reused"],
                              new_rows=measured["spawned"] - measured["reused"])
    if result["freelist"]["new_rows"] < 0:
        errors.append("World reused more rows than it spawned")
    hits = measured["hits"] + measured["script_hits"]
    result["native_hit_fraction"] = measured["hits"] / hits if hits else None
    admitted = result["roster"]["handle_admissions"]
    result["handle_admission_fraction"] = admitted / measured["spawned"] if measured["spawned"] else None
    return result


def startup_failures(report, expected_profile):
    policy = report.get("runtime")
    if not isinstance(policy, dict) or policy.get("abi") != WORLD_ABI or policy.get("native_failure") != "":
        return [f"native runtime unavailable or incompatible with ABI {WORLD_ABI}"]
    if policy.get("profile") != expected_profile:
        return [f"expected startup profile {expected_profile}, observed {policy.get('profile')}"]
    return []


def read_trace(path):
    with path.open("rb") as stream:
        header = json.loads(stream.readline())
        names = header["columns"]
        frames = header["frames"]
        if not 0 < frames <= header["capacity"] or len(names) != len(set(names)):
            raise ValueError("empty or wrapped frame trace")
        fmt = struct.Struct("<" + "d" * len(names))
        data = stream.read()
        if len(data) != frames * fmt.size:
            raise ValueError("incomplete frame trace")
        rows = [dict(zip(names, values)) for values in fmt.iter_unpack(data)]
    for i, row in enumerate(rows):
        if (not all(map(math.isfinite, row.values())) or row["interval_us"] <= 0
                or any(row[k] < 0 or not row[k].is_integer()
                       for k in ("frame", "tick", "steps", "live") if k in row)):
            raise ValueError(f"invalid measurements at frame {i}")
        if any(row[name] < 0 or not row[name].is_integer() for name in WORK if name in row):
            raise ValueError(f"invalid work delta at frame {i}")
        if i and (row["frame"] != rows[i - 1]["frame"] + 1
                  or row["tick"] - rows[i - 1]["tick"] != row["steps"]):
            raise ValueError(f"discontinuous frame trace at frame {i}")
    return rows


def compare_state_proofs(reference, candidate, ticks):
    """Report the first divergent 1-based physics sample. Reject partial captures."""
    if ticks < 1:
        raise ValueError("empty campaign state proof")
    left, right = reference.read_bytes(), candidate.read_bytes()
    if len(left) != ticks * 32 or len(right) != len(left):
        raise ValueError("truncated or mismatched campaign state proof")
    for offset in range(0, len(left), 32):
        if left[offset:offset + 32] != right[offset:offset + 32]:
            return offset // 32 + 1
    return None


def inspect_campaign_proof(binary, ticks):
    """Validate the state and ordered event lanes independently of timings."""
    if not isinstance(ticks, int) or ticks <= 0:
        raise ValueError("invalid proof tick count")
    result = {}
    for extension in ("proof", "events"):
        data = Path(str(binary) + "." + extension).read_bytes()
        if len(data) != ticks * 32:
            raise ValueError(f"incomplete {extension} digests")
        result[extension + "_sha256"] = hashlib.sha256(data).hexdigest()
    rows = 0
    counts = Counter()
    raw = hashlib.sha256()
    with Path(str(binary) + ".events.jsonl").open("rb") as lines:
        for rows, line in enumerate(lines, 1):
            entries = json.loads(line)
            if not isinstance(entries, list) or any(not isinstance(row, list) or not row or
                                                    not isinstance(row[0], str) for row in entries):
                raise ValueError(f"malformed event list at tick {rows}")
            counts.update(row[0] for row in entries)
            raw.update(line.rstrip(b"\r\n") + b"\n")
    if rows != ticks:
        raise ValueError("incomplete ordered event capture")
    return dict(result, fields_sha256=raw.hexdigest(), ticks=rows, counts=dict(counts), count=sum(counts.values()))


def compare_campaign_proofs(reference, candidate, ticks):
    before = inspect_campaign_proof(reference, ticks)
    after = inspect_campaign_proof(candidate, ticks)
    def first(suffix):
        return compare_state_proofs(Path(str(reference) + suffix), Path(str(candidate) + suffix), ticks)
    report = dict(reference=before, candidate=after, first_state=first(".proof"),
                  first_event_tick=first(".events"), passed=before == after)
    if before["fields_sha256"] != after["fields_sha256"]:
        with Path(str(reference) + ".events.jsonl").open("rb") as a, Path(str(candidate) + ".events.jsonl").open("rb") as b:
            for tick, (u, v) in enumerate(zip(a, b), 1):
                if u.rstrip() == v.rstrip():
                    continue
                left, right = json.loads(u), json.loads(v)
                i = next((idx for idx, (x, y) in enumerate(zip(left, right)) if x != y), min(len(left), len(right)))
                report["first_event_fields"] = dict(tick=tick, index=i, reference=left[i:i+1], candidate=right[i:i+1])
                break
    return report


def analyze_steps(path, frames):
    """Cross-check step membership, keep actual frame latency separate."""
    with path.open("rb") as stream:
        header = json.loads(stream.readline())
        names = header["columns"]
        count = header["ticks"]
        if (not 0 < count <= 65536 or not frames or count != sum(row["steps"] for row in frames)
                # Frame-only rendering counters follow the last workload field.
                or names != ["tick", "live", *list(frames[0])[12:list(frames[0]).index("kills") + 1]]):
            raise ValueError("unexpected physics trace layout or length")
        fmt = struct.Struct("<" + "d" * len(names))
        data = stream.read()
        if len(data) != count * fmt.size:
            raise ValueError("truncated physics trace")
    ticks = iter(fmt.iter_unpack(data))
    work_hash = hashlib.sha256()
    fingerprint = struct.Struct("<" + "d" * (len(WORK) + 2))
    peaks = {}
    totals = {k: 0 for k in WORK}
    over = {key: 0 for key in names if key.endswith("_us")}
    for frame in frames:
        for i in range(int(frame["steps"])):
            row = dict(zip(names, next(ticks)))
            if (row["tick"] != frame["tick"] - frame["steps"] + i + 1
                    or not all(math.isfinite(v) and v >= 0 and v.is_integer() for v in row.values())):
                raise ValueError("misaligned or invalid physics step")
            work_hash.update(fingerprint.pack(row["tick"], row["live"], *(row[key] for key in WORK)))
            for key in WORK:
                totals[key] += row[key]
            for key in over:
                over[key] += int(row[key] > 16670)
            for key in names[2:]:
                if row[key] and (key not in peaks or row[key] > peaks[key][key]):
                    peaks[key] = dict(row, frame=frame["frame"])
    frame_work = {k: sum(f[k] for f in frames) for k in WORK}
    return dict(ticks=count, step_work_sha256=work_hash.hexdigest(), peaks=peaks, exceeds_frame_budget={k: v for k, v in over.items() if v},
                work=totals, frame_minus_physics_work={k: frame_work[k] - totals[k] for k in WORK})


def segment_costs(rows, steps):
    """Inclusive measurements. Parent/child timers overlap and must not be summed."""
    segments = {}
    for key in rows[0]:
        if key == "interval_us" or not key.endswith("_us"):
            continue
        values = sorted(row[key] for row in rows)
        total = sum(values) / 1000
        segments[key[:-3]] = dict(total_ms=total, mean_ms_per_frame=total / len(rows),
                                  amortized_ms_per_tick=total / steps if steps else None,
                                  p95_frame_ms=values[math.ceil(len(rows) * 0.95) - 1] / 1000,
                                  max_frame_ms=values[-1] / 1000)
    return dict(sorted(segments.items(), key=lambda pair: -pair[1]["total_ms"]))


def summarize(rows, scenario=REGULAR):
    intervals = sorted(row["interval_us"] for row in rows)
    size = len(rows)
    p95, p99, p999, worst, avg_steps = FRAME_LIMITS[scenario]
    limits = {"p95": (0.95, p95), "p99": (0.99, p99),
              "p99.9": (0.999, p999), "max": (1, worst)}
    quantiles = {name: intervals[math.ceil(fraction * size) - 1]
                 for name, (fraction, _) in limits.items()}
    failures = [name for name, value in quantiles.items() if value > limits[name][1]]
    steps = sum(row["steps"] for row in rows)
    if steps / size > avg_steps:
        failures.append("avg_physics_steps")
    duration = sum(intervals) / 1_000_000
    if duration < 600 or steps < 36000:
        failures.append("incomplete_soak")
    if abs(steps / duration - 60) > 0.5:
        failures.append("clock_drift")
    counters = ("hits", "area_queries", "area_candidates", "expirations", "reinforcements",
                "kills", "draws", "video_bytes", "objects", "nodes", "queue", "gpu_ms", "cpu_ms")
    return {
        "inclusive_segments": segment_costs(rows, steps),
        "work_totals": {key: sum(r[column] for r in rows)
                        for column, key in WORK.items() if column in rows[0]},
        "frame_peaks": {key: max(row[key] for row in rows) for key in counters if key in rows[0]},
        "frame_p95": {key: sorted(row[key] for row in rows)[math.ceil(size * .95) - 1]
                      for key in ("gpu_ms", "cpu_ms", "nodes", "draws", "scene_draws",
                                  "shadow_draws", "canvas_draws", "scene_primitives", "shadow_primitives")
                      if key in rows[0]},
        "frames": size, "seconds": duration, "ticks": steps,
        "budget_us": {key: value for key, (_, value) in limits.items()},
        "physics_hz": steps / duration, "fps": size / duration,
        "avg_physics_steps": steps / size, "timing_failures": failures,
        "interval_ms": {name: value / 1000 for name, value in quantiles.items()},
        "slow_frames": {str(ms): sum(value > ms * 1000 for value in intervals)
                        for ms in (22, 33.3, 50)},
        "live_in_band_fraction": sum(950 <= r["live"] <= 1050 for r in rows) / size,
        "worst_frames": sorted(rows, key=lambda r: r["interval_us"], reverse=True)[:10],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    parser.add_argument("--check-soak-timing", action="store_true")
    parser.add_argument("--reference", type=Path, help="compare both fixed-clock proof streams")
    parser.add_argument("--proof-ticks", type=int, default=600)
    parser.add_argument("--scenario", choices=FRAME_LIMITS, default=REGULAR)
    args = parser.parse_args()
    frames = read_trace(args.trace)
    report = summarize(frames, args.scenario)
    physics = Path(str(args.trace) + ".ticks")
    if physics.is_file():
        report["physics"] = analyze_steps(physics, frames)
    if args.reference:
        report["parity"] = compare_campaign_proofs(args.reference, args.trace, args.proof_ticks)
    print(json.dumps(report, indent=2))
    if args.reference and not report["parity"]["passed"]:
        raise SystemExit(1)
    if args.check_soak_timing and report["timing_failures"]:
        raise SystemExit(1)
