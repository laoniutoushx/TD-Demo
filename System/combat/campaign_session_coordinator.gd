extends Node

const DraftOverlayScript = preload("res://System/combat/draft_overlay.gd")
const Campaign20WaveFactoryScript = preload("res://System/combat/campaign_20wave_factory.gd")
const ContentValidatorScript = preload("res://System/combat/content_validator.gd")
const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")

var draft_overlay: Control = null
var start_wave_button: Button = null
var _level_ref: WeakRef = null
var _opening_withdrawn_count: int = 0


func setup_campaign(level_node: Node, modal_layer: CanvasLayer, campaign_id: StringName = &"stage_01_campaign_20") -> bool:
	_level_ref = weakref(level_node)
	var camp: Resource = Campaign20WaveFactoryScript.get_campaign_definition(campaign_id)
	var diag := CombatCompiler.Diagnostics.new()
	ContentValidatorScript.validate_campaign(camp, camp.resource_path if camp != null else String(campaign_id), diag)
	if not diag.is_ok():
		for err in diag.errors:
			push_error("Invalid CampaignDefinition blocked: %s -> %s" % [str(err.get("path", "")), str(err.get("message", ""))])
		return false
	var wm: Variant = level_node.get(&"wave_manager")
	var combat_context = level_node.get(&"combat_context")
	if is_instance_valid(wm):
		wm.use_population_cap_mode = true
		wm.loop_enemy_path = bool(camp.get(&"loop_enemy_path"))
		wm.boss_loop_path = bool(camp.get(&"boss_loop_path")) if camp.get(&"boss_loop_path") != null else true
		wm.max_population = maxi(1, int(camp.get(&"max_population")))
		wm.grace_seconds = maxf(0.5, float(camp.get(&"grace_seconds")))
		wm.enemy_aura_chance = clampf(float(camp.get(&"enemy_aura_chance")), 0.0, 1.0) if camp.get(&"enemy_aura_chance") != null else 0.0
		wm.enemy_aura_min_wave = maxi(1, int(camp.get(&"enemy_aura_min_wave"))) if camp.get(&"enemy_aura_min_wave") != null else 2
		wm.population_service.configure(wm.max_population, wm.grace_seconds)
		wm.manual_waves = true
		wm.ready_for_wave = false
		wm.auto_start_waves = bool(camp.get(&"auto_start_waves"))
		wm.opening_wave_delay = maxf(0.5, float(camp.get(&"opening_wave_delay")))
		wm.wave_auto_interval = maxf(0.0, float(camp.get(&"wave_auto_interval")))
		wm.auto_wave_countdown = -1.0
		wm.cur_wave_index = 0
		wm.wave_resources = Campaign20WaveFactoryScript.build_20_wave_campaign(null, null, campaign_id)
		if combat_context != null and combat_context.world != null:
			wm.prepare_minion_templates()
		# Prepare once before spawners register. The population fixture changes
		# admission and counts only. It uses the very same model catalogue.
		var director := level_node.get_node_or_null(^"CrowdVisualDirector") as CrowdVisualDirector
		if director != null and is_instance_valid(SOS.main.player_controller):
			director.prepare_campaign(wm.wave_resources, SOS.main.player_controller,
				maxi(1128, int(wm.max_population) + 128), wm.minion_templates)
		var ui_node: Variant = level_node.get(&"ui")
		if is_instance_valid(ui_node) and ui_node.has_method(&"set_wave_overview"):
			ui_node.call(&"set_wave_overview", 0, wm.wave_resources.size())
		var pop_hud: Variant = level_node.get(&"population_hud")
		if is_instance_valid(pop_hud) and pop_hud.has_method(&"set_loop_mode"):
			pop_hud.call(&"set_loop_mode", wm.loop_enemy_path)
	if combat_context != null:
		combat_context.draft.target_context = weakref(combat_context)
		combat_context.draft.register_cards(CardDraftService.OrdinaryCards.build())
		combat_context.global_stats[&"bounce_damage_retention"] = float(camp.get(&"bounce_damage_retention"))
	var economy := ItemSystem.Balance.section("economy")
	var start_gold := int(economy.get("starting_gold", {}).get(String(campaign_id), camp.starting_gold))
	SOS.main.player_controller.set_wood(self, int(economy.get("starting_wood", 0)))
	combat_context.global_stats[&"wave_reward_base"] = float(economy.get("wave_gold_base", 45))
	combat_context.global_stats[&"wave_reward_per_wave"] = float(economy.get("wave_gold_step", 7))
	combat_context.global_stats[&"sell_refund_ratio"] = float(economy.get("sell_refund", 0.5))
	if start_gold > 0 and is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
		SOS.main.player_controller.set_money(SOS.main.player_controller, start_gold)
	var base_hp := int(camp.get(&"base_life")) if camp.get(&"base_life") != null else 0
	if base_hp > 0 and level_node.is_inside_tree():
		var base_node := level_node.get_tree().get_first_node_in_group("base")
		if is_instance_valid(base_node):
			base_node.set(&"life", base_hp)
	register_campaign_towers_on_builder(level_node.get(&"builder"), campaign_id)
	register_campaign_towers_on_builder(level_node.get_node_or_null("InitialBuilderTower"), campaign_id)
	_opening_withdrawn_count = 0
	var lc: Variant = SOS.main.level_controller if is_instance_valid(SOS.main) else null
	if ItemSystem.Balance.scenario_override.is_empty() and is_instance_valid(lc) and lc.save_service != null and not lc.pending_stash_indices.is_empty() and is_instance_valid(SystemUtil.item_system):
		var indices: Array = lc.pending_stash_indices.duplicate()
		lc.pending_stash_indices.clear()
		var withdrawn: Array = lc.save_service.withdraw_stash_indices_and_save(indices)
		for item_res in withdrawn:
			SystemUtil.item_system.backpack_items.append(item_res)
		_opening_withdrawn_count = withdrawn.size()
	if not is_instance_valid(draft_overlay):
		draft_overlay = DraftOverlayScript.mount(level_node)
	SOS.main.level_controller.game_ui.idle.connect(open_next_queued_draft)
	_setup_opening_blessing_and_wave_btn(modal_layer, wm)
	return true


