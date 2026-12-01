# 《守卫世界树》系统架构与内容接入指南

> 本文档为四阶段架构重构后的正式工程架构规范，面向批量新增关卡、防御塔、怪物、装备、融合配方、技能与神明祝福的日常内容生产。

---

## 一、五层架构总览

系统严格遵循 **分层 + 模块化**、**事件驱动 + 声明式**、**类型化 Godot Resource 为唯一主来源** 五层结构：

```
表现与交互层 (Presentation / HUD)
  ├─ Levels/level_1/level.gd                       # 薄场景装配与端口注入壳
  ├─ Components/hud/turret_evolution_hud.gd        # 选中塔演化条、信息展示、选材弹窗
  ├─ Components/hud/roguelike_forge_overlay.gd     # 锻造工坊面板（动态读取传奇配方）
  └─ System/combat/draft_overlay.gd                # 祝福/战术抽卡面板
        │ 仅调用命令 / 订阅 SignalBus 与领域信号
        ▼
会话编排层 (Application / Session)
  ├─ Scripts/controller/LevelController.gd         # 关卡转场、准入校验、胜负与存档结算
  ├─ System/combat/campaign_session_coordinator.gd # 战役校验、解锁塔注册、开局必选祝福、开波状态
  ├─ Levels/level_1/prototype_sandbox_bootstrap.gd # 原型/沙盒独立启动组件
  └─ Waves/WaveManager.gd                          # 纯刷怪、存活统计、人口上限、清波事件与胜负判定
        │ 依赖注入 Port (economy / population / buff / attribute / control)
        ▼
声明式战斗域层 (Domain / Combat Engine)
  ├─ System/combat/battle_context.gd               # 会话身份、事件编号派发、单位/作用域租约管理、共鸣幂等计算
  ├─ System/combat/rule_service.gd                 # 通用 TriggerRuleDefinition 事件分发引擎
  ├─ System/combat/buff_service.gd                 # 租约化 Buff/Debuff、叠加刷新、状态标记与自动清理
  ├─ System/combat/attribute_service.gd            # 租约化属性计算
  ├─ System/combat/control_service.gd              # 租约化行为控制锁 (CanMove / CanAttack / CanCast)
  ├─ System/damage_system/DamageSystem.gd          # 消费通用攻击修饰（如 guaranteed_crit_interval）
  ├─ System/item_system/ItemSystem.gd              # 物品装配、词条/唯一修饰/必暴租约管理与回收
  ├─ System/item_system/item_merge_service.gd      # 六阶合成、定向锻造、按 ContentRegistry 合成橙装
  └─ System/combat/tower_evolution_service.gd      # 升星、转职、吞噬、按 ContentRegistry 执行融合与挂载能力束
        │ 通过租约与事件驱动
        ▼
实体层 (Entity)
  ├─ Unit/turret/scenes/turret.gd                  # 瞄准状态机、发弹、按 TowerFormDefinition 数据驱动切换形态
  └─ Unit/enemy/enemy.gd                           # 沿路径移动、状态机、领域信号、仅通过弱引用读取所属 BattleContext
        │ 读取静态定义（运行时实例隔离）
        ▼
类型化内容与校验层 (Data / Registry / Validator)
  ├─ Content/                                      # Inspector 可直接编辑的正式 .tres 资产目录
  ├─ System/combat/content_registry.gd             # 显式目录索引 + 校验门禁 + 静态定义只读查询
  └─ System/combat/content_validator.gd            # 全库静态校验（ID/重复/引用/场景根/事件名/形态/波次）
```

---

## 二、正式内容资产目录 (`res://Content/`)

