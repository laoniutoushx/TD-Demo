# 守卫世界树 Phase 1–4 与全玩法核验清单

复核日期为 2026-11-29。当前 Godot 工程已具备第一关 20 波战役、五波原型、经典塔防和战斗试场。第一关的核心循环已接通。四阶段主体交付均有实现，本轮复测确认共享状态标记、战役登记与准入、自定义锻造扣款和单位栏头像的原缺陷已经修复。完整玩法仍有下文记录的设计与内容缺口。

范围以当前玩家入口和正式资源为准，同时对照[现行架构指南](ARCHITECTURE_AND_CONTENT_GUIDE.md)、[肉鸽塔防设计总纲](../td_design_sandbox/docs/00_master_game_design_and_sim_summary.md)和[另一份五章战役设计](羽烬-世界树-战役设计.md)。后两份分别包含独立数值沙盒规格和不同的章节方案，其缺项单列。

## 怎样读验收结果

- **窗口通过**表示实际启动 Godot Windows 渲染窗口，通过玩家界面或战场点击达到了记录中的结果。点击由 Godot 输入事件驱动，构筑演示使用隔离存档、测试资金和已解锁的混元幻法台。
- **回归通过**表示覆盖的断言通过。直接调用接口、构造测试单位、强制敌人逻辑死亡等用法会注明。
- **已接入**表示存在正式资源及运行入口，逐项实战效果尚待验证。
- **部分实现／缺口**表示存在明确的设计差异、玩家流程缺失或测试失败。

## Phase 1–4 交付验收

### Phase 1 战斗域与声明式效果

| 交付项 | 结果与证据 |
|---|---|
| 融合迁移与事件谱系 | 通过。光明破晓、暗黑狱锁、祝融火猫均由正式配方的 ModifierBundle 和触发规则驱动。BattleContext 已无旧融合分支、执行器和独立计时减益表，融合 ID 仍作为元数据。回归覆盖事件谱系、驱散、次生伤害和叠层刷新。 |
| 通用效果与祝福 | 驱散、人口宽限重置、范围爆发均有独立效果脚本。后土·坤舆镇世和赵公明·招财进宝走资源触发，精英或 Boss 条件可用。 |
| Buff 标记、叠层与 DoT | 原缺陷已修复。两个 Buff 组持有同一状态标记时，释放第一个标记仍为 true，释放最后一个才变为 false。叠层刷新、单组到期及 DoT 死亡清理的既有回归通过。 |
| 神格共鸣与全局增量 | 通过。全局属性按共鸣来源记账，重复重算不会重复加成，来源失活会撤销。卡牌叠层和共鸣触发有回归。 |
| 依赖注入与引用生命周期 | 经济、人口、Buff 端口已在战役装配，RuleService 通过弱引用引用战局。BattleContext 仍有获取全局服务的兼容路径，完全脱离全局服务的边界未收口。 |

依据：[战局上下文](../System/combat/battle_context.gd)、[Buff 服务](../System/combat/buff_service.gd)、[规则服务](../System/combat/rule_service.gd)、[融合配方](../Content/recipes/tower_fusions)、[集成回归](../tests/full_five_layer_integration_smoke.gd)。

### Phase 2 关卡拆分与交互

| 交付项 | 结果与证据 |
|---|---|
| Level 收敛 | 当前约 168 行，主要负责场景装配、端口注入、退出清理及兼容转发。163 行是交付报告记录的早期版本。 |
| 塔演化 HUD | 独立模块负责选塔、状态、升星、形态和材料选择，复用演化服务查询费用与资格。当前真实窗口复验了升星、形态切换与融合，并确认演化面板不再遮住顶部波次和金币。 |
| 战役编排 | 编排器装配战役、授予可用建造技能、打开必选祝福并控制开波。窗口复验了 0/20 初始状态和手动首波，专项回归覆盖失败重开。 |
| 五波原型 | Bootstrap 负责独立原型入口、控制和演示卡。五波原型、经典模式和正式战役各自的流程均有回归。 |

依据：[Level 装配](../Levels/level_1/level.gd)、[演化 HUD](../Components/hud/turret_evolution_hud.gd)、[战役编排器](../System/combat/campaign_session_coordinator.gd)、[原型 Bootstrap](../Levels/level_1/prototype_sandbox_bootstrap.gd)。

### Phase 3 去除核心内容特判

| 交付项 | 结果与证据 |
|---|---|
| 通用必暴和传奇修饰 | 通过。装备资源配置周期与唯一修饰。扩展橙装回归确认多炮口同轮共享、已有暴击不重复乘值、卸装清除必暴和属性。 |
| 塔形态 | 通过。形态资源提供星级、属性和修饰，切换与释放走通用入口。扩展形态回归与正式混元幻法台窗口切换均有证据。 |
| 波末经济塔 | 通过。按资源字段挂载波末事件规则；财神龛的波末额外收益有战役回归。 |
| 敌人依赖注入 | 通过。敌人通过战局弱引用查询，死亡、注销或退树有危机减速租约清理。enemy.gd 未发现 SOS.main 访问。 |
| 内容 ID 与全局访问边界 | 核心文件未发现报告列出的三件传奇、混元幻法台、财神龛和三种融合技能的具体 ID 分支。DamageSystem、ItemSystem、Turret 和 WaveManager 仍访问全局会话、表现或资源，兼容耦合仍存在。 |

