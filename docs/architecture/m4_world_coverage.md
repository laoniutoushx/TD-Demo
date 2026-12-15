# M4 第一批 World 覆盖复核

以 0a68de9 的 ABI 17 为基线。CPU 数据取自 Windows Release、固定选牌、600 步，无明细采样。诊断明细和自由时钟结果单独列出。默认启动路径未变。

## 代理伤害来源

迁移前使用 m41-detail，按来源、标识、角色、调用路径与目标类型汇总。保留旧 hits 技能口径，新增 proxy_hits 覆盖所有正伤害。下表为两个场景各自的前五项。

| 场景 | 来源 | 标识 | 角色 | 调用路径 | 迁移前 | 迁移后 |
|---|---|---|---|---|---:|---:|
| regular | UNIT | xuan_ming_array | splash | /projectile/splash/fallback/resolver | 1009 | 0 |
| regular | SKILL | zhu_xian_crossbow | distant_strike | /level/rules/resolver | 115 | 0 |
| regular | UNIT | zhu_xian_crossbow | split | /projectile/primary/resolver | 93 | 0 |
| regular | SKILL | zhen_yue_cannon | doom_expire | /level/buffs/resolver | 90 | 0 |
| regular | UNIT | zhu_xian_crossbow | primary | /projectile/primary/resolver | 33 | 0 |
| extreme | SKILL | storm_spirit | primary | /level/skills/runner/effect:plasma_field_effect/resolver | 1565 | 0 |
| extreme | UNIT | flame_sovereign | splash | /projectile/splash/fallback/resolver | 915 | 0 |
| extreme | SKILL | frost_empress | primary | /level/skills/runner/effect:frost_nova_effect/resolver | 594 | 0 |
| extreme | UNIT | frost_empress | splash | /projectile/splash/fallback/resolver | 520 | 0 |
| extreme | SKILL | tide_emperor | primary | /level/skills/runner/effect:war_stomp_effect/resolver | 366 | 0 |

常规前五占 96.61%，极限占 77.46%。常规 UNIT 1148、SKILL 239，极限 UNIT 2329、SKILL 2783。迁移后两个场景的代理命中均为 0。诊断中的 not_attempted 表示在通用 Resolver 防御入口没有进入单行原生结算，不表示此前从未尝试外层批处理。

79f766d 将已完成来源和闪避判定的普通攻击送入单目标 span。73ab678 将同一路径用于技能。传入已掷出的伤害与元素倍率，原生命令不再消耗随机数。保留原来的脚本生命写入、击杀确认和回调时序。临时护盾、监听、脚本命中特性、视图授权失败等仍可回退。测试负载没有覆盖所有可能组合。

## 600 步独立分项

| 场景 | 指标 | World | 实体精英 | Boss | 其他逻辑事件 | 战斗总数 | 未解释 |
|---|---|---:|---:|---:|---|---:|---:|
| 常规 | 命中 | 73683 | 2594 | 463 | 0 | 76740 | 0 |
| 常规 | 击杀 | 1219 | 46 | 0 | 0 | 1265 | 0 |
| 常规 | 到期 | 3731 | — | — | 实体 352、别名 224、回调退场 23 | 4330 | 0 |
| 极限 | 命中 | 191361 | 12384 | 844 | 0 | 204589 | 0 |
| 极限 | 击杀 | 1966 | 130 | 1 | 0 | 2097 | 0 |
| 极限 | 到期 | 1070 | — | — | 实体 1714、别名 149、回调退场 55 | 2988 | 0 |

命中在正伤害提交时按目标身份采集，批量路径采用提交行数。击杀沿用生命写入前捕获的身份，避免退场后的代理被误判为实体。到期处理期间已发生清理的逻辑租约单独计数。World 原始计数只读。coverage_breakdown 同时校验分项总和、原生分项与 World 增量、代理分项与 script_hits。旧 world_coverage 准入规则全部保留。

## 性能与验证

常规 CPU 6.322 → 6.451 ms/步（+2.04%），极限技能 14.272 → 14.158 ms/步（−0.80%）。单轮固定负载未触发交错复测。未达到 4 和 7 ms/步目标。仅作热点定位的明细显示，常规 native_aura 与 zone_enter 自耗时分别为 0.744 和 0.629 ms/步。极限 meteor_buff/refresh 为 1.924 ms/步。

## 显式生产配置实时短测

| 场景 | 步数 | 代理命中 | P95 ms | P99 ms | 平均物理步 | 时钟漂移 | 击杀差 | 命中差 | 到期差 |
|---|---:|---:|---:|---:|---:|---|---:|---:|---:|
| regular-release | 602 | 0 | 133.84 | 231.277 | 3.382 | -2.566 Hz | 35 | 3348 | 738 |
| regular-dev | 601 | 0 | 173.8 | 418.613 | 4.007 | -8.350 Hz | 42 | 3298 | 604 |
| extreme-release | 601 | 0 | 566.173 | 775.658 | 6.533 | -27.728 Hz | 131 | 14036 | 1893 |
| extreme-dev | 600 | 0 | 481.018 | 1152.045 | 6.818 | -30.114 Hz | 131 | 16448 | 1479 |

差额按战斗总数减 World 增量计算。自由时钟测试禁用明细，战斗量随追帧和选牌变化。不能将固定步分项直接套用到实时差额。帧时、追帧、时钟漂移和原始 World 总数门槛仍未通过。保留现有硬门槛，跳过长测，不切换默认路径。是否按实体和逻辑租约分别验收留待独立评审。

## 复测入口与证据

本地证据均位于 .godot 下，使用新目录复测。m41-baseline.json 记录原始报告哈希。m43a2 与 m43b2 各自对齐冻结回放的 125537 和 318304 条事件。m43-final 下 21 项 Godot 契约、58 项 Python 测试、独立 C++ 测试、缺失扩展、旧 ABI 与延迟绑定检查通过。诊断脚本曾出现编译依赖与退出超时，另一次导出前发现类型推断错误。修复后全量重跑，失败样本均未纳入。

使用 tests/run_m4_campaign.py 运行 campaign_regular_1000 和 campaign_extreme_1000。Release 使用 m43-final-pack/game/TD-Demo.console.exe，开发版省略 --release-console。

- 固定负载 m43-perf 使用 --combat-profile=candidate --m4-tick-trace --m4-fixed-draft --m4-array-trace。对照组为 r6-perf。
- 诊断 m43-detail 额外添加 --m4-profile-cpu-detail。使用 tests/report_cpu_detail.py 核对同包指纹和调用归因。明细与非明细的选牌、击杀、命中和到期量一致。
- 实时 m43-production 使用 --combat-profile=production --m4-tick-trace。
