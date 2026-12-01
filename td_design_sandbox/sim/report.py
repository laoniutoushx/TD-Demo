from collections import Counter
from typing import List
from .models import RunResult


def format_ascii_bar(val: int, max_val: int, width: int = 25) -> str:
    filled = int(round((val / max(1, max_val)) * width))
    filled = max(0, min(width, filled))
    return "#" * filled + "-" * (width - filled)


def summarize_runs(results: List[RunResult], strategy_name: str, max_pop: int) -> str:
    total = len(results)
    wins = sum(1 for r in results if r.won)
    win_rate = (wins / total) * 100.0 if total else 0.0
    avg_wave = sum(r.final_wave for r in results) / total
    avg_peak = sum(r.peak_population for r in results) / total
    avg_bless = sum(len(r.blessings_taken) for r in results) / total
    avg_drops = sum(r.equips_dropped for r in results) / total
    avg_merges = sum(r.equips_merged for r in results) / total

    fail_waves = Counter(r.final_wave for r in results if not r.won)
    highest_rarities = Counter(r.highest_equip_rarity for r in results)

    lines = [
        f"=== 模拟报告 ({strategy_name}, 共 {total} 局) ===",
        f"胜率: {wins}/{total} ({win_rate:.1f}%) | 平均到达波次: {avg_wave:.2f} | 平均峰值人口: {avg_peak:.1f}/{max_pop}",
        f"平均祝福数: {avg_bless:.1f} | 平均掉装: {avg_drops:.1f} | 平均合成: {avg_merges:.1f}",
        f"最高装备品阶分布: {dict(highest_rarities)}",
    ]
    if fail_waves:
        lines.append(f"失败高危波次分布: {dict(sorted(fail_waves.items()))}")

    # Wave-by-wave average peak population curve
    wave_peaks = {}
    wave_counts = {}
    for r in results:
        for ws in r.wave_summaries:
            wave_peaks[ws.wave] = wave_peaks.get(ws.wave, 0) + ws.peak_population
            wave_counts[ws.wave] = wave_counts.get(ws.wave, 0) + 1

    lines.append("\n各波次平均全屏人口压力曲线:")
    for w in sorted(wave_peaks.keys()):
        avg_p = wave_peaks[w] / wave_counts[w]
        bar = format_ascii_bar(int(round(avg_p)), max_pop)
        lines.append(f"  Wave {w:2d}: [{bar}] {avg_p:4.1f}/{max_pop} (样本:{wave_counts[w]})")

    if total == 1:
        r0 = results[0]
        lines.append(f"\n单局结局: {'胜利!' if r0.won else '失败 - ' + (r0.fail_reason or '')}")
        lines.append(f"激活神格共鸣: {r0.resonances_unlocked or '无'}")
        lines.append(f"已选祝福({len(r0.blessings_taken)}): {', '.join(r0.blessings_taken) if r0.blessings_taken else '无'}")

    return "\n".join(lines)