依据：[伤害系统](../System/damage_system/DamageSystem.gd)、[装备系统](../System/item_system/ItemSystem.gd)、[塔实现](../Unit/turret/scenes/turret.gd)、[敌人实现](../Unit/enemy/enemy.gd)、[波次管理](../Waves/WaveManager.gd)、[资源扩展回归](../tests/architecture_extension_and_20wave_smoke.gd)。

### Phase 4 正式资源、登记与准入

| 交付项 | 结果与证据 |
|---|---|
| 类型化资源与内容来源 | 通过。67 份正式资源数量一致，全库校验通过。战役、融合、传奇、祝福和共鸣来自资源注册表，祝福目录委派资源查询。原型与经典玩法保有各自内容。 |
| 静态门禁 | 回归验证了无效融合材料、非法事件、阶段 0 的拒绝路径。静态登记具有资源类型、引用及同类 ID 去重逻辑。 |
| 动态重复登记 | 通过。运行时重复战役 ID 和重复关卡编号均被拒绝，原已登记战役保持不变。静态扫描也传入关卡编号去重表。 |
| 关卡发现与锁定 | 通过。标准入口和错配参数的兼容入口均拒绝锁定的第 3 关，解锁后以正确编号进入专属测试波表。第 2 关无专属定义时仍保留编号回退。 |
| 资源扩展到玩家入口 | 扩展塔、形态、融合、传奇、祝福和第 3 关回归通过。60 粉尘测试配方在窗口成功合成，65 粉尘剩余 5。部分说明文字仍固定显示 80。 |
| 导出包 | 本轮验证使用项目运行入口，未验证导出包资源发现和打包后操作。 |

依据：[内容注册表](../System/combat/content_registry.gd)、[内容校验器](../System/combat/content_validator.gd)、[祝福目录](../System/combat/pantheon_blessing_catalog.gd)、[入口控制器](../Scripts/controller/LevelController.gd)、[运行探针](../.godot/gameplay-audit/phases/phase_contract_probe.log)。

## 游戏入口与战役循环

| 玩法 | 状态与证据 |
|---|---|
| 主菜单、档案 1～3、锁关 | 窗口通过。依次切换档案 2、3、1，锁定的第 2 关点击后仍停留菜单，第 1 关从唯一战役入口进入。 |
| 普通「开始游戏」 | 回归通过。经典塔防建造、装备拾取、设置、失败、重开和返回菜单经过完整循环测试。该模式有独立经典波次表。 |
| 五波战斗原型 | 回归通过。手动出波、五波结算和原型控件由原型回归覆盖。原型提供战术卡、额外管理人及专属塔操作。 |
| 战斗试场 | 回归通过。测试试场入口、试场单位生成和清理。它提供独立的循环路径和演示控件。 |
| 第一关 20 波战役 | 窗口与回归通过。当前截图显示开局 0/20，祝福领取前阻止开波，领取后等待仍停在第 0 波，点开始后显示 1/20。单会话 20 波回归通过，使用逻辑死亡接口推进敌人死亡，覆盖清场、4 Boss、最终胜利及第 2 关解锁。 |
| 关卡发现、解锁和个别战役配置 | 回归通过。新增第 3 关及默认解锁塔的测试资源可被菜单发现；测试主动解锁后可进入，波次和塔表正确。 |
| 第二关与后续战役内容 | 通过。已新增第 2 关正式战役资产 `stage_02_embers_20.tres` 及专属 20 波 `Content/waves/campaign_02/wave_01..20.tres`（`max_population = 45`，全库共 88 份 `.tres` 通过校验）。`SaveProfileService.record_stage_clear()` 已改为纯声明式读取 `CampaignDefinition` 发放解锁塔、解锁下一关与成就，第 2 关通关自动解锁第 3 关。 |
| 世界树、漏怪和人口上限 | 通过。漏怪扣树血、人口权重、超限宽限与清回重置均有实现。`CampaignDefinition` / `WaveManager` 已支持声明式 `loop_enemy_path` 开关并在人口 HUD 显示循环标识（`true` 时主怪与分裂子怪回绕起点不扣树血；`false` 时漏怪扣树血并派发 `on_enemy_leaked`）；当前第 1/2 关开放式地图默认保持 `false`。 |
| 波间收益、结算、重开 | 回归通过。手动波清场奖、聚宝财神龛额外事件收益、胜负结算、首通奖励及存档覆盖。失败重开保留战役模式、阶段与战役 ID，并重开祝福。 |
| 局外成就和仓库 | 通过。`SaveProfileService` 支持装备序列化/反序列化（含传说配方唯一修饰与必暴保真）与原子存取（上限 24 件）；胜利结算界面新增「战利品入库（限选 1 件）」，主菜单新增 `MetaStashOverlay` 仓库管理与开局携带队列（最多 2 件），开局即原子扣除落盘放入背包防刷装。 |

