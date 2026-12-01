# 肉鸽塔防（全屏上限制）基础设计与数值模拟器沙盒

本目录为**完全独立的设计与数值验证沙盒**，不依赖也不修改 Godot 工程代码。你可以直接修改 `config/*.json` 中的参数与规则，并通过 `run_sim.py` 快速模拟整局玩法、波次压力与流派强度。

## 目录结构

```text
td_design_sandbox/
├── README.md                          # 本说明文件
├── docs/                              # 基础设计文档（可作为策划案与开发规格）
│   ├── 00_master_game_design_and_sim_summary.md # 【总纲】所有确认玩法、机制、点子与模拟测试纪要
│   ├── 01_core_gameplay_and_limits.md # 核心循环、全屏上限胜负、经济与伤害公式/7x7矩阵
│   ├── 02_blessings_and_n_pick_1.md   # 神之祝福流派、共鸣羁绊、击杀/波次 N选1
│   ├── 03_equipment_drop_system.md    # 随机掉落装备、保底、词条与强化/合成
│   ├── 04_tower_design.md             # 绿圈四阶进化与7大基础塔型设计
│   ├── 05_monsters_and_boss_mechanics.md # 怪物词缀、人口权重、波次与 BOSS 机制
│   ├── 06_green_circle_tower_deep_dive.md # 【深度】参考《绿色循环圈外传》的14种塔单位、合体/吞噬与流派全解析
│   └── 07_w3x_769_source_analysis.md  # 【拆解】《绿色循环圈外传7.6.9.w3x》源文件塔组数据与设计启示
├── config/                            # 可调数值配置表（修改后直接重跑模拟即可）
│   ├── game_rules.json                # 全局规则（上限、宽限时间、公式常数、N选1触发）
│   ├── waves.json                     # 20波示例波次配置
│   ├── towers.json                    # 防御塔属性与装备槽位
│   ├── blessings.json                 # 神之祝福池、品质权重与流派共鸣
│   ├── equipments.json                # 装备掉率、词条池与品质规则
│   └── bosses.json                    # BOSS 属性与技能机制
├── sim/                               # Python 模拟引擎（纯标准库，零外部依赖）
│   ├── models.py
│   ├── engine.py
│   ├── strategies.py
│   └── report.py
└── run_sim.py                         # 命令行入口
```

## 快速开始

在项目根目录或本目录下运行（需要 Python 3.10+，无需安装任何第三方库）：

### 1. 跑 1 局详细模拟（查看每波刷怪、峰值人口、祝福与装备事件）
```bash
python td_design_sandbox/run_sim.py --runs 1 --strategy balanced --verbose
```

### 2. 跑 50 局蒙特卡洛压测（统计胜率、爆屏高危波次、平均DPS）
```bash
python td_design_sandbox/run_sim.py --runs 50 --strategy balanced
```

### 3. 对比“无祝福裸打基准线”与不同流派
```bash
python td_design_sandbox/run_sim.py --runs 20 --strategy no_blessing_baseline
python td_design_sandbox/run_sim.py --runs 20 --strategy flame_aoe
python td_design_sandbox/run_sim.py --runs 20 --strategy thunder_speed
python td_design_sandbox/run_sim.py --runs 20 --strategy frost_crit
```

### 4. 导出 Markdown 模拟报告
```bash
python td_design_sandbox/run_sim.py --runs 30 --strategy balanced --export-md td_design_sandbox/sim_report.md
```

## 调参建议流程
1. 先跑 `--strategy no_blessing_baseline`，确认不拿祝福时玩家会在第 8~12 波左右因清怪不足而触发全屏上限失败（验证“必须依赖肉鸽成长”的压迫感）。
2. 再跑 `--strategy balanced` 与各流派，调整 `config/waves.json` 的血量/刷怪间隔，或 `config/game_rules.json` 的 `max_population`（默认 50），使正常流派胜率落在 **55%~75%** 的健康区间。
3. 最后微调 `config/bosses.json` 的技能周期与狂暴时间，确保 BOSS 波既紧张又不会无解。
