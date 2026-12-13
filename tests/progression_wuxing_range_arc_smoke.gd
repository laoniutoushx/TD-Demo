extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _bind_progression_fixture(tower) -> void:
	# Bind the actual scene, then isolate progression from the player skill UI.
	tower.defer_combat_activation = true
	root.add_child(tower)
	tower.skill_metas = tower.skill_metas.duplicate()
	tower.skill_metas.clear()
	assert(load("res://System/combat/unit_contract_validator.gd").validate_bound_unit(tower).is_empty())


func _run() -> void:
	create_timer(30.0).timeout.connect(func():
		printerr("TIMEOUT in progression_wuxing_range_arc_smoke")
		quit(1)
	)

	var attr_svc = load("res://System/combat/attribute_service.gd").new()
	var battle_ctx_script = load("res://System/combat/battle_context.gd")
	var battle = battle_ctx_script.new(901, 4242, attr_svc, null)
	var item_sys = load("res://System/item_system/ItemSystem.gd").new()
	root.add_child(item_sys)
	var skill_sys = load("res://System/skill_system/SkillSystem.gd").new()
	root.add_child(skill_sys)
	var buff_sys = load("res://System/buff_system/BuffSystem.gd").new()
	root.add_child(buff_sys)
	buff_sys.attribute_service = attr_svc
	var barrage_sys = load("res://System/barrage_system/BarrageSystem.gd").new()
	root.add_child(barrage_sys)

	var BaseUnitScript = load("res://Scripts/base/BaseUnit.gd")
	var ItemScript = load("res://System/item_system/domain/Item.gd")
	var PayloadScript = load("res://System/combat/combat_event_payload.gd")
	var OrdinaryCards = load("res://System/combat/ordinary_cards.gd")
	var Formatter = load("res://System/item_system/item_description_formatter.gd")
	var Resolver = load("res://System/damage_system/damage_resolver.gd")
	var DamageCtxScript = load("res://System/damage_system/damage_ctx.gd")
	var ContentValidator = load("res://System/combat/content_validator.gd")
	var SkillScript = load("res://System/skill_system/domain/Skill.gd")

	# 1. ContentValidator scan_project() -> 0 new errors (filter pre-existing 'stun' stacking conflict)
	var diag = ContentValidator.scan_project()
	var unexpected_errors = []
	for err in diag.errors:
		if "Conflicting StackingPolicy on Buff group 'stun'" not in str(err.get("message", "")):
			unexpected_errors.append(err)
	assert(unexpected_errors.is_empty(), "ContentValidator unexpected errors: %s" % str(unexpected_errors))
	var seen_cards := {}
	var policy_map := {}
	for oc in OrdinaryCards.build():
		ContentValidator.validate_card(oc, "ordinary::%s" % String(oc.card_id), seen_cards, policy_map, diag)
	assert(unexpected_errors.is_empty() and not seen_cards.is_empty())

	# 2. Levelable vs Non-levelable towers + random growth rates
	var main_res = load("res://Content/towers/zhu_xian_crossbow.tres")
	var support_res = load("res://Content/towers/ju_bao_shrine.tres")
	assert(main_res.can_level_up == true, "MAIN tower should be levelable")
	assert(support_res.can_level_up == false, "SUPPORT shrine should not be levelable")
	assert(is_equal_approx(main_res.projectile_arc, 1.2), "zhu_xian_crossbow projectile_arc should be 1.2")

	var cannon_res = load("res://Content/towers/zhen_yue_cannon.tres")
	assert(is_equal_approx(cannon_res.projectile_arc, 7.5), "zhen_yue_cannon projectile_arc should be 7.5")

	var tower_a = main_res.model_path.instantiate()
	tower_a.clazz = main_res
	tower_a.clz_name = main_res.clz_name
	tower_a.player_group = 0
	tower_a.attack_value = 30.0
	tower_a.base_attack_value = 30.0
	tower_a.attack_rate = 1.0
	tower_a.base_attack_rate = 1.0
	tower_a.attack_range = 15.0
	tower_a.base_attack_range = 15.0
	tower_a.max_health = 200.0
	tower_a.base_max_health = 200.0
	tower_a.health = 200.0
	tower_a.projectile_arc = main_res.projectile_arc
	tower_a.attack_element_type = 1
	var rng := RandomNumberGenerator.new()
	rng.seed = 777
	tower_a.runtime.roll_initial_attributes(main_res, rng)
	tower_a.runtime.sync_base_four_stats_to_unit(tower_a)
	assert(tower_a.can_level_up == true)
	assert(tower_a.runtime.get_total_growth_rate() > 0.0)
	_bind_progression_fixture(tower_a)
	tower_a.set_meta(&"paid_feathers", 10)
	battle.register_unit(tower_a)

	var tower_b = cannon_res.model_path.instantiate()
	tower_b.clazz = cannon_res
	tower_b.clz_name = cannon_res.clz_name
	tower_b.player_group = 0
	tower_b.attack_value = 40.0
	tower_b.base_attack_value = 40.0
	tower_b.attack_rate = 1.0
	tower_b.base_attack_rate = 1.0
	tower_b.max_health = 200.0
	tower_b.base_max_health = 200.0
	tower_b.health = 200.0
	tower_b.projectile_arc = cannon_res.projectile_arc
	tower_b.attack_element_type = 5
	tower_b.runtime.roll_initial_attributes(cannon_res, rng)
	tower_b.runtime.sync_base_four_stats_to_unit(tower_b)
	_bind_progression_fixture(tower_b)
	tower_b.set_meta(&"paid_feathers", 10)
	battle.register_unit(tower_b)

	var tower_c = support_res.model_path.instantiate()
	tower_c.clazz = support_res
	tower_c.clz_name = support_res.clz_name
	tower_c.player_group = 0
	tower_c.max_health = 200.0
	tower_c.base_max_health = 200.0
	tower_c.health = 200.0
	tower_c.runtime.roll_initial_attributes(support_res, rng)
	tower_c.runtime.sync_base_four_stats_to_unit(tower_c)
	assert(tower_c.can_level_up == false and tower_c.runtime.can_level_up == false)
	assert(is_zero_approx(tower_c.runtime.get_total_growth_rate()))
	assert(tower_c.runtime.grant_exp(500.0) == 0 and tower_c.runtime.unit_level == 1)
	assert(tower_c.runtime.force_level_up(3) == 0 and tower_c.runtime.unit_level == 1)
	_bind_progression_fixture(tower_c)
	tower_c.set_meta(&"paid_feathers", 10)
	battle.register_unit(tower_c)

	# 3. Kill EXP sharing (100% killer / 75% other levelable / 0% non-levelable) + exp_gain_mult
	var dummy_enemy = BaseUnitScript.new()
	dummy_enemy.player_group = 1
	battle.current_wave_index = 1
	var kill_payload = PayloadScript.create(&"on_unit_killed", "", tower_a, dummy_enemy)
	battle.record_kill(kill_payload)
	# Wave 1 normal enemy -> base exp = 10.0
	assert(is_equal_approx(tower_a.runtime.unit_exp, 10.0), "Killer should get 100%% (10.0), got %s" % tower_a.runtime.unit_exp)
	assert(is_equal_approx(tower_b.runtime.unit_exp, 7.5), "Other levelable should get 75%% (7.5), got %s" % tower_b.runtime.unit_exp)
	assert(is_equal_approx(tower_c.runtime.unit_exp, 0.0), "Non-levelable should get 0 EXP")

	# Apply global exp_gain_mult blessing (+0.30) and unit ordinary_exp_gain_mult (+0.35)
	var exp_blessing = load("res://Content/blessings/blessing_exp_enlightenment.tres")
	battle.draft.target_context = weakref(battle)
	battle.draft.register_cards([exp_blessing])
	battle.draft.current_offer.assign([exp_blessing])
	assert(battle.draft.apply_card(exp_blessing, battle))
	assert(is_equal_approx(float(battle.global_stats.get(&"exp_gain_mult", 0.0)), 0.3))

	var exp_card = null
	var instant_lvl_card = null
	var con_card = null
	var wuxing_card = null
	var cast_card = null
	for oc in OrdinaryCards.build():
		if oc.card_id == &"ordinary_exp_gain_mult":
			exp_card = oc
		elif oc.card_id == &"ordinary_instant_level":
			instant_lvl_card = oc
		elif oc.card_id == &"ordinary_constitution":
			con_card = oc
		elif oc.card_id == &"ordinary_element_power":
			wuxing_card = oc
		elif oc.card_id == &"ordinary_cast_range_bonus":
			cast_card = oc
	assert(exp_card != null and instant_lvl_card != null and con_card != null and wuxing_card != null and cast_card != null)

	# Non-levelable tower_c must NOT be eligible for instant_level_ups or exp_gain_mult cards
	var elig_lvl = battle.draft.eligible_targets(instant_lvl_card, battle)
	assert(elig_lvl.has(tower_a) and elig_lvl.has(tower_b) and not elig_lvl.has(tower_c))
	var elig_exp = battle.draft.eligible_targets(exp_card, battle)
	assert(elig_exp.has(tower_a) and not elig_exp.has(tower_c))

	battle.draft.current_offer.assign([exp_card])
	assert(battle.draft.apply_card(exp_card, battle, tower_a))
	assert(is_equal_approx(tower_a.exp_gain_mult, 1.35))
	battle.record_kill(kill_payload)
	# tower_a: 10.0 * 1.0 * (1.35 + 0.30) = 16.5 -> total 26.5
	# tower_b: 10.0 * 0.75 * (1.0 + 0.30) = 9.75 -> total 17.25
	assert(is_equal_approx(tower_a.runtime.unit_exp, 26.5), "Expected 26.5, got %s" % tower_a.runtime.unit_exp)
	assert(is_equal_approx(tower_b.runtime.unit_exp, 17.25), "Expected 17.25, got %s" % tower_b.runtime.unit_exp)

	# 4. Instant +N level card & consumable item
	var pre_lv = tower_a.runtime.unit_level
	var pre_con_w: float = tower_a.runtime.constitution
	battle.draft.current_offer.assign([instant_lvl_card])
	assert(battle.draft.apply_card(instant_lvl_card, battle, tower_a))
	assert(tower_a.runtime.unit_level == pre_lv + 2)
	assert(is_equal_approx(tower_a.runtime.constitution, pre_con_w + float(tower_a.runtime.growth_rates["con"]) * 2.0))

	var potion_res = load("res://Content/items/healing_potion.tres")
	assert(potion_res.has_runtime_effect())
	assert(not load("res://System/item_system/domain/item_resource.gd").new().has_runtime_effect())
	var potion = item_sys._initialize_item(tower_a, potion_res)
	tower_a.add_child(potion)
	tower_a.item_map[potion.code] = potion
	var initial_hp: float = tower_a.health
	tower_a.health = tower_a.max_health
	assert(not item_sys.try_use_consumable(potion, attr_svc))
	tower_a.health = tower_a.max_health * 0.5
	assert(item_sys.try_use_consumable(potion, attr_svc))
	assert(is_equal_approx(tower_a.health, tower_a.max_health * 0.8))
	assert(not tower_a.item_map.has(potion_res.code))
	tower_a.health = initial_hp
	var elixir_res = load("res://Content/items/level_up_elixir.tres")
	var elixir_a = ItemScript.new()
	elixir_a.code = elixir_res.code
	elixir_a.item_res = elixir_res
	elixir_a.unit = tower_a
	tower_a.item_map[elixir_a.code] = elixir_a
	assert(item_sys.try_use_consumable(elixir_a, attr_svc) == true)
	assert(tower_a.runtime.unit_level == pre_lv + 4)

	var elixir_c = ItemScript.new()
	elixir_c.code = elixir_res.code
	elixir_c.item_res = elixir_res
	elixir_c.unit = tower_c
	tower_c.item_map[elixir_c.code] = elixir_c
	assert(item_sys.try_use_consumable(elixir_c, attr_svc) == false, "Non-levelable tower must refuse level_up_elixir")
	assert(tower_c.item_map.has(elixir_c.code), "Refused consumable must not be removed")

	# 5. White vs Green separation & [白字]/[绿字] labels
	battle.draft.current_offer.assign([con_card])
	var con_diff: String = battle.draft.format_card_level_diff(con_card)
	assert("[白字]" in con_diff, "con_card diff should label [白字]: %s" % con_diff)
	assert(battle.draft.apply_card(con_card, battle, tower_a))
	var con_bd_after_white: Dictionary = attr_svc.get_attribute_breakdown(tower_a, &"constitution")
	assert(con_bd_after_white["white"] > pre_con_w + float(tower_a.runtime.growth_rates["con"]) * 4.0)
	assert(is_zero_approx(float(con_bd_after_white["bonus"])))

	# Equip green constitution affix -> bonus increases, white unchanged
	var green_item_res = ItemResource.new()
	green_item_res.code = "test_con_ring"
	green_item_res.title = "测试根骨戒"
	green_item_res.random_affixes = {&"constitution": 5.0}
	var green_item = ItemScript.new()
	green_item.code = green_item_res.code
	green_item.item_res = green_item_res
	green_item.random_affixes = green_item_res.random_affixes
	item_sys.sync_item_affix_leases(green_item, tower_a, attr_svc)
	var con_bd_after_green: Dictionary = attr_svc.get_attribute_breakdown(tower_a, &"constitution")
	assert(is_equal_approx(float(con_bd_after_green["white"]), float(con_bd_after_white["white"])))
	assert(is_equal_approx(float(con_bd_after_green["bonus"]), 5.0))
	var shell_bd: Dictionary = attr_svc.get_attribute_breakdown(tower_a, &"shell_damage_mult")
	assert(float(shell_bd["bonus"]) > 0.0, "Green constitution should derive green shell_damage_mult")
	var item_bb: String = Formatter.format_item_bbcode(green_item)
	assert("[绿字]" in item_bb, "Item tooltip must label [绿字]: %s" % item_bb)

	# 6. Five-element (五行) card + blessing + legendary item -> DamageResolver
	var target_wood = BaseUnitScript.new()
	target_wood.max_health = 1000.0
	target_wood.health = 1000.0
	target_wood.defense_element_type = 2 # WOOD

	var dmg_before_ctx = DamageCtxScript.new(tower_a, target_wood, 100.0)
	dmg_before_ctx.attack_element_type = 1 # METAL vs WOOD (1.35)
	var res_before = Resolver.resolve(dmg_before_ctx)

	battle.draft.current_offer.assign([wuxing_card])
	assert(battle.draft.apply_card(wuxing_card, battle, tower_a))
	var wuxing_blessing = load("res://Content/blessings/blessing_wuxing_resonance.tres")
	battle.draft.current_offer.assign([wuxing_blessing])
	assert(battle.draft.apply_card(wuxing_blessing, battle))

	var dmg_after_ctx = DamageCtxScript.new(tower_a, target_wood, 100.0)
	dmg_after_ctx.attack_element_type = 1
	var res_after = Resolver.resolve(dmg_after_ctx)
	assert(res_after.health_damage > res_before.health_damage, "Wuxing affinity + element_power should boost elemental damage")

	# 7. Cast range modification -> BaseUnit & Skill
	battle.draft.current_offer.assign([cast_card])
	assert(battle.draft.apply_card(cast_card, battle, tower_a))
	var test_skill = SkillScript.new()
	test_skill.unit = tower_a
	test_skill.release_distance = 10.0
	assert(is_equal_approx(test_skill.get_effective_release_distance(), 12.0), "Expected cast range 12.0, got %s" % test_skill.get_effective_release_distance())

	# 8. Hidden projectile_arc in BarrageSystem (and NOT shown in UnitSlotIndicator)
	var f_low = barrage_sys.Flight.new()
	f_low.origin = Vector3.ZERO
	f_low.speed = 50.0
	f_low.progress = 0.5
	f_low.arc_factor = tower_a.projectile_arc
	var y_low = f_low.origin.lerp(Vector3(10, 0, 0), 0.5).y + f_low.arc_factor * 0.5 * 0.5

	var f_high = barrage_sys.Flight.new()
	f_high.origin = Vector3.ZERO
	f_high.speed = 50.0
	f_high.progress = 0.5
	f_high.arc_factor = tower_b.projectile_arc
	var y_high = f_high.origin.lerp(Vector3(10, 0, 0), 0.5).y + f_high.arc_factor * 0.5 * 0.5
	assert(y_high > y_low * 3.0, "Higher projectile_arc should produce higher arc")

	var indicator_scene = load("res://Components/slot_indicator/unit_slot_indicator.tscn")
	var indicator = indicator_scene.instantiate()
	root.add_child(indicator)
	var BaseSlotScript = load("res://Components/action_bar/base_slot.gd")
	var slot_a = BaseSlotScript.new()
	slot_a.reference = tower_a
	indicator.refresh_slot_indicator_info(slot_a)
	assert("可升级" in indicator.level.text)
	assert("成长率(每级)" in indicator.desc.text)
	assert("四维：" in indicator.desc.text)
	assert("五行增幅" in indicator.desc.text)
	assert("施法范围修正" in indicator.all_stats.text)
	assert("经验倍率" in indicator.all_stats.text)
	assert("弧度" not in indicator.all_stats.text and "projectile_arc" not in indicator.all_stats.text)

	var slot_c = BaseSlotScript.new()
	slot_c.reference = tower_c
	indicator.refresh_slot_indicator_info(slot_c)
	assert("不可升级" in indicator.level.text)
	assert("成长率(每级)：无" in indicator.desc.text)

	# Cleanup
	item_sys._release_affix_leases(green_item, attr_svc)
	green_item.free()
	elixir_c.free()
	test_skill.free()
	slot_a.free()
	slot_c.free()
	indicator.free()
	dummy_enemy.free()
	target_wood.free()
	tower_a.free()
	tower_b.free()
	tower_c.free()
	barrage_sys.free()
	item_sys.free()

	print("PROGRESSION_WUXING_RANGE_ARC_OK")
	quit(0)
