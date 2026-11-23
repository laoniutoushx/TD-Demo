class_name Level extends Node3D


@onready var ui: Node = $UI
@onready var action_bar: ActionBar = $ActionBar
@onready var builder: Turret = %JingweiBuilder
# Compatibility for existing level checks and review tools.
@onready var gdbot: Turret = builder

@onready var turret_manager: TurretManager = $TurretManager

@onready var wave_manager: WaveManager = $WaveManager



const BattleContext = preload("res://System/combat/battle_context.gd")
const DraftOverlayScript = preload("res://System/combat/draft_overlay.gd")
var combat_context: BattleContext
var draft_overlay: Control
var _extra_builders: Array[Node] = []


func _enter_tree() -> void:
    combat_context = BattleContext.new(SOS.main.level_controller.session_id)


func _physics_process(delta: float) -> void:
    if combat_context == null or not SOS.main.level_controller.battle_active:
        return
    combat_context.advance(delta, SystemUtil.skill_system.combat_ticker, SystemUtil.buff_system.buff_service)


func _exit_tree() -> void:
    if combat_context != null:
        combat_context.clear()


func _ready() -> void:
    var health_layer := CanvasLayer.new()
    health_layer.layer = 0
    add_child(health_layer)
    var health_bars := Control.new()
    health_bars.set_script(preload("res://Components/health_bar/screen_health_bars.gd"))
    health_layer.add_child(health_bars)
    SOS.main.apply_graphics(self)
    SignalBus.bgm_volume_changed.connect(self._on_bgm_volume_changed)
    combat_context.register_unit(builder)
    var initial_builder_tower := get_node_or_null("InitialBuilderTower") as BaseUnit
    if is_instance_valid(initial_builder_tower):
        combat_context.register_unit(initial_builder_tower)
    if wave_manager.manual_waves:
        var prototype_ui_layer := CanvasLayer.new()
        prototype_ui_layer.layer = 12
        add_child(prototype_ui_layer)
        var start_wave := Button.new()
        start_wave.text = "开始第 1 波"
        start_wave.custom_minimum_size = Vector2(156.0, 40.0)
        start_wave.add_to_group("blocks_world_input")
        prototype_ui_layer.add_child(start_wave)
        start_wave.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
        start_wave.offset_left = -180.0
        start_wave.offset_right = -24.0
        start_wave.offset_top = 110.0
        start_wave.pressed.connect(func() -> void:
            start_wave.disabled = true
            wave_manager.start_next_wave()
        )
        wave_manager.preparation_started.connect(func(index: int) -> void:
            start_wave.text = "开始第 %d 波" % index
            start_wave.disabled = false
            if index in [3, 5] and draft_overlay.open_draft(self, 3):
                start_wave.disabled = true
        )
        _setup_sandbox_draft_and_synergies()
        draft_overlay = DraftOverlayScript.new()
        prototype_ui_layer.add_child(draft_overlay)
        draft_overlay.draft_closed.connect(func() -> void:
            start_wave.disabled = not wave_manager.ready_for_wave
        )
        _add_prototype_tower_controls(prototype_ui_layer)
        if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
            SOS.main.message_bar.set_message("准备期：请先布塔，点击右上角【开始第 1 波】手动出怪")
    $BGMPlayer.bus = "Music"
    $BGMPlayer.volume_db = 0.0


func _on_bgm_volume_changed(value: float) -> void:
    $BGMPlayer.volume_db = 0.0


func _add_prototype_tower_controls(layer: CanvasLayer) -> void:
    var controls := HBoxContainer.new()
    layer.add_child(controls)
    controls.position = Vector2(16.0, 110.0)
    var actions: Array[Callable] = [
        turret_manager.upgrade_prototype_tower,
        turret_manager.sell_prototype_tower,
        turret_manager.toggle_prototype_gear,
    ]
    var labels := ["升级 · 90 羽灵", "出售", "装卸连射机括"]
    for index in actions.size():
        var button := Button.new()
        button.text = labels[index]
        button.add_to_group("blocks_world_input")
        controls.add_child(button)
        button.pressed.connect(_run_prototype_tower_action.bind(actions[index]))
    if "--combat-sandbox-tools" in OS.get_cmdline_user_args():
        var draft_btn := Button.new()
        draft_btn.text = "战术抽卡 (3选1)"
        draft_btn.add_to_group("blocks_world_input")
        controls.add_child(draft_btn)
        draft_btn.pressed.connect(func() -> void:
            if is_instance_valid(draft_overlay):
                draft_overlay.open_draft(self, 3)
        )
        var spawn_mgr_btn := Button.new()
        spawn_mgr_btn.text = "增派测试管理人"
        spawn_mgr_btn.add_to_group("blocks_world_input")
        controls.add_child(spawn_mgr_btn)
        spawn_mgr_btn.pressed.connect(spawn_extra_builder)