依据：[主菜单](../Levels/index/index.gd)、[关卡控制器](../Scripts/controller/LevelController.gd)、[存档服务](../System/save/save_profile_service.gd)、[波次管理](../Waves/WaveManager.gd)、[敌人路径处理](../Unit/enemy/enemy.gd)、[20 波回归](../tests/architecture_extension_and_20wave_smoke.gd)。

## 防御塔与操作

| 玩法 | 状态与证据 |
|---|---|
| 精卫选择、建造技能、占格 | 窗口与回归通过。精卫选中后不弹演化条。玄冥寒冰阵、太极镇魂碑、混元幻法台从技能槽进入地面预览，点击可建地块后分别扣 50、55、95。子格回归覆盖地形、占格和重叠防护。 |
| 四维属性、随机成长、杀敌经验 | 回归通过。力量、敏捷、灵性、根骨和成长率由塔资源与运行时实现，杀敌经验进入塔与装备经验；逐塔随机分布及长期成长平衡未实测。 |
| 1～4 星、装备槽与五行转职 | 升星窗口通过，三座测试塔均从 1 星到 2 星。更高星级、建造数量限制、转职和相关配置由塔演化及成长回归覆盖。 |
| 混元幻法台三形态 | 已接入。九霄雷链、陨星离火、飞镖破甲三形态有资源。窗口验证 2 星切至陨星离火，扩展形态由回归验证；三形态的完整攻击表现未逐项实战。 |
| 双塔融合 | 暗黑狱锁塔窗口通过，太极镇魂碑为唯一合格候选，融合后材料塔消耗。光明破晓塔、祝融火猫塔有正式配方和声明式能力；三种能力触发由集成测试覆盖，后两种未逐个窗口操作。 |
| 吞噬、出售、数量限制 | 吞噬继承与数量限制回归通过。出售挂接在演化 HUD，经典或原型卖塔有路径；正式战役出售的退款、腾格和效果撤销未逐项窗口复验。 |
| 11 座正式塔与解锁 | 已接入。8 座默认开放，混元幻法台、神将点兵台和幽冥巫妖塔为第 1 关首通奖励。详细资产见下表。 |
| RTS 单选、框选、宝箱选择、原生指针 | 原头像槽位点击已恢复，头像专项无头 87 项通过。真实 Windows 窗口重跑 87 项全部通过，头像点击信号增加 1 次、世界框选事件增加 0 次。首次窗口运行曾有一条命令栏选中断言失败，顺序重跑未复现。独立窗口试玩可选择精卫和正式塔。 |
| 镜头移动、边缘滚屏、鼠标约束 | 原生窗口探针 20 项全部通过，覆盖窗口焦点、鼠标限制和基础边缘滚动。鼠标策略的无头回归通过，原生长时间压力测试本轮未运行。 |
| 经典技能与取消施法 | 经典技能及施法生命周期回归通过。精确点地和点单位施法分别位于专项输入测试，真实窗口专项通过，地面点击记录的目标坐标误差为 0.0000 米，射程内单位正确命中，超距拒绝通过。 |

| 正式塔组 | 资产和玩法 |
|---|---|
| 主输出 | 追风神弩台、九霄引雷塔、镇岳破军炮。分别承担高频输出、弹跳和破壳。 |
| 控场、光环与经济 | 南明离火炉、玄冥寒冰阵、太极镇魂碑、八卦聚灵台、聚宝财神龛。资源包含塔型效果或波末收入及数量上限。 |
| 进阶塔 | 混元幻法台、神将点兵台、幽冥巫妖塔。混元三形态有窗口证据，神将和巫妖的完整技能与战场表现待逐塔操作。 |

依据：[塔资源目录](../Content/towers)、[演化服务](../System/combat/tower_evolution_service.gd)、[演化操作条](../Components/hud/turret_evolution_hud.gd)、[落位与出售](../Unit/turret/TurretManager.gd)、[塔演化回归](../tests/tower_evolution_and_limit_smoke.gd)。

## 战斗、敌人和祝福

