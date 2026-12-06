import argparse
import os
import json
import csv
import subprocess
import tempfile
from pathlib import Path
from sim.engine import TDSimulator
from sim.report import summarize_runs
from sim.strategies import STRATEGIES


def main() -> None:
    parser = argparse.ArgumentParser(description="TD Roguelike 数值与波次模拟器")
    parser.add_argument("--runs", type=int, default=20, help="模拟局数")
    parser.add_argument("--strategy", type=str, default="balanced",  help="AI 测试流派")
    parser.add_argument("--seed", type=int, default=42, help="随机种子")
    parser.add_argument("--verbose", action="store_true", help="打印单局每波详细日志")
    parser.add_argument("--config-dir", type=str, default=None, help="配置目录路径")
    parser.add_argument("--export-md", type=str, default=None, help="导出 Markdown 报告路径")
    parser.add_argument("--official", action="store_true", help="运行正式 Godot 战役规则")
    parser.add_argument("--godot", default=os.environ.get("GODOT", "godot"))
    parser.add_argument("--profile", type=Path)
    parser.add_argument("--stage", type=int, default=1)
    parser.add_argument("--output", type=Path, default=Path("balance-report.json"))
    parser.add_argument("--export-csv", type=Path)
    parser.add_argument("--max-seconds", type=float)
    parser.add_argument("--no-blessings", action="store_true")
    parser.add_argument("--no-equipment", action="store_true")
    parser.add_argument("--no-recovery", action="store_true")
    parser.add_argument("--compare-to", type=Path, help="对比另一份正式模拟 JSON")
    args = parser.parse_args()
    if args.official:
        project = Path(__file__).resolve().parent.parent
        profile_path = args.profile or project / "Content" / "balance_defaults.json"
        profile = json.loads(profile_path.read_text(encoding="utf-8"))
        with tempfile.TemporaryDirectory() as temp_dir:
            request = Path(temp_dir) / "request.json"
            request.write_text(json.dumps({
                "profile": profile, "stage": args.stage, "strategy": args.strategy,
                "seed": args.seed, "runs": args.runs, "output": str(args.output.resolve()),
                "no_blessings": args.no_blessings, "no_equipment": args.no_equipment, "no_recovery": args.no_recovery,
                **({"max_seconds": args.max_seconds} if args.max_seconds is not None else {}),
            }), encoding="utf-8")
            subprocess.run([args.godot, "--headless", "--fixed-fps", "60", "--log-file",
                            str(Path(temp_dir) / "godot.log"), "--path", str(project),
                            "--", f"--balance-scenario={request}"], check=True)
        result = json.loads(args.output.read_text(encoding="utf-8"))
        fields = ["strategy", "wave", "reached", "reach_rate", "complete", "p10", "p50", "p90",
                  "min_dps", "min_seed", "max_dps", "max_seed"]
        rows = []
        for row in result["summary"]:
            rows.append({**row, **{f"{side}_{key}": row.get(side, {}).get(key)
                                   for side in ("min", "max") for key in ("dps", "seed")}})
        if args.compare_to:
            base = json.loads(args.compare_to.read_text(encoding="utf-8"))
            by_wave = {(r.get("strategy"), r["wave"]): r for r in base["summary"]}
            fields += ["p50_delta", "reach_rate_delta"]
            for row in rows:
                previous = by_wave.get((row.get("strategy"), row["wave"]))
                if previous:
                    row["reach_rate_delta"] = row["reach_rate"] - previous["reach_rate"]
                    if "p50" in row and "p50" in previous:
                        row["p50_delta"] = row["p50"] - previous["p50"]
            result["comparison"] = {"baseline_hash": base.get("profile_hash"), "rows": rows}
            args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2), encoding="utf-8")
        if args.export_csv:
            with args.export_csv.open("w", newline="", encoding="utf-8-sig") as report:
                writer = csv.DictWriter(report, fieldnames=fields, extrasaction="ignore")
                writer.writeheader()
                writer.writerows(rows)
        if args.export_md:
            lines = ["# 正式战役模拟", "", "| " + " | ".join(fields) + " |",
                     "| " + " | ".join(["---"] * len(fields)) + " |"]
            for row in rows:
                lines.append("| " + " | ".join("" if row.get(k) is None else str(row[k]) for k in fields) + " |")
            Path(args.export_md).write_text("\n".join(lines) + "\n", encoding="utf-8")
        print(args.output.resolve())
        return
    if args.strategy not in STRATEGIES:
        parser.error("Unknown sandbox strategy: " + args.strategy)

    base_dir = os.path.dirname(os.path.abspath(__file__))
    config_dir = args.config_dir or os.path.join(base_dir, "config")

    strategy_cls = STRATEGIES[args.strategy]
    results = []
    max_pop = 50
    for i in range(args.runs):
        sim = TDSimulator(config_dir=config_dir, seed=args.seed + i)
        max_pop = int(sim.rules["max_population"])
        res = sim.run_single(strategy_cls(), verbose=(args.verbose and args.runs == 1))
        results.append(res)

    report = summarize_runs(results, args.strategy, max_pop)
    print("\n" + report)

    if args.export_md:
        with open(args.export_md, "w", encoding="utf-8") as f:
            f.write("# 肉鸽塔防模拟报告\n\n```text\n" + report + "\n```\n")
        print(f"\n报告已导出至: {args.export_md}")


if __name__ == "__main__":
    main()