| 目录 | 资源类型 | 作用 |
|---|---|---|
| `res://Content/towers/*.tres` | `TurretResource` | 正式防御塔定义（四维范围、攻击属性、技能列表、`unlocked_by_default`、`magic_forms`、`wave_clear_gold_*`） |
| `res://Content/bosses/*.tres` | `EnemyResource` | 正式 Boss 单位定义（血量、护壳、狂暴/召唤/护盾/干扰节奏） |
| `res://Content/waves/<campaign>/*.tres` | `WaveResource` | 各波次刷怪配置（引用普通/精英/Boss `EnemyResource`） |
| `res://Content/campaigns/*.tres` | `CampaignDefinition` | 关卡战役总表（聚合塔表、Boss 列表与波次序列；`stage_id >= 1`；主菜单与 `LevelController` 自动发现并生成入口） |
| `res://Content/recipes/tower_fusions/*.tres` | `TowerFusionRecipe` | 防御塔合体配方（材料塔 ID 存在性由 `ContentValidator` 校验、属性加成、声明式 `ability_bundle: ModifierBundle`） |
| `res://Content/recipes/legendary_items/*.tres` | `LegendaryItemRecipe` | 传奇装备配方（词条、成长属性、`guaranteed_crit_interval`、`unique_modifiers`、`modifier_bundle`） |
| `res://Content/blessings/*.tres` | `TacticalCardDefinition` | 神明祝福卡正式资产（20 张，`PantheonBlessingCatalog` 统一由 `ContentRegistry` 加载） |
| `res://Content/resonances/*.tres` | `SynergyDefinition` | 神格共鸣正式资产（5 个，含 `tiers` 与来源幂等 `global_stat_deltas`） |

> **唯一主来源原则**：所有正式游戏内容均以 Godot `.tres` 资源为唯一主来源，可直接在 Godot Inspector 中可视化配置与调整；JSON 仅用于外部批量导入/导出脚本，不作为运行时真相源。

---

## 三、批量内容接入操作指南（零代码改动）

### 3.1 新增一座防御塔（含可选多形态或波末产金）
1. 在 `res://Content/towers/` 新建或复制一份 `TurretResource` (`.tres`)，设置唯一的 `clz_name`、`title`、数值、`model_path`（根节点须继承 `turret.gd`）及 `skill_metas`。
   - **默认解锁控制**：`unlocked_by_default` 默认为 `true`，加入 `CampaignDefinition.towers` 后即可在默认存档中立即建造；若希望该塔通过通关进度解锁，在 Inspector 取消勾选 `unlocked_by_default = false` 即可由 `SaveProfileService` 控制解锁。
2. **若为多形态塔**：在 Inspector 的 `magic_forms` 数组中添加 `TowerFormDefinition` 子资源，配置 `form_id`、`min_star_level`、`attack_element_type` 和 `stat_modifiers`。`Turret.switch_magic_form()` 与进化 HUD 自动识别，无需修改任何脚本。
3. **若为波末经济塔**：设置 `wave_clear_gold_base` 和 `wave_clear_gold_per_star`。单位注册进 `BattleContext` 时会自动挂载 `on_wave_clear` 规则束，出售或死亡时自动卸载。
4. 将该 `.tres` 加入对应 `CampaignDefinition.towers` 数组即可。

### 3.2 新增防御塔合体配方与融合技能
1. 在 `res://Content/recipes/tower_fusions/` 新建 `TowerFusionRecipe` (`.tres`)。
2. 配置唯一 `recipe_id`、`title`、`required_tower_types`（至少 2 个）、`min_star_level`、`result_attack_element`、`stat_modifiers`。
3. 在 `ability_bundle` 中配置 `ModifierBundle` → `TriggerRuleDefinition`（如 `event_name = &"on_primary_hit"`, `scope = UNIT`）→ 组合通用 `EffectDefinition`（`DamageEffect`、`AoeBurstEffect`、`DispelGroupEffect`、`AcquireBuffEffect`、`ResetPopulationGraceEffect`、`ModifyResourceEffect` 等）。
4. `ContentRegistry` 启动时自动索引并由 `ContentValidator` 校验；`TurretEvolutionHud` 的融合下拉框与 `TowerEvolutionService` 自动生效。

