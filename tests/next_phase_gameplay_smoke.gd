extends SceneTree

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	root.size = Vector2i(1080, 768)
	var validator = load("res://System/combat/content_validator.gd")
	var registry = load("res://System/combat/content_registry.gd")
	var camp_cls = load("res://System/combat/campaign_definition.gd")
	var leg_cls = load("res://System/item_system/domain/legendary_item_recipe.gd")
	var merge_svc = load("res://System/item_system/item_merge_service.gd")

	# 1. Full Content/ scan must pass (including all 21 new Stage 2 assets -> 88 .tres total)
	registry.clear_cache()
	var scan_diag = validator.scan_project(["res://Content"])
	if not scan_diag.is_ok():
		for err in scan_diag.errors:
			print("SCAN_ERR: ", err)
	assert(scan_diag.is_ok())

	var campaigns: Dictionary = registry.get_campaigns()
	assert(campaigns.has(&"stage_01_campaign_20") and campaigns.has(&"stage_02_embers_20"))
	var s2_def: Resource = registry.get_campaign(&"stage_02_embers_20")
	assert(int(s2_def.get(&"stage_id")) == 2 and int(s2_def.get(&"max_population")) == 45)
	assert((s2_def.get(&"waves") as Array).size() == 20)

	# Invalid max_population & unknown first_clear_unlock_towers must be blocked
	var bad_pop: Resource = s2_def.duplicate(true)
	bad_pop.set(&"campaign_id", &"bad_pop_camp")
	bad_pop.set(&"stage_id", 98)
	bad_pop.set(&"max_population", 0)
	var bad_pop_diag = registry.register_campaign(bad_pop, "res://Content/bad_pop.tres")
	assert(not bad_pop_diag.is_ok())

	var bad_unlock: Resource = s2_def.duplicate(true)
	bad_unlock.set(&"campaign_id", &"bad_unlock_camp")
	bad_unlock.set(&"stage_id", 99)
	bad_unlock.get(&"first_clear_unlock_towers").assign([&"non_existent_tower_id"])
	var bad_unlock_diag = registry.register_campaign(bad_unlock, "res://Content/bad_unlock.tres")
	assert(not bad_unlock_diag.is_ok())

	# 2. Launch Main at 1080x768, reset slot 3, verify declarative Stage 1 -> Stage 2 unlock
	var main = (load("res://Main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	for _f in 8:
		await process_frame
	var lc = main.level_controller
	lc.save_service.create_or_reset_slot(3, "下阶段玩法验收档")
	var idx_scene = lc._cur_scene
	idx_scene.call(&"_refresh_save_panel")
	var stage2_btn = idx_scene.find_child("Stage2Button", true, false)
	assert(is_instance_valid(stage2_btn) and stage2_btn.disabled == true)
	assert(lc.start_campaign_20(2) == null)

	var s1_rewards: Dictionary = lc.save_service.record_stage_clear(1, 120)
	assert(s1_rewards.get("saved", false) == true)
	assert(lc.save_service.is_stage_unlocked(2))
	assert(lc.save_service.is_tower_unlocked("hun_yuan_magic"))
	assert(lc.save_service.is_tower_unlocked("shen_jiang_general"))
	assert(lc.save_service.is_tower_unlocked("you_ming_lich"))
	idx_scene.call(&"_refresh_save_panel")
	assert(stage2_btn.disabled == false)

	# 3. Enter Stage 2 (stage_02_embers_20) & verify 20 waves + max_population=45 + Forge dynamic hint
	var s2_lvl = lc.start_campaign(&"stage_02_embers_20")
	assert(is_instance_valid(s2_lvl))
	for _f in 8:
		await process_frame
	assert(lc.current_stage_id == 2 and lc.current_campaign_id == &"stage_02_embers_20")
	assert(s2_lvl.wave_manager.wave_resources.size() == 20)
	assert(s2_lvl.wave_manager.wave_resources[0].level_code == "campaign2_w01")
	assert(s2_lvl.wave_manager.max_population == 45)
	assert(s2_lvl.population_hud._pop_label.text == "全屏人口: 0 / 45")

	# Forge dynamic empty-selection hint
	var ext_leg = leg_cls.new()
	ext_leg.recipe_id = &"np_test_60_recipe"
	ext_leg.title = "六十尘测试橙装"
	ext_leg.desc = "测试动态文案"
	ext_leg.required_material_rarity = merge_svc.RarityTier.PURPLE
	ext_leg.dust_cost = 60
	assert(registry.register_legendary_item_recipe(ext_leg, "res://Content/np_test_60.tres").is_ok())
	s2_lvl.forge_overlay._legendary_recipe.add_item("六十尘测试橙装", s2_lvl.forge_overlay._legendary_recipe.item_count)
	var new_idx: int = s2_lvl.forge_overlay._legendary_recipe.item_count - 1
	s2_lvl.forge_overlay._legendary_recipe.set_item_metadata(new_idx, &"np_test_60_recipe")
	s2_lvl.forge_overlay._legendary_recipe.select(new_idx)
	s2_lvl.forge_overlay._update_item_detail()
	assert("60尘" in s2_lvl.forge_overlay._detail_label.text)

	# 4. Verify declarative loop_enemy_path (both true and false)
	var enemy_res = s2_lvl.wave_manager.wave_resources[0].enemy_spawner_resource[0].enemy_resource
	s2_lvl.wave_manager.loop_enemy_path = true
	s2_lvl.population_hud.set_loop_mode(true)
	assert("循环" in s2_lvl.population_hud._pop_label.text)
	var loop_enemy = main.unit_system.create_unit(enemy_res, 1)
	s2_lvl.wave_manager.get_node("%Path3D").add_child(loop_enemy)
	s2_lvl.wave_manager.register_enemy(loop_enemy, 1)
	assert(loop_enemy.has_meta(&"loop_path") and bool(loop_enemy.get_meta(&"loop_path")) == true)
	var base_node = s2_lvl.get_node("Base")
	base_node.life = 10
	base_node.current_life = 10
	var life_before: float = base_node.current_life
	loop_enemy.progress = 12.0
	loop_enemy._on_path_reached_end(1.0)
	assert(is_equal_approx(loop_enemy.progress, 0.0) and loop_enemy.is_alive())
	assert(is_equal_approx(base_node.current_life, life_before))
	assert(s2_lvl.wave_manager.live_enemies.has(loop_enemy.get_instance_id()))

	s2_lvl.wave_manager.loop_enemy_path = false
	var leak_enemy = main.unit_system.create_unit(enemy_res, 1)
	s2_lvl.wave_manager.get_node("%Path3D").add_child(leak_enemy)
	s2_lvl.wave_manager.register_enemy(leak_enemy, 1)
	assert(not leak_enemy.has_meta(&"loop_path"))
	var leak_box := [0]
	var leak_rule = load("res://System/combat/trigger_rule_definition.gd").new()
	leak_rule.rule_id = &"test_leak_rule"
	leak_rule.event_name = &"on_enemy_leaked"
	leak_rule.scope = 2
	var leak_cb := func(_p): leak_box[0] += 1
	s2_lvl.combat_context.rules.register_rule(leak_rule, null, "test_leak", leak_cb)
	leak_enemy._on_path_reached_end(1.0)
	s2_lvl.combat_context.triggers.advance()
	assert(base_node.current_life < life_before and leak_box[0] == 1 and not lc._battle_finished)

	# 5. Stage 2 victory -> generic Stage 3 unlock + Meta Stash Extraction -> Reload -> Loadout -> Atomic Withdraw -> Equip
	var p1 = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE)
	var p2 = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE)
	var storm_res: Dictionary = merge_svc.craft_legendary_recipe(p1, p2, &"storm_crossbow", 200)
	var storm_item = storm_res.get("item")
	assert(storm_item != null)
	main.item_system.backpack_items.append(storm_item)
	main.item_system.backpack_items.append(merge_svc.generate_random_item(merge_svc.RarityTier.BLUE))

	lc.finish_battle(true)
	for _f in 6:
		await process_frame
	assert(lc.save_service.is_stage_unlocked(3))
	assert("stage_2_clear" in lc.save_service.profile.get("achievements", []))
	var go_screen = lc._cur_scene
	assert(is_instance_valid(go_screen) and is_instance_valid(go_screen.find_child("StashExtractPanel", true, false)))
	assert(go_screen.action_extract_selected(0) == true)
	assert(go_screen.action_extract_selected(0) == false) # one extraction per win
	assert(lc.save_service.get_stash_items().size() == 1)

	# Return to menu, reload save from disk, open MetaStashOverlay, set loadout
	lc.return_to_menu("index")
	for _f in 8:
		await process_frame
	lc.save_service.load_slot(3)
	assert(lc.save_service.get_stash_items().size() == 1)
	var menu = lc._cur_scene
	menu._stash_overlay.open_stash()
	for _f in 4:
		await process_frame
	var stash_rect: Rect2 = menu._stash_overlay.get_global_rect()
	var stash_vp: Vector2 = menu._stash_overlay.get_viewport_rect().size
	assert(stash_rect.position.x >= 0.0 and stash_rect.position.y >= 0.0 and stash_rect.end.x <= stash_vp.x + 1.0 and stash_rect.end.y <= stash_vp.y + 1.0)
	menu._stash_overlay.select_indices([0])
	assert(menu._stash_overlay.action_set_loadout())
	assert(lc.pending_stash_indices == [0])
	menu._stash_overlay.close_stash()

	# Enter Stage 2 with loadout -> atomically deducted from stash & added to backpack with full legendary stats
	var run2_lvl = lc.start_campaign(&"stage_02_embers_20")
	for _f in 8:
		await process_frame
	assert(lc.save_service.get_stash_items().is_empty())
	assert(lc.pending_stash_indices.is_empty())
	assert(main.item_system.backpack_items.size() == 1)
	var carried = main.item_system.backpack_items[0]
	assert(carried.code == "storm_crossbow" and carried.guaranteed_crit_interval == 5)
	var test_tower = main.unit_system.create_unit(registry.get_tower(&"zhu_xian_crossbow"), 0)
	run2_lvl.turret_manager.add_child(test_tower)
	run2_lvl.combat_context.register_unit(test_tower)
	assert(main.item_system.grant_item(test_tower, carried) != null)
	for r_i in range(1, 6):
		var is_g: bool = test_tower.runtime.record_primary_attack_round("stash_r_%d" % r_i)
		assert(is_g == (r_i == 5))

	# Test MetaStashOverlay discard persistence
	lc.return_to_menu("index")
	for _f in 8:
		await process_frame
	assert(lc.save_service.stash_item_and_save(merge_svc.generate_random_item(merge_svc.RarityTier.GREEN)))
	assert(lc.save_service.get_stash_items().size() == 1)
	var menu2 = lc._cur_scene
	menu2._stash_overlay.open_stash()
	menu2._stash_overlay.select_indices([0])
	assert(menu2._stash_overlay.action_discard_selected())
	assert(lc.save_service.get_stash_items().is_empty())
	lc.save_service.load_slot(3)
	assert(lc.save_service.get_stash_items().is_empty())

	main.queue_free()
	for _f in 6:
		await process_frame
	registry.clear_cache()
	print("NEXT_PHASE_GAMEPLAY_OK")
	quit(0)
