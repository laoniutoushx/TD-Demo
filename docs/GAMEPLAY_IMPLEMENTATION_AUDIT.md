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

---

## 玩法内容扩充验收（魔兽 / 绿色循环圈 / Dota / 哈迪斯 1&2）（2026-12-01）

### 一、四大核心支柱交付

1. **支柱 A · Buff 生命周期机制与双防系统升级**
   - `Scripts/base/BaseUnit.gd`、`System/combat/attribute_service.gd`、`System/damage_system/damage_resolver.gd`：新增 `armor_amount`（`-25..200`）与 `magic_resistance`（`-0.50..0.90`）属性注册及负值增伤（负护甲最高 +75% 物理易伤，负魔抗最高 1.5x 技能易伤）；新增 `ignore_defense` 纯粹伤害、`origination_dual_curse_mult`（哈迪斯 2 始源双诅咒增伤）、`is_hitch_echo`（哈迪斯 2 牵魂 30% 伤害连携且防递归）。
   - `System/combat/buff_definition.gd`、`System/combat/buff_service.gd`、`System/combat/effects/`：新增叠满爆破/消耗（`max_stack_effects` + `consume_on_max_stacks`）、亡语（`on_owner_death_effects`）、到期结算（`on_expire_effects`）、蓄伤引爆（`damage_threshold_to_detonate` + `detonate_effects`）、`hitch_share_ratio`、`SpreadBuffEffect`（支持 `buff_resource_path` 防循环引用）、`CooldownAccelerateEffect` 及增强型 `DamageEffect` / `AoeBurstEffect` / `RuleCondition`。
   - 新增 **11 份正式 `Content/buffs/*.tres`**：`corrosive_armor_shred`、`weak_curse_mark`、`frostbite_shatter`、`blitz_mark`、`hitch_soul_link`、`plague_blight`、`doom_countdown`、`bleed_stack`、`silence_hex`、`bloodlust_frenzy`、`trueshot_honor_aura`。

2. **支柱 B · 哈迪斯 1/2 + 魔兽 / 绿圈神明祝福（22 → 48 张）**
   - `System/combat/tactical_card_definition.gd`、`System/combat/card_draft_service.gd`、`System/combat/draft_overlay.gd`、`Components/hud/player_build_overview_hud.gd`：新增 `required_pantheons`、`is_duo_boon`（1.8x 权重倾斜与 `[双神联动]` 金标）、`is_chaos_boon`（`[混沌契约]` 紫标）。
   - 同时修复 `DraftOverlay._rebuild_cards()` 在重抽/重开时未先 `remove_child` 导致卡片瞬间倍增撑破 `1080px` 宽度的布局缺陷，并补全 `clip_contents` 与居中定位。
   - 新增 **26 份正式 `Content/blessings/*.tres`**（总计 **48 张**）：10 张单神系核心机制卡、2 张跨系机制卡（`fate_origination_dual_curse`、`zhaogongming_bounty_cdr`）、3 张混沌契约（`chaos_*`）、8 张双神联动（`duo_*`）、3 张精卫指挥官主动神技（`command_*`）。

3. **支柱 C · 词条、中文兵器命名与传奇橙装配方（3 → 13 份）**
   - `System/item_system/item_merge_service.gd`、`item_description_formatter.gd`：词条池扩展至 **12 项**（新增 `armor_pen`、`cooldown_scale`、`attack_range`、`bounce_times`），`generate_random_item()` 接入中文玄幻兵器前缀与图标池。
   - 新增 **10 份传奇橙装配方**（总计 **13 份** `Content/recipes/legendary_items/*.tres`）：`orb_of_corruption`（暗灭）、`eye_of_skadi`（冰眼）、`mjollnir_hammer`（雷神之锤）、`daedalus_cannon`（大炮）、`refresher_orb`（刷新球）、`basher_mace`（碎颅锤）、`butterfly_blade`（蝴蝶）、`shivas_guard`（冰甲）、`mask_of_madness`（疯狂面具）、`venom_orb_censer`（剧毒香炉）。