### 3.3 新增传奇装备配方
1. 在 `res://Content/recipes/legendary_items/` 新建 `LegendaryItemRecipe` (`.tres`)。
2. 配置唯一 `recipe_id`、`title`、`dust_cost`、`affixes`、`stat_per_level`：
   - **每 N 轮主攻击必暴**：直接设置 `guaranteed_crit_interval = N`（例如 `5`），多火力点同轮共享判定、卸下自动清零。
   - **唯一常驻属性**：在 `unique_modifiers` 数组添加 `AttributeModifierDef`（如 `splash_radius`、`armor_pen`、`shell_damage_mult`）。
   - **触发型特效**：在 `modifier_bundle` 中挂接 `TriggerRuleDefinition`。
3. `RoguelikeForgeOverlay` 下拉列表与 `ItemMergeService` 自动生效。

### 3.4 新增关卡（战役定义）
1. 在 `res://Content/waves/<new_campaign>/` 创建该关卡的 `WaveResource` (`.tres`) 文件。
2. 在 `res://Content/campaigns/` 创建新的 `CampaignDefinition` (`.tres`)，设置唯一 `campaign_id`、`stage_id`（必须 `>= 1`）并关联 `towers`、`bosses`、`waves`。
3. 主菜单 `Levels/index/index.gd` 会自动从 `ContentRegistry.get_campaigns_sorted()` 生成该战役的入口按钮，并按 `SaveProfileService.is_stage_unlocked(stage_id)` 控制锁定/可进入状态；`LevelController` 与 `CampaignSessionCoordinator` 会加载对应 `campaign_id` 的专属波次和塔表，并在进局前调用 `ContentValidator.validate_campaign()` 阻止任何无效配置进入会话。

### 3.5 新增神明祝福与神格共鸣
1. 在 `res://Content/blessings/` 新建 `TacticalCardDefinition` (`.tres`)，配置唯一 `card_id`、`title`、`pantheon`、`rarity (0..3)`、`max_stacks (>= 1)` 及 `bundle` / `global_stat_deltas` / `reroll_bonus`。
2. 在 `res://Content/resonances/` 新建 `SynergyDefinition` (`.tres`)，配置唯一 `synergy_id`、`required_tag`、`tiers` 与可选 `global_stat_deltas`。
3. `ContentRegistry` 启动时自动索引并由 `ContentValidator` 校验，`PantheonBlessingCatalog.install_into()` 自动注入牌池与共鸣表，无需修改 GDScript。

---

## 四、已发布战斗事件契约 (`ContentValidator.KNOWN_EVENTS`)

所有 `TriggerRuleDefinition.event_name` 必须使用以下已发布事件名，否则会被 `ContentValidator` 拦截：

- `&"on_attack_fired"` — 单位发起主攻击时
- `&"on_primary_hit"` — 主攻击弹体有效命中目标时
- `&"on_damage_dealt"` — 伤害结算完成后
- `&"on_shell_broken"` — 目标护壳被击破时
- `&"on_unit_killed"` — 单位被击杀时
- `&"on_kill_streak"` — 达到连杀里程碑时
- `&"on_wave_start"` — 波次开始时
- `&"on_wave_clear"` — 波次清场完成时
- `&"on_enemy_leaked"` — 敌人漏怪到达世界树时
- `&"on_hit"` — 通用命中事件

---

## 五、架构红线与质量校验

1. **禁止内容 ID 侵入核心引擎**：`BattleContext`、`DamageSystem`、`ItemSystem`、`Turret`、`Enemy`、`WaveManager` 禁止出现具体装备名、塔名或形态名硬编码分支。
2. **禁止实体向上遍历场景树**：`Enemy` / `Turret` 等实体不得在帧循环中穿透 `SOS.main.level_controller._cur_scene`；应通过 `BattleContext` 弱引用与端口查询状态，并在死亡/退局时释放全部租约。
3. **新增机制先扩领域模块**：若现有 `EffectDefinition` / `RuleCondition` 无法表达新机制，应新增通用可复用的 `EffectDefinition` 或 `RuleCondition` 资源脚本，而非把逻辑写进 `BattleContext` 或 `Level`。
4. **提交前全库校验与回归**：运行 `ContentValidator.scan_project()` 及 `tests/architecture_extension_and_20wave_smoke.gd` 与核心 10 项回归测试，确认零脚本错误、零校验错误、零 ObjectDB 泄漏。
