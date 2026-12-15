# ABI 15 有序 Buff 与脚本桥接

数值槽位的令牌包含代际。BuffStore 在令牌下登记公开租约 ID 与来源，按加入顺序保存 REFRESH 和 LONGEST 的别名。先移除同刻到期的别名，主租约退出时由原生端选出首个存活者。脚本核对提升顺序，再交接表现和周期效果。独立原生计时器保持独立，脚本可观察的有序租约只进入会话时间线，数值槽保留截止时间以核验到期统计。

BuffService 保留业务入口、全局编号、脚本索引与时间线协调。BuffScriptRuntime 处理脚本效果、免疫和抗性。BuffProxyBridge 负责借出与投影，BuffEventDispatcher 负责释放和重入通知，BuffPresentation 负责显示。跨层共享同一服务对象。临时借出不重新分配数值槽。脚本专有效果、未支持的组合和可观察的属性控制仍走脚本。

## 回归记录

初版三轮交错复测见 .godot/r4-pairs/comparison.json。常规 6.367 ms/步，极限技能 14.829 ms/步，后者回退 5.98%。修正版以 status_target_spec 代替整行快照，并复用相同抗性和时长的减速定义。新增原生测试覆盖别名取消、槽位复用、同一时限只登记一次和组合减速。独立 C++17 测试通过，预留后 40000 次租约测试无新增分配。

修正版在 .godot/r4-b-perf-{regular,extreme} 单轮复核，常规 6.387、极限技能 14.340 ms/步。两套 600 步对账见 .godot/r4-b-{regular,extreme}。CPU 诊断首次打印成功标志后退出超时，单独重跑与 .godot/r4-final 全量重跑均正常退出，21 项契约通过。54 项 Python 测试、缺失扩展、ABI 14 回退和延迟加载通过。
