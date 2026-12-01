import argparse
import os
from sim.engine import TDSimulator
from sim.report import summarize_runs
from sim.strategies import STRATEGIES


def main() -> None:
    parser = argparse.ArgumentParser(description="TD Roguelike 数值与波次模拟器")
    parser.add_argument("--runs", type=int, default=20, help="模拟局数")
    parser.add_argument("--strategy", type=str, default="balanced", choices=list(STRATEGIES.keys()), help="AI 测试流派")
    parser.add_argument("--seed", type=int, default=42, help="随机种子")
    parser.add_argument("--verbose", action="store_true", help="打印单局每波详细日志")
    parser.add_argument("--config-dir", type=str, default=None, help="配置目录路径")
    parser.add_argument("--export-md", type=str, default=None, help="导出 Markdown 报告路径")
    args = parser.parse_args()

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