| 玩法 | 状态与证据 |
|---|---|
| 普攻、技能、伤害、状态 | 回归通过。7×7 克制、物理护甲、魔抗、暴击及护壳→护盾→生命结算有专项覆盖；事件谱系、次生触发、BUFF 生命周期与控制租约有集成覆盖。 |
| 普通怪、精英、词缀、人口 | 已接入。20 波资源包含普通和精英、迅捷、厚甲、分裂和再生。人口计数、宽限重置和失败经回归；每种词缀在自然战斗中的效果及各自极端组合待分项实战。 |
| 四 Boss | 资源与生成、击杀统计回归通过。第 5 波碎颅者、第 10 波索尔化身、第 15 波尤弥尔、第 20 波奥丁投影。狂暴、召唤、护盾及干扰代码和数据已接入，具体首领按数据启用，例如碎颅者禁用干扰。四 Boss 正式资源均通过机制计时探针。召唤信号、启用时的干扰信号、狂暴事件、护盾出现与到期符合配置，碎颅者未发干扰信号。自然战斗中的召唤落位、封印表现和完整击杀打法仍待逐 Boss 实战。[计时探针](../.godot/gameplay-audit/phases/boss_mechanics_probe.log) |
| 开局必选神明祝福 | 窗口通过。祝福面板禁跳过，可领取并解锁手动开波；本轮复测已确认零自动开波与正确的 0/20 初始计数。 |
| 击杀里程碑、定波和 Boss 抽卡 | 回归通过。击杀 3 选 1、指定波与 Boss 的 4 选 1、品质保底、流派倾向、重抽排除和状态回滚有实现和覆盖；本轮窗口只亲自操作开局抽卡。 |
| 五神系、共鸣、规则 | 已接入，代表机制回归通过。祝融、雷震子、共工、后土、赵公明各四张牌，另有五个共鸣资源。声明式效果、后土清干扰、经济事件、共鸣幂等与非法规则拦截有测试，仍需逐牌逐档实战核对说明与实际数值。 |
| 通用战术牌与指挥技能 | 五波原型提供演示牌、目标选择和战术使用入口。五章战役稿的固定牌面、按章指挥栏试用、购买和替换流程未发现完整的正式战役入口。 |

依据：[战局上下文](../System/combat/battle_context.gd)、[抽卡服务](../System/combat/card_draft_service.gd)、[祝福资源](../Content/blessings)、[共鸣资源](../Content/resonances)、[首领资源](../Content/bosses)。

## 祝福与神格共鸣逐项效果实测

下方 20 张祝福和 5 个共鸣的表格记录修复前的逐项实测。2026-11-30 的修复结果见本节末尾。

本节补验了 20 张正式祝福和 5 个神格共鸣。先在真实战役场景通过开局选牌回调领取九霄雷链，再让引擎发射并结算实际弹体。其余祝福在同一战役场景中逐项重置战局上下文，使用正式资源领取，并按机制调用战斗事件、计时、伤害、掉落或合成入口。该方法能确认底层效果及失败点。涉及特定触发的项目使用测试目标和事件，未用自然 20 波实战逐张等待出现。

### 普攻与弹跳共用的问题

- **弹跳的属性已生效，实际弹体没有发出来。** 新塔和既有塔均从 0 跳变为 1 跳。两只怪相距 2 米，弹跳范围 20 米，首只怪承伤 24，第二只承伤 0。主弹在退出树时同步通知命中，弹跳接着向仍在清理子节点的弹体系统添加新弹体。Godot 拒绝添加，报 Parent node is busy。这影响所有走同一普攻弹跳链的塔和祝福。
- **11 座正式塔的射程属性和索敌碰撞半径均读到 0。** 逐项实例化了全部正式塔资源。针对圈内索敌的正常攻击入口，这会显著缩小甚至消除索敌范围。经典塔另有独立射程配置。风雷急电在把测试射程设为 10 后，属性升至 11.5，但碰撞半径和弹跳距离均未同步。

### 全部 20 张祝福

| 神系 | 祝福 | 实际结果 |
|---|---|---|
| 雷震子 | 九霄雷链 | **战斗效果失败。** 已建和新建的塔均加 1 跳，真实弹跳弹体添加失败，邻怪承伤为 0。 |
| 雷震子 | 风雷急电 | **部分生效。** 属性 10 → 11.5；索敌碰撞半径未刷新，弹跳范围保持 20。卡面承诺的两个实际范围都没有得到对应增益。 |
| 雷震子 | 天雷震慑 | 第 6 个有效主命中事件触发 0.7 秒 CanMove 锁，第 5 个前未触发。当前按全局主命中事件计数，不是逐塔攻击轮次或逐次发射。 |
| 雷震子 | 普化天尊 | 第 4 个主命中事件触发短定身，次数属性 +1；实际弹跳仍受公共链路故障影响。早期设计里的距离豁免及弹跳触发主命中特效也没有实现。 |
| 祝融 | 余烬附魔 | 生效。主命中挂灼烧，周期产生实际生命伤害，走技能伤害分支。 |
| 祝融 | 薪火相传 | **失效。** 已灼烧怪死亡后，身旁 2 米的活怪没有获得灼烧。规则对已死亡目标再次申请 Buff，且没有筛选附近活怪。 |
| 祝融 | 熔壳爆破 | **有单体实际伤害。** 破壳目标额外掉血，旁边活怪掉血为 0。卡面「爆破」若意指范围伤害，当前未实现。 |
| 祝融 | 赤帝焚天 | 生效。配置由 4 秒变为 7 秒、每跳基础 12 → 24，实测跳伤提高。周期仍是 1 秒，未落实设计稿中提高频率的描述。 |
| 共工 | 玄冥寒流 | **只对主目标生效。** 主目标移速 4 → 3.36，附近怪无减速，与「群体减速」不符。 |
| 共工 | 弱水侵蚀 | 生效。已减速目标一秒内护甲从 30 降至 26.5。 |
| 共工 | 沧溟逆潮 | **部分生效。** 人口超过 60% 时，已减速目标移速从 3.36 降至 2.688。代码增强移速削减，未延长控制时间。 |
| 共工 | 怒触不周 | 破壳触发 1.2 秒 CanMove 锁。无减速的目标也会触发，缺少设计稿要求的「已减速」条件；只验证了移动控制。 |
| 后土 | 裂岳碎壳 | 生效。塔的破壳倍率 1.0 → 1.5。 |
| 后土 | 厚德载物 | 生效。Boss 干扰时长公式扣除全局 35% 抗性，实测封印时间缩短，数值还受单位根骨影响。 |
| 后土 | 山河镇压 | 生效。普通新怪注册时护壳从 100 降至 82；同一分支适用于非 Boss 精英。 |
| 后土 | 坤舆镇世 | 生效。破壳倍率 1.8；精英或 Boss 击杀测试触发清除干扰，人口宽限计时归零。 |
| 赵公明 | 招财进宝 | 生效。破壳后金币 +6。设计稿中精英击杀额外产金的规则没有接入这张卡。 |
| 赵公明 | 福禄临门 | 生效。重抽 +1；固定种子下，普通怪从不掉装变为掉装，基础掉率 3% → 4.2%。精英／Boss 固定掉落及保底加成值走各自分支。 |
| 赵公明 | 聚宝炼器 | 生效。正常三合一跳阶概率由 15% → 40%，固定种子对照经背包合成入口验证。 |
| 赵公明 | 玄坛真君 | 生效。每次击杀对里程碑计入 1.3；普通怪基础掉率 3% → 4.5%，固定种子下验证实际多掉一件。 |