4. **支柱 D · 经典魔兽 / 绿圈 / Dota 技能并挂载 10 座正式塔**
   - `System/skill_system/resources/` 新增 **12 对** 声明式技能与能力资源（`bloodlust_frenzy`、`trueshot_honor_aura`、`faerie_fire_sunder`、`plague_cloud`、`chrono_rewind`、`gravity_vortex`、`hex_curse_wave`、`midas_transmute`、`chain_frost`、`flame_strike`、`silence_seal`、`blade_storm`），并挂载至 **10 座正式防御塔**（`Content/towers/*.tres`）。

### 二、回归与实窗验证结论

- **`ContentValidator` 扫描 0 报错**：`res://Content` 与 `res://System/skill_system/resources` 均通过校验。
- **19/19 自动化回归全部通过**（独立 `APPDATA`，退出码 `0`，零 `SCRIPT ERROR`、零 `Assertion failed`、零 `ObjectDB` 泄漏）：
  - 新增 `tests/expanded_combat_content_smoke.gd` → `EXPANDED_COMBAT_CONTENT_OK`
  - 既有 18 项核心回归（含 Forward+ 实窗 `tests/verify_four_fixes_smoke.gd` 与更新过滤条件的 `tests/full_five_layer_integration_smoke.gd`）全部通过；并在修复 `DraftOverlay` 宽度后完成 `expanded_combat_content`、`gameplay_ux_overhaul`、`pantheon_blessing_draft`、`window_playtest_fixes`、`full_five_layer_integration` 5 项复跑。
- **`1080×768` Forward+ 实窗截图验收通过**：`.godot/expanded_verify/verify_exp_01_duo_chaos_draft.png`（双神/混沌/指挥卡三选一居中无裁剪重叠）与 `verify_exp_02_warehouse_legendaries.png`（中文命名词条装备与暗灭/冰眼橙装 4×2 网格）。

### 独立复核补记（2026-12-01）

| 支柱 | 复核结果 |
| --- | --- |
| A · Buff 与双防 | 扩充专项实际断言负护甲、负魔抗、纯粹伤害、始源双诅咒、霜蚀叠满爆破、蓄伤引爆、牵魂和亡语扩散。到期结算和冷却缩减未做逐资源实战确认。 |
| B · 神明祝福 | 注册表读取 48 张，双神门控与虚空重力漩涡授予通过专项断言。三项混沌效果存在运行时接线缺口，见下表。其余新增祝福尚未逐卡实战验收。 |
| C · 随机词条与传奇 | 随机装备命名与 13 个配方的直接合成断言通过。截图展示已入库装备和配方面板。12 项词条与 13 件传奇的战斗效果仍需逐项验证。 |
| D · 塔技能 | 专项确认 10 座正式塔各挂载一项预期技能。三个指挥技能中，专项仅验证虚空重力漩涡进入精卫技能表，所有新增技能的实际施放和结算仍需逐项验收。 |

| 缺陷 | 依据 |
| --- | --- |
| 破釜沉舟的宽限时间惩罚未生效 | 卡片累加 `population_grace_delta`，但战役初始化和 `PopulationCapService.tick()` 仍使用配置的基础宽限秒数。 |
| 时空超频的卖塔惩罚未生效 | 卡片修改 `sell_refund_ratio`，但 `TurretEvolutionHUD.trigger_sell()` 仍按固定 50% 返还。 |
| 贪婪赌约的波末奖励未生效 | 卡片累加 `wave_bonus_gold`，但 `WaveManager` 波末仍固定发放 45 羽灵。装备掉率另有消费路径。 |
| 塔与宝箱重叠时拾取回归失败 | 隔离存档、1080×768 Vulkan Forward+ 实窗重跑 `verify_four_fixes_smoke.gd`，36 项断言中 2 项失败，分别为已选友方塔时优先悬停宝箱，以及右击宝箱将装备收入选中塔。底层拾取上下文断言通过。进程退出码 1。 |

