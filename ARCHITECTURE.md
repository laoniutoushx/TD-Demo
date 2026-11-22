# 羽烬·世界树战斗架构

## 当前实现

现有 Main 与 LevelController 管理关卡、胜负与会话。Level1 继续提供道路、精卫、建造网格和 HUD。UnitSystem 实例化 TurretResource 与 EnemyResource，并为敌人初始化护壳和护盾。

DamageSystem 负责普攻发射与弹跳，BarrageSystem 负责飞行。BaseUnit 的单位伤害入口把 DamageCtx 交给 DamageResolver。结算器应用来源与目标修饰，计算护壳、护盾和生命损失，并返回逐层结果及破壳、暴击、闪避和死亡标志。BaseUnit 继续提供旧调用方使用的布尔语义及表现通知。

EnemyResource 可启用分层防御，并配置护壳、护盾及到达终点的树血损失。TurretResource 可配置对护壳的倍率，并选择 FIRST 或 NEAREST。FIRST 按实际漏怪点的剩余路程排序，NEAREST 按水平距离排序。现有资源默认沿用原有索敌与防御行为。

## 五波原型

从主菜单的「五波战斗原型」进入。关卡复用 Level1，波次取自 Prototype.tres。初始 140 羽灵、30 树血，每波生成结束且存活列表为空后发放 45 羽灵。下一波手动开始，第五波清场进入胜利。精卫的三个原型建造命令复用原建造系统和现有塔场景，分别用于验证路线索敌、护壳倍率和命中灼烧。灼烧由 BuffService 调度。

## 会话、构筑与弹道

Level 创建原型 BattleContext，统一推进技能、状态和触发队列，管理已部署单位的会话身份。UnitRuntime 保存生命和分层防御池。AttributeService 继续负责有效属性与来源租约，节点暴露兼容访问入口。原型灼烧通过会话队列派发，同根同订阅一次、深度上限 8、同 Tick 同订阅最多 5 次。旧主动技能继续沿用已验收的阶段执行器。

原型投射物在发射时锁定伤害和破壳倍率，命中读取目标当前防御。目标失效则取消。源塔出售后，已发弹体仍可结算，源塔的灼烧派生取消。会话切换禁止旧弹体提交。

原型塔可花 90 羽灵原位升级一次，基础攻击加 30%。出售退回一半实付费用并释放占格。连射机括是本局共享的一件装备，移动或卸下时释放旧塔的属性租约。升级保留当前塔实例及装备，现有演示关卡仍使用它的替换式升级。

## 验证与性能基线

- 五波脚本验证建造扣费、手动开波、五波奖励、升级、装卸、出售和胜利。
- 五波实战脚本通过正常建造与实际塔攻击完成关卡。
- 专项回归覆盖分层防御、灼烧截止和触发预算。
- Forward+ 在 i7-11700K、RTX 3060、1080×768 下运行独立固定负载 60 秒。负载包含 30 座塔的场景、200 个移动敌人、500 个无 VFX 的活动弹体和 100 个周期状态，不模拟这些塔同时开火。渲染帧间隔 P50/P95 为 18.95/29.55 ms，物理处理 P50/P95 为 17.96/19.62 ms，返回菜单后活动弹体为 0。该结果作为基线，帧时间验收预算仍待目标硬件确定。

声明式技能、状态和表现的专项契约见 [战斗流程](docs/architecture/combat_pipeline.md)。


## 阶段 1–4 迁移进度

五波模式在第 2、4 波清场后进入战术补给。面板打开时阻止开波、正式落位和连射机括移装。单位和装备卡进入选目标状态，右键或 ESC 返回。调试工具栏的手动发牌及增派建造者通过 `--combat-sandbox-tools` 启用。塔型和全局挂载为当前及新部署的匹配单位分别持有租约。

战局分配无根事件的根 ID，范围伤害可继承触发谱系。攻击发射、状态施加、漏怪和清波已发布事件。漏怪先使用战局每波抵扣额度，再提交树血。区域效果注册到技能时钟。

