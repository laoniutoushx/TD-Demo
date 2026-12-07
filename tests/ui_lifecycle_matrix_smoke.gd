extends SceneTree

var _failures := 0
var _assertions := 0
var _started := Time.get_ticks_msec()


func _initialize() -> void:
	call_deferred("_run")


func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - _started > 60000:
		push_error("UI_LIFECYCLE_MATRIX_TIMEOUT")
		quit(1)
	return false


func _check(cond: bool, msg: String) -> void:
	_assertions += 1
	if not cond:
		_failures += 1
		push_error("[FAIL] %s" % msg)


func _push_click(pos: Vector2, button: MouseButton = MOUSE_BUTTON_LEFT) -> void:
	for pressed in [true, false]:
		var ev := InputEventMouseButton.new()
		ev.position = pos
		ev.global_position = pos
		ev.button_index = button
		ev.pressed = pressed
		root.push_input(ev, true)


func _push_key(keycode: Key) -> void:
	var ev := InputEventKey.new()
	ev.keycode = keycode
	ev.pressed = true
	root.push_input(ev, true)


func _run() -> void:
	var registry = load("res://System/combat/content_registry.gd")
	var skill_cls = load("res://System/skill_system/domain/Skill.gd")
	var skill_meta_cls = load("res://System/skill_system/domain/SkillMetaResource.gd")
	var common_util = load("res://Scripts/utils/CommonUtil.gd")
	var sig_bus = root.get_node("SignalBus")
	var main = (load("res://Main.tscn") as PackedScene).instantiate()
	root.size = Vector2i(1080, 768)
	root.add_child(main)
	for _f in 6:
		await process_frame

	var lc = main.level_controller
	lc.save_service.create_or_reset_slot(1, "UI生命周期矩阵测试")
	var lvl = lc.start_campaign_20(1)
	_check(is_instance_valid(lvl), "Campaign level must start")
	for _f in 12:
		await process_frame

	var rts = lvl.get_node_or_null("RTSController")
	if rts:
		rts.edge_scroll_enabled = false
	var ui = lc.game_ui
	var pc = main.player_controller
	var tm = lvl.turret_manager
	var draft = lvl.draft_overlay
	var bctx = lvl.combat_context

	# 1. Layering & Opening Hard-Modal Isolation
	_check(draft.visible and ui.owns(draft, &"draft"), "Opening deity draft must own &" + "draft")
	var draft_layer: CanvasLayer = draft.get_parent() as CanvasLayer
	var modal_layer: CanvasLayer = lvl._evolution_hud.evolution_panel.get_parent() as CanvasLayer
	var talent_layer: CanvasLayer = lvl.ui.talent_choose.get_parent() as CanvasLayer
	var settings_btn := lvl.ui.find_children("*", "Button", true, false)[0] as Button
	var settings_layer: CanvasLayer = settings_btn.get_parent() as CanvasLayer
	_check(draft_layer.layer == 130 and modal_layer.layer == 30, "Draft layer (130) must sit above modal_layer (30)")
	_check(talent_layer.layer == 132 and settings_layer.layer == 140, "Talent layer (132) and Settings layer (140) ordering")
	_check(is_instance_valid(draft._backdrop) and draft._backdrop.visible, "Draft backdrop must be visible during draft")
	_check(not ui.can_acquire(lvl.forge_overlay, &"panel"), "Hard modal draft must reject forge preemption")
	lvl.forge_overlay.open_forge()
	_check(not lvl.forge_overlay.visible and ui.owns(draft, &"draft"), "Forge must not open over active draft")

	# Pick opening deity + card
	draft._cards_box.get_child(0).pressed.emit()
	await process_frame
	draft._on_pick_card(bctx.draft.current_offer[0])
	await process_frame
	_check(not draft.visible and not draft._backdrop.visible and ui.available(), "Closing draft returns cleanly to idle")

	# 2. Real GUI click on Build Slot -> Immediate Preview (no 0.1s race) -> ESC & Right-Click Cancel
	pc.set_money(self, 2000)
	pc.set_wood(self, 20)
	sig_bus.player_selected_units.emit({lvl.builder.get_instance_id(): lvl.builder}, Vector3.ZERO, 0)
	await process_frame
	var build_skill = null
	for sk in lvl.builder.skill_map.values():
		if common_util.is_flag_set(skill_meta_cls.SKILL_EFFECT_TYPE.BUILDING, sk.effect_type):
			build_skill = sk
			break
	_check(build_skill != null and is_instance_valid(build_skill.slot), "Builder must expose a building skill slot")

	var slot_center: Vector2 = build_skill.slot.get_global_transform_with_canvas() * (build_skill.slot.size * 0.5)
	var money_before_click: int = pc.money
	_push_click(slot_center, MOUSE_BUTTON_LEFT)
	await process_frame
	_check(build_skill.current_state == skill_cls.SKILL_STATE.Building_Indicate, "Real slot click enters Building_Indicate immediately")
	_check(ui.owns(build_skill, &"build") and is_instance_valid(tm.turret), "Preview ghost exists immediately without 0.1s gap")
	_check(not lvl.action_bar.layer.visible and main.building_key_indicator.visible, "ActionBar hidden and BuildingKeyIndicator visible")
	_check(pc.money == money_before_click, "Clicking build slot must not place tower or charge cost on same click")

	# Cancel via ESC
	_push_key(KEY_ESCAPE)
	await process_frame
	_check(ui.available() and build_skill.current_state == skill_cls.SKILL_STATE.Idle, "ESC must exit Building_Indicate to idle")
	_check(pc.player_status == pc.PLAYER_STATUS.DEFAULT and not main.building_key_indicator.visible, "ESC must reset player_status and key indicator")
	_check(lvl.action_bar.layer.visible and not is_instance_valid(tm.turret) and tm.skill_context == null, "ESC must restore ActionBar and clear TurretManager preview")

	# Re-enter build and cancel via battlefield Right-Click
	_push_click(slot_center, MOUSE_BUTTON_LEFT)
	await process_frame
	_check(ui.owns(build_skill, &"build") and is_instance_valid(tm.turret), "Can re-enter build after ESC cancel")
	_push_click(Vector2(540.0, 384.0), MOUSE_BUTTON_RIGHT)
	await process_frame
	_check(ui.available() and build_skill.current_state == skill_cls.SKILL_STATE.Idle and not is_instance_valid(tm.turret), "Battlefield right-click must cancel build cleanly")

	# 3. Normal placement + Shift continuous placement (single charge each, no null skill_context dereference)
	var build_cells: Array[Vector3i] = []
	for x in range(-12, 12):
		for z in range(-12, 12):
			var c := Vector3i(x, 0, z)
			if tm.placement_reason(c, build_skill.skill_meta_res.building_res) == "":
				var overlaps := false
				for existing in build_cells:
					if absi(existing.x - c.x) < 2 and absi(existing.z - c.z) < 2:
						overlaps = true
						break
				if not overlaps:
					build_cells.append(c)
			if build_cells.size() == 3:
				break
		if build_cells.size() == 3:
			break
	_check(build_cells.size() == 3, "Need 3 buildable cells")
	var price := int(build_skill.skill_meta_res.building_res.money_cost)
	var gold_start: int = pc.money

	# Normal single placement
	_push_click(slot_center, MOUSE_BUTTON_LEFT)
	await process_frame
	_check(tm.confirm_build(build_cells[0], false), "Normal single placement must succeed")
	await process_frame
	_check(pc.money == gold_start - price, "Normal placement charges once")
	_check(ui.available() and not is_instance_valid(tm.turret) and tm.skill_context == null, "Normal placement returns cleanly to idle")
	await build_skill.cool_down_timer.timeout

	# Shift continuous placement + cancel
	_push_click(slot_center, MOUSE_BUTTON_LEFT)
	await process_frame
	var first_ctx = tm.skill_context
	_check(tm.confirm_build(build_cells[1], true), "Shift placement #1 must succeed")
	_check(tm.skill_context == first_ctx and is_instance_valid(tm.turret) and ui.owns(build_skill, &"build"), "Shift keeps same preview context")
	await build_skill.cool_down_timer.timeout
	_check(tm.confirm_build(build_cells[2], true), "Shift placement #2 must succeed")
	_check(pc.money == gold_start - 3 * price, "Shift placements charge exact cost once each")
	_push_key(KEY_ESCAPE)
	await process_frame
	_check(ui.available() and not is_instance_valid(tm.turret), "Shift mode exits cleanly via ESC")

	# 4. Preemption Matrix: build -> panel -> transfer -> panel, plus queued reward & Settings suspend
	var merge_svc = load("res://System/item_system/item_merge_service.gd")
	main.item_system.backpack_items.append(merge_svc.generate_random_item(1))
	await build_skill.cool_down_timer.timeout
	_push_click(slot_center, MOUSE_BUTTON_LEFT)
	await process_frame
	_check(ui.owns(build_skill, &"build"), "Build active before preemption")

	# Queued blessing during build must NOT interrupt build and must preserve offer_queue
	lvl._campaign_coordinator.on_blessing_draft_requested(&"wave_clear", 3, 1)
	_check(not draft.visible and bctx.draft.offer_queue.size() == 1, "Queued blessing waits while build active")

	# Opening Forge preempts build cleanly
	lvl.forge_overlay.open_forge()
	await process_frame
	_check(ui.owns(lvl.forge_overlay, &"panel") and lvl.forge_overlay.visible, "Forge preempts build cleanly")
	_check(build_skill.current_state == skill_cls.SKILL_STATE.Idle and not is_instance_valid(tm.turret) and not main.building_key_indicator.visible, "Preempted build cleans all state")

	# Right-click card inside Forge via real GUI press+release -> enters transfer without same-frame cancel
	var card_panel: PanelContainer = lvl.forge_overlay._card_panels[0]
	var card_center: Vector2 = card_panel.get_global_transform_with_canvas() * (card_panel.size * 0.5)
	var tc = lvl.item_transfer_controller
	_push_click(card_center, MOUSE_BUTTON_RIGHT)
	await process_frame
	_check(ui.owns(tc, &"transfer") and tc.is_transferring() and not lvl.forge_overlay.visible, "Forge right-click starts transfer without same-frame cancel")

	# Settings suspend + resume during transfer
	var settings = lc.open_settings()
	_check(paused and ui.suspended and not tc._carry_icon.visible, "Settings suspends transfer")
	settings.toggle()
	await process_frame
	await process_frame
	_check(not paused and ui.owns(tc, &"transfer") and tc._carry_icon.visible, "Closing settings resumes transfer")

	# Opening Overview preempts transfer -> closing Overview via ESC drains queued draft!
	lvl.build_overview_hud.open_overview()
	await process_frame
	_check(ui.owns(lvl.build_overview_hud.panel, &"panel") and not tc.is_transferring(), "Overview preempts transfer")
	_push_key(KEY_ESCAPE)
	await process_frame
	await process_frame
	_check(ui.owns(draft, &"draft") and draft.visible and bctx.draft.offer_queue.is_empty(), "Queued draft opens automatically on idle")

	# Pick a target/equipment card -> draft_target hides backdrop & ESC assigns random target
	var t_tower = instance_from_id(tm.occupied[build_cells[0]])
	_check(is_instance_valid(t_tower), "Built tower exists for draft target")
	var ordinary = load("res://System/combat/ordinary_cards.gd").build()[0]
	bctx.draft.current_offer.assign([ordinary])
	draft._rebuild_cards([ordinary])
	draft._on_pick_card(ordinary)
	await process_frame
	_check(ui.owns(draft, &"draft_target") and not draft._backdrop.visible, "draft_target hides backdrop")
	_push_key(KEY_ESCAPE)
	await process_frame
	_check(ui.available() and not draft.visible, "draft_target ESC assigns random target and returns to idle")

	# Regression: bundle-less unit card (ordinary_instant_level) must not crash on fresh tower
	var instant_card = null
	for oc in load("res://System/combat/ordinary_cards.gd").build():
		if oc.card_id == &"ordinary_instant_level":
			instant_card = oc
			break
	_check(instant_card != null and instant_card.bundle == null, "Found bundle-less ordinary_instant_level card")
	bctx.draft.current_offer.assign([instant_card])
	_check(draft.open_draft(lvl, 1), "Open draft for ordinary_instant_level")
	draft._on_pick_card(instant_card)
	await process_frame
	_check(ui.owns(draft, &"draft_target"), "ordinary_instant_level enters draft_target")
	_push_key(KEY_ESCAPE)
	await process_frame
	_check(ui.available() and not draft.visible and bctx.unit_card_level(t_tower, "card:ordinary_instant_level") == 1, "Bundle-less ordinary_instant_level commits cleanly without crash (lv=1)")
	bctx.draft.current_offer.assign([instant_card])
	_check(bctx.draft.apply_card(instant_card, bctx, t_tower) and bctx.unit_card_level(t_tower, "card:ordinary_instant_level") == 2, "Second ordinary_instant_level increments level to 2")

	# 5. Talent Choose UI: ESC before commit, zero leaked _input, commit lock + completion
	sig_bus.player_selected_units.emit({lvl.builder.get_instance_id(): lvl.builder}, Vector3.ZERO, 0)
	await process_frame
	var empty_player_slot := lvl.action_bar.player_bar.get_child(0) as Control
	var pslot_center: Vector2 = empty_player_slot.get_global_transform_with_canvas() * (empty_player_slot.size * 0.5)
	_push_click(pslot_center, MOUSE_BUTTON_LEFT)
	await process_frame
	_check(ui.owns(lvl.ui.talent_choose, &"talent") and lvl.ui.talent_choose.visible, "Clicking empty talent slot opens TalentChoose")
	_push_key(KEY_ESCAPE)
	await process_frame
	_check(ui.available() and not lvl.ui.talent_choose.visible and pc.player_status == pc.PLAYER_STATUS.DEFAULT, "ESC cancels TalentChoose cleanly")

	# Verify clicking screen after ESC does NOT leak and select a talent
	var talent_card := lvl.ui.talent_choose.find_child("ChooseTalentBar", true, false) as Control
	var card_color_rect := talent_card.get_node("%ColorRect") as ColorRect
	var tc_center: Vector2 = card_color_rect.get_global_transform_with_canvas() * (card_color_rect.size * 0.5)
	_push_click(tc_center, MOUSE_BUTTON_LEFT)
	await process_frame
	_check(pc.player_talent_map.is_empty(), "No leaked input after TalentChoose ESC close")

	# Reopen (re-select builder since clicking empty ground cleared selection) and actually commit talent
	sig_bus.player_selected_units.emit({lvl.builder.get_instance_id(): lvl.builder}, Vector3.ZERO, 0)
	await process_frame
	empty_player_slot = lvl.action_bar.player_bar.get_child(0) as Control
	pslot_center = empty_player_slot.get_global_transform_with_canvas() * (empty_player_slot.size * 0.5)
	_push_click(pslot_center, MOUSE_BUTTON_LEFT)
	await process_frame
	await process_frame
	tc_center = card_color_rect.get_global_rect().get_center()
	_push_click(tc_center, MOUSE_BUTTON_LEFT)
	_check(lvl.ui.talent_choose.committing, "TalentChoose locks committing immediately")
	_push_key(KEY_ESCAPE)
	_check(ui.owns(lvl.ui.talent_choose, &"talent"), "ESC cannot abort committing talent animation")
	for _f in 40:
		if ui.available():
			break
		await create_timer(0.05).timeout
	_check(ui.available() and not lvl.ui.talent_choose.visible and not pc.player_talent_map.is_empty(), "Talent commit completes cleanly to idle")

	# 6. Stale Cool_Down timeout (same-skill and cross-skill) + mode_changed handoff + failed open_draft isolation
	var aim_skill = main.skill_system.grant_skill(lvl.builder, load("res://System/skill_system/resources/damage/storm_hammer.tres"))
	aim_skill.cooldown = 0.05
	aim_skill.change_state(skill_cls.SKILL_STATE.Cool_Down)
	var saved_build_cd := float(build_skill.cooldown)
	build_skill.cooldown = 0.05
	build_skill.change_state(skill_cls.SKILL_STATE.Cool_Down)
	build_skill.change_state(skill_cls.SKILL_STATE.Idle)
	build_skill.cooldown = saved_build_cd
	await process_frame
	slot_center = build_skill.slot.get_global_transform_with_canvas() * (build_skill.slot.size * 0.5)
	_push_click(slot_center, MOUSE_BUTTON_LEFT)
	await process_frame
	_check(ui.owns(build_skill, &"build"), "Build active while stale cooldown timers are pending")
	bctx.draft.current_offer.clear()
	_check(not draft.open_draft(lvl, 3) and bctx.draft.current_offer.is_empty(), "Failed open_draft while busy leaves current_offer unmutated")
	await create_timer(0.08).timeout
	_check(ui.owns(build_skill, &"build") and build_skill.current_state == skill_cls.SKILL_STATE.Building_Indicate, "Stale cooldown finish (same-skill & cross-skill) does not disrupt build")

	var mode_log: Array[Array] = []
	var log_cb := func(prev_m: StringName, next_m: StringName, owner_n: Node) -> void:
		mode_log.append([prev_m, next_m, owner_n])
	ui.mode_changed.connect(log_cb)
	lvl.forge_overlay.open_forge()
	ui.mode_changed.disconnect(log_cb)
	_check(mode_log.size() == 1 and mode_log[0][0] == &"build" and mode_log[0][1] == &"panel" and mode_log[0][2] == lvl.forge_overlay, "Atomic handoff emits single direct mode_changed without intermediate idle")
	_push_key(KEY_ESCAPE)
	await process_frame

	# 7. Selected tower death closes Material Picker & frees UI lock
	var t_hero1 = main.unit_system.create_unit(registry.get_tower(&"xuan_ming_array"), 0)
	var t_hero2 = main.unit_system.create_unit(registry.get_tower(&"tai_ji_stele"), 0)
	t_hero1.runtime.star_level = 2
	t_hero2.runtime.star_level = 2
	tm.add_child(t_hero1)
	tm.add_child(t_hero2)
	bctx.register_unit(t_hero1)
	bctx.register_unit(t_hero2)
	pc.refresh_selection_units({t_hero1.get_instance_id(): t_hero1}, Vector3.ZERO, 0)
	await process_frame
	_check(lvl._trigger_selected_fuse(), "Material picker opens")
	_check(ui.owns(lvl.material_picker, &"panel"), "Material picker holds panel lock")
	t_hero1.do_logical_death(&"test")
	await process_frame
	await process_frame
	_check(not lvl.material_picker.visible and ui.available(), "Tower death closes material picker and frees UI lock")

	# 8. Caster death during Building_Indicate recovers cleanly to idle
	var extra_builder = lvl.spawn_extra_builder()
	var extra_build = null
	for sk in extra_builder.skill_map.values():
		if common_util.is_flag_set(skill_meta_cls.SKILL_EFFECT_TYPE.BUILDING, sk.effect_type):
			extra_build = sk
			break
	extra_build.change_state(skill_cls.SKILL_STATE.Building_Indicate)
	await process_frame
	_check(ui.owns(extra_build, &"build"), "Extra builder entered Building_Indicate")
	extra_builder.do_logical_death(&"test")
	await process_frame
	await process_frame
	_check(ui.available() and pc.player_status == pc.PLAYER_STATUS.DEFAULT and not is_instance_valid(tm.turret), "Caster death recovers build state to idle")

	# 11. Turret scenes without exported turret_top resolve visual pivot & aim safely (regression for turret.gd:210)
	var turret_test_root := Node3D.new()
	root.add_child(turret_test_root)
	var enemy_stub := Node3D.new()
	enemy_stub.position = Vector3(5.0, 0.0, 5.0)
	turret_test_root.add_child(enemy_stub)
	for scene_path in ["res://Unit/turret/scenes/magician.tscn", "res://Unit/turret/scenes/wukong.tscn"]:
		var packed := load(scene_path) as PackedScene
		_check(packed != null, "Loaded turret scene: %s" % scene_path)
		if packed == null:
			continue
		var t_node := packed.instantiate()
		turret_test_root.add_child(t_node)
		await process_frame
		var top: Node3D = t_node._resolve_turret_top()
		_check(is_instance_valid(top) and t_node.turret_top == top, "Resolved turret_top for %s" % scene_path)
		_check(top != t_node.hud and not String(top.name).begins_with("RangeIndicator"), "Resolved visual turret_top (not HUD/indicator) for %s: %s" % [scene_path, str(top.name)])
		t_node.current_enemy = enemy_stub
		t_node.current_state = 2 # TurretState.AIMMING
		t_node.acquire_slerp_progress = 0.5
		t_node._aim_turret_top_toward(enemy_stub, 0.5, false)
		t_node._aim_turret_top_toward(enemy_stub, 1.0, true)
		enemy_stub.global_position = top.global_position
		t_node._aim_turret_top_toward(enemy_stub, 0.5, false)
		t_node._aim_turret_top_toward(enemy_stub, 1.0, true)
		enemy_stub.global_position = Vector3(5.0, 0.0, 5.0)
	turret_test_root.queue_free()
	await process_frame

	# Clean exit
	await lc.return_to_menu()
	_check(ui.available() and ui.scene_state == &"menu", "Return to menu leaves clean idle UI")
	main.queue_free()
	await process_frame
	await process_frame
	registry.clear_cache()

	print("UI_LIFECYCLE_MATRIX_ASSERTIONS: %d; failures=%d" % [_assertions, _failures])
	if _failures == 0:
		print("UI_LIFECYCLE_MATRIX_OK")
	quit(1 if _failures > 0 else 0)
