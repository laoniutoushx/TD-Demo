"""Inspect M4 frame records. Timing alone cannot certify a game workload."""

import argparse
import hashlib
import json
import math
import struct
from pathlib import Path


WORK = dict(hits="damaging_hits", area_queries="skill_area_queries",
            area_candidates="skill_area_candidates", expirations="buff_expirations",
            reinforcements="reinforcements", kills="kills")


def read_trace(path):
    with path.open("rb") as stream:
        header = json.loads(stream.readline())
        names = header["columns"]
        frames = header["frames"]
        if not 0 < frames <= header["capacity"]:
            raise ValueError("empty or wrapped frame trace")
        fmt = struct.Struct("<" + "d" * len(names))
        data = stream.read()
        if len(data) != frames * fmt.size:
            raise ValueError("incomplete frame trace")
        rows = [dict(zip(names, values)) for values in fmt.iter_unpack(data)]
    for i, row in enumerate(rows):
        if not all(map(math.isfinite, row.values())) or row["interval_us"] <= 0 or row["steps"] < 0:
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


def analyze_steps(path, frames):
    """Cross-check step membership, keep actual frame latency separate."""
    with path.open("rb") as stream:
        header = json.loads(stream.readline())
        names = header["columns"]
        count = header["ticks"]
        if (not 0 < count <= 65536 or not frames or count != sum(row["steps"] for row in frames)
                or names != ["tick", "live", *list(frames[0])[12:]]):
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


def summarize(rows):
    intervals = sorted(row["interval_us"] for row in rows)
    size = len(rows)
    limits = {"p95": (0.95, 16670), "p99": (0.99, 22000),
              "p99.9": (0.999, 33300), "max": (1, 50000)}
    quantiles = {name: intervals[math.ceil(fraction * size) - 1]
                 for name, (fraction, _) in limits.items()}
    failures = [name for name, value in quantiles.items() if value > limits[name][1]]
    steps = sum(row["steps"] for row in rows)
    if steps / size > 1.15:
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
        "frames": size, "seconds": duration, "ticks": steps,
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
    args = parser.parse_args()
    frames = read_trace(args.trace)
    report = summarize(frames)
    physics = Path(str(args.trace) + ".ticks")
    if physics.is_file():
        report["physics"] = analyze_steps(physics, frames)
    print(json.dumps(report, indent=2))
    if args.check_soak_timing and report["timing_failures"]:
        raise SystemExit(1)