func on_blessing_draft_requested(kind: StringName, pick_count: int, min_rarity: int) -> void:
	var lvl := _get_level()
	var bctx: Variant = lvl.get(&"combat_context") if is_instance_valid(lvl) else null
	if bctx == null or not is_instance_valid(draft_overlay):
		return
	if ItemSystem.Balance.scenario_options.get("no_blessings", false):
		if kind == &"boss_killed":
			return
		if kind == &"kill_milestone":
			kind = &"wave_clear"
	bctx.draft.enqueue_offer(kind, pick_count, min_rarity, bctx.current_wave_index)
	if not draft_overlay.draft_closed.is_connected(open_next_queued_draft):
		draft_overlay.draft_closed.connect(open_next_queued_draft, CONNECT_DEFERRED)
	if not draft_overlay.visible:
		open_next_queued_draft()


func open_next_queued_draft() -> void:
	if not is_inside_tree() or not is_instance_valid(SOS.main) or not is_instance_valid(SOS.main.level_controller) or not SOS.main.level_controller.battle_active:
		return
	var lvl := _get_level()
	var bctx: Variant = lvl.get(&"combat_context") if is_instance_valid(lvl) else null
	if bctx == null or not is_instance_valid(draft_overlay) or draft_overlay.visible or not SOS.main.level_controller.game_ui.available():
		return
	if draft_overlay.has_method(&"open_queued_draft"):
		draft_overlay.call(&"open_queued_draft", lvl)


const HERO_TOWER_ORDER := [
	"jiu_xiao_thunder", "storm_spirit", "zhu_xian_crossbow", "void_ranger",
	"shen_jiang_general", "zhen_yue_cannon", "flame_sovereign", "frost_empress",
	"you_ming_lich", "shadow_warlock", "hun_yuan_magic", "starfall_oracle",
	"tide_emperor", "chrono_warden", "wealth_marshal",
]
const NORMAL_TOWER_ORDER := [
	"ba_gua_aura", "tai_ji_stele", "xuan_ming_array", "nan_ming_furnace",
	"ju_bao_shrine", "war_drum_totem", "gravity_pylon", "silence_monolith",
	"hex_totem", "venom_cauldron", "fodder_effigy", "impale_spike",
	"mana_burn_obelisk", "jumang_sapling",
]