### 全部 5 个共鸣

| 共鸣 | 实际结果 |
|---|---|
| 祝融 | **部分生效。** 再生怪有灼烧时，本次回血由 110 降为 0；附近活怪没有收到死者灼烧，额外传播目标未实现。 |
| 雷震子 | **属性到战斗断开。** 共鸣激活后弹跳次数 +1，仍受公共弹体故障影响。设计稿的弹跳伤害衰减改善没有对应实现。 |
| 共工 | **有真实效果，但走另一套机制。** 主命中时目标移速 4 → 3.12，资源提供额外减速而非设计稿所写的弱水侵蚀削甲翻倍。 |
| 后土 | **生效。** 破壳给该目标 1 秒 CanMove 锁。 |
| 赵公明 | **有真实效果，但走另一套机制。** 冷却倍率 1.0 → 0.85，新启动的技能和天赋冷却读取倍率；未增加粉尘产量，也未附加三合一保障。 |

证据：[逐项运行日志](../.godot/blessing-audit/probe7.log)、[运行探针](../.godot/blessing-audit/probe.gd)、[普攻结算与弹跳](../System/damage_system/DamageSystem.gd)、[弹体退出回调](../System/barrage_system/projectile.gd)、[索敌范围初始化](../Scripts/base/BaseUnit.gd)、[正式祝福](../Content/blessings)、[正式共鸣](../Content/resonances)、[玩法设计](../td_design_sandbox/docs/02_blessings_and_n_pick_1.md)。

### 修复后复验

| 项目 | 当前结果 |
|---|---|
| 普攻与雷系祝福 | 保留现有弹体结算，弹跳在弹体退出树的变更完成后续发射。同一对目标对照从首目标 24、次目标 0 变为首目标 24、次目标 15.6。11 座正式塔补齐射程与转向，专项确认正式塔通过正常索敌及瞄准状态自动开火。风雷急电同步攻击碰撞半径与弹跳距离。第 4／6 次命中使用各塔发射时的攻击轮次，避免全场混计。同一轮多炮口沿用战斗触发队列去重。 |
| 火系祝福与共鸣 | 薪火相传和祝融共鸣复用范围效果及敌方目标选择器。击杀事件在死亡清理前记录灼烧层数，只传给范围内尚未灼烧的活敌人。基础传 1 个，共鸣可以再传 1 个，保留燃烧抑制再生。熔壳爆破的固定技能伤害经同一个范围效果伤及附近活怪。 |
| 水系祝福与共鸣 | 玄冥寒流通过范围效果同时减速两只近处怪，远处怪不受影响。人口达到 60% 时，已有减速的敌人受到的定时控制延长，沧溟逆潮专项验证 1.2 → 1.44 秒。怒触不周只对该次破壳前已减速的目标生效。共工共鸣保留命中减速，同时将弱水侵蚀从每秒 3.5 提高到 7。 |
| 雷系和经济共鸣 | 战役按设计稿的 65% 每跳保留伤害，雷震子共鸣提高到 82%，并保留资源已有的 +1 跳。赵公明共鸣保留冷却修饰，并经现有分解服务实际增加 50% 粉尘。有效同阶材料三合一沿用现有升品规则。 |
| 其余现行卡牌 | 逐项复跑确认余烬附魔、赤帝焚天、后土四张、赵公明四张及后土共鸣继续生效，包括伤害、金币、护壳、清封印、重抽、普通怪掉落、三合一跳阶和里程碑。 |