旧斧头的 +200 攻击已改为物品实例持有修饰租约。贪婪的开波收入订阅战局规则，冷却天赋调用即时重置效果，终结天赋提交类型化技能伤害。力场使用按来源隔离的临时护盾池，暴击与闪避保留旧概率控制器并由结算器执行。回复使用 BuffService 周期与生命／法力池效果。普通与原型共用普攻发射快照、弹跳结算与关卡技能时钟。

本轮新增签收：
- `Buff.gd` 将旧 `attack_speed` 修饰映射为 `attack_rate` 的 `AttributeService` 乘法租约（`rage_power` 等不再直接覆盖基础攻速）；
- `SlowPower` 迁至 `AreaEffectEmitter` + `BuffDefinition`（`move_slow` 最强覆盖组），由 `CombatTicker` 推进并在来源离场/死亡时释放；
- `BattleContext.apply_bundle` 补齐 `cues`（`PresentationPort` 表现租约）与 `aura_buff`（`AreaEffectEmitter` 光环租约），`release_all()` 时统一回收；
- `CardDraftService` 装备卡通过 `ItemSystem.grant_item()` 在目标单位上实例化真实 `Item`（写入 `item_map`、发出 `unit_item_added` 并在移除/出售时回收租约）；
- `TalentResource` 支持 `ability_definition` 与 `modifier_bundle`，`TalentSystem.release()` 与 `SkillSystem.release_ability()` 共用声明式执行器，`Skill`/`Talent` 冷却均接入 `cooldown_scale`；
- `Peaceful` 迁至 `AreaEffectEmitter` + `BuffDefinition` + `ModifyUnitPoolEffect`，由 `CombatTicker` 推进并在施法结束时释放；
- `SkillSystem.release()` 所有主动技能均统一经 `CombatTicker`（`AbilityRunner`）调度前摇与释放（无 `AbilityDefinition` 的旧脚本通过 `ScriptActionEffect` 桥接执行），`StormHammer` 与 `IceStorm` 改用 `BuffService.acquire()` 托管眩晕与减速租约；
- `greedy_talent.gd` / `greedy_talent.tres`、`cooldown_talent.tres`、`shutdown_talent.tres` 全部迁至 `ModifierBundle` / `AbilityDefinition`，已移除 `TalentSystem.gd` 旧 `talent_script` 执行分支；
- `critical_hit.gd`、`missing.gd`、`force_field.gd`、`recovery.gd` 与 `bounce_attack.gd`、`mult_attack.gd`、`rage_power.gd` 全部迁离 `BuffSystem.apply()`（11/11 无头回归测试通过，退出零泄漏）；
- `ItemSystem.gd`、`SkillSystem.gd`、`TalentSystem.gd` 均已脱离 `BuffSystem.init_buff_for_unit_by_res()`，该方法已从 `BuffSystem.gd` 删除；
- 全部技能资源（含效果、治疗、建造、升级、Boss 与主动伤害技能）已迁至原生 `EffectDefinition` / `AbilityDefinition` / `ModifierBundle`（含 7 个主动伤害技能拆分为 `MeteorBarrageEffect`、`StormHammerEffect`、`ForkedLightningEffect`、`ScreamWaveEffect`、`ThunderChainEffect`、`TornadoFoxIEffect`），`skill_script =`、`skill_logic_script` 引用与 `SkillSystem.gd` 旧脚本实例化分支均已清零并移除；
- 已删除 27 个已废弃的旧技能、天赋与桥接脚本（含 `ScriptActionEffect`、`SkillNodeRunnerEffect`、`building_base_turret.gd`、`building_level_up.gd`、`cooldown_talent.gd`、`greedy_talent.gd`、`shutdown_talent.gd` 及全部旧 `damage`/`effect`/`heal` 脚本），升级取消时 `Turret` 与 `UpgradeTowerEffect` 同步恢复物理处理；14/14 无头回归测试通过；
- 30 塔真实开火压测（`prototype_pressure.gd -- --live-towers`，60 秒 Forward+ 1080×768，30 座开火塔 + 60 移动敌 + 60 状态）：物理处理 P50/P95 为 `10.33 / 15.25 ms`（低于 `16.67 ms` 门槛），渲染帧间隔 P50/P95 为 `16.65 / 20.59 ms`，退回菜单后弹体归零。

后续视觉与波次表现阶段可按需继续细化各主动技能的阶段演出与 VFX 表现。