func _strip_legacy_building_skills(builder: BaseUnit) -> void:
	if not is_instance_valid(builder):
		return
	var to_remove: Array[Skill] = []
	for sk_v in builder.skill_map.values():
		var sk: Skill = sk_v as Skill
		if is_instance_valid(sk) and CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, sk.effect_type):
			to_remove.append(sk)
	for sk in to_remove:
		builder.skill_map.erase(sk.code)
		if builder.skill_metas != null and sk.skill_meta_res != null:
			builder.skill_metas.erase(sk.skill_meta_res)
		if sk.get_parent() == builder:
			builder.remove_child(sk)
		sk.queue_free()


func register_campaign_towers_on_builder(builder: Variant, campaign_id: StringName = &"stage_01_campaign_20") -> void:
	if not is_instance_valid(builder) or not is_instance_valid(SystemUtil.skill_system):
		return
	var b_unit := builder as BaseUnit
	if is_instance_valid(b_unit):
		_strip_legacy_building_skills(b_unit)
		b_unit.set_meta(&"jingwei_roster", true)
	var roster: Dictionary = Campaign20WaveFactoryScript.build_eastern_tower_roster(campaign_id)
	var save_svc: Variant = SOS.main.level_controller.save_service if (is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller)) else null
	var unlocked_list: Array[TurretResource] = []
	for tower_id in roster.keys():
		var t_res: TurretResource = roster[tower_id]
		var is_unlocked: bool = t_res.unlocked_by_default or (save_svc != null and save_svc.is_tower_unlocked(String(tower_id)))
		if is_unlocked:
			unlocked_list.append(t_res)
	unlocked_list.sort_custom(func(a: TurretResource, b: TurretResource) -> bool:
		var a_hero: bool = a.can_level_up
		var b_hero: bool = b.can_level_up
		if a_hero != b_hero:
			return a_hero
		var order_arr := HERO_TOWER_ORDER if a_hero else NORMAL_TOWER_ORDER
		var a_idx := order_arr.find(a.clz_name)
		var b_idx := order_arr.find(b.clz_name)
		if a_idx >= 0 and b_idx >= 0:
			return a_idx < b_idx
		if a_idx >= 0 or b_idx >= 0:
			return a_idx >= 0
		return a.money_cost < b.money_cost
	)
	for t_res in unlocked_list:
		if not builder.skill_map.has(String(t_res.clz_name)):
			SystemUtil.skill_system.grant_build_tower(builder, t_res)
	if is_instance_valid(BaseSlot.action_bar) and BaseSlot.action_bar.active_unit == builder:
		BaseSlot.action_bar.refresh_unit(builder)


func _get_level() -> Node:
	return _level_ref.get_ref() as Node if _level_ref != null else null


func _setup_opening_blessing_and_wave_btn(layer: CanvasLayer, wave_manager: Variant) -> void:
	if not is_instance_valid(layer) or not is_instance_valid(wave_manager):
		return
	start_wave_button = Button.new()
	start_wave_button.name = "CampaignStartWaveButton"
	start_wave_button.theme = HudPanelStyleScript.make_compact_theme(15)
	start_wave_button.text = "请先领取开局祝福"
	start_wave_button.add_theme_font_size_override("font_size", 15)
	start_wave_button.custom_minimum_size = Vector2(180.0, 36.0)
	start_wave_button.disabled = true
	start_wave_button.add_to_group("blocks_world_input")
	layer.add_child(start_wave_button)
	start_wave_button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	start_wave_button.offset_left = -204.0
	start_wave_button.offset_right = -24.0
	start_wave_button.offset_top = 148.0
	start_wave_button.offset_bottom = 184.0
	start_wave_button.pressed.connect(func() -> void:
		if not SOS.main.level_controller.game_ui.available(): return
		start_wave_button.disabled = true
		wave_manager.start_next_wave()
	)
	wave_manager.preparation_started.connect(func(index: int) -> void:
		start_wave_button.text = "第 %d 波 · %s" % [index, wave_manager.get_wave_threat(index)]
		start_wave_button.disabled = wave_manager.cur_wave_index == 0 and is_instance_valid(draft_overlay) and draft_overlay.visible
	)
	if wave_manager.has_signal(&"auto_wave_countdown_updated"):
		wave_manager.auto_wave_countdown_updated.connect(func(next_wave: int, remaining: float) -> void:
			if not is_instance_valid(start_wave_button):
				return
			start_wave_button.text = "第 %d 波 · %s (%.1fs)" % [next_wave, wave_manager.get_wave_threat(next_wave), maxf(0.0, remaining)]
			start_wave_button.disabled = (wave_manager.cur_wave_index == 0 and is_instance_valid(draft_overlay) and draft_overlay.visible) or not wave_manager.ready_for_wave
		)
	if not SignalBus.wave_start.is_connected(_on_wave_started_ui):
		SignalBus.wave_start.connect(_on_wave_started_ui)
	if is_instance_valid(draft_overlay) and not draft_overlay.draft_closed.is_connected(_on_campaign_draft_closed):
		draft_overlay.draft_closed.connect(_on_campaign_draft_closed)
	call_deferred(&"_open_opening_deity_blessing")