func spawn_extra_builder() -> BaseUnit:
    var extra: BaseUnit = (load("res://Unit/player/jingwei/jingwei_builder.tscn") as PackedScene).instantiate() as BaseUnit
    add_child(extra)
    var offset := Vector3(2.5 * float(_extra_builders.size() + 1), 0.0, 0.0)
    extra.global_position = builder.global_position + offset
    _extra_builders.append(extra)
    if combat_context != null:
        combat_context.register_unit(extra)
    if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
        SOS.main.message_bar.set_message("已增派测试管理人 #%d" % _extra_builders.size())
    return extra


func _setup_sandbox_draft_and_synergies() -> void:
    if combat_context == null:
        return
    var syn_bundle := ModifierBundle.new()
    syn_bundle.bundle_id = &"syn_rapid_t1"
    var syn_mod := AttributeModifierDef.new()
    syn_mod.attribute = &"attack_rate"
    syn_mod.op = CombatTypes.ModOp.PERCENT_ADD
    syn_mod.value = 0.2
    syn_bundle.stat_modifiers.assign([syn_mod])
    var syn_def := SynergyDefinition.new()
    syn_def.synergy_id = &"rapid_fire"
    syn_def.title = "连射协同"
    syn_def.required_tag = &"rapid"
    syn_def.count_unique_types = false
    syn_def.tiers = [{"required_count": 2, "bundle": syn_bundle}]
    combat_context.synergies.register_definition(syn_def)

    var card_tower := TacticalCardDefinition.new()
    card_tower.card_id = &"sandbox_unlock_fox"
    card_tower.title = "解锁灵狐战法塔"
    card_tower.desc = "赋予当前管理人建造灵狐战法塔的能力。"
    card_tower.card_scope = TacticalCardDefinition.CardScope.GRANT_TOWER
    card_tower.grant_tower_resource = load("res://Unit/turret/resources/Fox_Mega.tres")

    var card_syn := TacticalCardDefinition.new()
    card_syn.card_id = &"sandbox_rapid_emblem"
    card_syn.title = "连射羁绊徽章"
    card_syn.desc = "「连射协同」羁绊计数 +1（满 2 激活全队攻速 +20%）。"
    card_syn.card_scope = TacticalCardDefinition.CardScope.SYNERGY_BOOST
    card_syn.synergy_id = &"rapid_fire"
    card_syn.synergy_count_delta = 1

    var eq_bundle := ModifierBundle.new()
    eq_bundle.bundle_id = &"sandbox_gear_overclock"
    var eq_mod := AttributeModifierDef.new()
    eq_mod.attribute = &"attack_rate"
    eq_mod.op = CombatTypes.ModOp.PERCENT_ADD
    eq_mod.value = 0.25
    eq_bundle.stat_modifiers.assign([eq_mod])
    var card_eq := TacticalCardDefinition.new()
    card_eq.card_id = &"sandbox_gear_overclock"
    card_eq.title = "超频机括"
    card_eq.desc = "为选中塔装配一件装备：攻速 +25%（不限总件数）。"
    card_eq.card_scope = TacticalCardDefinition.CardScope.EQUIPMENT
    card_eq.bundle = eq_bundle

    var unit_bundle := ModifierBundle.new()
    unit_bundle.bundle_id = &"sandbox_unit_amplify"
    var unit_mod := AttributeModifierDef.new()
    unit_mod.attribute = &"damage_dealt_mult"
    unit_mod.op = CombatTypes.ModOp.PERCENT_ADD
    unit_mod.value = 0.3
    unit_bundle.stat_modifiers.assign([unit_mod])
    var card_unit := TacticalCardDefinition.new()
    card_unit.card_id = &"sandbox_unit_amplify"
    card_unit.title = "核心增幅"
    card_unit.desc = "指定一座己方塔最终伤害 +30%。"
    card_unit.card_scope = TacticalCardDefinition.CardScope.TARGET_UNIT
    card_unit.bundle = unit_bundle

    var bounty_eff := ModifyResourceEffect.new()
    bounty_eff.feathers_delta = 10
    var bounty_rule := TriggerRuleDefinition.new()
    bounty_rule.rule_id = &"sandbox_shell_bounty"
    bounty_rule.event_name = &"on_shell_broken"
    bounty_rule.scope = TriggerRuleDefinition.RuleScope.GLOBAL
    bounty_rule.max_triggers_per_wave = 1
    bounty_rule.effects.assign([bounty_eff])
    var bounty_bundle := ModifierBundle.new()
    bounty_bundle.bundle_id = &"sandbox_shell_bounty"
    bounty_bundle.trigger_rules.assign([bounty_rule])
    var card_bounty := TacticalCardDefinition.new()
    card_bounty.card_id = &"sandbox_shell_bounty"
    card_bounty.title = "断甲赏令"
    card_bounty.desc = "每波首次击破护壳时，立即获得 10 羽灵。"
    card_bounty.card_scope = TacticalCardDefinition.CardScope.GLOBAL_RULE
    card_bounty.bundle = bounty_bundle

    var type_bundle := ModifierBundle.new()
    type_bundle.bundle_id = &"repeater_calibration"
    var type_modifier := AttributeModifierDef.new()
    type_modifier.attribute = &"attack_value"
    type_modifier.op = CombatTypes.ModOp.PERCENT_ADD
    type_modifier.value = 0.15
    type_bundle.stat_modifiers.assign([type_modifier])
    var type_card := TacticalCardDefinition.new()
    type_card.card_id = &"repeater_calibration"
    type_card.title = "弩台校准"
    type_card.desc = "现有及后续速射弩台的攻击力提高 15%。"
    type_card.card_scope = TacticalCardDefinition.CardScope.TOWER_TYPE
    type_card.affected_tower_type = &"prototype_repeater"
    type_card.bundle = type_bundle
    var command_card := TacticalCardDefinition.new()
    command_card.card_id = &"fox_command"
    command_card.title = "灵狐龙卷"
    command_card.desc = "为精卫解锁灵狐龙卷技能。"
    command_card.card_scope = TacticalCardDefinition.CardScope.COMMAND_SKILL
    command_card.grant_skill_meta = load("res://System/skill_system/resources/damage/tornado_fox.tres")
    combat_context.draft.fallback_feathers = 45
    combat_context.draft.register_cards([card_tower, card_syn, card_eq, card_unit, card_bounty, type_card, command_card])


func _run_prototype_tower_action(action: Callable) -> void:
    var selection := PlayerController.PlayerSelect.unit_map()
    if selection.size() != 1:
        SOS.main.message_bar.set_message("请先选中一座己方防御塔")
        return
    var tower := selection.values()[0] as Turret
    if action.call(tower):
        if action == turret_manager.upgrade_prototype_tower:
            SOS.main.message_bar.set_message("升级成功：基础攻击 +30%")
        elif action == turret_manager.sell_prototype_tower:
            SOS.main.message_bar.set_message("已出售防御塔并返还 50% 羽灵")
        elif action == turret_manager.toggle_prototype_gear:
            SOS.main.message_bar.set_message("已切换连射机括装配状态")
        return
    if action == turret_manager.upgrade_prototype_tower and is_instance_valid(tower):
        if tower.has_meta(&"prototype_upgraded"):
            SOS.main.message_bar.set_message("该防御塔已达上限（仅可升级一次）")
            return
        if SOS.main.player_controller.money < 90:
            SOS.main.message_bar.set_message("羽灵不足：升级需要 90 羽灵")
            return
    SOS.main.message_bar.set_message("请选择一座可执行此操作的己方塔")