11 座正式塔采用已有五波原型的射程 18 和转向 10。范围减速、爆破和传染采用既有范围效果的 3.5 米默认半径。5 张与旧设计稿存在冲突的祝福（普化天尊、风雷急电、赤帝焚天、招财进宝、福禄临门）已确认全部按现行 `.tres` 卡面定稿，并已反向同步更新 `02_blessings_and_n_pick_1.md` 与 `00_master_game_design_and_sim_summary.md`；同时清理 `zhaogongming_gold.tres` 遗留未读字段。

15 项无头回归全部通过。真实 Forward+ 窗口专项通过，并经游戏退出流程正常退出。完整自然 20 波通关的平衡性未在本轮验证。

证据：[新增战斗效果回归](../tests/blessing_effects_smoke.gd)、[窗口验证](../.godot/blessing-fix/verified/window-clean-exit.log)、[25 项复测日志](../.godot/blessing-fix/verified/all_blessings.log)。

## 装备与锻造

| 玩法 | 状态与证据 |
|---|---|
| 白、绿、蓝、红、紫、橙及词条 | 回归通过。六阶生成和词条规则已实现。 |
| 普通怪概率、连续未掉落加成、精英和 Boss 掉落 | 已接入。敌人正常死亡走对应掉落分支；无预置掉落表时生成肉鸽背包装备。代码以 25 次未掉落为加成阈值，Boss 有双掉落概率。真实通关中的掉率分布未实测。 |
| 掉落拾取、装备、卸下和成长 | 经典拾取及装备效果回归通过；肉鸽装备可以从背包绑定塔、卸下并移除词条效果，成长装备随击杀加经验。两个来源进入背包的方式不同，正式工坊各装备操作仍待互操作窗口回归。 |
| 三合一、定向保主词条、分解粉尘 | 引擎与工坊入口均已接入。三合一跳阶、定向锻造及费用覆盖于合成回归；各按钮的成功、失败、取消路径未全部窗口复验。 |
| 橙装指定配方 | 窗口证据覆盖炼狱火炮的两紫装、80 粉尘合成。风暴连弩与碎虚之矛有正式配方，扩展传奇及必暴效果在回归中通过。 |
| 配方成本与材料匹配 | 自定义费用扣款、空选中动态粉尘说明及缺材料提示均已按选中配方实时读取。60 粉尘配方在真实窗口以 65 粉尘合成，余额为 5。配方仍以材料稀有度匹配，指定两件紫装 ID 的机制尚未落地。 |

依据：[背包、掉落与装备](../System/item_system/ItemSystem.gd)、[工坊](../Components/hud/roguelike_forge_overlay.gd)、[合成服务](../System/item_system/item_merge_service.gd)、[装备回归](../tests/item_merge_and_growth_smoke.gd)。

## 五章战役设计与当前内容的差异

| 设计条目 | 当前落地 |
|---|---|
| 黑岩山 25 波、第 2～5 章、双路汇流决战和混编重玩 | 当前玩法主线为一份 20 波人口战役，另含经典和试场内容。未发现这五章的正式战役定义、专属波表或最终界门决战。 |
| 朱羽 Q/W/E/R、英雄专属装备、树卫支援 | 现有管理人、经典英雄技能及塔配置可运行。未发现该设计中的完整朱羽四技能、树卫试玩与章节联动。 |
| 树根补给站、付费战术牌、修复树血、初次通关试用 | 有战术抽卡与锻造工坊。代码中有卡牌价格字段，但未发现正式补给站、库存交易、付费修复与按章试用链路。 |
| 设计稿指定触发波次、指定初抽、各章专属奖励 | 当前实现采用神明祝福、里程碑和固定波数抽选，另有第 1 关通关奖励。五章设计所列具体触发与奖励计划没有逐条落地。 |

## 复测范围和证据

玩法核验执行 20 个独立回归脚本。四阶段核验另补跑 6 个架构与迁移回归，全部通过，架构复验 7 个历史断言全部满足。12 项核心回归全部通过；扩展的 8 项中 7 项通过，单位选择专项仍失败。窗口模式复查确认点地／点单位施法和原生边缘滚屏探针均通过，当时框选专项的头像输入断言在无头和渲染窗口均失败，本轮修复结果见下一段。定位数据见[头像点击探针](../.godot/gameplay-audit/native/portrait_probe.log)。既有无头 Shader 编译器诊断仍出现。

