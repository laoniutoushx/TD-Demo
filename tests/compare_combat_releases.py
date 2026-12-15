"""Measure three interleaved fixed-clock Release pairs without certifying M4."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
from statistics import median
import subprocess
import sys

from report_cpu_pivot import read_trial
from run_pressure import ROOT
from m4_trace import WORLD_ABI


def measure(samples, metric, route_d):
    a, b = (median(samples[arm]) for arm in "AB")
    return dict(samples=samples, metric=metric, baseline_ms=a, candidate_ms=b,
                change_pct=round((b/a-1)*100, 3), route_d_ms=route_d,
                passed=b <= 1.05 * min(a, route_d))


def compare(root, baseline, candidate, baseline_abi=13):
    root.mkdir(parents=True, exist_ok=True)
    report = {}
    manifests = {arm: sha256((pack / "manifest.json").read_bytes()).hexdigest()
                 for arm, pack in (("A", baseline), ("B", candidate))}
    for scene, key in (("regular", "level+projectile"), ("extreme", "skills")):
        frozen = ROOT / ".godot/refactor-r0" / ("d2-on-" + scene)
        expected, _, previous = read_trial(frozen, scene)
        expected_expiry = json.loads((frozen / "summary.json").read_bytes())["campaign"]["workload"]["buff_expirations"]
        samples = {"A": [], "B": []}
        for number, order in enumerate(("AB", "BA", "AB"), 1):
            for arm in order:
                pack = baseline if arm == "A" else candidate
                path = root / f"{scene}-{number}-{arm}"
                summary = path / "summary.json"
                if not summary.exists():
                    command = [sys.executable, "tests/run_m4_campaign.py", "--output", path,
                               "--scenario", f"campaign_{scene}_1000", "--release-console",
                               pack / "game/TD-Demo.console.exe", "--", "--combat-profile=candidate",
                               "--m4-tick-trace", "--m4-fixed-draft", "--m4-array-trace"]
                    with path.with_suffix(".txt").open("xb") as log:
                        # The existing M4 timing and coverage gates may still fail.
                        subprocess.run(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT, check=False)
                fingerprint, digest, cost = read_trial(path, scene)
                data = json.loads(summary.read_bytes())
                runtime = data["campaign"]["runtime"]
                if (fingerprint != expected or data["campaign"]["workload"]["buff_expirations"] != expected_expiry
                        or runtime["native_failure"] or runtime["profile"] != "candidate"
                        or runtime["abi"] != (baseline_abi if arm == "A" else WORLD_ABI)
                        or Path(data["build"]["manifest"]).resolve() != (pack / "manifest.json").resolve()
                        or digest != manifests[arm]):
                    raise ValueError(f"{path}: build or workload mismatch")
                samples[arm].append(cost[key])
                print(path.name, cost[key], flush=True)
        report[scene] = measure(samples, key, previous[key])
        report[scene]["manifest_sha256"] = manifests
        (root / "comparison.json").write_text(json.dumps(report, indent=2), encoding="utf8")
    return all(item["passed"] for item in report.values())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--baseline-abi", type=int, default=13)
    args = parser.parse_args()
    raise SystemExit(int(not compare(args.output.resolve(), args.baseline.resolve(), args.candidate.resolve(), args.baseline_abi)))
