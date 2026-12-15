# ABI 16 空间索引

World 通过 SpatialIndex 统一维护 8 米 XZ 桶、注册顺序和模拟顺序。桶内成员显式区分原生句柄和 Actor 实例 ID。每个成员保存桶内位置，删除时更新尾部交换过来的成员。Actor 独立查询使用同一桶内的 Actor 顺序，以保持最后一个句柄离场后遍历顺序不变。TDSpatialQuery 只处理姿态绑定及输入候选的几何筛选，不持有桶。脚本侧保留注册顺序和当前位置键，绑定 World 时迁移敌人桶，解绑时恢复脚本桶。其他单位组仍使用脚本索引。

原始查询还包含已出生但尚未注册的行。目标查询按注册身份过滤，再应用高度、免疫、阵营与排序规则。三维和 XZ 查询分别按对应距离判定，边界包含在内。

tests/combat_buffs_test.cpp 覆盖同值异类成员、尾交换、负坐标和高度边界。独立 C++17 测试与 54 项 Python、21 项 Godot 契约通过。缺少扩展、ABI 15 和延迟绑定检查通过。.godot/r5-a-{regular,extreme} 分别对齐 125537 和 318304 条事件。Windows Release 常规 6.403、极限技能 14.315 ms/步，见 .godot/r5-perf-{regular,extreme}。
