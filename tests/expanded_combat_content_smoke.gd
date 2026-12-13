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
	var registry := load("res://System/combat/content_registry.gd")
	var validator := load("res://System/combat/content_validator.gd")
	var merge_svc := load("res://System/item_system/item_merge_service.gd")
	var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
	var dmg_res_cls := load("res://System/damage_system/damage_resolver.gd")

	# 1. Full ContentValidator scan
	var diag = validator.scan_project(["res://Content"])
	assert(diag.is_ok(), "ContentValidator Content failed: %s" % str(diag.errors))
	var skill_diag = validator.scan_project(["res://System/skill_system/resources"])
	assert(skill_diag.is_ok(), "ContentValidator Skills failed: %s" % str(skill_diag.errors))
	var blessings: int = registry._list_tres(registry.BLESSINGS_DIR).size()
	var recipe_count: int = registry._list_tres(registry.LEGENDARY_ITEMS_DIR).size()
	assert(blessings >= 51 and registry.get_blessings().size() == blessings, "Missing registered blessing")
	assert(recipe_count >= 15 and registry.get_legendary_item_recipes().size() == recipe_count, "Missing registered legendary recipe")

	var lc = sos.main.level_controller
	lc.save_service = load("res://System/save/save_profile_service.gd").new("res://.godot/expanded-content-smoke")
	lc.save_service.create_or_reset_slot(2, "扩充机制回归档")
	var lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(lvl))
	for _i in 6:
		await process_frame

	var bctx = lvl.combat_context
	var bs = bctx.resolve_buff_service()
	var attr_svc = bctx._get_attribute_service()

	lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
	for opening_card in bctx.draft.current_offer:
		assert(opening_card.required_pantheons.is_empty(), "Opening draft offered a card with unmet pantheon prerequisites")

	# Close opening draft cleanly after picking 1 card
	if not bctx.draft.current_offer.is_empty():
		bctx.draft.apply_card(bctx.draft.current_offer[0], bctx, lvl.builder, lvl.builder)
	lvl.draft_overlay.close_draft()
	await process_frame

	# Spawn helper enemies & ally tower
	var enemy_res = lvl.wave_manager.wave_resources[0].enemy_spawner_resource[0].enemy_resource
	var e1 = _spawn_enemy(lvl, sys_util, enemy_res, Vector3(15.0, 0.165, 0.0), 1000.0)
	var e2 = _spawn_enemy(lvl, sys_util, enemy_res, Vector3(16.5, 0.165, 0.0), 1000.0)
	var tower_res = registry.get_tower(&"zhu_xian_crossbow")
	var tower = sys_util.unit_system.create_unit(tower_res, 0)
	lvl.turret_manager.add_child(tower)
	tower.global_position = Vector3(13.0, 0.165, 2.0)
	tower.player_group = 0
	tower.change_state(tower.TurretState.IDLE)
	bctx.register_unit(tower)
	await process_frame

	# 2. Negative Armor & Negative Magic Resistance + Pure Damage
	e1.use_layered_defense = true
	e1.armor_amount = 0.0
	e1.base_armor_amount = 0.0
	e1.magic_resistance = 0.0
	e1.base_magic_resistance = 0.0
	var b_corrode = ResourceLoader.load("res://Content/buffs/corrosive_armor_shred.tres")
	for _s in 5:
		bs.acquire(b_corrode, tower, e1)
	assert(e1.armor_amount <= -19.5, "5-stack corrosive_armor_shred must push armor to -20, got %.1f" % e1.armor_amount)

	var hp_before: float = e1.health
	var phys_ctx = dmg_ctx_cls.new(tower, e1, 100.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.UNIT)
	dmg_res_cls.resolve(phys_ctx, false, true)
	var phys_taken: float = hp_before - e1.health
	assert(phys_taken > 120.0, "Negative armor (-20) must amplify 100 physical dmg (>120), got %.1f" % phys_taken)

	var b_weak = ResourceLoader.load("res://Content/buffs/weak_curse_mark.tres")
	bs.acquire(b_weak, tower, e1)
	assert(e1.magic_resistance < 0.0, "weak_curse_mark must push magic_resistance negative")
	var hp_before_skill: float = e1.health
	var skill_ctx = dmg_ctx_cls.new(tower, e1, 100.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
	dmg_res_cls.resolve(skill_ctx, false, true)
	var skill_taken: float = hp_before_skill - e1.health
	assert(skill_taken > 120.0, "Negative MR + weak must amplify 100 skill dmg, got %.1f" % skill_taken)

	# Pure ignore_defense test
	e2.use_layered_defense = true
	e2.armor_amount = 80.0
	e2.base_armor_amount = 80.0
	var hp2_before: float = e2.health
	var pure_ctx = dmg_ctx_cls.new(tower, e2, 50.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.UNIT)
	pure_ctx.ignore_defense = true
	dmg_res_cls.resolve(pure_ctx, false, true)
	assert(is_equal_approx(hp2_before - e2.health, 50.0), "ignore_defense must deal exact 50 pure damage")
	e2.armor_amount = 0.0
	e2.base_armor_amount = 0.0

	# 3. Hades 2 Origination (Dual-Curse +35%)
	var orig_card = registry.get_blessing(&"fate_origination_dual_curse")
	assert(orig_card != null and bctx.draft.apply_card(orig_card, bctx, null, lvl.builder, true))
	var hp_orig_before: float = e1.health
	var orig_ctx = dmg_ctx_cls.new(tower, e1, 100.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.UNIT)
	orig_ctx.ignore_defense = true
	dmg_res_cls.resolve(orig_ctx, false, false)
	var orig_taken: float = hp_orig_before - e1.health
	assert(is_equal_approx(orig_taken, 135.0), "Origination with 2+ curses must deal 135 pure dmg, got %.1f" % orig_taken)

	# 4. 4-Stack Frostbite Shatter consumes stacks & stuns
	var b_frost = ResourceLoader.load("res://Content/buffs/frostbite_shatter.tres")
	var hp_frost_before: float = e2.health
	for _s in 4:
		bs.acquire(b_frost, tower, e2)
	assert(bs.get_group_stacks(e2, &"frostbite_shatter") == 0, "4th stack of frostbite_shatter must detonate and consume stacks")
	assert(bs.has_active_group(e2, &"frost_stun"), "frostbite_shatter detonation must apply stun")
	assert(e2.health < hp_frost_before, "frostbite_shatter detonation must deal AoE burst damage")

	# 5. Blitz threshold detonation
	var b_blitz = ResourceLoader.load("res://Content/buffs/blitz_mark.tres")
	bs.acquire(b_blitz, tower, e2)
	assert(bs.has_active_group(e2, &"blitz_mark"))
	var blitz_dmg_ctx = dmg_ctx_cls.new(tower, e2, 90.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.UNIT)
	blitz_dmg_ctx.ignore_defense = true
	var hp_pre_blitz: float = e2.health
	dmg_res_cls.resolve(blitz_dmg_ctx, false, true)
	assert(not bs.has_active_group(e2, &"blitz_mark"), "Blitz must detonate and clear after reaching 80 dmg threshold")
	assert(hp_pre_blitz - e2.health >= 180.0, "Blitz detonation must add 95 pure AoE damage")

	# 6. Hitch soul link (30% shared damage, no infinite loop)
	var b_hitch = ResourceLoader.load("res://Content/buffs/hitch_soul_link.tres")
	bs.acquire(b_hitch, tower, e1)
	bs.acquire(b_hitch, tower, e2)
	var e2_hp_pre_hitch: float = e2.health
	var hitch_hit = dmg_ctx_cls.new(tower, e1, 100.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.UNIT)
	hitch_hit.ignore_defense = true
	dmg_res_cls.resolve(hitch_hit, false, true)
	assert(e2.health < e2_hp_pre_hitch, "Hitch must echo damage from e1 to e2")

	# 7. Plague blight death burst & spread
	var e3 = _spawn_enemy(lvl, sys_util, enemy_res, Vector3(15.0, 0.165, 1.5), 40.0)
	var e4 = _spawn_enemy(lvl, sys_util, enemy_res, Vector3(16.0, 0.165, 1.5), 1000.0)
	var b_plague = ResourceLoader.load("res://Content/buffs/plague_blight.tres")
	bs.acquire(b_plague, tower, e3)
	var e4_pre_death: float = e4.health
	var kill_ctx = dmg_ctx_cls.new(tower, e3, 60.0, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.UNIT)
	kill_ctx.ignore_defense = true
	dmg_res_cls.resolve(kill_ctx, false, true)
	assert(not e3.is_alive(), "e3 must be dead")
	assert(e4.health < e4_pre_death, "plague_blight death burst must damage nearby e4")
	assert(bs.has_active_group(e4, &"plague_blight"), "plague_blight death must spread to nearby e4")

	# 8. Duo Boons prerequisite gating
	var duo_card = registry.get_blessing(&"duo_thunder_water_storm")
	assert(duo_card != null)
	bctx.draft.pantheon_counts.clear()
	assert(not bctx.draft.is_card_eligible(duo_card, {}), "Duo Boon must be ineligible before both pantheons are collected")
	bctx.draft.pantheon_counts[&"thunder"] = 1
	assert(not bctx.draft.is_card_eligible(duo_card, {}), "Duo Boon must stay ineligible with only 1 pantheon")
	bctx.draft.pantheon_counts[&"frost"] = 1
	assert(bctx.draft.is_card_eligible(duo_card, {}), "Duo Boon must unlock when both thunder & frost >= 1")

	# 9. Command Skill Blessing grants skill to JingweiBuilder
	var cmd_card = registry.get_blessing(&"command_gravity_vortex")
	assert(cmd_card != null and bctx.draft.apply_card(cmd_card, bctx, lvl.builder, lvl.builder, true))
	assert(lvl.builder.skill_map.has("gravity_vortex"), "COMMAND_SKILL blessing must grant gravity_vortex to builder")

	# 10. All Legendary Recipes & Random Chinese Weapon Naming
	var rand_item = merge_svc.generate_random_item(2)
	assert(not rand_item.title.is_empty() and not rand_item.title.begins_with("装备"), "Random item must get themed Chinese title, got: %s" % rand_item.title)
	var recipes: Dictionary = registry.get_legendary_item_recipes()
	assert(recipes.size() == recipe_count)
	for rid in recipes.keys():
		var mat_a = merge_svc.generate_random_item(4)
		var mat_b = merge_svc.generate_random_item(4)
		var res: Dictionary = merge_svc.craft_legendary_recipe(mat_a, mat_b, rid, 500)
		assert(res.get("item") != null, "Failed to craft legendary recipe: %s" % String(rid))

	# 11. Check the original skills and the current tower owners
	var expected_tower_skills := {
		&"zhu_xian_crossbow": "mirror_image",
		&"jiu_xiao_thunder": "thunder_chain",
		&"silence_monolith": "silence_seal",
		&"frost_empress": "chain_frost",
		&"zhen_yue_cannon": "flame_strike",
		&"shen_jiang_general": "blade_storm",
		&"xuan_ming_array": "chrono_rewind",
		&"tai_ji_stele": "faerie_fire_sunder",
		&"nan_ming_furnace": "plague_cloud",
		&"ba_gua_aura": "trueshot_honor_aura",
		&"ju_bao_shrine": "midas_transmute",
		&"you_ming_lich": "gravity_vortex",
	}
	for tid in expected_tower_skills.keys():
		var tres = registry.get_tower(tid)
		assert(tres != null)
		var found := false
		for sm in tres.skill_metas:
			if sm != null and sm.code == expected_tower_skills[tid]:
				found = true
				break
		assert(found, "Tower %s missing expected skill %s" % [String(tid), expected_tower_skills[tid]])

	# Exercise the campaign's actual consumers after taking each contract.
	for card_id in [&"chaos_greed_pact", &"chaos_haste_overclock", &"chaos_glass_cannon"]:
		if not bctx.draft.card_stacks.has(card_id):
			assert(bctx.draft.apply_card(registry.get_blessing(card_id), bctx, null, lvl.builder, true))
	var player = main_node.player_controller
	var wm = lvl.wave_manager
	var gold_before: int = player.money
	wm.generated_waves[1] = true
	wm._check_clear()
	assert(player.money - gold_before == 80, "Wave clear should pay 45 base plus 35 from Greed Pact")
	wm._check_clear()
	assert(player.money - gold_before == 80, "The same wave must only pay once")

	tower.set_meta(&"paid_feathers", 100)
	player.refresh_selection_units({tower.get_instance_id(): tower}, tower.global_position, 0)
	gold_before = player.money
	assert(lvl._trigger_selected_sell(), "Campaign evolution UI should sell the selected tower")
	assert(not tower.is_alive() and player.money - gold_before == 30, "Overclock should reduce a 100-feather tower's refund to 30")

	var cap = wm.population_service
	var grace: float = cap.grace_seconds - 1.5
	cap.register_unit(-1, cap.max_population)
	wm._process(grace - 0.1)
	assert(not wm.is_game_over, "Glass Cannon should preserve the remaining grace period")
	wm._process(0.11)
	assert(wm.is_game_over, "Glass Cannon should end the battle 1.5 seconds earlier")

	main_node.queue_free()
	await process_frame
	await process_frame
	registry.clear_cache()
	print("EXPANDED_COMBAT_CONTENT_OK")
	quit(0)


func _spawn_enemy(lvl, sys_util, enemy_res, pos: Vector3, hp_val: float):
	var e = sys_util.unit_system.create_unit(enemy_res, 1)
	lvl.add_child(e)
	e.global_position = pos
	e.player_group = 1
	e.max_health = hp_val
	e.base_max_health = hp_val
	e.health = hp_val
	bctx_register(lvl, e)
	return e


func bctx_register(lvl, u) -> void:
	if is_instance_valid(lvl) and lvl.combat_context != null:
		lvl.combat_context.register_unit(u)
