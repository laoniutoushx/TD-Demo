extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var matrix = load("res://System/damage_system/damage_type_matrix.gd")
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var ctx_cls = load("res://System/damage_system/damage_ctx.gd")
	var attr_svc = load("res://System/combat/attribute_service.gd").new()
	var ctrl_svc = load("res://System/combat/control_service.gd").new()
	var bctx = load("res://System/combat/battle_context.gd").new(1, 2026, attr_svc, ctrl_svc)
	var catalog = load("res://System/combat/pantheon_blessing_catalog.gd")
	var factory = load("res://System/combat/campaign_20wave_factory.gd")
	var evo_svc = load("res://System/combat/tower_evolution_service.gd")
	var item_sys = load("res://System/item_system/ItemSystem.gd").new()
	var merge_svc = load("res://System/item_system/item_merge_service.gd")

	# 1. Layer 1: Spirit skill mult + Skill explicit element override
	var caster = load("res://Scripts/base/BaseUnit.gd").new()
	caster.attack_element_type = matrix.AttackElementType.METAL
	caster.runtime.spirit = 20.0  # +50% skill dmg
	var skill_ctx = ctx_cls.new(caster, null, 100.0, ctx_cls.DamageType.NORMAL, ctx_cls.DamageSourceType.SKILL)
	skill_ctx.attack_element_type = matrix.AttackElementType.FIRE
	resolver.apply_combat_context_defaults(skill_ctx, caster)
	assert(is_equal_approx(skill_ctx.damage, 150.0))
	assert(skill_ctx.attack_element_type == matrix.AttackElementType.FIRE)

	# 2. Layer 2: Campaign 20-Wave Factory + Boss + Affix setup + PopulationHud
	var towers: Dictionary = factory.build_eastern_tower_roster()
	var bosses: Dictionary = factory.build_western_boss_roster()
	var waves_20: Array = factory.build_20_wave_campaign()
	assert(towers.size() == 29 and bosses.size() == 8 and waves_20.size() == 40)
	assert(waves_20[18].enemy_spawner_resource.size() == 2 and waves_20[19].enemy_spawner_resource.size() == 2 and waves_20[38].enemy_spawner_resource.size() == 2 and waves_20[39].enemy_spawner_resource.size() == 2)
	var pop_svc = load("res://System/combat/population_cap_service.gd").new()
	var pop_hud = load("res://Components/hud/population_hud.gd").new()
	pop_hud._ready()
	pop_hud.bind_service(pop_svc)
	pop_svc.register_unit(1, 5)
	assert("5 / 50" in pop_hud._pop_label.text)

	var boss_unit = load("res://Unit/enemy/enemy.gd").new()
	boss_unit.clazz = bosses[&"odin_projection"]
	boss_unit.max_health = 1000.0
	boss_unit.health = 1000.0
	boss_unit.process_boss_mechanics(16.0)
	assert(boss_unit.shield_remaining > 0.0)
	boss_unit.process_boss_mechanics(6.1)
	assert(is_equal_approx(boss_unit.shield_remaining, 0.0))

	# 3. Layer 3: Dual-track queue + reroll_current + 20 real pantheon cards + 3-stack resonance
	catalog.install_into(bctx)
	bctx.draft.rerolls_remaining = 2
	bctx.draft.enqueue_offer(&"wave_clear", 4, 1, 6)
	bctx.draft.enqueue_offer(&"boss_killed", 4, 2, 10)
	var first_offer = bctx.draft.pop_next_offer()
	assert(first_offer.size() == 4 and first_offer[0].rarity >= 1)
	var rerolled = bctx.draft.reroll_current()
	assert(rerolled.size() == 4 and rerolled[0].rarity >= 1)
	# Apply 3 flame cards -> unlocks zhurong_resonance (tier 0)
	var flame_cards := 0
	for c in bctx.draft.pool:
		if c.card_id in [&"zhurong_ember", &"zhurong_inferno", &"zhurong_melt"] and flame_cards < 3:
			assert(bctx.draft.apply_card(c, bctx, null, null, true))
			flame_cards += 1
	assert(flame_cards == 3)
	assert(bctx.synergies.get_active_tier(&"zhurong_resonance") == 0)
	assert(is_equal_approx(float(bctx.global_stats.get(&"burn_blocks_regen", 0.0)), 1.0))

	# Bug #4 & #5: Stackable card stacks twice & resonance applies to all allies even without tags
	bctx.register_unit(caster)
	var chain_card = null
	for c in bctx.draft.pool:
		if c.card_id == &"leizhenzi_chain":
			chain_card = c
			break
	assert(chain_card != null)
	var bounce_before: int = caster.bounce_times
	assert(bctx.draft.apply_card(chain_card, bctx, null, null, true))
	assert(bctx.draft.apply_card(chain_card, bctx, null, null, true))
	assert(caster.bounce_times == bounce_before + 2)
	var thunder_extra := 0
	for c in bctx.draft.pool:
		if c.pantheon == &"thunder" and c.card_id != &"leizhenzi_chain" and bctx.draft.is_card_eligible(c, {}) and c.card_scope == TacticalCardDefinition.CardScope.GLOBAL_RULE and thunder_extra < 2:
			assert(bctx.draft.apply_card(c, bctx, null, null, true))
			thunder_extra += 1
	assert(bctx.synergies.get_active_tier(&"leizhenzi_resonance") == 0)
	assert(caster.bounce_times == bounce_before + 3)

	# Verify reroll_current() rolls back and preserves rerolls_remaining when candidates < count
	var saved_pool: Array = bctx.draft.pool.duplicate()
	bctx.draft.pool = saved_pool.slice(0, 5)
	bctx.draft.rerolls_remaining = 1
	bctx.draft.active_offer_meta = {"count": 4, "current_wave": 6, "min_rarity": 1}
	var offer4: Array = bctx.draft.roll_weighted_offer(4, 6, 1, {})
	assert(offer4.size() == 4)
	var after_reroll: Array = bctx.draft.reroll_current({})
	assert(after_reroll == offer4 and bctx.draft.rerolls_remaining == 1)
	bctx.draft.pool = saved_pool

	# 4. Layer 4: ItemSystem backpack, 6-tier drop, salvage, directed forge, legendary recipe & slot unlock
	assert(item_sys.get_max_slots_for_unit(caster) == 2)
	caster.runtime.apply_star_growth()
	caster.runtime.apply_star_growth()  # star 3
	assert(item_sys.get_max_slots_for_unit(caster) == 3)

	var p1 = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE, bctx.rng)
	var p2 = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE, bctx.rng)
	item_sys.backpack_items.append_array([p1, p2])
	item_sys.dust_balance = 100
	# Bug #9: duplicate indices rejected
	var dup3: Array[int] = [0, 0, 1]
	var dup2: Array[int] = [1, 1]
	assert(item_sys.merge_three_from_backpack(dup3, bctx) == null)
	assert(item_sys.directed_forge_from_backpack(0, dup2, 25) == null)
	var crafted = item_sys.craft_legendary_from_backpack(0, 1, &"storm_crossbow", 80)
	assert(crafted != null and crafted.rarity_tier == merge_svc.RarityTier.ORANGE and item_sys.dust_balance == 20)

	# Bug #8: boss_dmg attribute increases damage against Boss and Elite (population_weight >= 2)
	caster.boss_dmg = 0.5
	var boss_dmg_ctx = ctx_cls.new(caster, boss_unit, 100.0, ctx_cls.DamageType.NORMAL, ctx_cls.DamageSourceType.UNIT)
	var boss_res = resolver.resolve(boss_dmg_ctx, true)
	assert(boss_res.health_damage >= 149.0)
	var elite_unit = load("res://Unit/enemy/enemy.gd").new()
	var elite_res = load("res://Unit/enemy/EnemyResource.gd").new()
	elite_res.population_weight = 2
	elite_unit.clazz = elite_res
	elite_unit.max_health = 500.0
	elite_unit.health = 500.0
	var elite_dmg_ctx = ctx_cls.new(caster, elite_unit, 100.0, ctx_cls.DamageType.NORMAL, ctx_cls.DamageSourceType.UNIT)
	var elite_out = resolver.resolve(elite_dmg_ctx, true)
	assert(elite_out.health_damage >= 149.0)
	caster.boss_dmg = 0.0
	# Phase 4: armor_pen penetration check
	elite_unit.use_layered_defense = true
	elite_unit.armor_amount = 40.0
	caster.armor_pen = 0.50
	var pen_ctx = ctx_cls.new(caster, elite_unit, 100.0, ctx_cls.DamageType.NORMAL, ctx_cls.DamageSourceType.UNIT)
	var pen_out = resolver.resolve(pen_ctx, true)
	assert(is_equal_approx(pen_out.health_damage, 100.0 / (1.0 + 0.06 * 20.0)))
	caster.armor_pen = 0.0
	elite_unit.free()

	# 5. Layer 5: Recipe fusion (with type validation) + 3 distinct hit abilities + reset_session
	var res_a = load("res://Unit/turret/TurretResource.gd").new()
	res_a.clz_name = "zhen_yue_cannon"
	res_a.title = "镇岳破军炮"
	caster.clazz = res_a
	var res_b = load("res://Unit/turret/TurretResource.gd").new()
	res_b.clz_name = "jiu_xiao_thunder"
	res_b.title = "九霄引雷塔"
	var partner = load("res://Scripts/base/BaseUnit.gd").new()
	partner.clazz = res_b
	partner.runtime.star_level = 2
	caster.shell_damage_mult = 1.0
	caster.base_shell_damage_mult = 1.0
	# Mismatched recipe must fail
	bctx.register_unit(caster)
	assert(not evo_svc.request_fuse_recipe(caster, partner, &"anhei_prison", attr_svc, true, bctx))
	# Matching recipe succeeds and mounts declarative ModifierBundle via RuleService
	assert(evo_svc.request_fuse_recipe(caster, partner, &"guangming_dawn", attr_svc, true, bctx))
	assert(caster.attack_element_type == matrix.AttackElementType.DIVINE)
	assert(caster.get_meta(&"fused_recipe_id") == &"guangming_dawn")
	assert(caster.get_meta(&"fused_ability_id") == &"dawn_judgment")
	assert(caster.clazz.title == "光明破晓塔" and caster.clazz.tower_tier == 4)
	assert(caster.shell_damage_mult >= 2.5)

	# Verify all 3 fused abilities execute via formal .tres TowerFusionRecipe ability_bundle + RuleService dispatch
	var content_reg = load("res://System/combat/content_registry.gd")
	var payload_cls = load("res://System/combat/combat_event_payload.gd")
	var buff_svc = load("res://System/combat/buff_service.gd").new(attr_svc, ctrl_svc)
	bctx.set_buff_service(buff_svc)
	var shield_def = load("res://System/combat/buff_definition.gd").new()
	shield_def.buff_id = &"test_shield"
	shield_def.group_id = &"shield"
	shield_def.duration = 5.0
	var dummy_enemy = load("res://Unit/enemy/enemy.gd").new()
	dummy_enemy.max_health = 10000.0
	dummy_enemy.health = 10000.0
	dummy_enemy.use_layered_defense = true
	dummy_enemy.armor_shell_remaining = 20.0
	dummy_enemy.shield_remaining = 10.0
	dummy_enemy.move_speed = 5.0
	dummy_enemy.base_move_speed = 5.0
	buff_svc.acquire(shield_def, caster, dummy_enemy)
	assert(buff_svc.has_active_group(dummy_enemy, &"shield"))
	caster.attack_value = 40.0
	bctx.emit_combat_event(&"on_primary_hit", payload_cls.create(&"on_primary_hit", "t1", caster, dummy_enemy))
	bctx.advance_rules_only(0.0)
	assert(dummy_enemy.armor_shell_remaining < 20.0 and dummy_enemy.shield_remaining < 10.0 and dummy_enemy.health < 10000.0)
	assert(not buff_svc.has_active_group(dummy_enemy, &"shield"))
	assert(dummy_enemy.get_meta(&"regen_dispelled", false) == true)
	bctx._release_unit_bundles(caster.get_instance_id())

	var shackle_bundle: ModifierBundle = content_reg.get_tower_fusion_recipe(&"anhei_prison").get(&"ability_bundle")
	var shackle_scope = bctx.apply_unit_bundle(shackle_bundle, caster, "test_void_shackle")
	bctx.emit_combat_event(&"on_primary_hit", payload_cls.create(&"on_primary_hit", "t2", caster, dummy_enemy))
	bctx.advance_rules_only(0.0)
	bctx.emit_combat_event(&"on_primary_hit", payload_cls.create(&"on_primary_hit", "t2b", caster, dummy_enemy))
	bctx.advance_rules_only(0.0)
	assert(not ctrl_svc.is_allowed(dummy_enemy, &"CanMove") and is_equal_approx(dummy_enemy.move_speed, 3.25))
	bctx.advance_rules_only(0.65)
	assert(ctrl_svc.is_allowed(dummy_enemy, &"CanMove") and is_equal_approx(dummy_enemy.move_speed, 3.25))
	bctx.advance_rules_only(2.0)
	assert(is_equal_approx(dummy_enemy.move_speed, 5.0))
	shackle_scope.release_all()

	var nova_bundle: ModifierBundle = content_reg.get_tower_fusion_recipe(&"zhurong_firecat").get(&"ability_bundle")
	var nova_scope = bctx.apply_unit_bundle(nova_bundle, caster, "test_firecat_nova")
	var hp_before_nova: float = dummy_enemy.health
	for h_idx in range(5):
		bctx.emit_combat_event(&"on_primary_hit", payload_cls.create(&"on_primary_hit", "t3_%d" % h_idx, caster, dummy_enemy))
		bctx.advance_rules_only(0.0)
	assert(dummy_enemy.health < hp_before_nova and is_equal_approx(dummy_enemy.damage_taken_mult, 1.60))
	# Verify repeat hit refreshes 4.0s duration of all stacks without exceeding 3 stacks
	bctx.advance_rules_only(2.5)
	assert(is_equal_approx(dummy_enemy.damage_taken_mult, 1.60))
	bctx.emit_combat_event(&"on_primary_hit", payload_cls.create(&"on_primary_hit", "t3_refresh", caster, dummy_enemy))
	bctx.advance_rules_only(0.0)
	bctx.advance_rules_only(2.5)
	assert(is_equal_approx(dummy_enemy.damage_taken_mult, 1.60))
	bctx.advance_rules_only(1.6)
	assert(is_equal_approx(dummy_enemy.damage_taken_mult, 1.0))
	assert(dummy_enemy.get_meta(&"regen_dispelled", false) == false)
	nova_scope.release_all()
	buff_svc.clear_all()
	dummy_enemy.free()

	item_sys.pity_misses = 12
	item_sys.reset_session()
	assert(item_sys.backpack_items.is_empty() and item_sys.dust_balance == 0 and item_sys.pity_misses == 0)

	# Clean up unit-level fixtures before launching Main campaign flow
	for l in caster.runtime._stat_leases:
		attr_svc.release(l)
	caster.runtime._stat_leases.clear()
	bctx.clear()
	caster.free()
	partner.free()
	boss_unit.free()
	pop_hud.free()
	item_sys.free()

	# Phase 1: SaveProfileService multi-slot & unlock check
	var save_svc = load("res://System/save/save_profile_service.gd").new("user://saves_smoke_test")
	save_svc.create_or_reset_slot(1, "测试档案1")
	assert(save_svc.is_tower_unlocked("zhu_xian_crossbow") and not save_svc.is_tower_unlocked("hun_yuan_magic"))
	var rw_dict: Dictionary = save_svc.record_stage_clear(1, 120)
	assert(save_svc.is_tower_unlocked("hun_yuan_magic") and save_svc.is_stage_unlocked(2) and rw_dict.get("saved", false) == true)
	# #4: Corrupted field type recovery
	save_svc.profile["stash_items"] = "corrupted_string"
	save_svc.save_active()
	save_svc.load_slot(1)
	assert(save_svc.profile["stash_items"] is Array)

	# 6. End-to-End Campaign-20 + Spawning + Forge UI + Evolution Bar verification
	# Verify Main Menu has Campaign20Button & SaveAndStagePanel, then launch Campaign 20
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var index_scene = main.level_controller._cur_scene
	assert(index_scene != null and index_scene.find_child("Campaign20Button", true, false) != null and index_scene.get_node_or_null("SaveAndStagePanel") != null)
	# #2: Locked Stage 2 must be rejected without mutating current_stage_id
	main.level_controller.save_service.create_or_reset_slot(1, "隔离测试")
	assert(main.level_controller.start_campaign_20(2) == null and main.level_controller.current_stage_id == 1)
	var camp_lvl = main.level_controller.start_campaign_20(1)
	assert(camp_lvl != null)
	await process_frame
	await process_frame
	# #1: Opening blessing cannot be skipped; must pick a card to unlock start button
	assert(camp_lvl.draft_overlay.visible == true and camp_lvl.draft_overlay.allow_skip == false and camp_lvl.campaign_start_wave_button.disabled == true)
	camp_lvl.draft_overlay.close_draft()
	assert(camp_lvl.campaign_start_wave_button.disabled == true)
	camp_lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
	camp_lvl.combat_context.draft.apply_card(camp_lvl.combat_context.draft.current_offer[0], camp_lvl.combat_context, null, null, true)
	camp_lvl.draft_overlay.close_draft()
	assert(camp_lvl.campaign_start_wave_button.disabled == false)
	for tid in ["zhu_xian_crossbow", "jiu_xiao_thunder", "zhen_yue_cannon", "nan_ming_furnace", "xuan_ming_array", "tai_ji_stele", "ba_gua_aura"]:
		assert(camp_lvl.builder.skill_map.has(tid))
	assert(camp_lvl.enable_pantheon_blessings == true)
	assert(camp_lvl.wave_manager.use_population_cap_mode == true)
	assert(camp_lvl.wave_manager.wave_resources.size() == 40)
	assert(is_instance_valid(camp_lvl.population_hud))
	assert(is_instance_valid(camp_lvl.forge_overlay))
	assert(is_instance_valid(camp_lvl.evolution_bar))

	# Verify Wave 1 actually spawns in-memory Campaign EnemyResource via EnemySpawner
	camp_lvl.wave_manager.start_next_wave()
	var spawned_enemy: Node = null
	for _f in range(180):
		await physics_frame
		for e in get_nodes_in_group("enemy"):
			if e.has_method(&"process_pantheon_debuffs"):
				spawned_enemy = e
				break
		if is_instance_valid(spawned_enemy):
			break
	assert(is_instance_valid(spawned_enemy))
	var start_prog: float = spawned_enemy.progress
	for _mf in range(20):
		await physics_frame
	assert(spawned_enemy.progress > start_prog)

	# Bug #1: crisis_slow_boost applies when slowed + >=60% pop, and releases when external slow expires
	camp_lvl.combat_context.global_stats[&"crisis_slow_boost"] = 0.25
	camp_lvl.wave_manager.population_service.register_unit(999001, int(ceil(camp_lvl.wave_manager.population_service.max_population * 0.62)))
	var live_bs = root.get_node("SystemUtil").buff_system.buff_service
	var slow_def = load("res://System/combat/buff_definition.gd").new()
	slow_def.buff_id = &"test_ext_slow"
	slow_def.group_id = &"move_slow"
	slow_def.duration = 2.0
	var slow_mod = load("res://System/combat/attribute_modifier_def.gd").new()
	slow_mod.attribute = &"move_speed"
	slow_mod.op = load("res://System/combat/combat_types.gd").ModOp.MULTIPLY
	slow_mod.value = 0.8
	slow_def.modifiers.append(slow_mod)
	var base_spd: float = spawned_enemy.base_move_speed
	live_bs.acquire(slow_def, camp_lvl.builder, spawned_enemy)
	spawned_enemy.process_pantheon_debuffs(0.1)
	assert(spawned_enemy.move_speed < base_spd * 0.79)
	live_bs.remove_group(spawned_enemy, &"move_slow")
	spawned_enemy.process_pantheon_debuffs(0.1)
	assert(is_equal_approx(spawned_enemy.move_speed, base_spd))
	camp_lvl.wave_manager.population_service.unregister_unit(999001)

	# Verify Forge UI 3-to-1 merge + legendary recipe craft (Bug #2)
	var live_item_sys = main.item_system
	for _i in range(3):
		live_item_sys.backpack_items.append(merge_svc.generate_random_item(merge_svc.RarityTier.WHITE, camp_lvl.combat_context.rng))
	camp_lvl.forge_overlay.open_forge()
	camp_lvl.forge_overlay.select_indices([0, 1, 2])
	assert(camp_lvl.forge_overlay.action_merge_three())
	assert(live_item_sys.backpack_items.size() == 1)
	assert(live_item_sys.backpack_items[0].rarity_tier >= merge_svc.RarityTier.GREEN)
	live_item_sys.backpack_items.clear()
	live_item_sys.backpack_items.append(merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE, camp_lvl.combat_context.rng))
	live_item_sys.backpack_items.append(merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE, camp_lvl.combat_context.rng))
	live_item_sys.dust_balance = 100
	main.player_controller.set_wood(self, 10)
	camp_lvl.forge_overlay.refresh()
	camp_lvl.forge_overlay.select_indices([0, 1])
	assert(camp_lvl.forge_overlay.action_craft_legendary())
	assert(live_item_sys.backpack_items.size() == 1 and live_item_sys.backpack_items[0].rarity_tier == merge_svc.RarityTier.ORANGE)
	# Phase 4: Equip & Unequip via Forge Overlay
	var equip_host = main.unit_system.create_unit(towers[&"zhu_xian_crossbow"], 0)
	camp_lvl.turret_manager.add_child(equip_host)
	camp_lvl.forge_overlay.set_selected_unit(equip_host)
	camp_lvl.forge_overlay.select_indices([0])
	assert(camp_lvl.forge_overlay.action_equip_selected())
	assert(live_item_sys.backpack_items.is_empty() and equip_host.item_map.size() == 1)
	assert(camp_lvl.forge_overlay.action_unequip_selected(0))
	assert(live_item_sys.backpack_items.size() == 1 and equip_host.item_map.is_empty())
	camp_lvl.forge_overlay.close_forge()

	# Phase 2: hun_yuan_magic 3-form switch check
	var magic_tower = main.unit_system.create_unit(towers[&"hun_yuan_magic"], 0)
	camp_lvl.turret_manager.add_child(magic_tower)
	magic_tower.runtime.star_level = 2
	assert(magic_tower.switch_magic_form(&"meteor_fire"))
	assert(magic_tower.attack_element_type == matrix.AttackElementType.FIRE and magic_tower.splash_radius >= 3.0)
	# #6: Invalid form must return false and preserve active meteor_fire form
	assert(not magic_tower.switch_magic_form(&"invalid_form"))
	assert(magic_tower.attack_element_type == matrix.AttackElementType.FIRE and magic_tower.splash_radius >= 3.0)

	# Verify Evolution Bar selection + star up + explicit material picker fusion on formal Eastern towers
	var t_cannon = main.unit_system.create_unit(towers[&"zhen_yue_cannon"], 0)
	var t_thunder = main.unit_system.create_unit(towers[&"jiu_xiao_thunder"], 0)
	camp_lvl.turret_manager.add_child(t_cannon)
	camp_lvl.turret_manager.add_child(t_thunder)
	camp_lvl.combat_context.register_unit(t_cannon)
	camp_lvl.combat_context.register_unit(t_thunder)
	main.player_controller.set_money(self, 1000)
	var sig_bus = root.get_node("SignalBus")
	sig_bus.player_selected_units.emit({t_thunder.get_instance_id(): t_thunder}, Vector3.ZERO, 0)
	assert(camp_lvl._trigger_selected_star_up())
	sig_bus.player_selected_units.emit({t_cannon.get_instance_id(): t_cannon}, Vector3.ZERO, 0)
	assert(camp_lvl.evolution_bar.visible == true)
	assert(camp_lvl._trigger_selected_star_up())
	assert(t_cannon.runtime.star_level == 2 and t_thunder.runtime.star_level == 2)
	assert(camp_lvl._trigger_selected_fuse())
	assert(is_instance_valid(camp_lvl.material_picker) and camp_lvl.material_picker.visible)
	assert(camp_lvl.confirm_material_picker(0, &"guangming_dawn"))
	assert(t_cannon.clazz.title == "光明破晓塔" and t_cannon.get_meta(&"fused_ability_id") == &"dawn_judgment")

	# Verify target qualification checks (enemy / dead / multi-select / branch_at_star2 gate rejected)
	assert(not evo_svc.evolve_star(spawned_enemy, null))
	assert(not evo_svc.branch_attack_element(t_cannon, 2))  # t_cannon already tier 4 / branch disabled or test support
	assert(live_item_sys.grant_item(spawned_enemy, merge_svc.generate_random_item(merge_svc.RarityTier.WHITE, camp_lvl.combat_context.rng)) == null)
	sig_bus.player_selected_units.emit({t_cannon.get_instance_id(): t_cannon, camp_lvl.builder.get_instance_id(): camp_lvl.builder}, Vector3.ZERO, 0)
	assert(camp_lvl.evolution_bar.visible == false)
	assert(camp_lvl.draft_overlay.get_parent() is CanvasLayer and (camp_lvl.draft_overlay.get_parent() as CanvasLayer).layer >= 20)

	# Verify anhei_prison and zhurong_firecat via material picker
	var t_array = main.unit_system.create_unit(towers[&"xuan_ming_array"], 0)
	var t_stele = main.unit_system.create_unit(towers[&"tai_ji_stele"], 0)
	t_array.runtime.star_level = 2
	t_stele.runtime.star_level = 2
	camp_lvl.turret_manager.add_child(t_array)
	camp_lvl.turret_manager.add_child(t_stele)
	camp_lvl.combat_context.register_unit(t_array)
	camp_lvl.combat_context.register_unit(t_stele)
	sig_bus.player_selected_units.emit({t_array.get_instance_id(): t_array}, Vector3.ZERO, 0)
	main.player_controller.set_wood(main, 10)
	assert(camp_lvl._trigger_selected_fuse())
	var stele_idx: int = camp_lvl._picker_candidates.find(t_stele)
	assert(stele_idx >= 0 and camp_lvl.confirm_material_picker(stele_idx, &"anhei_prison"))
	assert(t_array.clazz.title == "暗黑狱锁塔" and t_array.get_meta(&"fused_ability_id") == &"void_shackle")

	# Bug #3 tightened: non-kill removal (&"removed") and leak (&"leaked") must NOT win; actual &"killed" wins
	camp_lvl.wave_manager.cancel_spawning()
	main.level_controller._battle_finished = false
	main.level_controller.result.clear()
	camp_lvl.wave_manager.is_game_over = false
	camp_lvl.wave_manager.all_spawning_finished = true
	camp_lvl.wave_manager.live_enemies.clear()
	var final_boss_res = camp_lvl.wave_manager.wave_resources[39].enemy_spawner_resource[-1].enemy_resource
	var final_boss_removed = main.unit_system.create_unit(final_boss_res, 1)
	camp_lvl.add_child(final_boss_removed)
	camp_lvl.wave_manager.register_enemy(final_boss_removed, 40)
	final_boss_removed.do_logical_death(&"removed")
	await process_frame
	assert(camp_lvl.wave_manager.final_boss_killed == false)
	assert(main.level_controller.result.get("is_win", true) == false)

	main.level_controller._battle_finished = false
	main.level_controller.result.clear()
	camp_lvl.wave_manager.is_game_over = false
	camp_lvl.wave_manager.all_spawning_finished = true
	camp_lvl.wave_manager.live_enemies.clear()
	var final_boss_killed_unit = main.unit_system.create_unit(final_boss_res, 1)
	camp_lvl.add_child(final_boss_killed_unit)
	camp_lvl.wave_manager.register_enemy(final_boss_killed_unit, 40)
	final_boss_killed_unit.do_logical_death(&"killed")
	await process_frame
	assert(camp_lvl.wave_manager.final_boss_killed == true)
	assert(main.level_controller.result.get("is_win", false) == true)

	main.queue_free()
	await process_frame
	await process_frame

	print("FULL_FIVE_LAYER_INTEGRATION_OK")
	quit(0)
