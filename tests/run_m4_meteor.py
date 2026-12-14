"""Sequential same-build meteor experiment. Timing captures never certify M4."""
import argparse
import json
from pathlib import Path
from statistics import median
import subprocess
import sys

from report_cpu_pivot import read_trial
from run_pressure import ROOT

ORDERS = ((0, 1, 2, 3), (3, 2, 1, 0), (2, 0, 3, 1))
NAMES = ("c1", "c2a", "c2b", "c3", "c41", "c42", "c43")


def measure(root, console, rounds, diagnostic=False, c4=False):
    fingerprints = {}
    manifest = None
    samples = {}
    for number, order in enumerate(ORDERS[:rounds], 1):
        for position in order:
            stage = (2, 4, 5, 6)[position] if c4 else position
            if diagnostic and stage == 1:
                continue
            for scene in ("regular", "extreme"):
                label = NAMES[stage] + (f"-{number}" if number > 1 else "")
                out = root / (label + "-" + scene)
                summary = out / "summary.json"
                flag = f"--m4-meteor={stage}"
                cmd = [sys.executable, "tests/run_m4_campaign.py", "--output", str(out),
                       "--scenario", f"campaign_{scene}_1000", "--release-console", str(console),
                       "--", "--combat-profile=candidate", "--m4-fixed-draft", "--m4-tick-trace", flag]
                if diagnostic:
                    cmd.append("--m4-profile-cpu-detail")
                if not summary.exists():
                    with (root / (out.name + ".txt")).open("xb") as stream:
                        status = subprocess.run(cmd, cwd=ROOT, stdout=stream).returncode
                    if status not in (0, 1) or not summary.exists():
                        raise RuntimeError(out)
                data = json.loads(summary.read_bytes())
                key, digest, times = read_trial(out, scene)
                if manifest is None:
                    manifest = digest
                if (digest != manifest or key != fingerprints.setdefault(scene, key)
                        or flag not in data["command"] or str(console) not in data["command"]
                        or "--combat-profile=candidate" not in data["command"]
                        or ("cpu_detail" in data) != diagnostic
                        or not data["build"]["engine"].startswith("4.8.stable.mono.")):
                    raise ValueError(f"incomparable capture {out}")
                w = data["campaign"]["workload"]
                if scene == "extreme" and (bool(w.get("meteor_consumed")) != (stage > 0)
                                            or bool(w.get("meteor_renew")) != (stage in (3, 6))):
                    raise ValueError(f"missing or leaking meteor path {out}")
                if scene == "extreme" and stage >= 4 and not (
                        w.get("impact_view_fast", 0) + w.get("impact_view_native", 0)):
                    raise ValueError(f"missing proxy refresh {out}")
                cost = times["level+projectile" if scene == "regular" else "skills"]
                row = dict(ms=cost, ms_per_1k_hits=round(cost * 600000 / w["damaging_hits"], 4),
                           view_native=w.get("impact_view_native", 0), view_fast=w.get("impact_view_fast", 0),
                           script_hits=w.get("handle_script_skill_hits", 0), failures=data["failures"])
                samples.setdefault(NAMES[stage] + "-" + scene, []).append(row)
                print(out.name, cost, row["script_hits"], flush=True)
    return {name: dict(samples=rows, median_ms=median(r["ms"] for r in rows),
                       median_ms_per_1k_hits=median(r["ms_per_1k_hits"] for r in rows))
            for name, rows in samples.items()}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("console", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--rounds", type=int, default=3, choices=(1, 2, 3))
    parser.add_argument("--diagnostic", action="store_true")
    parser.add_argument("--c4", action="store_true", help="Compare C2 with stages 4, 5 and 6")
    args = parser.parse_args()
    folder = args.output.resolve()
    if not folder.is_relative_to((ROOT / ".godot").resolve()):
        parser.error("capture inside .godot")
    folder.mkdir(parents=True, exist_ok=True)
    results = measure(folder, args.console.resolve(), 1 if args.diagnostic else args.rounds, args.diagnostic, args.c4)
    (folder / "comparison.json").write_text(json.dumps(results, indent=2), encoding="utf8")