func _exit_tree() -> void:
	if SignalBus.wave_start.is_connected(_on_wave_started_ui):
		SignalBus.wave_start.disconnect(_on_wave_started_ui)
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and is_instance_valid(SOS.main.level_controller.game_ui):
		var ui = SOS.main.level_controller.game_ui
		if ui.idle.is_connected(open_next_queued_draft):
			ui.idle.disconnect(open_next_queued_draft)


func _on_wave_started_ui(wave_index: int, _wave_resource: Variant, _wave_resources: Array) -> void:
	var level := _get_level() as Level
	if is_instance_valid(level) and is_instance_valid(level.wave_manager):
		SOS.main.message_bar.set_message("第 %d 波 · %s" % [wave_index + 1, level.wave_manager.get_wave_threat(wave_index + 1)])
	if is_instance_valid(start_wave_button):
		start_wave_button.text = "第 %d 波进行中" % (wave_index + 1)
		start_wave_button.disabled = true


func _open_opening_deity_blessing() -> void:
	var lvl := _get_level()
	if not is_instance_valid(lvl) or lvl.get(&"combat_context") == null or not is_instance_valid(draft_overlay):
		return
	if draft_overlay.has_method(&"set_allow_skip"):
		draft_overlay.call(&"set_allow_skip", false)
	draft_overlay.open_deity_selection(lvl)
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
		var msg := "开局神谕：先选一项神明祝福，再建塔迎敌。"
		if _opening_withdrawn_count > 0:
			msg += "（已从局外仓库携带 %d 件装备入背包）" % _opening_withdrawn_count
		SOS.main.message_bar.set_message(msg)


func _on_campaign_draft_closed() -> void:
	var lvl := _get_level()
	var bctx: Variant = lvl.get(&"combat_context") if is_instance_valid(lvl) else null
	var wm: Variant = lvl.get(&"wave_manager") if is_instance_valid(lvl) else null
	var has_opening_pick: bool = bctx != null and not bctx.draft.card_stacks.is_empty()
	if not has_opening_pick and is_instance_valid(draft_overlay) and not ItemSystem.Balance.scenario_options.get("no_blessings", false):
		draft_overlay.open_deity_selection(lvl)
		return
	if is_instance_valid(draft_overlay) and draft_overlay.has_method(&"set_allow_skip"):
		draft_overlay.call(&"set_allow_skip", true)
	if is_instance_valid(wm) and wm.cur_wave_index == 0 and not wm.wave_resources.is_empty():
		wm.ready_for_wave = true
		if wm.auto_start_waves and wm.auto_wave_countdown < 0.0:
			wm.schedule_auto_wave(wm.opening_wave_delay)
	if is_instance_valid(start_wave_button) and is_instance_valid(wm):
		if wm.auto_start_waves and wm.auto_wave_countdown >= 0.0:
			start_wave_button.text = "第 %d 波 (%.1fs) 立即开波" % [maxi(1, wm.cur_wave_index + 1), wm.auto_wave_countdown]
		else:
			start_wave_button.text = "开始第 %d 波" % maxi(1, wm.cur_wave_index + 1)
		start_wave_button.disabled = not wm.ready_for_wave