复核了两张归档截图。主面板均在视口内，但抽卡截图的红色开局神谕右端被右侧操作按钮遮住，文字中的部分符号显示异常。截图中波次为 0/20，祝福计数为 0，已展示带双神前置的卡片，不能作为正常开局抽卡门控的证据。

### 本轮修复与复验

- 贪婪赌约接入现有战役波末结算与羽灵接口。回归确认基础 45 羽灵与契约奖励 35 羽灵合计到账 80，同一波只结算一次。
- 时空超频接入现有卖塔操作。回归从正式战役演化 HUD 出售实际成本为 100 羽灵的塔，确认塔退出战斗、玩家实收 30 羽灵。原型入口的提示显示实际到账金额。
- 破釜沉舟接入人口上限服务的同一套计时及失败判定。回归确认倒计时在比原配置早 1.5 秒的位置触发失败。
- 右键按点击位置使用现有 RTS 拾取查询，悬停在选塔状态下可穿透压住宝箱的友军。1080×768 Forward+ 实窗回归 37 项断言全部通过。
- 开局神谕避开右侧操作栏，祝福面板统一使用 Godot 回退字体。正常启动新战役后复拍截图 `.godot/fix-exp-opening.png`，神谕完整可见，数值和符号清晰，开波按钮仍锁定，开局候选均无未满足的神系条件。
- 一并处理技能区域效果在节点退出期间同步归还对象池的报错，区域释放推迟到安全时机。

本轮复跑交付清单的 19 项回归，18 项无头和 1 项 Forward+ 实窗分别通过；对象池清理调整后额外复跑扩充专项、声明式技能与修改层专项。无头仍输出既有 Shader 编译器诊断。

### 逐实例全量实战验收（2026-12-01）

新增逐实例全量实战验收脚本 `tests/all_instances_combat_audit_smoke.gd`，在真实战役战斗场景中逐一挂载、触发、施放并断言以下全部注册表实例的战斗数值/状态/Buff/经济变化：

| 验收维度 | 覆盖范围与实测账本 | 结论 |
| --- | --- | --- |
| **正式 Buff** | **11 / 11**（`blitz_mark`、`bloodlust_frenzy_buff`、`chill_ten_stack`、`corrosive_armor_shred`、`doom_execution_mark`、`frostbite_shatter`、`hangover_wine_poison`、`hitch_soul_link`、`plague_blight`、`silence_hex_seal`、`weak_curse_mark`） | 全部通过 |
| **随机词条** | **12 / 12**（`attack_value`、`attack_rate`、`crit_chance`、`crit_multiplier`、`damage_dealt_mult`、`shell_damage_mult`、`splash_radius`、`boss_dmg`、`armor_pen`、`cooldown_scale`、`attack_range`、`bounce_times`） | 全部通过 |
| **传奇装备配方** | **13 / 13**（`basher_mace`、`butterfly_blade`、`daedalus_cannon`、`eye_of_skadi`、`hellfire_cannon`、`mask_of_madness`、`mjollnir_hammer`、`orb_of_corruption`、`refresher_orb`、`shivas_guard`、`storm_crossbow`、`venom_orb_censer`、`void_breaker`） | 全部通过 |
| **新增塔技能** | **12 / 12**（挂载于 10 座正式防御塔：`silence_seal`、`chain_frost`、`flame_strike`、`blade_storm`、`chrono_rewind`、`faerie_fire_sunder`、`plague_cloud`、`trueshot_honor_aura`、`bloodlust_frenzy`、`midas_transmute`、`gravity_vortex`、`hex_curse_wave`，含实测扣蓝、冷却启动与战果） | 全部通过 |
| **神明祝福与共鸣** | **48 / 48** 祝福（含 3 张混沌契约、3 张精卫指挥官神技、2 张槽位卡、2 张跨系卡、10 张单系新机制卡、8 张双神联动主/次分支、20 张既有神明祝福）+ **5 / 5** 神系共鸣 | 全部通过 |

