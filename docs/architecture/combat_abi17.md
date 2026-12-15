# ABI 17 实体分配与启动策略

EntityStore 使用后进先出的空闲槽。低 32 位仍为槽位，高位使用进程级代际。代际耗尽的槽不再复用。销毁时活跃行尾交换，目标注册顺序独立保存。已移除 EnTT 和 TDCombatVitals 类。独立测试会话也由 TDCombatWorld 创建。

陨石固定 C4.1，移除后续批量减速试验及多档计时工具。Route D 不包含托管技能投射物。渲染和 Godot 4.8 Mono 不变。

| 启动方式 | 行为 |
|---|---|
| 不带参数 | 沿用现有发行路径，日志标为 default |
| --combat-profile=reference | 基准脚本路径 |
| --combat-profile=candidate | 整组启用 Route D |
| --combat-profile=production | 显式生产验收，独立记录启动身份，与候选组使用相同功能集合 |

后两组缺少扩展或 ABI 不匹配时回退。历史单项开关仅当 Godot 通过 --script 或 -s 运行 tests 下的脚本时解析。tests/check_combat_abi.py 用新进程检查加载、回退和诊断开关隔离。

## 验收记录

独立 C++17 测试、56 项 Python 测试、21 项 Godot 契约通过。扩展缺失、ABI 16 回退、ABI 17 直接与延迟加载通过。候选与显式生产配置各自完成常规和极限 600 步回放，逐步状态一致，分别对齐 125537 与 318304 条事件。见 .godot/r6-final、.godot/r6-a-{regular,extreme} 和 .godot/r6-prod-{regular,extreme}。

固定负载复测示例使用新输出目录。极限场景改用 campaign_extreme_1000。生产实时短测仅传 --combat-profile=production 和 --m4-tick-trace。tests/run_m4_round.py 中的 --production 用于无参数默认路径复验，与显式生产预验区分。

```powershell
python tests/run_m4_campaign.py --output .godot/abi17-repeat-regular --scenario campaign_regular_1000 --release-console .godot/r6-final-pack/game/TD-Demo.console.exe -- --combat-profile=candidate --m4-tick-trace --m4-fixed-draft --m4-array-trace
```

Windows Release 固定负载指纹与 ABI 13 相同，常规 CPU 6.322 ms/步（−0.09%），极限技能 14.272 ms/步（+3.15%），见 .godot/r6-perf-{regular,extreme}。两项都低于重构的 5% 回退门槛。M4 绝对目标仍为 4 和 7 ms/步。

## 显式生产配置实时短测

下表来自 .godot/r6-production-*/summary.json。计数按 World / 战斗总数列出。

| 场景 | 步数 | 帧间隔 P95 (ms) | 代理伤害 | 击杀 | 命中 | 到期 |
|---|---:|---:|---:|---:|---:|---:|
| extreme-dev | 601 | 632.998 | 6710 | 1885 / 2120 | 220506 / 240823 | 1278 / 3050 |
| extreme-release | 602 | 390.492 | 7652 | 1894 / 2108 | 164232 / 188317 | 896 / 2749 |
| regular-dev | 604 | 286.147 | 927 | 890 / 942 | 68604 / 72813 | 3605 / 4249 |
| regular-release | 603 | 127.899 | 931 | 912 / 964 | 68765 / 72959 | 3603 / 4247 |

四组都未通过帧时、时钟漂移和 World 覆盖检查。按 tests/run_m4_round.py 的 eligible 判定，各自跳过 36000 步长测。保留原默认路径。
