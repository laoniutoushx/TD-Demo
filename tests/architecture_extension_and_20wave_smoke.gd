extends SceneTree

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var validator = load("res://System/combat/content_validator.gd")
	var registry = load("res://System/combat/content_registry.gd")
	var attr_mod_cls = load("res://System/combat/attribute_modifier_def.gd")
	var combat_types = load("res://System/combat/combat_types.gd")
	var form_cls = load("res://System/combat/tower_form_definition.gd")
	var leg_cls = load("res://System/item_system/domain/legendary_item_recipe.gd")
	var fusion_cls = load("res://System/combat/tower_fusion_recipe.gd")
	var camp_cls = load("res://System/combat/campaign_definition.gd")
	var bundle_cls = load("res://System/combat/modifier_bundle.gd")
	var rule_cls = load("res://System/combat/trigger_rule_definition.gd")
	var dmg_eff_cls = load("res://System/combat/effects/damage_effect.gd")
	var merge_svc = load("res://System/item_system/item_merge_service.gd")
	var evo_svc = load("res://System/combat/tower_evolution_service.gd")

	# 1. Formal Content/*.tres validation gate (including blessings & resonances)
	var reg_diag = registry.reload()
	assert(reg_diag.is_ok())
	var scan_diag = validator.scan_project(["res://Content"])
	assert(scan_diag.is_ok())
	assert(registry.get_towers().size() == 29)
	assert(registry.get_bosses().size() == 8)
	assert(registry.get_tower_fusion_recipes().size() == 3)
	assert(registry.get_legendary_item_recipes().size() >= 13)
	assert(registry.get_blessings().size() >= 48)
	assert(registry.get_resonances().size() == 5)
	var catalog_cls = load("res://System/combat/pantheon_blessing_catalog.gd")
	var base_card_count: int = catalog_cls.build_cards().size()
	assert(base_card_count >= 48 and catalog_cls.build_resonances().size() == 5)

	# 2. Invalid definitions must be rejected with path + field error and blocked from registry
	var bad_leg = leg_cls.new()
	bad_leg.recipe_id = &""
	bad_leg.title = ""
	var bad_leg_diag = registry.register_legendary_item_recipe(bad_leg, "res://Content/test_bad_leg.tres")
	assert(not bad_leg_diag.is_ok() and bad_leg_diag.errors.size() >= 2)
	assert(registry.get_legendary_item_recipe(&"") == null)

	var bad_fusion = fusion_cls.new()
	bad_fusion.recipe_id = &"bad_unknown_event_recipe"
	bad_fusion.title = "非法事件配方"
	bad_fusion.required_tower_types.assign(["zhu_xian_crossbow", "jiu_xiao_thunder"])
	var bad_rule = rule_cls.new()
	bad_rule.event_name = &"on_nonexistent_event"
	var bad_bundle = bundle_cls.new()
	bad_bundle.trigger_rules.assign([bad_rule])
	bad_fusion.ability_bundle = bad_bundle
	var bad_fusion_diag = registry.register_tower_fusion_recipe(bad_fusion, "res://Content/test_bad_fusion.tres")
	assert(not bad_fusion_diag.is_ok())
	assert(registry.get_tower_fusion_recipe(&"bad_unknown_event_recipe") == null)

	# Audit Gap #2a: Fusion recipe with nonexistent tower IDs must be rejected
	var ghost_fusion = fusion_cls.new()
	ghost_fusion.recipe_id = &"bad_ghost_towers_recipe"
	ghost_fusion.title = "非法塔ID配方"
	ghost_fusion.required_tower_types.assign(["nonexistent_tower_alpha", "nonexistent_tower_beta"])
	var ok_rule = rule_cls.new()
	ok_rule.event_name = &"on_primary_hit"
	var ok_bundle = bundle_cls.new()
	ok_bundle.trigger_rules.assign([ok_rule])
	ghost_fusion.ability_bundle = ok_bundle
	var ghost_fusion_diag = registry.register_tower_fusion_recipe(ghost_fusion, "res://Content/test_ghost_fusion.tres")
	assert(not ghost_fusion_diag.is_ok())
	assert(registry.get_tower_fusion_recipe(&"bad_ghost_towers_recipe") == null)

	# Audit Gap #2b: Campaign with stage_id <= 0 must be rejected even if waves/towers are valid
	var zero_stage_camp: Resource = registry.get_campaign(&"stage_01_campaign_20").duplicate()
	zero_stage_camp.set(&"campaign_id", &"bad_stage_zero_campaign")
	zero_stage_camp.set(&"stage_id", 0)
	var zero_stage_diag = registry.register_campaign(zero_stage_camp, "res://Content/test_stage0.tres")
	assert(not zero_stage_diag.is_ok())
	assert(registry.get_campaign(&"bad_stage_zero_campaign") == null)

	var bad_camp = camp_cls.new()
	bad_camp.campaign_id = &"bad_empty_campaign"
	var bad_camp_diag = registry.register_campaign(bad_camp, "res://Content/test_bad_camp.tres")
	assert(not bad_camp_diag.is_ok())
	assert(registry.get_campaign(&"bad_empty_campaign") == null)

	# 3. Resource extension check: add brand-new legendary recipe + tower fusion + tower form purely via Resources
	var ext_leg = leg_cls.new()
	ext_leg.recipe_id = &"ext_triple_crit_bow"
	ext_leg.title = "三连必暴测试弓"
	ext_leg.desc = "扩展资源测试：每第3轮主攻击必暴"
	ext_leg.required_material_rarity = merge_svc.RarityTier.PURPLE
	ext_leg.dust_cost = 60
	ext_leg.guaranteed_crit_interval = 3
	ext_leg.affixes = {&"attack_rate": 0.20}
	ext_leg.stat_per_level = {"agi": 1.0}
	var ext_umod = attr_mod_cls.new()
	ext_umod.attribute = &"armor_pen"
	ext_umod.op = combat_types.ModOp.FLAT_ADD
	ext_umod.value = 0.15
	ext_leg.unique_modifiers.assign([ext_umod])
	assert(registry.register_legendary_item_recipe(ext_leg, "res://Content/ext_leg.tres").is_ok())

	var p1 = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE)
	var p2 = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE)
	var crafted_res: Dictionary = merge_svc.craft_legendary_recipe(p1, p2, &"ext_triple_crit_bow", 100)
	var crafted_item = crafted_res["item"]
	assert(crafted_item != null and crafted_item.guaranteed_crit_interval == 3 and crafted_res["dust_spent"] == 60)

	var ext_fusion = fusion_cls.new()
	ext_fusion.recipe_id = &"ext_solar_lance"
	ext_fusion.title = "扩展烈阳枪塔"
	ext_fusion.ability_id = &"ext_solar_strike"
	ext_fusion.min_star_level = 2
	ext_fusion.required_tower_types.assign(["zhu_xian_crossbow", "nan_ming_furnace"])
	ext_fusion.result_attack_element = 4
	var ext_dmg = dmg_eff_cls.new()
	ext_dmg.damage_multiplier = 0.50
	ext_dmg.force_skill_source = true
	ext_dmg.is_secondary = true
	ext_dmg.hit_role = &"ext_solar"
	var ext_rule = rule_cls.new()
	ext_rule.rule_id = &"ext_solar_rule"
	ext_rule.event_name = &"on_primary_hit"
	ext_rule.scope = rule_cls.RuleScope.UNIT
	ext_rule.effects.assign([ext_dmg])
	var ext_bundle = bundle_cls.new()
	ext_bundle.bundle_id = &"ext_solar_bundle"
	ext_bundle.trigger_rules.assign([ext_rule])
	ext_fusion.ability_bundle = ext_bundle
	assert(registry.register_tower_fusion_recipe(ext_fusion, "res://Content/ext_fusion.tres").is_ok())

	# 4. Launch live Main scene: test multi-muzzle guaranteed crit + unequip reset + new tower form + FULL 20-WAVE SINGLE-SESSION VICTORY
	var main = (load("res://main.tscn") as PackedScene).instantiate()
	root.add_child(main)
	for _f in 6:
		await process_frame

	var lc = main.level_controller
	lc.save_service.create_or_reset_slot(2, "20波架构验收档")

	# Audit Gap #1 & #3: Register a brand-new CampaignDefinition (stage 3) with a brand-new default-unlocked tower
	# and verify main menu automatically creates an entry, gates it by save unlock, enters THAT campaign's waves,
	# and exposes the new default-unlocked tower on builder without editing SaveProfileService!
	var base_s1: Resource = registry.get_campaign(&"stage_01_campaign_20")
	var ext_sun_tower: Resource = registry.get_towers()[&"zhu_xian_crossbow"].duplicate()
	ext_sun_tower.set(&"clz_name", "ext_sun_archer")
	ext_sun_tower.set(&"title", "扩展烈阳神弓")
	ext_sun_tower.set(&"unlocked_by_default", true)
	var locked_adv_tower: Resource = registry.get_towers()[&"hun_yuan_magic"]
	var ext_camp: Resource = camp_cls.new()
	ext_camp.set(&"campaign_id", &"ext_stage_3_trial")
	ext_camp.set(&"title", "第 3 关：扩展试炼")
	ext_camp.set(&"stage_id", 3)
	ext_camp.get(&"towers").assign([ext_sun_tower, locked_adv_tower])
	ext_camp.get(&"bosses").assign([registry.get_bosses()[&"skullcrusher"]])
	ext_camp.get(&"waves").assign([(base_s1.get(&"waves") as Array)[0]])
	assert(registry.register_campaign(ext_camp, "res://Content/campaigns/ext_stage_3_trial.tres").is_ok())

	# Audit Contract: Duplicate campaign_id or duplicate stage_id must be rejected without overwriting
	var dup_id_camp: Resource = ext_camp.duplicate()
	dup_id_camp.set(&"stage_id", 4)
	assert(not registry.register_campaign(dup_id_camp, "res://Content/campaigns/dup_id.tres").is_ok())
	assert(int(registry.get_campaign(&"ext_stage_3_trial").get(&"stage_id")) == 3)
	var dup_stage_camp: Resource = ext_camp.duplicate()
	dup_stage_camp.set(&"campaign_id", &"ext_stage_3_dup")
	assert(not registry.register_campaign(dup_stage_camp, "res://Content/campaigns/dup_stage.tres").is_ok())
	assert(registry.get_campaign(&"ext_stage_3_dup") == null)

	var idx_scene = lc._cur_scene
	assert(is_instance_valid(idx_scene) and idx_scene.has_method(&"refresh_campaign_entries"))
	idx_scene.call(&"refresh_campaign_entries")
	var ext_btn = idx_scene.find_child("CampaignEntry_ext_stage_3_trial", true, false)
	assert(is_instance_valid(ext_btn) and ext_btn.disabled == true)
	# Locked stage 3 must be rejected by both canonical and compat LevelController entries
	assert(lc.start_campaign(&"ext_stage_3_trial") == null)
	assert(lc.start_campaign_20(1, &"ext_stage_3_trial") == null)
	# Unlock stage 3 -> menu button unlocks & entering loads ext_stage_3_trial's exact 1 wave & default-unlocked tower
	lc.save_service.unlock_stage(3)
	idx_scene.call(&"_refresh_save_panel")
	assert(ext_btn.disabled == false)
	var ext_lvl = lc.start_campaign(&"ext_stage_3_trial")
	assert(is_instance_valid(ext_lvl))
	for _f in 4:
		await process_frame
	assert(ext_lvl.wave_manager.wave_resources.size() == 1)
	assert(ext_lvl.builder.skill_map.has("ext_sun_archer"))
	assert(not ext_lvl.builder.skill_map.has("hun_yuan_magic"))
	lc.return_to_menu("index")
	for _f in 6:
		await process_frame

	# Audit Gap #3: Runtime-registered blessing card flows into PantheonBlessingCatalog automatically
	var card_cls = load("res://System/combat/tactical_card_definition.gd")
	var ext_card = card_cls.new()
	ext_card.card_id = &"ext_wind_blessing"
	ext_card.title = "扩展风神赐福"
	ext_card.desc = "扩展测试祝福"
	ext_card.pantheon = &"fate"
	ext_card.rarity = 1
	ext_card.max_stacks = 1
	ext_card.card_scope = card_cls.CardScope.GLOBAL_RULE
	ext_card.global_stat_deltas = {&"drop_rate_mult": 0.15}
	assert(registry.register_blessing(ext_card, "res://Content/blessings/ext_wind_blessing.tres").is_ok())
	assert(catalog_cls.build_cards().size() == base_card_count + 1)

	# Now reset slot 2 and run Stage 1 full 20-wave single-session campaign victory
	lc.save_service.create_or_reset_slot(2, "20波架构验收档")
	var camp_lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(camp_lvl))
	for _f in 6:
		await process_frame

	# Complete mandatory opening blessing
	assert(camp_lvl.draft_overlay.visible and camp_lvl.campaign_start_wave_button.disabled)
	camp_lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
	assert(not camp_lvl.combat_context.draft.current_offer.is_empty())
	camp_lvl.draft_overlay._on_pick_card(camp_lvl.combat_context.draft.current_offer[0])
	await process_frame
	assert(not camp_lvl.draft_overlay.visible and not camp_lvl.campaign_start_wave_button.disabled)

	# Verify generic guaranteed_crit_interval (3-round interval, shared across multi-muzzle, reset on unequip, single crit multiplier)
	var towers: Dictionary = registry.get_towers()
	var crit_tower = main.unit_system.create_unit(towers[&"zhu_xian_crossbow"], 0)
	camp_lvl.turret_manager.add_child(crit_tower)
	camp_lvl.combat_context.register_unit(crit_tower)
	crit_tower.attack_value = 50.0
	crit_tower.base_attack_value = 50.0
	crit_tower.crit_chance = 0.0
	crit_tower.base_crit_chance = 0.0
	crit_tower.crit_multiplier = 2.0
	crit_tower.base_crit_multiplier = 2.0
	var equipped_bow = main.item_system.grant_item(crit_tower, crafted_item)
	assert(equipped_bow != null and is_equal_approx(crit_tower.armor_pen, 0.15))
	var crit_dummy = load("res://Unit/enemy/enemy.gd").new()
	crit_dummy.max_health = 5000.0
	crit_dummy.health = 5000.0
	for r_idx in range(1, 4):
		var uid := "ext_round_%d" % r_idx
		crit_tower.runtime.record_primary_attack_round(uid)
		var snap_a = main.damage_system._create_attack_snapshot(crit_tower, crit_dummy, uid, &"primary")
		var snap_b = main.damage_system._create_attack_snapshot(crit_tower, crit_dummy, uid, &"primary")
		if r_idx < 3:
			assert(snap_a.damage_type == 0 and snap_b.damage_type == 0)
		else:
			# Both projectiles in round 3 share guaranteed crit & apply multiplier once
			assert(snap_a.damage_type == 1 and snap_b.damage_type == 1)
			var c_bounds: Vector2 = crit_tower.get_attack_damage_bounds()
			assert(snap_a.damage >= c_bounds.x * 2.0 - 0.01 and snap_a.damage <= c_bounds.y * 2.0 + 0.01)
	# Already-critical shot must NOT double-multiply crit_multiplier
	crit_tower.crit_chance = 1.0
	crit_tower.base_crit_chance = 1.0
	crit_tower.runtime.record_primary_attack_round("ext_r4")
	crit_tower.runtime.record_primary_attack_round("ext_r5")
	crit_tower.runtime.record_primary_attack_round("ext_r6")
	var already_crit_snap = main.damage_system._create_attack_snapshot(crit_tower, crit_dummy, "ext_r6", &"primary")
	var c_bounds2: Vector2 = crit_tower.get_attack_damage_bounds()
	assert(already_crit_snap.damage_type == 1 and already_crit_snap.damage >= c_bounds2.x * 2.0 - 0.01 and already_crit_snap.damage <= c_bounds2.y * 2.0 + 0.01)
	# Unequipping resets guaranteed crit lease and armor_pen
	assert(main.item_system.unequip_item_to_backpack(equipped_bow, crit_tower))
	assert(is_equal_approx(crit_tower.armor_pen, 0.0))
	assert(not crit_tower.runtime.record_primary_attack_round("after_unequip"))
	crit_dummy.free()

	# Audit Contract: Shared status_meta_flag across two Buff groups stays true until BOTH are removed
	var buff_def_cls = load("res://System/combat/buff_definition.gd")
	var bdef_a = buff_def_cls.new()
	bdef_a.buff_id = &"audit_shared_a"
	bdef_a.group_id = &"audit_shared_a"
	bdef_a.status_meta_flag = &"audit_shared_flag"
	bdef_a.lifetime_mode = combat_types.LifetimeMode.TIMED
	bdef_a.duration = 10.0
	var bdef_b = buff_def_cls.new()
	bdef_b.buff_id = &"audit_shared_b"
	bdef_b.group_id = &"audit_shared_b"
	bdef_b.status_meta_flag = &"audit_shared_flag"
	bdef_b.lifetime_mode = combat_types.LifetimeMode.TIMED
	bdef_b.duration = 10.0
	var lease_a = camp_lvl.combat_context.buff_service.acquire(bdef_a, crit_tower, crit_tower)
	var lease_b = camp_lvl.combat_context.buff_service.acquire(bdef_b, crit_tower, crit_tower)
	assert(crit_tower.get_meta(&"audit_shared_flag", false) == true)
	camp_lvl.combat_context.buff_service.release(lease_a)
	assert(crit_tower.get_meta(&"audit_shared_flag", false) == true)
	camp_lvl.combat_context.buff_service.release(lease_b)
	assert(crit_tower.get_meta(&"audit_shared_flag", false) == false)

	# Audit Contract: Forge overlay uses recipe.dust_cost (60) instead of hardcoded 80
	main.item_system.backpack_items.clear()
	main.item_system.backpack_items.append(merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE))
	main.item_system.backpack_items.append(merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE))
	main.item_system.dust_balance = 65
	main.player_controller.set_wood(self, 10)
	camp_lvl.forge_overlay.open_forge()
	for r_i in camp_lvl.forge_overlay._legendary_recipe.item_count:
		if camp_lvl.forge_overlay._legendary_recipe.get_item_metadata(r_i) == &"ext_triple_crit_bow":
			camp_lvl.forge_overlay._legendary_recipe.select(r_i)
			break
	camp_lvl.forge_overlay.select_indices([0, 1])
	assert(camp_lvl.forge_overlay.action_craft_legendary())
	assert(main.item_system.dust_balance == 5)
	camp_lvl.forge_overlay.close_forge()
	main.item_system.backpack_items.clear()
	main.item_system.dust_balance = 0

	# Verify resource-driven custom TowerFormDefinition on a newly extended tower
	var ext_tower_res: Resource = towers[&"zhu_xian_crossbow"].duplicate()
	ext_tower_res.set(&"clz_name", "ext_dual_form_tower")
	var ext_form = form_cls.new()
	ext_form.form_id = &"solar_beam"
	ext_form.title = "烈阳射线形态"
	ext_form.min_star_level = 2
	ext_form.attack_element_type = 4
	var fm_mod = attr_mod_cls.new()
	fm_mod.attribute = &"damage_dealt_mult"
	fm_mod.op = combat_types.ModOp.FLAT_ADD
	fm_mod.value = 0.40
	ext_form.stat_modifiers.assign([fm_mod])
	ext_tower_res.get(&"magic_forms").assign([ext_form])
	var ext_tower = main.unit_system.create_unit(ext_tower_res, 0)
	camp_lvl.turret_manager.add_child(ext_tower)
	camp_lvl.combat_context.register_unit(ext_tower)
	ext_tower.runtime.star_level = 2
	assert(ext_tower.switch_magic_form(&"solar_beam"))
	assert(ext_tower.attack_element_type == 4 and ext_tower.damage_dealt_mult >= 1.40)

	# Verify extended TowerFusionRecipe mounts and fires via RuleService with lineage
	var fuse_a = main.unit_system.create_unit(towers[&"zhu_xian_crossbow"], 0)
	var fuse_b = main.unit_system.create_unit(towers[&"nan_ming_furnace"], 0)
	fuse_a.runtime.star_level = 2
	fuse_b.runtime.star_level = 2
	camp_lvl.turret_manager.add_child(fuse_a)
	camp_lvl.turret_manager.add_child(fuse_b)
	camp_lvl.combat_context.register_unit(fuse_a)
	camp_lvl.combat_context.register_unit(fuse_b)
	assert(evo_svc.request_fuse_recipe(fuse_a, fuse_b, &"ext_solar_lance", main.buff_system.attribute_service, true, camp_lvl.combat_context))
	var lineage_target = load("res://Unit/enemy/enemy.gd").new()
	lineage_target.max_health = 500.0
	lineage_target.health = 500.0
	fuse_a.attack_value = 60.0
	var payload_cls = load("res://System/combat/combat_event_payload.gd")
	camp_lvl.combat_context.emit_combat_event(&"on_primary_hit", payload_cls.create(&"on_primary_hit", "ext_fuse_root", fuse_a, lineage_target))
	camp_lvl.combat_context.advance_rules_only(0.0)
	assert(lineage_target.health < 500.0)
	lineage_target.free()

	# Deploy ju_bao_shrine (1★ -> 24g per wave clear) to verify declarative on_wave_clear economy
	var shrine = main.unit_system.create_unit(towers[&"ju_bao_shrine"], 0)
	camp_lvl.turret_manager.add_child(shrine)
	camp_lvl.combat_context.register_unit(shrine)

	# 5. Drive ALL 40 WAVES in a SINGLE SESSION covering all 8 Bosses & formal Victory Settlement
	var wm = camp_lvl.wave_manager
	assert(wm.wave_resources.size() == 40)
	wm.auto_start_waves = false
	var expected_boss_waves := {
		5: &"skullcrusher", 10: &"thor_avatar", 15: &"ymir_giant", 20: &"odin_projection",
		25: &"fenrir_devourer", 30: &"jormungandr_serpent", 35: &"surtr_muspel_lord", 40: &"odin_allfather_true",
	}
	var defeated_bosses: Dictionary = {}

	# Compress spawn intervals on session-cloned waves so all 20 waves spawn rapidly in headless mode
	# while preserving exact unit counts, stats, affixes, and all 4 Bosses.
	var fast_waves: Array = []
	for w_res in wm.wave_resources:
		var wc: Resource = w_res.duplicate(false)
		var sps: Array = []
		for sp in w_res.get(&"enemy_spawner_resource"):
			var spc: Resource = sp.duplicate(false)
			spc.set(&"spawn_start_delay", 0.0)
			spc.set(&"spawn_interval", 0.0)
			sps.append(spc)
		wc.get(&"enemy_spawner_resource").assign(sps)
		fast_waves.append(wc)
	wm.wave_resources.assign(fast_waves)

	for w in range(1, 41):
		# Resolve any pending blessing draft cleanly before next wave
		while is_instance_valid(camp_lvl.draft_overlay) and camp_lvl.draft_overlay.visible:
			if camp_lvl.draft_overlay._pending_card != null:
				camp_lvl.draft_overlay._random_target()
			elif not camp_lvl.combat_context.draft.current_offer.is_empty():
				camp_lvl.draft_overlay._on_pick_card(camp_lvl.combat_context.draft.current_offer[0])
			elif camp_lvl.draft_overlay._opening_pick and camp_lvl.draft_overlay._cards_box.get_child_count() > 0:
				camp_lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
			else:
				camp_lvl.draft_overlay.close_draft()
			await process_frame
		var money_before: int = main.player_controller.money
		var started: bool = wm.start_next_wave()
		assert(started)
		# Wait until wave finishes spawning while clearing enemies cleanly with &"killed"
		var safety := 0
		while not wm.cleared_waves.has(w) and safety < 240:
			await process_frame
			safety += 1
			for enemy in get_nodes_in_group("enemy"):
				if is_instance_valid(enemy) and enemy.has_method(&"is_alive") and bool(enemy.call(&"is_alive")):
					var clz = enemy.get(&"clazz")
					if clz != null and clz.get(&"is_boss") == true:
						defeated_bosses[StringName(str(clz.get(&"clz_name")))] = w
					enemy.call(&"do_logical_death", &"killed")
					enemy.queue_free()
			if wm.generated_waves.has(w) and wm.live_enemies.is_empty():
				wm._check_clear()
		if not wm.cleared_waves.has(w):
			printerr("WAVE %d NOT CLEARED: generated=%s live=%d game_over=%s pop=%d/%d" % [
				w, str(wm.generated_waves.has(w)), wm.live_enemies.size(), str(wm.is_game_over),
				wm.population_service.current_population, wm.population_service.max_population
			])
		assert(wm.cleared_waves.has(w))
		if w == 1:
			# Manual wave reward (+45) + ju_bao_shrine 1★ (+18 + 6 = +24) = at least +69 gold
			assert(main.player_controller.money >= money_before + 69)
		if expected_boss_waves.has(w):
			var expected_bid: StringName = expected_boss_waves[w]
			assert(defeated_bosses.get(expected_bid, -1) == w)

	for _f in 6:
		await process_frame
	assert(defeated_bosses.size() == 8)
	assert(wm.final_boss_killed == true)
	assert(lc.result.get("is_win", false) == true)
	assert(int(lc.result.get("waves", 0)) == 40)
	var stage_rewards: Dictionary = lc.result.get("stage_rewards", {})
	assert(stage_rewards.get("saved", false) == true)
	assert(lc.save_service.is_stage_unlocked(2))

	# Clean exit to verify zero leaks
	lc.return_to_menu("index")
	for _f in 8:
		await process_frame
	main.queue_free()
	for _f in 6:
		await process_frame
	registry.clear_cache()

	print("ARCHITECTURE_EXTENSION_AND_20WAVE_OK")
	quit(0)