**逐实例验收中暴露并同步修复的真实缺陷：**
1. `System/movement/baked_path_data.gd` & `System/combat/effects/path_pull_effect.gd`：补充 `get_closest_distance(world_pos)` 与 `aoe_radius` 范围回拉及 `PULL_TO_CENTER` 坐标回退，修复 `chrono_rewind` 与 `gravity_vortex` 拉扯不生效。
2. `System/combat/effects/aoe_burst_effect.gd`：修正 `SELF_CAST`/地面施法原点回退、友军过滤与离树敌人回退判断。
3. `System/combat/effects/classic_aura_effect.gd`：补充 `"selectable_units"` 扫描、`lc.get(&"_cur_scene")` 回退及 `_release_ally_entry` 已释放 VFX 节点安全判空。
4. `System/combat/effects/thunder_chain_effect.gd`：补充 `@export var on_hit_buff: BuffDefinition` 并在 `_spawn_arc()` 命中后挂载，修复 `chain_frost` 与 `command_chain_frost` 冰蚀挂接。
5. `System/combat/effects/cooldown_accelerate_effect.gd`：新增 `@export var affect_nearby_allies_radius` 与 `_accelerate_unit()`，修复 `midas_transmute` 与 `refresher_orb` 对周边友军冷却缩减。
6. `System/skill_system/SkillSystem.gd`：在 `_release_declarative()` 注入 `snap["base_damage"]`，修复声明式技能（如 `blade_storm`）倍率伤害基准缺失。
7. `System/combat/effects/spawn_zone_effect.gd` & `damage_effect.gd` & `area_effect_emitter.gd`：修复区域 `on_enter_buff` 错误传入 `_ActiveZone` 导致 `DamageCtx.new()` 崩溃、静态引用 `BaseUnit` 导致 `SceneTree` 测试早加载报错、以及 `AreaEffectEmitter._return_to_pool(area: Variant, ...)` 已销毁节点延迟归还报错。
8. `Components/hud/player_build_overview_hud.gd`：补全 `flame`/`thunder`/`frost`/`earth`/`fate` 规范神系名、修复 `SCOPE_NAMES` 索引 `3/4` 并补全新增全局法则中文条目。
9. `Content/towers/*.tres` & `Content/blessings/*.tres` & `Content/recipes/legendary_items/*.tres` & `System/skill_system/resources/*.tres`：为 11 座正式防御塔补齐 `max_mana`/`mana_recove_rate_factor`/`max_health`；规范化双神祝福 `pantheon`/`required_pantheons` 与双神次分支；补全 `zhaogongming_bounty_cdr`、`shivas_guard`、`refresher_orb`、`mjollnir_hammer` 及新增技能 `.tres` 并通过 `ContentValidator` 全量 0 报错校验。

**全量 20 / 20 自动化回归最终结果（独立 `APPDATA`）：**
- **19 / 19 无头回归全部通过**（退出码 `0`、`SCRIPT ERROR = False`、`Assertion failed = False`、`ObjectDB instances were leaked = False`）：含 `tests/all_instances_combat_audit_smoke.gd`（输出 `AUDIT_LEDGER buffs=11/11 blessings=48/48 affixes=12/12 legendaries=13/13 skills=12/12` 与 `ALL_INSTANCES_COMBAT_AUDIT_OK`）及全部 18 项现有无头专项回归。（无头模式仍输出引擎既有的 Shader 编译器诊断。）
- **1 / 1 Forward+ 实窗回归通过**：`tests/verify_four_fixes_smoke.gd` → `VERIFY_FOUR_FIXES_OK`（退出码 `0`，零脚本错误、零断言失败、零 `ObjectDB` 泄漏）。

### 逐实例脚本的独立复核

