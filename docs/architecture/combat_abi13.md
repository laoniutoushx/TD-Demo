# 战斗内核首批迁移

## 回滚点

| 提交 | 内容 |
| --- | --- |
| `103aadf` | 冻结进入本轮前的 Route D 工作区，包含已有 Trail3D 等改动 |
| `d14c192` | R0 校验清单与生命周期保护测试 |
| `9278e89` | R1 组合式 World，仍使用 ABI 12 |

脚本和 DLL 必须配套回滚。回到 R1 时可从本机 `.godot/refactor-r1/native-flight` 恢复扩展，回到 R0 时使用 `.godot/refactor-r0/native-flight`。其他机器应在对应提交重新执行 `native/flight_step/build.ps1 -Godot <Godot控制台路径>`。

## 状态与调用顺序

World 直接继承 RefCounted。每个 World 的 CombatVitals 拥有一个 CombatTable，EntityStore 负责句柄。MovementSystem、ObserverRegistry、DamageResolver 引用同一张表。旧 TDCombatVitals 只用于独立的兼容会话。天雷和法术前缀保持原始所有者对象的身份校验。

脚本在扩展动态加载后通过 ClassDB 实例化 ABI 13 类型。调用方先编译 TDDamageCommand。百分比的计算阶段由 percent_before_crit 指定，元素倍率按防御元素编号索引。批量回调入口在第一次命中前快照数值和元素倍率，每次回调返回后重新检查下一个句柄。死亡队列由 EventBuffer 按发生顺序记录，回收仍由使用者触发。

处理混合目标时，TDDamageSpanRequest.prepare 设置命令、RNG、成员顺序和飘字通道，并清空上次的范围、游标和诅咒设置。area 设置空间筛选。curses 按成员顺序提供参考倍率，dual_curses 分别设置双诅咒倍率和当前获准代理的倍率。resume 设置游标、静默状态、获准句柄和表现标志。

resolve_span 返回已消费的成员数。负值表示拒绝，保留原有结果、生命值和 RNG。零值可能表示遇到借出的代理。调用方先消费 quiet_count 和按 ordinal 排列的表现记录，再检查 blocked 或 has_hit。每次进入脚本处理循环都使用独立的请求和结果，同一循环内复用，嵌套调用无法覆盖外层结果。

## 复验

本机冻结文件位于 `.godot/refactor-r0`，SHA-256 清单见 `tests/route_d_baseline.json`。回放与 Release 分开运行。前者开启状态和事件对账，后者沿用固定选牌、固定时钟、Forward+ 和 1920×1080 负载。

```powershell
python tests/check_combat_abi.py --legacy .godot/refactor-r0/native-flight
python tests/check_observer_binding.py
python -m unittest discover -s tests -p 'test_*.py'
python tests/compare_route_d.py .godot/abi13 .godot/abi13-perf
```

观察位别名测试覆盖实时掩码计算。静默段授权的重新核验和旧脚本反射清理属于 R3。Buff 生命周期、空间索引、EnTT 及生产策略仍遵循 Route D。未切换生产默认组。

## 验收记录

R0、R1、R2 分别通过 21 项 Godot 契约。R1 和 R2 均通过常规、极限各 600 步状态与事件对账。最终 ABI 13 的 Python 测试共 52 项，缺少扩展、ABI 12 回退、ABI 13 加载、观察绑定延迟加载均通过。Forward+ HUD 对照在原容差内通过，最大通道差为 1。波次 8–11 保留数组跟踪，未复现历史 TypedArray.has 错误。

| 场景 | 回放事件 | 伤害命中 | 击杀 | Buff 到期 | Release 指标 | Route D | ABI 13 | 变化 |
| --- | ---: | ---: | ---: | ---: | --- | ---: | ---: | ---: |
| 常规 | 125537 | 76740 | 1265 | 4330 | level + projectile_resolution | 6.195 | 6.328 | +2.15% |
| 极限 | 318304 | 204589 | 2097 | 2988 | skills | 13.923 | 13.836 | −0.62% |

耗时单位为 ms/步，每场景一个固定负载样本。种子、选牌、命中、击杀、到期计数相同。表现合并条数和部分快捷路径计数有差异。两项关键指标未触发 5% 复测门槛。完整 M4 仍未通过，基线和本次都有帧时间、时钟漂移、脚本代理伤害和 World 统计对账问题。未执行长测。

最终 DLL 的 SHA-256 为 `2d73691b5dc45bb863634a00af4c66c529af4f6a22718101a2e5007d508ed0c3`。本机证据包括 `.godot/abi13-contracts/contracts.json`、`.godot/abi13-comparison.json` 和 `.godot/r2-standard-export/manifest.json`。恢复模式导出遇到 Mono 编辑器计时器错误，性能数据只采用通过审核的普通导出包。
