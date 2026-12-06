extends SceneTree

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var registry = load("res://System/combat/content_registry.gd")
	var sig_bus = root.get_node("SignalBus")

	var main = (load("res://main.tscn") as PackedScene).instantiate()
	root.size = Vector2i(1080, 768)
	root.add_child(main)
	for _f in 8:
		await process_frame

	var lc = main.level_controller
	lc.save_service.create_or_reset_slot(1, "窗口修复验收档")

	# Bug #7: Main Menu has no duplicate Stage 1 button & SaveAndStagePanel sits cleanly on the right
	var idx_scene = lc._cur_scene
	assert(is_instance_valid(idx_scene))
	var save_panel = idx_scene.find_child("SaveAndStagePanel", true, false)
	assert(is_instance_valid(save_panel))
	var vp_size: Vector2 = save_panel.get_viewport_rect().size
	assert(save_panel.get_global_rect().position.x >= vp_size.x * 0.45)
	var stage1_matches := 0
	for b in idx_scene.find_children("*", "Button", true, false):
		if b.name == "Campaign20Button":
			stage1_matches += 1
	assert(stage1_matches == 1)

	# Enter Stage 1 campaign
	var camp_lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(camp_lvl))
	for _f in 15:
		await process_frame

	# Bug #1 (Blocker): Opening blessing open -> NO auto-start, wave 0/20, zero enemies, start_next_wave blocked!
	var wm = camp_lvl.wave_manager
	assert(wm.manual_waves == true and wm.use_population_cap_mode == true)
	assert(wm.wave_resources.size() == 40)
	assert(wm.cur_wave_index == 0)
	assert(wm.live_enemies.is_empty())
	var wave_lbl = camp_lvl.ui.find_child("WaveLabel", true, false)
	assert(is_instance_valid(wave_lbl) and wave_lbl.text == "Wave: 0/40")
	assert(camp_lvl.draft_overlay.visible == true)
	assert(camp_lvl.campaign_start_wave_button.disabled == true)
	assert(not wm.start_next_wave())
	var draft_rect: Rect2 = camp_lvl.draft_overlay.get_global_rect()
	var draft_vp: Vector2 = camp_lvl.draft_overlay.get_viewport_rect().size
	assert(draft_rect.size.y <= 460.0 and draft_rect.end.y <= draft_vp.y + 1.0)
	for pb in camp_lvl.draft_overlay.find_children("PickCardButton*", "Button", true, false):
		var pr: Rect2 = pb.get_global_rect()
		assert(pr.position.y >= 0.0 and pr.end.y <= draft_vp.y + 1.0)

	# Pick opening blessing -> wait 15 more frames WITHOUT pressing Start Wave -> STILL wave 0, zero enemies!
	camp_lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
	assert(not camp_lvl.combat_context.draft.current_offer.is_empty())
	camp_lvl.draft_overlay._on_pick_card(camp_lvl.combat_context.draft.current_offer[0])
	for _f in 15:
		await process_frame
	assert(not camp_lvl.draft_overlay.visible)
	assert(not camp_lvl.campaign_start_wave_button.disabled)
	assert(wm.cur_wave_index == 0 and wm.live_enemies.is_empty())

	# Bug #2 (Blocker): Formal campaign towers use TARGETED (1) / GROUND (1) / BUILDING (4), open Building_Indicate preview, and do NOT deduct money on click!
	main.player_controller.set_money(self, 500)
	var xm_skill = camp_lvl.builder.skill_map.get("xuan_ming_array")
	var zx_skill = camp_lvl.builder.skill_map.get("zhu_xian_crossbow")
	assert(xm_skill != null and zx_skill != null)
	assert(xm_skill.release_type == 1 and xm_skill.target_type == 1 and xm_skill.effect_type == 4)
	assert(xm_skill.skill_meta_res.building_scene != null)
	assert(not xm_skill.icon_path.is_empty() and ResourceLoader.exists(xm_skill.icon_path))
	assert(not zx_skill.icon_path.is_empty() and ResourceLoader.exists(zx_skill.icon_path))

	sig_bus.player_selected_units.emit({camp_lvl.builder.get_instance_id(): camp_lvl.builder}, Vector3.ZERO, 0)
	await process_frame
	# Bug #5 (High): Selecting JingweiBuilder must NOT open TurretEvolutionBar!
	assert(camp_lvl.evolution_bar.visible == false)

	var money_before_click: int = main.player_controller.money
	var sbc = camp_lvl.action_bar.skill_bar_comp
	if not is_instance_valid(xm_skill.slot) and is_instance_valid(sbc) and sbc._skills.size() > sbc.PAGE_SIZE:
		var page_count := ceili(float(sbc._skills.size()) / float(sbc.PAGE_SIZE))
		for _p in page_count:
			if is_instance_valid(xm_skill.slot):
				break
			sbc._change_page(1)
			await process_frame
	assert(is_instance_valid(xm_skill.slot))
	xm_skill.slot.slot_clicked.emit(xm_skill.slot)
	await process_frame
	assert(xm_skill.current_state == xm_skill.SKILL_STATE.Building_Indicate)
	assert(main.player_controller.money == money_before_click)
	xm_skill.change_state(xm_skill.SKILL_STATE.Idle)
	await process_frame

	# Bug #3 (Blocker): RoguelikeForgeOverlay opens completely inside the viewport!
	camp_lvl.forge_overlay.open_forge()
	for _f in 3:
		await process_frame
	assert(camp_lvl.forge_overlay.visible == true)
	var forge_rect: Rect2 = camp_lvl.forge_overlay.get_global_rect()
	var forge_vp: Vector2 = camp_lvl.forge_overlay.get_viewport_rect().size
	assert(forge_rect.position.x >= 0.0 and forge_rect.position.y >= 0.0)
	assert(forge_rect.end.x <= forge_vp.x + 1.0 and forge_rect.end.y <= forge_vp.y + 1.0)
	var close_btn = camp_lvl.forge_overlay.find_child("CloseForgeButton", true, false)
	assert(is_instance_valid(close_btn))
	var close_center: Vector2 = close_btn.get_global_rect().get_center()
	assert(close_center.y > 0.0 and close_center.y < forge_vp.y)
	camp_lvl.forge_overlay.close_forge()

	# Bug #8 (Medium): PopulationHud cleared of top-left avatar & MessageBar wraps
	assert(camp_lvl.population_hud.get_global_rect().position.x >= 170.0)
	assert(main.message_bar.msg.autowrap_mode == TextServer.AUTOWRAP_WORD_SMART)

	# Bug #5 & #6: Selecting built tower opens EvolutionBar cleanly above ActionBar,
	# and Fusion Material Picker filters strictly by recipe!
	var towers: Dictionary = registry.get_towers()
	var t_xm = main.unit_system.create_unit(towers[&"xuan_ming_array"], 0)
	var t_tj = main.unit_system.create_unit(towers[&"tai_ji_stele"], 0)
	var t_hy = main.unit_system.create_unit(towers[&"hun_yuan_magic"], 0)
	t_xm.runtime.star_level = 2
	t_tj.runtime.star_level = 2
	t_hy.runtime.star_level = 2
	camp_lvl.turret_manager.add_child(t_xm)
	camp_lvl.turret_manager.add_child(t_tj)
	camp_lvl.turret_manager.add_child(t_hy)
	camp_lvl.combat_context.register_unit(t_xm)
	camp_lvl.combat_context.register_unit(t_tj)
	camp_lvl.combat_context.register_unit(t_hy)

	sig_bus.player_selected_units.emit({t_xm.get_instance_id(): t_xm}, Vector3.ZERO, 0)
	await process_frame
	assert(camp_lvl.evolution_bar.visible == true)
	var ev_panel = camp_lvl._evolution_hud.evolution_panel
	var ev_rect: Rect2 = ev_panel.get_global_rect()
	var wave_pill = camp_lvl.ui.find_child("WavePill", true, false)
	var wave_panel = camp_lvl.ui.find_child("WavePanel", true, false)
	var money_lbl = camp_lvl.ui.find_child("MoneyLabel", true, false)
	var forge_btn = camp_lvl.find_child("ForgeToggleButton", true, false)
	var msg_lbl = main.message_bar.find_child("Msg", true, false)
	var action_bar_panel = camp_lvl.action_bar.find_child("Container", true, false)
	assert(is_instance_valid(wave_pill) and not ev_rect.intersects(wave_pill.get_global_rect()))
	assert(is_instance_valid(wave_panel) and not ev_rect.intersects(wave_panel.get_global_rect()))
	assert(is_instance_valid(money_lbl) and not ev_rect.intersects(money_lbl.get_global_rect()))
	assert(is_instance_valid(forge_btn) and not ev_rect.intersects(forge_btn.get_global_rect()))
	assert(is_instance_valid(msg_lbl) and not ev_rect.intersects(msg_lbl.get_global_rect()))
	assert(is_instance_valid(action_bar_panel) and not ev_rect.intersects(action_bar_panel.get_global_rect()))
	assert(not ev_rect.intersects(camp_lvl.campaign_start_wave_button.get_global_rect()))
	assert(not ev_rect.intersects(camp_lvl.population_hud.get_global_rect()))
	assert(ev_rect.position.y >= 400.0 and ev_rect.end.y <= action_bar_panel.get_global_rect().position.y + 1.0)

	assert(camp_lvl._trigger_selected_fuse())
	await process_frame
	# Must auto-select anhei_prison and ONLY list compatible tai_ji_stele (NOT hun_yuan_magic!)
	assert(camp_lvl._picker_candidates.size() == 1)
	assert(camp_lvl._picker_candidates[0] == t_tj)
	assert(not (t_hy in camp_lvl._picker_candidates))
	var picker_rect: Rect2 = camp_lvl.material_picker.get_global_rect()
	var picker_vp: Vector2 = camp_lvl.material_picker.get_viewport_rect().size
	assert(picker_rect.position.x >= 0.0 and picker_rect.position.y >= 0.0)
	assert(picker_rect.size.y <= 360.0 and picker_rect.end.x <= picker_vp.x + 1.0 and picker_rect.end.y <= picker_vp.y + 1.0)
	assert(not picker_rect.intersects(ev_rect))
	assert(not picker_rect.intersects(wave_pill.get_global_rect()))
	assert(camp_lvl.confirm_material_picker(0, &"anhei_prison"))
	assert(t_xm.clazz.title == "暗黑狱锁塔")

	# Bug #4 (High): Failure settlement -> Restart button keeps campaign_active == true, stage_id == 1, 20 waves!
	lc.finish_battle(false)
	for _f in 4:
		await process_frame
	var go_screen = lc._cur_scene
	assert(is_instance_valid(go_screen) and go_screen.has_method(&"_on_restart_pressed"))
	go_screen.call(&"_on_restart_pressed")
	for _f in 12:
		await process_frame
	assert(lc.campaign_active == true)
	assert(lc.current_stage_id == 1)
	assert(lc.current_campaign_id == &"stage_01_campaign_20")
	var restarted_lvl = lc._cur_scene
	assert(is_instance_valid(restarted_lvl) and restarted_lvl.wave_manager.wave_resources.size() == 40)
	assert(restarted_lvl.wave_manager.cur_wave_index == 0 and restarted_lvl.wave_manager.live_enemies.is_empty())
	assert(restarted_lvl.draft_overlay.visible == true)

	# Clean exit to verify zero leaks
	lc.return_to_menu("index")
	for _f in 8:
		await process_frame
	main.queue_free()
	for _f in 6:
		await process_frame
	registry.clear_cache()

	print("WINDOW_PLAYTEST_FIXES_OK")
	quit(0)