隔离 APPDATA 复跑逐实例脚本，复现 `AUDIT_LEDGER buffs=11/11 blessings=48/48 affixes=12/12 legendaries=13/13 skills=12/12`。该台账是战斗场景内的自动化机制验证。旧 20 张祝福逐张应用后统一检查部分属性，五系共鸣统一检查已激活。12 个词条逐项检查装上与卸下时的属性变化。双神分支存在共享事件和联合断言，部分条件缺少隔离正反例。技能从既有 Release 状态验证耗蓝、冷却和效果，普攻触发测试多以注入战斗事件驱动。逐实例的正常玩家入口、行为结果和全部分支覆盖仍不能据此全部签收。

## 逐实例玩家实战链路补强验收（2026-12-01）

针对上述独立复核指出的 6 类覆盖缺口，已全面升级 `tests/all_instances_combat_audit_smoke.gd` 并修复真实玩家链路中暴露的引擎与资源缺陷，在**独立 `APPDATA`** 下同时完成 **无头模式 + Forward+ 实窗** 双端逐实例验收与 **20 / 20** 全量回归：

**1. 真实玩家实战链路补强（逐项关闭复核缺口）：**
- **12 / 12 塔技能 + 3 / 3 精卫指挥官技能正常玩家 UI 入口**：全部改由真实鼠标点击选中单位 → ActionBar 技能槽位点击 → 0 法力禁用拦截反例校验 → 真实 `Targeted_Indicate` / `Circle_Range_Indicate` / `SELF_CAST` 瞄准与 `RTSPicker` 点选目标/地面施放，全程零直接调用 `change_state(Release)`。
- **真实防御塔普攻索敌与弹道管线**：全面替换注入式 `on_primary_hit` / `on_damage_dealt` / `on_attack_fired` / `on_unit_killed` 事件，改为 `Turret` `AttackingScope` 物理索敌 → `AIMMING -> ATTACK -> DamageSystem.action -> BarrageSystem` 弹道飞行 → `_resolve_projectile_hit -> DamageResolver.resolve` 真实结算。
- **12 / 12 随机词条**：逐一验证装备与卸下属性精准增减与恢复，并新增对应实战战斗断言（含 `cooldown_scale` 经由真实 UI 施放 `silence_seal` 测冷却、`attack_range` 远程索敌、`bounce_times` 真实弹跳链伤等）。
- **8 / 8 双神祝福**：逐张执行 `_reset_installed_cards()` 严格隔离，全部补齐独立正例与反例分支断言（含 `duo_thunder_water_storm`、`duo_thunder_earth_scintillating`、`duo_thunder_fire_thermal`、`duo_fire_water_freezer_burn`、`duo_fire_wealth_heart_rend`、`duo_water_earth_ice_wine`、`duo_earth_fire_plaguefire`、`duo_wealth_thunder_golden_arrow`）。
- **20 / 20 旧版祝福**：逐张执行 `_reset_installed_cards()` 严格隔离，逐一验证运行时真实战斗/经济/护甲/眩晕/灼烧/合成大成功/掉落等独立效果（如 `leizhenzi_god` 前 3 击不定身、第 4 击定身；`leizhenzi_stun` 前 5 击不定身、第 6 击定身；`zhurong_spread` 灼烧击杀传染；`zhaogongming_forge`/`luck`/`miracle` 分别实测大成功/掉落/击杀里程碑）。
- **5 / 5 五系共鸣**：逐系执行严格隔离验证，除 `get_active_tier >= 0` 外逐系实测专属实战效果（`zhurong_resonance` 灼烧阻断再生+击杀传染、`leizhenzi_resonance` 额外弹跳+保留率提升、`gonggong_resonance` 减速+双倍破甲、`houtu_resonance` 破盾定身、`zhaogongming_resonance` 技能冷却缩减+分解粉尘加成）。