- [架构补跑和运行探针](../.godot/gameplay-audit/phases/)包含历史架构复验、战斗差距复验、统一修复、两组工作包、迁移一致性，以及共享状态标记、战役准入和 Boss 计时数据。
- 67 份正式资源，包括 1 份战役、20 波、11 座塔、4 个 Boss、20 张祝福、5 个共鸣、3 份融合配方、3 份传奇装备配方。
- 当前版本窗口复跑使用 1080×768、Forward+、独立 APPDATA。截图确认 0/20、1/20、顶部信息与演化面板分离、融合候选只有太极镇魂碑；日志保留了实际点击、落位扣款和融合结果。
- 当前窗口流程进入第 1 波。20 波完整胜利有自动化证据，完整自然战斗、所有塔和祝福组合、Boss 时间轴、所有锻造分支和长期平衡仍缺逐项实战数据。
- 测试证据包括[战役和界面](../.godot/gameplay-audit/campaign/)、[伤害／祝福／装备／演化](../.godot/gameplay-audit/combat/)与[真实窗口输入](../.godot/gameplay-audit/native/)。战役窗口步骤和截图见 [replay.log](../.godot/gameplay-audit/window/replay.log)、[开局截图](../.godot/gameplay-audit/window/02-opening.png)、[融合截图](../.godot/gameplay-audit/window/08-fusion.png)和[第 1 波截图](../.godot/gameplay-audit/window/09-manual-wave.png)。
- [本轮日志与截图](../.godot/gameplay-audit/)存于 Godot 本地工作目录。[前轮工坊合成和战役重开窗口日志](../.godot/phase-audit-final/forge-restart.log)及[归档窗口测试](../tests/window_playtest_fixes_smoke.gd)支持相应条目。

### 五项缺陷修复复测

12 项核心回归重新通过，无头头像探针和真实窗口顺序重跑均 87 项通过。真实窗口首次运行的一条命令栏断言失败已单独保留，其稳定性尚无定论。窗口自定义锻造使用两件紫装和 65 粉尘，选择费用 60 的测试配方，实际合成后余 5。缺材料提示显示 60，初始说明仍显示「橙装:2紫+80尘」。窗口重开仍保留第 1 关、20 波以及开局必选祝福。

证据：[本轮复测目录](../.godot/gameplay-audit/fix-recheck/)、[无头头像探针](../.godot/gameplay-audit/fix-recheck/native/headless_portrait.log)、[窗口第一次选择回归](../.godot/gameplay-audit/fix-recheck/native/selection_input_smoke.log)、[窗口顺序重跑](../.godot/gameplay-audit/fix-recheck/native/window_portrait_retry.log)、[窗口自定义锻造日志](../.godot/gameplay-audit/fix-recheck/window/forge_cost.log)。


---

## 玩法与 UX 全面升级验收（2026-11-30）

### 一、交付模块

1. **WP-1 · 固定间隔自动开波（无需手动点击）**
   - `System/combat/campaign_definition.gd` 新增 `auto_start_waves = true`、`opening_wave_delay = 6.0`、`wave_auto_interval = 12.0`。
   - `Waves/WaveManager.gd` 新增 `schedule_auto_wave()`、`auto_wave_countdown_updated` 信号及 `_process(delta)` 倒计时逻辑；在 `draft_overlay.visible` 或尚未领取开局祝福时自动暂停；每波刷怪完成（`spawning_finished`）后立即调度下一波倒计时，不等待清场。
   - `System/combat/campaign_session_coordinator.gd` 在领取开局祝福后自动启动第 1 波倒计时，并在右上角按钮实时显示 `第 X 波 (Y.Ys) 立即开波`（仍支持提前手动点击）。

2. **WP-5 · 差异化防御塔装备槽位（0~3 槽）与赐福解锁**
   - `Unit/turret/TurretResource.gd` 新增 `initial_item_slots`、`max_item_slots`、`slot_unlock_stars`，并同步更新全部 11 份 `Content/towers/*.tres`：
     - 主力/进阶塔（`zhu_xian_crossbow`、`jiu_xiao_thunder`、`zhen_yue_cannon`、`hun_yuan_magic`、`shen_jiang_general`、`you_ming_lich`）：`1 / 3`，`[2, 3]` 星解锁。
     - 辅助控制/灼烧塔（`nan_ming_furnace`、`xuan_ming_array`）：`1 / 3`，`[3]` 星解锁。
     - 纯光环/功能塔（`tai_ji_stele`、`ba_gua_aura`）：`0 / 2`，`[3]` 星解锁。
     - 纯经济塔（`ju_bao_shrine`）：`0 / 1`，`[]`（仅可由赐福解锁）。
   - `System/combat/unit_runtime.gd`、`modifier_bundle.gd`、`battle_context.gd`、`tower_evolution_service.gd`、`ItemSystem.gd`、`item_bar.gd` 支持 `0` 槽拦截、租赁式全局/单体解锁，以及 `已解锁 / 🔒未解锁 / —` 槽位状态。
   - 新增 2 份正式 `.tres` 赐福（总计 22 份祝福）：`Content/blessings/zhaogongming_slot_forge.tres`（`TARGET_UNIT`，立即解锁目标塔全部可用装备栏）与 `Content/blessings/houtu_slot_expand.tres`（`GLOBAL_RULE`，全局所有友方塔额外解锁 +1 装备栏）。

