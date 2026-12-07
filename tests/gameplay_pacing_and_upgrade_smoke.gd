extends SceneTree


func _init() -> void:
	call_deferred(&"_run")


func _find_slot_for_skill(skill_bar: Node, skill_code: String) -> Node:
	if skill_bar == null:
		return null
	for child in skill_bar.get_children():
		var ref: Variant = child.get(&"reference")
		if ref != null and str(ref.get(&"code")) == skill_code:
			return child
	return null


func _run() -> void:
	root.size = Vector2i(1080, 768)
	var main_scene := load("res://Main.tscn") as PackedScene
	var main_node := main_scene.instantiate()
	root.add_child(main_node)
	for _i in 4:
		await process_frame

	var dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
	var dmg_res_cls = load("res://System/damage_system/damage_resolver.gd")
	var registry = load("res://System/combat/content_registry.gd")
	var validator = load("res://System/combat/content_validator.gd")
	var skill_cls = load("res://System/skill_system/domain/Skill.gd")
	var skill_meta_cls = load("res://System/skill_system/domain/SkillMetaResource.gd")
	var common_util = load("res://Scripts/utils/CommonUtil.gd")

	var diag = validator.scan_project(["res://Content"])
	assert(diag.is_ok(), "ContentValidator issues found: %s" % str(diag.errors))
	assert(registry.get_blessings().size() >= 48, "Expected at least 48 formal blessings")

	# 1. Verify CampaignDefinition 0.0s wave_auto_interval & wave invariants
	var c1: Resource = load("res://Content/campaigns/stage_01_campaign_20.tres")
	var c2: Resource = load("res://Content/campaigns/stage_02_embers_20.tres")
	assert(c1 != null and is_equal_approx(float(c1.get(&"wave_auto_interval")), 0.0), "stage_01 wave_auto_interval must be 0.0")
	assert(c2 != null and is_equal_approx(float(c2.get(&"wave_auto_interval")), 0.0), "stage_02 wave_auto_interval must be 0.0")

	var w1: Resource = load("res://Content/waves/campaign_20/wave_01.tres")
	var w2: Resource = load("res://Content/waves/campaign_20/wave_02.tres")
	var w1_enm: Resource = w1.enemy_spawner_resource[0].enemy_resource
	var w2_enm: Resource = w2.enemy_spawner_resource[0].enemy_resource
	assert(w1_enm.use_layered_defense == false and is_equal_approx(w1_enm.armor_amount, 0.0), "wave_01 dummy template invariant broken")
	assert(w1_enm.max_health >= 150.0, "wave_01 HP should be rebalanced >= 150")
	assert(w2_enm.use_layered_defense == true and w2_enm.armor_amount > 0.0, "wave_02 should use layered defense with WC3 armor")

	# 2. Verify WC3 armor formula
	var dummy = load("res://Scripts/base/BaseUnit.gd").new()
	dummy.max_health = 1000.0
	dummy.health = 1000.0
	dummy.use_layered_defense = true
	dummy.armor_amount = 50.0
	var c_wc3 = dmg_ctx_cls.new(null, dummy, 100.0)
	c_wc3.armor_min_damage_ratio = 0.15
	var r_wc3 = dmg_res_cls.resolve(c_wc3, true, true)
	assert(is_equal_approx(r_wc3.health_damage, 25.0), "WC3 50 armor should reduce 100 to 25, got %s" % r_wc3.health_damage)

	dummy.armor_amount = -10.0
	var c_neg = dmg_ctx_cls.new(null, dummy, 100.0)
	var r_neg = dmg_res_cls.resolve(c_neg, true, true)
	var expected_neg := 100.0 * minf(1.75, 2.0 - pow(0.94, 10.0))
	assert(is_equal_approx(r_neg.health_damage, expected_neg), "WC3 -10 armor mismatch: got %s" % r_neg.health_damage)
	dummy.free()

	var sos := root.get_node("SOS")
	var sys_util := root.get_node("SystemUtil")
	var lc = sos.main.level_controller
	lc.save_service.create_or_reset_slot(2, "节奏与升级冒烟档")
	var lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(lvl))
	for _i in 8:
		await process_frame

	var wm = lvl.wave_manager
	var bctx = lvl.combat_context
	var pc = sos.main.player_controller
	var bar = lvl.action_bar
	assert(is_equal_approx(wm.wave_auto_interval, 0.0), "Runtime WaveManager.wave_auto_interval must be 0.0")

	# Opening Wave 0 gate blocks until first blessing picked
	assert(lvl.draft_overlay.visible == true, "Wave 0 opening draft must show")
	var w1_blocked: bool = await wm.start_next_wave()
	assert(w1_blocked == false, "Wave 1 must not start before opening pick")
	lvl.draft_overlay._select_deity(&"earth")
	var offer0: Array = bctx.draft.current_offer
	assert(not offer0.is_empty())
	assert(bctx.draft.apply_card(offer0[0], bctx, lvl.builder, lvl.builder))
	lvl.draft_overlay.close_draft()
	for _i in 3:
		await process_frame

	# Start Wave 1
	wm.auto_wave_countdown = 0.01
	wm._process(0.05)
	for _i in 6:
		await process_frame
	assert(wm.cur_wave_index == 1, "Wave 1 must be active")

	# Non-blocking mid-battle draft: opening draft_overlay during Wave 1+ does NOT block Wave 2
	lvl.draft_overlay.visible = true
	if is_instance_valid(wm.cur_wave_spawner) and not wm.cur_wave_spawner.finished:
		wm.cur_wave_spawner.finished = true
		wm.cur_wave_spawner.spawning_finished.emit()
	for _i in 6:
		await process_frame
	assert(wm.cur_wave_index >= 2, "Wave 2 must start seamlessly at 0.0s while draft_overlay is visible")
	lvl.draft_overlay.visible = false

	# 3. Verify User-triggered vs Programmatic ActionBar hide & restore
	pc.refresh_selection_units({lvl.builder.get_instance_id(): lvl.builder}, lvl.builder.global_position, pc.PLAYER_STATUS.DEFAULT)
	for _i in 4:
		await process_frame
	assert(bar.layer.visible == true, "ActionBar must be visible when builder selected")

	var build_skill = null
	for sk in lvl.builder.skill_map.values():
		if common_util.is_flag_set(skill_meta_cls.SKILL_EFFECT_TYPE.BUILDING, sk.effect_type):
			build_skill = sk
			break
	assert(build_skill != null, "Builder must have a building skill")

	# Programmatic state change must NOT hide ActionBar
	build_skill.change_state(skill_cls.SKILL_STATE.Building_Indicate)
	await process_frame
	assert(bar.layer.visible == true, "Programmatic Building_Indicate MUST NOT hide ActionBar")
	build_skill.change_state(skill_cls.SKILL_STATE.Idle)
	await process_frame
	assert(bar.layer.visible == true)

	# User-triggered slot click MUST hide ActionBar and keep it hidden after 0.1s Building_Indicate timer
	var build_slot = build_skill.slot
	assert(build_slot != null, "Building slot must exist on build_skill.slot")
	bar.skill_bar_comp._on_slot_clicked(build_slot)
	assert(bar.layer.visible == false, "User-triggered Building_Indicate MUST hide ActionBar")
	for _i in 10:
		await create_timer(0.02).timeout
	assert(bar.layer.visible == false, "ActionBar must stay hidden after 0.1s building_floor_indicator_show")

	build_skill.change_state(skill_cls.SKILL_STATE.Idle)
	await process_frame
	assert(bar.layer.visible == true, "Cancelling Building_Indicate must restore ActionBar")

	# 4. Blessing & Command Skill leveling + Draft Card Lv.X -> Lv.Y UI + Overview HUD
	var chain_card = registry.get_blessing(&"leizhenzi_chain")
	assert(chain_card != null and not chain_card.unique_per_run and chain_card.max_stacks == 5)
	assert(bctx.draft.apply_card(chain_card, bctx, null, lvl.builder, true), "leizhenzi_chain Lv.1 apply failed")
	assert(bctx.draft.get_card_level(&"leizhenzi_chain") == 1)
	assert("Lv.1 → Lv.2" in bctx.draft.format_card_level_badge(chain_card))

	assert(bctx.draft.apply_card(chain_card, bctx, null, lvl.builder, true), "leizhenzi_chain Lv.2 upgrade failed")
	assert(bctx.draft.get_card_level(&"leizhenzi_chain") == 2)

	var cmd_card = registry.get_blessing(&"command_chain_frost")
	assert(cmd_card != null and not cmd_card.unique_per_run and cmd_card.max_stacks == 5)
	var base_skill_wave := int(cmd_card.grant_skill_meta.get(&"wave"))
	var base_skill_cd := float(cmd_card.grant_skill_meta.get(&"cooldown"))
	assert(bctx.draft.apply_card(cmd_card, bctx, lvl.builder, lvl.builder, true), "command_chain_frost Lv.1 failed")
	var cf_skill = lvl.builder.skill_map.get("chain_frost")
	assert(cf_skill != null and cf_skill.level == 1)

	# Programmatic Targeted_Indicate on command skill must NOT hide ActionBar
	cf_skill.change_state(skill_cls.SKILL_STATE.Targeted_Indicate)
	await process_frame
	assert(bar.layer.visible == true, "Programmatic Targeted_Indicate MUST NOT hide ActionBar")
	cf_skill.change_state(skill_cls.SKILL_STATE.Idle)

	# User-triggered click on command skill slot MUST hide ActionBar and restore on Idle
	pc.refresh_selection_units({lvl.builder.get_instance_id(): lvl.builder}, lvl.builder.global_position, pc.PLAYER_STATUS.DEFAULT)
	for _i in 3:
		await process_frame
	var cf_slot = cf_skill.slot
	assert(cf_slot != null, "chain_frost slot must exist on cf_skill.slot")
	bar.skill_bar_comp._on_slot_clicked(cf_slot)
	assert(bar.layer.visible == false, "User-triggered Targeted_Indicate MUST hide ActionBar")
	cf_skill.change_state(skill_cls.SKILL_STATE.Idle)
	await process_frame
	assert(bar.layer.visible == true, "Exiting Targeted_Indicate must restore ActionBar")

	# Upgrade command_chain_frost to Lv.2
	assert(bctx.draft.apply_card(cmd_card, bctx, lvl.builder, lvl.builder, true), "command_chain_frost Lv.2 failed")
	assert(cf_skill.level == 2, "chain_frost level should be 2")
	assert(cf_skill.wave == base_skill_wave + 1, "chain_frost wave should scale 7 -> 8")
	assert(cf_skill.cooldown < base_skill_cd, "chain_frost cooldown should decrease on upgrade")
	assert(int(cmd_card.grant_skill_meta.get(&"wave")) == base_skill_wave, "Base SkillMetaResource on disk must NOT be mutated")

	# DraftOverlay UI badge & height check
	bctx.draft.current_offer.clear()
	bctx.draft.current_offer.append_array([chain_card, cmd_card, registry.get_blessing(&"gonggong_chill")])
	assert(lvl.draft_overlay.open_draft(lvl, 3))
	await process_frame
	assert(lvl.draft_overlay.size.y <= 460.0, "DraftOverlay height exceeded 460: %s" % lvl.draft_overlay.size.y)
	var level_labels: Array = lvl.draft_overlay.find_children("CardLevelLabel", "Label", true, false)
	assert(level_labels.size() == 3, "Expected 3 CardLevelLabels")
	assert("Lv.2 → Lv.3" in (level_labels[0] as Label).text, "Unexpected CardLevelLabel text: %s" % (level_labels[0] as Label).text)
	var progress_tracks: Array = lvl.draft_overlay.find_children("CardLevelProgress", "HBoxContainer", true, false)
	assert(progress_tracks.size() == 3 and progress_tracks[0].get_child_count() == 5)
	assert(progress_tracks[0].get_child(0).color == progress_tracks[0].get_child(1).color)
	assert(progress_tracks[0].get_child(1).color != progress_tracks[0].get_child(2).color)
	assert(progress_tracks[0].get_child(2).color != progress_tracks[0].get_child(3).color)
	var gains: Array = lvl.draft_overlay.find_children("CardDiffLabel", "Label", true, false)
	assert(gains.size() == 3 and "冷却" in gains[1].text and "弹跳" in gains[1].text)
	lvl.draft_overlay.close_draft()

	var gravity = registry.get_blessing(&"command_gravity_vortex")
	var gravity_base = gravity.grant_skill_meta.ability_definition.phases[0].on_enter[0]
	var base_periodic_distance: float = gravity_base.periodic_effects[0].distance_m
	for rank in range(1, 4):
		bctx.draft.current_offer.assign([gravity])
		assert(lvl.draft_overlay.open_draft(lvl, 1))
		lvl.draft_overlay._on_pick_card(gravity)
		assert(bctx.draft.get_card_level(gravity.card_id) == rank)
	var upgraded_gravity = lvl.builder.skill_map[gravity.grant_skill_meta.code]
	var upgraded_periodic = upgraded_gravity.skill_meta_res.ability_definition.phases[0].on_enter[0].periodic_effects[0]
	assert(is_equal_approx(upgraded_periodic.distance_m, base_periodic_distance * 1.24))
	assert(is_equal_approx(gravity_base.periodic_effects[0].distance_m, base_periodic_distance))

	# Overview HUD shows Lv.2/5
	if is_instance_valid(lvl.build_overview_hud):
		lvl.build_overview_hud.refresh()
		var rt: RichTextLabel = lvl.build_overview_hud.get(&"_rich_text") as RichTextLabel
		if rt == null:
			rt = lvl.build_overview_hud.find_child("OverviewRichText", true, false) as RichTextLabel
		assert(rt != null and "Lv.2/5" in rt.text, "Overview HUD must show Lv.2/5, got: %s" % (rt.text if rt != null else "<null>"))

	# 5a. Any-damage Health Bar visibility (shield hit at full HP)
	var enemy = sys_util.unit_system.create_unit(w1_enm, 1)
	lvl.add_child(enemy)
	enemy.global_position = Vector3(10.0, 0.2, 10.0)
	for _i in 3:
		await process_frame
	enemy.use_layered_defense = true
	enemy.shield_remaining = 500.0
	var bars_node = get_first_node_in_group("screen_health_bars")
	assert(bars_node != null)
	var eid: int = enemy.get_instance_id()
	assert(bars_node.states.has(eid), "Enemy must be registered in ScreenHealthBars")
	assert(bars_node.states[eid].visible_in_hud == false, "Undamaged unselected enemy must start hidden")

	var shield_ctx = dmg_ctx_cls.new(lvl.builder, enemy, 25.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
	shield_ctx.damage_category = dmg_ctx_cls.DamageCategory.MAGICAL
	var shield_res = dmg_res_cls.resolve(shield_ctx, true, true)
	assert(shield_res.shield_damage > 0.0 and is_equal_approx(enemy.health, enemy.max_health), "Damage should be absorbed by shield")
	await process_frame
	assert(bars_node.states[eid].has_taken_damage == true, "has_taken_damage must be true after shield hit")
	assert(bars_node.states[eid].visible_in_hud == true, "Health bar must show immediately on shield damage")

	# 5b. Any-damage Health Bar visibility (armor_shell hit at full HP)
	var shell_enemy = sys_util.unit_system.create_unit(w1_enm, 1)
	lvl.add_child(shell_enemy)
	shell_enemy.global_position = Vector3(12.0, 0.2, 10.0)
	for _i in 3:
		await process_frame
	shell_enemy.use_layered_defense = true
	shell_enemy.armor_shell_remaining = 400.0
	var seid: int = shell_enemy.get_instance_id()
	assert(bars_node.states.has(seid) and bars_node.states[seid].visible_in_hud == false)
	var shell_ctx = dmg_ctx_cls.new(lvl.builder, shell_enemy, 25.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
	shell_ctx.damage_category = dmg_ctx_cls.DamageCategory.MAGICAL
	var shell_res = dmg_res_cls.resolve(shell_ctx, true, true)
	assert(shell_res.shell_damage > 0.0 and is_equal_approx(shell_enemy.health, shell_enemy.max_health))
	await process_frame
	assert(bars_node.states[seid].has_taken_damage == true and bars_node.states[seid].visible_in_hud == true, "Health bar must show immediately on armor_shell damage")

	# 6. Verify haste affix speed boost
	var haste_res := w1_enm.duplicate()
	var haste_affixes: Array[StringName] = [&"haste"]
	haste_res.affixes = haste_affixes
	var haste_enemy = sys_util.unit_system.create_unit(haste_res, 1)
	lvl.add_child(haste_enemy)
	assert(is_equal_approx(haste_enemy.move_speed, w1_enm.move_speed * 1.25), "haste affix must multiply move_speed by 1.25")

	# Shift uses the same confirmed placement path twice while keeping the preview active.
	pc.refresh_selection_units({lvl.builder.get_instance_id(): lvl.builder}, lvl.builder.global_position, pc.PLAYER_STATUS.DEFAULT)
	await process_frame
	build_skill = lvl.builder.skill_map.get("jumang_sapling")
	assert(build_skill != null, "Campaign roster build skill should be available at opening")
	var skill_bar = bar.skill_bar_comp
	while build_skill.slot == null and not skill_bar._pager.get_child(2).disabled:
		skill_bar._change_page(1)
	assert(build_skill.slot != null, "Later roster pages must expose the build skill")
	assert(build_skill.slot._building_cost_label.visible)
	bar.skill_bar_comp._on_slot_clicked(build_skill.slot)
	await create_timer(0.15).timeout
	var manager = lvl.turret_manager
	var preview_before_settings: Node3D = manager.turret
	var build_settings = lc.open_settings()
	assert(paused and not preview_before_settings.visible)
	build_settings.toggle()
	await process_frame
	await process_frame
	assert(not paused and manager.turret == preview_before_settings and preview_before_settings.visible)
	var build_cells: Array[Vector3i] = []
	for cell in manager.grid.get_used_cells():
		var point: Vector3 = manager.grid.to_global(manager.grid.map_to_local(cell))
		var subcell: Vector3i = manager.world_to_subcell(point) - Vector3i(1, 0, 1)
		if manager.placement_reason(subcell) == "":
			build_cells.append(subcell)
		if build_cells.size() == 2:
			break
	assert(build_cells.size() == 2, "Expected two buildable cells")
	var original_money: int = pc.money
	var price: int = build_skill.skill_meta_res.building_res.money_cost
	pc.set_money(lvl.builder, maxi(original_money, 3 * price))
	var start_money: int = pc.money
	var preview_ghost: Node3D = manager.turret
	assert(manager.confirm_build(build_cells[0], true), "First Shift placement failed")
	var first: Node3D = instance_from_id(manager.occupied[build_cells[0]]) as Node3D
	assert(is_instance_valid(first) and is_instance_valid(manager.turret) and manager.turret == preview_ghost and first != preview_ghost, "Shift must keep visual preview active and spawn distinct building")
	assert(not manager.placement_reason(build_cells[0]).is_empty(), "First footprint must be reserved")
	assert(build_skill.current_state == skill_cls.SKILL_STATE.Building_Indicate and not bar.layer.visible)
	assert(not manager.confirm_build(build_cells[1], true), "Shift placement must respect cooldown")
	await build_skill.cool_down_timer.timeout
	assert(manager.confirm_build(build_cells[1], true), "Second Shift placement failed")
	var second: Node3D = instance_from_id(manager.occupied[build_cells[1]]) as Node3D
	assert(is_instance_valid(second) and second != first and second != preview_ghost)
	assert(pc.money == start_money - 2 * price, "Each building must charge exactly once")
	var cancelled_preview: Node3D = manager.turret

	# Cancel restores ActionBar
	var cancel := InputEventKey.new()
	cancel.keycode = KEY_ESCAPE
	cancel.pressed = true
	manager._unhandled_input(cancel)
	await process_frame
	assert(bar.layer.visible == true, "Cancelling Building_Indicate must restore ActionBar")
	assert(not is_instance_valid(cancelled_preview) and is_instance_valid(first) and is_instance_valid(second))
	pc.set_money(lvl.builder, original_money)

	var vfx_system = sys_util.vfx_system
	var effect: Node3D = vfx_system.create_vfx("hit_sparks", null)
	assert(is_instance_valid(effect))
	vfx_system.recycle_vfx(effect)
	vfx_system.recycle_vfx(effect)
	assert(vfx_system.create_vfx("hit_sparks", null) == effect, "Recycling twice must not duplicate a pool entry")
	vfx_system.recycle_vfx(effect)
	var old_effect_id := effect.get_instance_id()
	effect.free()
	var replacement: Node3D = vfx_system.create_vfx("hit_sparks", null)
	assert(is_instance_valid(replacement) and replacement.get_instance_id() != old_effect_id)
	vfx_system.recycle_vfx(replacement)
	await create_timer(1.5).timeout
	assert(first.has_meta(&"paid_feathers") and second.has_meta(&"paid_feathers"), "Both Shift placements must finish construction")

	var expired_source = load("res://Scripts/base/BaseUnit.gd").new()
	var detached_hit = dmg_ctx_cls.new(expired_source, haste_enemy, 10.0)
	expired_source.free()
	assert(detached_hit.source == null)
	haste_enemy.use_layered_defense = false
	var detached_result = dmg_res_cls.resolve(detached_hit, false, true)
	assert(detached_result.health_damage > 0.0 and detached_result.target_alive)

	var crossbow = sys_util.unit_system.create_unit(load("res://Content/towers/zhu_xian_crossbow.tres"), 0)
	lvl.turret_manager.add_child(crossbow)
	crossbow.global_position = haste_enemy.global_position + Vector3(8.0, 0.0, 0.0)
	var fire_marks: Array = common_util.get_fire_pos(crossbow)
	assert(not fire_marks.is_empty())
	var old_health: float = haste_enemy.health
	sys_util.damage_system.process_single_fire_position_async(crossbow, haste_enemy, fire_marks[0], "smoke:detached")
	crossbow.free()
	var impact_timeout := create_timer(3.0)
	while haste_enemy.health == old_health and impact_timeout.time_left > 0.0:
		await physics_frame
	assert(haste_enemy.health < old_health, "Crossbow shots must hit after the source is freed")

	haste_enemy.use_layered_defense = true
	haste_enemy.armor_shell_remaining = 5.0
	var kills_before: int = bctx.total_kills
	detached_hit.damage = 10000.0
	var fatal_result = dmg_res_cls.resolve(detached_hit, false, true)
	assert(fatal_result.shell_broken and fatal_result.killed)
	assert(bctx.total_kills == kills_before + 1, "A source-less kill must count exactly once")
	dmg_res_cls.resolve(detached_hit, false, true)
	assert(bctx.total_kills == kills_before + 1)

	print("GAMEPLAY_PACING_AND_UPGRADE_SMOKE: PASS")
	quit(0)
