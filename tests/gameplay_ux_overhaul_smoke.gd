extends SceneTree

func _init() -> void:
	call_deferred(&"_run")


func _run() -> void:
	root.size = Vector2i(1080, 768)
	var main_scene := load("res://Main.tscn") as PackedScene
	var main_node := main_scene.instantiate()
	root.add_child(main_node)
	for _i in 4:
		await process_frame

	var sos := root.get_node_or_null(^"SOS")
	var sys_util := root.get_node_or_null(^"SystemUtil")
	var sig_bus := root.get_node_or_null(^"SignalBus")
	var registry := load("res://System/combat/content_registry.gd")
	var validator := load("res://System/combat/content_validator.gd")
	var fmt := load("res://System/item_system/item_description_formatter.gd")
	var merge_svc := load("res://System/item_system/item_merge_service.gd")
	var rts_picker := load("res://Scripts/utils/RTSPicker.gd")

	var scan_diag = validator.scan_project(["res://Content"])
	assert(scan_diag.is_ok(), "ContentValidator failed")
	assert(registry.get_blessings().size() == 48, "Expected 48 formal blessings")

	var lc = sos.main.level_controller
	lc.save_service.create_or_reset_slot(2, "UX总览回归档")
	var lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(lvl))
	for _i in 6:
		await process_frame

	var wm = lvl.wave_manager
	var bctx = lvl.combat_context
	var item_sys = sys_util.item_system
	var pc = sos.main.player_controller

	# ---------------------------------------------------------
	# WP-1: Auto-Wave Progression & Pause During Draft
	# ---------------------------------------------------------
	assert(wm.auto_start_waves == true, "Campaign should enable auto_start_waves")
	assert(lvl.draft_overlay.visible == true, "Opening blessing must be open")
	assert(wm.cur_wave_index == 0, "Should stay at wave 0 before opening pick")
	assert(wm.auto_wave_countdown < 0.0, "Countdown must not run before opening pick")

	# Pick opening blessing
	var opening_cards: Array = bctx.draft.current_offer
	assert(not opening_cards.is_empty(), "Opening offer must be populated")
	assert(bctx.draft.apply_card(opening_cards[0], bctx, lvl.builder, lvl.builder), "Opening pick failed")
	lvl.draft_overlay.close_draft()
	for _i in 3:
		await process_frame

	assert(wm.ready_for_wave == true, "Wave 1 must be ready after opening pick")
	assert(wm.auto_wave_countdown > 0.0, "Opening auto-wave countdown must start")

	# Pause check while draft_overlay is visible
	lvl.draft_overlay.visible = true
	var paused_cd: float = wm.auto_wave_countdown
	wm._process(1.0)
	assert(is_equal_approx(wm.auto_wave_countdown, paused_cd), "Countdown must pause when draft_overlay is visible")
	lvl.draft_overlay.visible = false

	# Tick countdown down to auto-start Wave 1
	wm.auto_wave_countdown = 0.05
	wm._process(0.1)
	for _i in 10:
		await process_frame
	assert(wm.cur_wave_index >= 1, "Wave 1 must auto-start without clicking")
	# Simulate Wave 1 spawner finishing while mid-battle draft is open -> seamless 0.0s Wave 2 start
	lvl.draft_overlay.visible = true
	if is_instance_valid(wm.cur_wave_spawner) and not wm.cur_wave_spawner.finished:
		wm.cur_wave_spawner.finished = true
		wm.cur_wave_spawner.spawning_finished.emit()
	for _i in 6:
		await process_frame
	assert(wm.cur_wave_index >= 2, "Wave 2 must start seamlessly at 0.0s even while mid-battle draft_overlay is visible")
	lvl.draft_overlay.visible = false

	# ---------------------------------------------------------
	# WP-5: Differentiated Item Slots (0~3) & Blessing Unlock
	# ---------------------------------------------------------
	var t_crossbow = _spawn_test_turret(lvl, sys_util, registry.get_tower(&"zhu_xian_crossbow"), Vector3(16.0, 0.165, 2.0))
	var t_stele = _spawn_test_turret(lvl, sys_util, registry.get_tower(&"tai_ji_stele"), Vector3(19.0, 0.165, 2.0))
	var t_shrine = _spawn_test_turret(lvl, sys_util, registry.get_tower(&"ju_bao_shrine"), Vector3(22.0, 0.165, 2.0))
	for _i in 3:
		await process_frame

	assert(t_crossbow.runtime.get_unlocked_item_slots() == 1 and t_crossbow.runtime.get_max_item_slots() == 3)
	assert(t_stele.runtime.get_unlocked_item_slots() == 0 and t_stele.runtime.get_max_item_slots() == 2)
	assert(t_shrine.runtime.get_unlocked_item_slots() == 0 and t_shrine.runtime.get_max_item_slots() == 1)

	var test_item_a = merge_svc.generate_random_item(1)
	test_item_a.code = "ux_test_a"
	test_item_a.title = "玄铁重弩箭"
	assert(item_sys.can_grant_item(t_stele, test_item_a) == false, "0-slot stele must reject item")
	assert(item_sys.can_grant_item(t_shrine, test_item_a) == false, "0-slot shrine must reject item")
	assert(item_sys.grant_item(t_crossbow, test_item_a) != null, "1-slot crossbow must accept 1st item")

	var test_item_b = merge_svc.generate_random_item(2)
	test_item_b.code = "ux_test_b"
	test_item_b.title = "太极破阵玉佩"
	assert(item_sys.can_grant_item(t_crossbow, test_item_b) == false, "1-slot crossbow at 1★ must reject 2nd item")

	# Star-up unlocks 2nd and 3rd slot on crossbow
	pc.set_money(self, 5000)
	assert(t_crossbow.request_star_up())
	assert(t_crossbow.runtime.get_unlocked_item_slots() == 2, "2★ crossbow must have 2 slots")
	assert(t_crossbow.request_star_up())
	assert(t_crossbow.runtime.get_unlocked_item_slots() == 3, "3★ crossbow must have 3 slots")

	# Global slot expand blessing (houtu_slot_expand)
	var c_houtu = registry.get_blessing(&"houtu_slot_expand")
	assert(c_houtu != null)
	assert(bctx.draft.apply_card(c_houtu, bctx, null, lvl.builder, true), "houtu_slot_expand apply failed")
	assert(t_stele.runtime.get_unlocked_item_slots() == 1, "houtu_slot_expand must unlock 1 slot on stele")
	assert(t_shrine.runtime.get_unlocked_item_slots() == 1, "houtu_slot_expand must unlock 1 slot on shrine")

	# Target unit full-slot blessing (zhaogongming_slot_forge)
	var t_crossbow2 = _spawn_test_turret(lvl, sys_util, registry.get_tower(&"zhu_xian_crossbow"), Vector3(16.0, 0.165, -2.0))
	await process_frame
	var c_zgm = registry.get_blessing(&"zhaogongming_slot_forge")
	assert(c_zgm != null)
	assert(bctx.draft.apply_card(c_zgm, bctx, t_crossbow2, lvl.builder, true), "zhaogongming_slot_forge apply failed")
	assert(t_crossbow2.runtime.get_unlocked_item_slots() == 3, "zhaogongming_slot_forge must unlock all 3 slots")

	# ---------------------------------------------------------
	# WP-2: ItemDescriptionFormatter & ItemNameBadge
	# ---------------------------------------------------------
	var purple_item = merge_svc.generate_random_item(4)
	purple_item.code = "ux_purple_1"
	purple_item.title = "九霄紫电神符"
	var bb := fmt.format_item_bbcode(purple_item) as String
	assert(bb.contains("【基础属性】") and bb.contains("【特效与词条】") and bb.contains("【合成与分解】"))
	assert(bb.contains("130 粉尘"), "Purple item salvage dust should be 130")
	assert(bb.contains("粉尘") or bb.contains("尘"), "Purple item should show legendary recipe dust cost")
	assert(fmt.get_short_name(purple_item, 5).length() <= 5)

	# Select t_crossbow and check ActionBar ItemNameBadge
	pc.refresh_selection_units({t_crossbow.get_instance_id(): t_crossbow}, Vector3.ZERO, pc.PLAYER_STATUS.DEFAULT)
	await process_frame
	var item_bar = lvl.action_bar.find_child("ItemBar", true, false)
	assert(is_instance_valid(item_bar))
	var first_slot = item_bar.get_child(0)
	var badge = first_slot.get_node_or_null("ItemNameBadge")
	assert(is_instance_valid(badge) and badge.visible and badge.text == "玄铁重弩箭", "ItemNameBadge must show equipped item name")

	# ---------------------------------------------------------
	# WP-3: PlayerBuildOverviewHud
	# ---------------------------------------------------------
	var overview_hud = lvl.build_overview_hud
	assert(is_instance_valid(overview_hud))
	overview_hud.open_overview()
	await process_frame
	assert(overview_hud.panel.visible == true)
	var rtl_text: String = overview_hud._rich_text.text
	assert(rtl_text.contains("五神系共鸣进度") and rtl_text.contains("已持有神明祝福") and rtl_text.contains("玩家天赋"))
	assert(rtl_text.contains("后土载物"), "Overview must list applied blessings")
	var vp_rect := Rect2(Vector2.ZERO, Vector2(1080.0, 768.0))
	assert(vp_rect.encloses(overview_hud.panel.get_rect()), "Overview panel must fit inside 1080x768")
	overview_hud.close_overview()

	# Check top-right buttons don't overlap each other
	var forge_btn = lvl._evolution_hud.get_parent().find_child("ForgeToggleButton", true, false)
	var wave_btn = lvl.campaign_start_wave_button
	var build_btn = overview_hud.toggle_button
	assert(is_instance_valid(forge_btn) and is_instance_valid(wave_btn) and is_instance_valid(build_btn))
	assert(not forge_btn.get_rect().intersects(wave_btn.get_rect()), "Forge & Wave buttons must not overlap")
	assert(not wave_btn.get_rect().intersects(build_btn.get_rect()), "Wave & BuildOverview buttons must not overlap")

	# ---------------------------------------------------------
	# WP-4: WarehouseTower, Grid Forge, Auto-Merge, RTS Item Transfer
	# ---------------------------------------------------------
	assert(is_instance_valid(lvl.warehouse_tower), "WarehouseTower must be spawned on map")
	assert(rts_picker.is_selectable(lvl.warehouse_tower), "WarehouseTower must be RTSPicker selectable")
	pc.refresh_selection_units({}, Vector3.ZERO, pc.PLAYER_STATUS.DEFAULT)
	await process_frame
	var cam: Camera3D = lvl.get_node("RayPickerCamera")
	var wh_screen: Vector2 = cam.unproject_position(lvl.warehouse_tower.get_selection_aabb().get_center())
	pc.update_hover_state(wh_screen)
	assert(pc._current_hovered_target == lvl.warehouse_tower, "Hovering WarehouseTower must target it")
	var wh_press := InputEventMouseButton.new()
	wh_press.button_index = MOUSE_BUTTON_LEFT
	wh_press.pressed = true
	wh_press.position = wh_screen
	pc.selection_box._unhandled_input(wh_press)
	var wh_release := InputEventMouseButton.new()
	wh_release.button_index = MOUSE_BUTTON_LEFT
	wh_release.pressed = false
	wh_release.position = wh_screen
	pc.selection_box._input(wh_release)
	await process_frame
	assert(lvl.forge_overlay.visible == true, "Real SelectionBox left-click on WarehouseTower must open forge_overlay")

	# Drag box-selection across WarehouseTower must NOT open forge_overlay
	lvl.forge_overlay.close_forge()
	await process_frame
	var drag_press := InputEventMouseButton.new()
	drag_press.button_index = MOUSE_BUTTON_LEFT
	drag_press.pressed = true
	drag_press.position = wh_screen - Vector2(30.0, 30.0)
	pc.selection_box._unhandled_input(drag_press)
	var drag_motion := InputEventMouseMotion.new()
	drag_motion.button_mask = MOUSE_BUTTON_MASK_LEFT
	drag_motion.position = wh_screen + Vector2(30.0, 30.0)
	pc.selection_box._input(drag_motion)
	var drag_release := InputEventMouseButton.new()
	drag_release.button_index = MOUSE_BUTTON_LEFT
	drag_release.pressed = false
	drag_release.position = wh_screen + Vector2(30.0, 30.0)
	pc.selection_box._input(drag_release)
	await process_frame
	assert(lvl.forge_overlay.visible == false, "Drag box-selection over WarehouseTower must not open forge_overlay")
	lvl.forge_overlay.open_forge()

	# Auto-merge 9 white -> 3 green -> 1 blue
	item_sys.backpack_items.clear()
	for idx in 9:
		var w = merge_svc.generate_random_item(0)
		w.code = "w_%d" % idx
		w.title = "白胚%d" % idx
		item_sys.backpack_items.append(w)
	var merged_cnt: int = lvl.forge_overlay.action_auto_merge_all()
	assert(merged_cnt >= 3, "9 white -> 3 green -> 1+ blue/higher should perform >=3 merges, got %d" % merged_cnt)
	assert(item_sys.backpack_items.size() >= 1 and item_sys.backpack_items.size() <= 3, "Expected 1..3 merged items left")
	var max_tier := 0
	for bi in item_sys.backpack_items:
		max_tier = maxi(max_tier, int(bi.rarity_tier))
	assert(max_tier >= 2, "Expected at least blue+ item after auto-merge")

	# Shift multi-select + merge selected
	item_sys.backpack_items.clear()
	for idx in 3:
		var g = merge_svc.generate_random_item(1)
		g.code = "g_%d" % idx
		g.title = "绿胚%d" % idx
		item_sys.backpack_items.append(g)
	lvl.forge_overlay.refresh()
	lvl.forge_overlay.select_indices([0, 1, 2])
	assert(lvl.forge_overlay.action_merge_selected() == true, "merge_selected must merge 3 selected green items")
	assert(item_sys.backpack_items.size() == 1 and item_sys.backpack_items[0].rarity_tier >= 2)

	# ItemTransferController: backpack -> unit, unit -> ground chest -> pickup, unit -> warehouse, cancel
	var tc = lvl.item_transfer_controller
	assert(is_instance_valid(tc))
	var bp_before: int = item_sys.backpack_items.size()
	assert(tc.begin_transfer_from_backpack(0) == true)
	assert(tc.is_transferring() == true)
	# Cancel leaves backpack intact
	tc.cancel_transfer()
	assert(not tc.is_transferring() and item_sys.backpack_items.size() == bp_before)

	# Transfer backpack -> t_crossbow
	assert(tc.begin_transfer_from_backpack(0) == true)
	assert(tc.complete_transfer_to_unit(t_crossbow) == true)
	assert(item_sys.backpack_items.size() == bp_before - 1)
	assert(t_crossbow.item_map.size() == 2)

	# Transfer from unit -> ground chest -> pick up back to t_crossbow2
	var eq_item = t_crossbow.item_map["ux_test_a"]
	assert(tc.begin_transfer_from_unit(t_crossbow, eq_item) == true)
	assert(tc.complete_transfer_to_ground(Vector3(14.0, 0.165, 0.0)) == true)
	await process_frame
	assert(not t_crossbow.item_map.has("ux_test_a"), "Item must be removed from source unit when dropped")
	var chests := get_nodes_in_group("treasure_chests")
	assert(not chests.is_empty(), "Ground drop must spawn TreasureChest")
	var dropped_chest = null
	for c in chests:
		if c.get(&"item_resource") == test_item_a:
			dropped_chest = c
			break
	assert(is_instance_valid(dropped_chest), "Ground drop must spawn TreasureChest with item_resource")
	var picked = item_sys.pick_up(t_crossbow2, dropped_chest)
	assert(picked != null, "Picking up dropped TreasureChest must equip item")
	assert(t_crossbow2.item_map.has("ux_test_a"), "Expected ux_test_a in item_map, got: %s" % str(t_crossbow2.item_map.keys()))

	# Transfer from unit -> warehouse returns to backpack
	var eq_item2 = t_crossbow2.item_map["ux_test_a"]
	var bp_cnt: int = int(item_sys.backpack_items.size())
	assert(tc.begin_transfer_from_unit(t_crossbow2, eq_item2) == true)
	assert(tc.complete_transfer_to_warehouse() == true)
	await process_frame
	assert(not t_crossbow2.item_map.has("ux_test_a"))
	assert(item_sys.backpack_items.size() == bp_cnt + 1, "Returning to warehouse must place item back in backpack")

	# Clean shutdown
	main_node.queue_free()
	await process_frame
	await process_frame
	registry.clear_cache()
	print("GAMEPLAY_UX_OVERHAUL_OK")
	quit(0)


func _spawn_test_turret(lvl, sys_util, t_res, pos: Vector3):
	var t = sys_util.unit_system.create_unit(t_res, 0)
	lvl.turret_manager.add_child(t)
	t.global_position = pos
	t.player_group = 0
	t.player_owner_idx = 0
	t.change_state(t.TurretState.IDLE)
	lvl.combat_context.register_unit(t)
	return t