3. **WP-2 · 标准化装备描述与紧凑高信息量 UI**
   - 新增 `System/item_system/item_description_formatter.gd`（`ItemDescriptionFormatter`）：统一品阶颜色、中文属性名、短名称（<=5 字），并输出 4 段式标准 BBCode（标题品阶/成长等级、`【基础属性】`、`【特效与词条】`、`【合成与分解】`含紫→橙配方名与真实 `dust_cost`）。
   - 收紧 `Components/slot_indicator/unit_slot_indicator.tscn/.gd` 与 `item_slot_indicator.tscn/.gd` 字号，补全攻速/DPS/暴击/护甲/魔抗/四维/槽位，以及 `ItemResource` 悬停兼容。
   - `Components/action_bar/base_slot.gd` 为装备槽新增底部品阶着色短名标签 `ItemNameBadge`；`Components/hud/turret_evolution_hud.gd` 改为两行紧凑属性面板并监听装备/槽位变化自动刷新。

4. **WP-3 · 玩家祝福、天赋与五神系共鸣总览 HUD**
   - 新增 `Components/hud/player_build_overview_hud.gd`（`PlayerBuildOverviewHud`）并挂载到 `Levels/level_1/level.gd`。
   - 右上角 `祝福与天赋 (N)` 按钮可打开 `580×420` 滚动总览面板，实时展示五神系共鸣进度、已持有神明祝福（含堆叠数、范围、效果）、玩家天赋及全局战局属性加成。

5. **WP-4 · 地图实体「神匠仓库塔」+ RTS 直觉拿取/丢弃 + 网格工坊 UI**
   - 新增地图 3D 实体 `Unit/turret/scenes/warehouse_tower.gd`（`WarehouseTower`），自动生成于 `(5.0, 0.165, 0.0)`，纳入 `RTSPicker` 可选体系，左键点击即打开仓库面板（右上角原按钮同步改名为 `神匠仓库塔`）。
   - 新增 `Components/hud/item_transfer_controller.gd`（`ItemTransferController`）：在仓库网格或塔底栏装备槽右键点击装备，进入 3D 宝箱跟随鼠标状态；左键点塔直接装备/转移、左键点仓库塔存回背包、左键点地面生成携带完整 `ItemResource` 的 `TreasureChest`、右键或 ESC 零损耗取消。
   - `Components/hud/roguelike_forge_overlay.gd` 升级为 4 列装备网格卡片，支持 Shift/Ctrl 多选高亮、悬停查看 4 段式 BBCode、右键拿起，并新增 `一键合成`（白→绿→蓝→红→紫→随机橙链式三合一）与 `合成选中` 按钮。

### 二、回归与实窗验证结论

- **18/18 自动化回归全部通过**（独立 `APPDATA`，退出码 `0`，零 `SCRIPT ERROR`、零 `Assertion failed`、零 `ObjectDB` 泄漏）：
  - `tests/gameplay_ux_overhaul_smoke.gd` → `GAMEPLAY_UX_OVERHAUL_OK`
  - `tests/window_playtest_fixes_smoke.gd` → `WINDOW_PLAYTEST_FIXES_OK`
  - `tests/verify_four_fixes_smoke.gd`（Forward+ 实窗）→ `VERIFY_FOUR_FIXES_OK`
  - `tests/architecture_extension_and_20wave_smoke.gd` → `ARCHITECTURE_EXTENSION_AND_20WAVE_OK`
  - `tests/next_phase_gameplay_smoke.gd` → `NEXT_PHASE_GAMEPLAY_OK`
  - `tests/blessing_effects_smoke.gd` → `BLESSING_EFFECTS_OK`
  - `tests/pantheon_blessing_draft_smoke.gd` → `PANTHEON_BLESSING_DRAFT_OK`
  - `tests/tower_evolution_and_limit_smoke.gd` → `TOWER_EVOLUTION_AND_LIMIT_OK`
  - `tests/item_merge_and_growth_smoke.gd` → `ITEM_MERGE_AND_GROWTH_OK`
  - `tests/damage_matrix_and_growth_smoke.gd` → `DAMAGE_MATRIX_AND_GROWTH_OK`
  - `tests/population_cap_and_affix_smoke.gd` → `POPULATION_CAP_AND_AFFIX_OK`
  - `tests/full_five_layer_integration_smoke.gd` → `FULL_FIVE_LAYER_INTEGRATION_OK`
  - `tests/combat_unified_fixes_smoke.gd` → `UNIFIED_FIXES_OK`
  - `tests/combat_wp1_smoke.gd` → `COMBAT_WP1_OK`
  - `tests/combat_wp234_smoke.gd` → `COMBAT_WP234_OK`
  - `tests/cross_system_contracts_smoke.gd` → `CROSS_SYSTEM_CONTRACTS_OK`
  - `tests/selection_input_smoke.gd` → `SELECTION_INPUT_OK`
  - `tests/rts_quality_smoke.gd` → `RTS_QUALITY_OK`
- **`1080×768` Forward+ 实窗截图验收通过**：已检查仓库塔地图落位、4 列网格工坊与标准描述、祝福天赋总览面板、以及装备短名徽章与浮窗（`.godot/ux_verify/verify_ux_01..04.png`）。