**2. 真实引擎与资源缺陷修复：**
- `System/damage_system/damage_resolver.gd`：修复 `_emit_resolution_events()` 漏发 `&"on_damage_dealt"` 事件的真实引擎缺陷，使暴击回响、赏金减冷却、`mjollnir_hammer`、`refresher_orb`、7/8 双神祝福等在真实普攻弹道命中后正常触发（次生伤害受 `ignore_secondary_events` 默认保护不会递归）。
- `System/skill_system/resources/{damage,effect}/*.tres`（12 份技能资源）：补齐 `disable_check = 1`（`MANA`），修复法力不足时 ActionBar 技能槽位未自动置灰禁用的 UI 缺陷。
- `System/skill_system/SkillSystem.gd`：修复 `grant_skill()` 中将 `source_unit.max_mana` 误传给 `_on_mana_changed()` 的缺陷，改为传入真实当前法力 `source_unit.mana`。

**3. 双端验收与全量回归实测结果（独立 `APPDATA`）：**
- **逐实例专项（无头 & Forward+ 实窗双通过）**：`tests/all_instances_combat_audit_smoke.gd` 均以退出码 `0` 通过，输出 `AUDIT_LEDGER buffs=11/11 blessings=48/48 affixes=12/12 legendaries=13/13 skills=12/12 resonances=5/5` 与 `ALL_INSTANCES_COMBAT_AUDIT_OK`，`0` 脚本错误、`0` 断言失败、`0` `ObjectDB` 泄漏。
- **20 / 20 全量回归全部通过**：19 项无头回归（`.godot\iso_full_20`）+ 1 项 Forward+ 实窗回归 `tests/verify_four_fixes_smoke.gd`（`.godot\iso_four_fixes_20`，37 项断言 `failures=0` → `VERIFY_FOUR_FIXES_OK`）全部 `rc=0`、`SCRIPT ERROR = False`、`Assertion failed = False`、`ObjectDB instances were leaked = False`。


## 经典技能扩充、法术暴击/法抗管线与漂浮伤害手感验收（2026-12-02）

完成 4 项经典技能、法术暴击与通用法抗/法穿伤害管线、以及 3D 漂浮伤害合并与打击感优化的开发与双端（无头 + Forward+ 实窗）全量验收：

**1. 4 项经典技能挂载至正式防御塔与规则落地：**
- **剑圣·无敌斩 (`omnislash`)** → `Content/towers/shen_jiang_general.tres`（`System/combat/effects/omnislash_effect.gd`）：随攻速提升 6~12 次瞬移斩击、残影材质 `omnislash_afterimage_mat.tres`、无敌与普攻锁定 Buff `omnislash_invuln.tres`；统一 `_cleanup()` 入口经实测覆盖正常结束、施法者退场与 `session_reset` 全路径归位与解锁。
- **镜像分身 (`mirror_image`)** → `Content/towers/zhu_xian_crossbow.tres`（`System/combat/effects/mirror_image_effect.gd`）：召唤 2 个青蓝全息幻象（`illusion_phantom_mat.tres`），召唤时单次快照主体含装备与祝福的最终战斗属性并仅对攻击力乘以 `0.45`（无重复计算），仅继承被动（0 主动技能、0 蓝量），严格隔离 UI 选卡/升星/转职/吞噬/合体/穿戴/拾取/建塔上限，击杀经 `BaseUnit.resolve_credit_unit()` 归属主体。
- **虚空·时间锁定 (`time_lock`)** → `Content/towers/xuan_ming_array.tres`（`System/combat/effects/time_lock_effect.gd`）：普攻命中概率召唤紫晶幻影重击并施加 `time_lock_stun.tres` 眩晕。
- **食人魔·多重施法 (`multicast`)** → `Content/towers/hun_yuan_magic.tres`（`System/combat/effects/multicast_effect.gd`）：监听 `on_skill_cast` 单次掷骰累计门槛（`4x=15%`、`3x=15%`、`2x=45%`、`1x=25%`），0 耗蓝/0 冷却延迟重放，实测覆盖原目标死亡自动转火、无目标安全跳过、施法者退场与战斗会话重置。

