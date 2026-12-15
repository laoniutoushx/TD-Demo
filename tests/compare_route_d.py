"""Check frozen Route D files, 600-step proofs and comparable Release samples."""
import argparse
import hashlib
import json
from pathlib import Path

from report_cpu_pivot import read_trial


def compare(baseline, proof, release):
    frozen = json.loads(Path(__file__).with_name("route_d_baseline.json").read_bytes())
    for name, expected in frozen["sha256"].items():
        path = baseline / name.replace("\\", "/")
        if hashlib.sha256(path.read_bytes()).hexdigest() != expected:
            raise ValueError(f"Baseline changed: {path}")
    report = {}
    for scenario in ("regular", "extreme"):
        replay = json.loads((Path(f"{proof}-{scenario}") / "summary.json").read_bytes())
        parity = replay["trace"]["parity"]
        reference = parity["reference"]
        if not replay["parity_passed"] or not parity["passed"] or reference["ticks"] != 600:
            raise ValueError(f"{scenario}: incomplete or divergent replay")
        for suffix, key in (("proof", "proof"), ("events", "events"), ("events.jsonl", "fields")):
            lane = f"d-proof-{scenario}\\frames.bin.{suffix}"
            if reference[key + "_sha256"] != frozen["sha256"][lane]:
                raise ValueError(f"Unexpected reference: {lane}")
        frozen_dir = baseline / ("d2-on-" + scenario)
        trial_dir = Path(f"{release}-{scenario}")
        before, _, base = read_trial(frozen_dir, scenario)
        after, digest, sample = read_trial(trial_dir, scenario)
        if before != after:
            raise ValueError(f"{scenario}: seed, draft, damaging hits or kills changed")
        original, current = [json.loads((d / "summary.json").read_bytes()) for d in (frozen_dir, trial_dir)]
        if original["campaign"]["workload"]["buff_expirations"] != current["campaign"]["workload"]["buff_expirations"]:
            raise ValueError(f"{scenario}: Buff expiration count changed")
        new_failures = set(current["failures"]) - set(original["failures"])
        if new_failures:
            raise ValueError(f"{scenario}: new M4 failures {sorted(new_failures)}")
        key = "level+projectile" if scenario == "regular" else "skills"
        delta = 100 * (sample[key] / base[key] - 1)
        report[scenario] = dict(ticks=600, events=reference["count"], manifest=digest,
                                metric=key, baseline_ms=base[key], sample_ms=sample[key],
                                change_pct=round(delta, 2), repeat_required=delta > 5,
                                remaining_m4_failures=current["failures"])
    if report["regular"]["manifest"] != report["extreme"]["manifest"]:
        raise ValueError("Release samples use different builds")
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("proof", type=Path, help="Replay directory prefix without -regular or -extreme")
    parser.add_argument("release", type=Path, help="Release directory prefix without scenario suffix")
    parser.add_argument("--baseline", type=Path, default=Path(".godot/refactor-r0"))
    args = parser.parse_args()
    result = compare(args.baseline, args.proof, args.release)
    print(json.dumps(result, indent=2))
    raise SystemExit(int(any(row["repeat_required"] for row in result.values())))
