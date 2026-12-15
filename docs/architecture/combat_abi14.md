# ABI 14 战斗桥接

## R3.1 借出代理

代理池在进入场景后登记完整句柄、代理实例、会话，以及回调数组、临时护盾和闪避字典的共享引用。原生端按实例 ID 弱查找节点，每次使用前检查容器、信号连接、免疫元数据和节点存活状态。直接替换容器、退场和回收都会撤销绑定。规则、命中特性和诅咒状态继续由相应服务发布。

显式首行授权只随当前请求进入紧接的一次提交。prepare、resume、提交、重绑或观察版本变化都会使旧授权失效。SPAN_VIEWS 在无回调的连续段内逐行核验。遇到不能确认的代理时，游标停在该行，保留 HP 和随机数状态，交还脚本按原顺序处理。陨石几何筛选不授予伤害权限。减速续期沿用 C4.1 的脚本时间线。

### 验收

- 基线清单见 tests/abi13_baseline.json。ABI 13、缺失扩展均回退，当前扩展与延迟加载通过。
- .godot/r31-check 下 21 项契约通过。Python 54 项通过。常规和极限各 600 步，分别对齐 125537 和 318304 个事件，详见 .godot/r31-check-{regular,extreme}/summary.json。
- 首次对所有代理中断批处理导致极限技能耗时升至 20.85 ms/步。改用实时容器核验后，.godot/r31-pairs/comparison.json 记录三轮 AB、BA、AB 交错结果。常规中位数 6.243 → 6.189，极限技能 13.971 → 14.472 ms/步。
- tests/compare_combat_releases.py 核对构建清单、实际 ABI、固定选牌、种子、命中、击杀与到期数。历史包会触发当前 M4 工具的 ABI 提示。性能对照不构成生产认证，帧耗时与 World 覆盖仍未过关。
- 收紧缺失绑定拒绝并复用减速观察检查后，最终包 .godot/r31-check-pack 单轮复核为常规 6.204、极限技能 14.079 ms/步，见 .godot/r31-finalperf-{regular,extreme}。

## R3.2 法术与移动

脚本捕获无观察者的法术前缀，原生端按单位 ID 与句柄核验行归属，返回伤害、暴击值和首次受伤索引。脚本再按顺序发布 HUD 与恢复通知。路径采样绑定时传入高度策略，移动提交只接收可恢复行和返回的脏标记。加载器检查 commit_motion 参数数以拒绝早期开发包。

.godot/r32-a 下 21 项契约通过，两套 600 步对账与 R3.1 一致。.godot/r32-perf-{regular,extreme} 的 Windows Release 为常规 6.223、极限技能 14.136 ms/步。

## R3.3 眩晕批量提交与天雷

批处理以命名快照传入属性和控制资格。原生端验证重复 ID、时长和姿态代际，提交无回调前缀，返回表现页、伤害量和持续时间。脚本沿用 TimedControlStore 和 ControlService 登记、释放并发布状态。

.godot/r33-a 下 21 项契约与两套 600 步对账通过。补充的重复 ID、非有限时长、同刻租约取消见 .godot/r33-queue。Windows Release 常规 6.270、极限技能 14.153 ms/步，见 .godot/r33-perf-{regular,extreme}。

## R3.4 时间线、空间筛选与 HUD

周期事件登记时捕获同刻优先级。空间筛选接收与候选顺序一致的资格列，HUD 接收锚点和数值快照。test_no_native_script_reflection 对业务目录中通过指针调用 get、set、call 等方法实施零容忍检查，排除第三方源码。

.godot/r34-a 的 21 项契约与两套 600 步对账通过。54 项 Python 测试通过。Forward+ 普通与缩放 HUD 的最大通道差值均为 1，详见 .godot/r34-hud.txt。Windows Release 常规 6.207、极限技能 14.278 ms/步，见 .godot/r34-perf-{regular,extreme}。生产默认路径未开启。