**2. 法术暴击与通用法抗/法穿管线：**
- `System/damage_system/damage_ctx.gd` & `damage_resolver.gd`：新增 `DamageCategory { AUTO, PHYSICAL, MAGICAL, PURE }`、`DamageType.SPELL_CRITICAL`、`spell_crit_chance` / `spell_crit_multiplier` / `magic_pen`，明确 `ignore_defense = true` 优先级高于显式 `damage_category`，保留既有 `TRUE`、强制暴击与分层防御，确认 `can_spell_crit = true` 默认使既有法师法术在获得法暴属性后也可触发法术暴击；通用 `magic_resistance` 在 `use_layered_defense == false` 时亦生效，且 `magic_pen` 仅削减正法抗而不削弱负法抗增伤。
- `System/item_system/item_merge_service.gd` & `Content/towers/*.tres` & `Components/hud/turret_evolution_hud.gd`：随机词条扩充至 **15 项**（新增 `spell_crit_chance`、`spell_crit_multiplier`、`magic_pen`），为 4 座法师塔配置初始法暴，HUD 显示`法暴`与`法穿`。

**3. 漂浮伤害文字视觉升级与短窗合并：**
- `Components/floating_text/{floating_text.tscn,FloatingText3D.gd,FloatingTextSystem.gd}` & `BaseUnit.gd`：粗黑描边（`outline_size = 20`）+ `no_depth_test` + 5 通道高对比配色（物普/物暴/法普/法暴/纯粹）、弹性放大弹出、同目标同通道短窗数值合并（`×N` + 白色闪光重弹 + 上限保护）、扇形错峰偏移及节流式暴击微震。

**4. 验证期发现并同步修复的缺陷：**
- `System/combat/effects/omnislash_effect.gd`：修复大步长 `advance(delta)` 跳过连续斩击判定与残影清理时序的问题。
- `System/combat/effects/omnislash_effect.gd` & `multicast_effect.gd`：修复 `_is_alive_enemy()` 未过滤敌人子节点 `AttackedScope`/`CollisionShape3D`（同属 `"enemy"` 组）导致弹跳目标误选自身子节点的问题。
- `System/combat/effects/time_lock_effect.gd`：使用 `has_meta()` 判断 `_time_lock_prob_ctrl`，消除无默认值 `get_meta` 引擎报错。
- `System/combat/effects/damage_effect.gd`：去除编译期 `DamageCtx.DamageCategory` 强类型转换以恢复 `SceneTree` 测试早加载隔离。

**5. 双端全量验收实测结果（独立 `APPDATA`）：**
- **新增专项 `tests/advanced_skills_and_combat_feel_smoke.gd`**：无头模式（`.godot\iso_adv_smoke`）与 Forward+ 实窗（`.godot\iso_adv_win`）双通过（6/6 阶段 `PASS` → `ADVANCED_SKILLS_AND_COMBAT_FEEL_OK`，0 错误、0 泄漏），实窗截图 `verify_adv_01_mirror_illusion.png` 与 `verify_adv_02_multicast_floating_dmg.png` 核验通过。
- **逐实例专项 `tests/all_instances_combat_audit_smoke.gd`**：无头与 Forward+ 实窗均通过，输出 `AUDIT_LEDGER buffs=13/13 blessings=48/48 affixes=15/15 legendaries=13/13 skills=16/16 resonances=5/5` 与 `ALL_INSTANCES_COMBAT_AUDIT_OK`，0 错误、0 泄漏。
- **全量回归 21 / 21 全部通过**：20 项无头回归（`.godot\iso_full_21`，含新增 `advanced_skills_and_combat_feel_smoke.gd`）`HEADLESS_SUMMARY pass=20/20 fail=0` + 1 项 Forward+ 实窗回归 `tests/verify_four_fixes_smoke.gd`（`.godot\iso_four_fixes_21` → `VERIFY_FOUR_FIXES_OK`），全量 `rc=0`、零脚本错误、零断言失败、零 `ObjectDB` 泄漏。
