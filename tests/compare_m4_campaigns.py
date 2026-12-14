"""Compare complete fixed-step campaign reports using the shipped balance."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess


ROOT = Path(__file__).resolve().parents[1]
# Both campaigns ship these towers. The general balance driver also includes
# flame_sovereign, unavailable on stage 2, and would stop after one purchase.
ROSTER = ["zhu_xian_crossbow", "zhen_yue_cannon", "jiu_xiao_thunder",
          "ba_gua_aura", "tai_ji_stele", "xuan_ming_array"]
CAMPAIGNS = {1: "stage_01_campaign_20", 2: "stage_02_embers_20"}


def run(godot, out, stage, flags, seed):
    out.mkdir()
    request = out / "scenario.json"
    profile = json.loads((ROOT / "Content/balance_defaults.json").read_text("utf8"))
    request.write_text(json.dumps(dict(profile=profile, stage=stage, seed=seed,
                                       runs=1, isolated_campaign=True, roster=ROSTER)), "utf8")
    with (out / "console.log").open("wb") as console:
        subprocess.run([godot, "--headless", "--fixed-fps", "60", "--quit-after", "115000",
                        "--log-file", str(out / "game.log"), "--",
                        "--balance-scenario=res://" + request.relative_to(ROOT).as_posix(),
                        *flags], cwd=ROOT, stdout=console, stderr=subprocess.STDOUT,
                       check=True, timeout=1800)
    report = json.loads((out / "scenario.json.result.json").read_text("utf8"))
    sample = report["samples"][0]
    if sample.get("campaign") != CAMPAIGNS[stage]:
        raise RuntimeError(f"Different campaign in {out}")
    if not sample["waves"] or not sample["complete"]:
        raise RuntimeError(f"Incomplete campaign in {out}")
    return sample


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--godot", required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--seed", type=int, default=42)
    parser.add_argument("flags", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    out = args.output.resolve()
    out.relative_to(ROOT / ".godot")
    out.mkdir(parents=True)
    flags = args.flags[1:] if args.flags[:1] == ["--"] else args.flags
    results = {"flags": flags, "seed": args.seed, "roster": ROSTER, "stages": {}}
    for stage in (1, 2):
        samples = []
        errors = []
        for name, switches in (("reference", ["--combat-profile=reference"]), ("candidate", flags)):
            folder = out / f"{stage}-{name}"
            try:
                sample = run(args.godot, folder, stage, switches, args.seed)
                samples.append(sample)
                built = {event["built"] for event in sample["events"] if "built" in event}
                if not set(ROSTER).issubset(built):
                    errors.append([name, "incomplete roster", sorted(built)])
            except (OSError, subprocess.SubprocessError, ValueError, KeyError, IndexError, RuntimeError) as exc:
                errors.append([name, str(exc)])
            for line in (folder / "console.log").read_text("utf8", errors="replace").splitlines():
                if "ERROR:" in line or "Assertion failed" in line:
                    errors.append([name, line])
        summary = dict(equal=len(samples) == 2 and samples[0] == samples[1], errors=errors, outcomes=[
            dict(win=s["win"], waves=len(s["waves"]), events=len(s["events"]),
                 towers=sum("built" in e for e in s["events"]),
                 digest=hashlib.sha256(json.dumps(s, sort_keys=True).encode()).hexdigest())
            for s in samples])
        results["stages"][stage] = summary
        (out / "summary.json").write_text(json.dumps(results, indent=2), "utf8")
        print(stage, summary["equal"], len(errors), summary["outcomes"], flush=True)
    return int(any(not s["equal"] or s["errors"] for s in results["stages"].values()))


if __name__ == "__main__":
    raise SystemExit(main())
