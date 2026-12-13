extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	create_timer(30.0).timeout.connect(func():
		printerr("unit_and_buff_hover_indicator_smoke: TIMEOUT")
		quit(1)
	)
	var registry = load("res://System/combat/content_registry.gd")
	var sig_bus = root.get_node("SignalBus")

	var main = (load("res://Main.tscn") as PackedScene).instantiate()
	root.size = Vector2i(1280, 800)
	root.add_child(main)
	for _f in 8:
		await process_frame

	var lc = main.level_controller
	lc.save_service.create_or_reset_slot(1, "悬停面板验收档")
	var camp_lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(camp_lvl))
	for _f in 15:
		await process_frame

	# Dismiss opening draft overlay so BattleInput.world_idle() is true.
	if camp_lvl.draft_overlay.visible:
		camp_lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
		assert(not camp_lvl.combat_context.draft.current_offer.is_empty())
		camp_lvl.draft_overlay._on_pick_card(camp_lvl.combat_context.draft.current_offer[0])
		for _f in 5:
			await process_frame
	assert(not camp_lvl.draft_overlay.visible)

	# 1. Test Turret unit hover indicator (all attributes + no dummy TargetType)
	var towers: Dictionary = registry.get_towers()
	var turret_res = null
	for t in towers.values():
		if t != null and t.get(&"model_path") != null and is_instance_valid(t.model_path):
			turret_res = t
			break
	assert(turret_res != null)

	var turret = turret_res.model_path.instantiate()
	turret.clazz = turret_res
	turret.player_group = 0
	camp_lvl.add_child(turret)
	for _f in 3:
		await process_frame

	var attr_svc = main.buff_system.attribute_service
	# 1a. Verify WC3 White + Green formula on AttributeService
	var wc3_unit = load("res://Scripts/base/BaseUnit.gd").new()
	wc3_unit.base_attack_value = 100.0
	wc3_unit.attack_value = 100.0
	var g_flat = attr_svc.acquire_modifier(wc3_unit, &"attack_value", CombatTypes.ModOp.FLAT_ADD, 50.0, &"test_green_flat", CombatTypes.StackingPolicy.INDEPENDENT, false)
	var g_pct = attr_svc.acquire_modifier(wc3_unit, &"attack_value", CombatTypes.ModOp.PERCENT_ADD, 0.30, &"test_green_pct", CombatTypes.StackingPolicy.INDEPENDENT, false)
	var bd1: Dictionary = attr_svc.get_attribute_breakdown(wc3_unit, &"attack_value")
	assert(is_equal_approx(float(bd1["white"]), 100.0), "WC3 white expected 100, got %s" % str(bd1))
	assert(is_equal_approx(float(bd1["effective"]), 180.0), "WC3 effective expected 180 (100+30+50), got %s" % str(bd1))
	assert(is_equal_approx(float(bd1["bonus"]), 80.0), "WC3 bonus expected 80, got %s" % str(bd1))
	var b_flat = attr_svc.acquire_modifier(wc3_unit, &"attack_value", CombatTypes.ModOp.FLAT_ADD, 20.0, &"test_base_flat", CombatTypes.StackingPolicy.INDEPENDENT, true)
	var bd2: Dictionary = attr_svc.get_attribute_breakdown(wc3_unit, &"attack_value")
	assert(is_equal_approx(float(bd2["white"]), 120.0), "WC3 white after base +20 expected 120, got %s" % str(bd2))
	assert(is_equal_approx(float(bd2["effective"]), 206.0), "WC3 effective expected 206 (120+36+50), got %s" % str(bd2))
	assert(is_equal_approx(float(bd2["bonus"]), 86.0), "WC3 bonus expected 86, got %s" % str(bd2))
	attr_svc.release(g_flat)
	attr_svc.release(g_pct)
	attr_svc.release(b_flat)
	wc3_unit.free()

	var test_leases: Array = [
		attr_svc.acquire_modifier(turret, &"hit_chance", CombatTypes.ModOp.FLAT_ADD, 0.25),
		attr_svc.acquire_modifier(turret, &"armor_amount", CombatTypes.ModOp.FLAT_ADD, -3.0),
		attr_svc.acquire_modifier(turret, &"crit_chance", CombatTypes.ModOp.FLAT_ADD, 0.25),
		attr_svc.acquire_modifier(turret, &"spell_crit_chance", CombatTypes.ModOp.FLAT_ADD, 0.15),
		attr_svc.acquire_modifier(turret, &"armor_pen", CombatTypes.ModOp.FLAT_ADD, 0.30),
		attr_svc.acquire_modifier(turret, &"magic_pen", CombatTypes.ModOp.FLAT_ADD, 0.20),
		attr_svc.acquire_modifier(turret, &"boss_dmg", CombatTypes.ModOp.FLAT_ADD, 0.40),
		attr_svc.acquire_modifier(turret, &"evasion_chance", CombatTypes.ModOp.FLAT_ADD, 0.12),
		attr_svc.acquire_modifier(turret, &"pierce_count", CombatTypes.ModOp.FLAT_ADD, 2.0),
		attr_svc.acquire_modifier(turret, &"splash_radius", CombatTypes.ModOp.FLAT_ADD, 3.5),
		attr_svc.acquire_modifier(turret, &"cooldown_scale", CombatTypes.ModOp.MULTIPLY, 0.80),
		attr_svc.acquire_modifier(turret, &"health_recove_rate_factor", CombatTypes.ModOp.FLAT_ADD, 12.0),
		attr_svc.acquire_modifier(turret, &"mana_recove_rate_factor", CombatTypes.ModOp.FLAT_ADD, 4.5),
		attr_svc.acquire_modifier(turret, &"crit_chance_resist", CombatTypes.ModOp.FLAT_ADD, 0.18),
		attr_svc.acquire_modifier(turret, &"max_hit_hp_ratio", CombatTypes.ModOp.FLAT_ADD, 0.35),
	]

	sig_bus.player_selected_units.emit({turret.get_instance_id(): turret}, Vector3.ZERO, 0)
	await process_frame

	var sel_bar: GridContainer = camp_lvl.action_bar.selection_bar
	assert(sel_bar.get_child_count() >= 1)
	var sel_slot = sel_bar.get_child(0)
	assert(is_instance_valid(sel_slot) and sel_slot.reference == turret)

	sel_slot.mouse_entered.emit()
	for _f in 4:
		await process_frame

	var u_ind = main.unit_slot_indicator
	assert(is_instance_valid(u_ind) and u_ind.visible and is_equal_approx(u_ind.modulate.a, 1.0))

	var unit_text := "\n".join([
		u_ind.title.text,
		u_ind.level.text,
		u_ind.money_cost.text,
		u_ind.wood_cost.text,
		u_ind.health.text,
		u_ind.mana.text,
		u_ind.desc.text,
		u_ind.element_phase.text,
		u_ind.damage.text,
		u_ind.attack_num.text,
		u_ind.attack_range.text,
		u_ind.target_type.text,
		u_ind.all_stats.text,
	])
	assert(not unit_text.contains("目标类型：地面、单位"))
	assert(u_ind.all_stats.text.contains("[color=#4ADE80]+"), "Missing green bonus color in AllStats")
	assert(u_ind.all_stats.text.contains("[color=#F87171]-"), "Missing red debuff color in AllStats")
	for expected in [
		"命中率", "金币消耗", "木材消耗", "护壳", "护盾", "攻击法球", "当前状态",
		"硬控抗性", "人口占位", "击杀奖励", "词缀", "单位标签", "羁绊标签", "免疫标签", "转向", "成长率",
		"物理暴击", "法术暴击", "护甲穿透", "法术穿透",
		"首领增伤", "破壳倍率", "闪避率", "穿透",
		"溅射", "冷却倍率", "生命回复", "比例回血",
		"法力回复", "抗暴击率", "抗暴伤", "抗比例伤",
		"单次承伤上限", "弹跳", "护甲", "魔抗",
		"伤害倍率", "承伤倍率", "攻属：", "防属：",
	]:
		assert(unit_text.contains(expected), "Unit indicator missing '%s'" % expected)

	sel_slot.mouse_exited.emit()
	await process_frame
	assert(not u_ind.visible)

	# 2. Test Enemy unit hover indicator (attack_range == 0, armor_shell, EnemyResource resistances/affixes)
	var enemy_res = load("res://Unit/enemy/resources/01_cow.tres").duplicate(true)
	enemy_res.clz_name = "test_armored_enemy"
	enemy_res.title = "玄甲妖兽"
	enemy_res.max_health = 1000.0
	enemy_res.move_speed = 6.5
	enemy_res.attack_range = 0.0
	enemy_res.use_layered_defense = true
	enemy_res.armor_shell = 300.0
	enemy_res.armor_amount = 15.0
	enemy_res.magic_resistance = 0.25
	enemy_res.hard_control_resist = 0.30
	enemy_res.slow_resist = 0.20
	enemy_res.periodic_debuff_resist = 0.15
	enemy_res.population_weight = 2
	enemy_res.tree_damage = 3
	enemy_res.affixes.assign([&"swift", &"armored"])

	var enemy_scene = (load("res://Unit/enemy/scenes/cow.tscn") as PackedScene).instantiate()
	enemy_scene.clazz = enemy_res
	enemy_scene.player_group = 1
	camp_lvl.add_child(enemy_scene)
	for _f in 3:
		await process_frame
	enemy_scene.armor_shell_remaining = 300.0
	enemy_scene.attack_range = 0.0

	if "--legacy-unit-hud" not in OS.get_cmdline_user_args():
		var bars: Variant = get_first_node_in_group(&"screen_health_bars")
		var enemy_id: int = enemy_scene.get_instance_id()
		var previous_health: float = enemy_scene.health
		var snapshot: float = bars.states[enemy_id].health
		enemy_scene.health -= 1.0
		sig_bus.unit_take_damage.emit(enemy_id, enemy_scene, 1.0)
		enemy_scene.health -= 2.0
		sig_bus.unit_take_damage.emit(enemy_id, enemy_scene, 2.0)
		assert(is_equal_approx(enemy_scene.health, previous_health - 3.0), "Logic health updates immediately")
		assert(bars._dirty_ids.has(enemy_id) and bars.states[enemy_id].health == snapshot, "HUD damage signals share a pending update")
		await process_frame
		await process_frame
		assert(not bars._dirty_ids.has(enemy_id) and is_equal_approx(bars.states[enemy_id].health, enemy_scene.health), "HUD reconciles the final health snapshot")
		enemy_scene.health = previous_health

	sig_bus.player_selected_units.emit({enemy_scene.get_instance_id(): enemy_scene}, Vector3.ZERO, 0)
	await process_frame
	var enemy_slot = sel_bar.get_child(0)
	enemy_slot.mouse_entered.emit()
	for _f in 4:
		await process_frame
	assert(u_ind.visible and is_equal_approx(u_ind.modulate.a, 1.0))
	var enemy_text := "\n".join([
		u_ind.health.text,
		u_ind.attack_range.text,
		u_ind.all_stats.text,
	])
	for expected_e in ["移速", "护壳", "硬控抗性", "减速抗性", "持续减益抗性", "词缀"]:
		assert(enemy_text.contains(expected_e), "Enemy indicator missing '%s'" % expected_e)
	enemy_slot.mouse_exited.emit()
	await process_frame

	# 3. Test BuffService + Legacy Buff hover indicator
	sig_bus.player_selected_units.emit({turret.get_instance_id(): turret}, Vector3.ZERO, 0)
	await process_frame

	var buff_svc: BuffService = main.buff_system.buff_service
	var dmg_eff := preload("res://System/combat/effects/damage_effect.gd").new()
	dmg_eff.damage_multiplier = 0.0
	dmg_eff.flat_bonus = 12.0

	var mod_def := AttributeModifierDef.new()
	mod_def.attribute = &"attack_value"
	mod_def.op = CombatTypes.ModOp.FLAT_ADD
	mod_def.value = 35.0
	mod_def.affects_base = true

	var hit_mod_def := AttributeModifierDef.new()
	hit_mod_def.attribute = &"hit_chance"
	hit_mod_def.op = CombatTypes.ModOp.FLAT_ADD
	hit_mod_def.value = 0.25

	var test_buff_def := BuffDefinition.new()
	test_buff_def.buff_id = &"test_hover_buff"
	test_buff_def.group_id = &"test_hover_buff"
	test_buff_def.title = "烈焰印记"
	test_buff_def.desc = "测试用状态效果"
	test_buff_def.icon_path = "res://icon.svg"
	test_buff_def.lifetime_mode = CombatTypes.LifetimeMode.TIMED
	test_buff_def.duration = 8.0
	test_buff_def.period = 1.0
	test_buff_def.stacking = CombatTypes.StackingPolicy.STACK
	test_buff_def.max_stacks = 5
	test_buff_def.tags.assign([&"buff", &"burn"])
	test_buff_def.modifiers.assign([mod_def, hit_mod_def])
	test_buff_def.controls.assign([&"CanMove"])
	test_buff_def.periodic_effects.assign([dmg_eff])

	var b_lease1 := buff_svc.acquire(test_buff_def, turret, turret)
	var b_lease2 := buff_svc.acquire(test_buff_def, turret, turret)
	assert(b_lease1.is_valid() and b_lease2.is_valid())

	var power_res = load("res://System/buff_system/resources/power_buff.tres")
	var legacy_buff = power_res.buff_script.new()
	assert(is_instance_valid(legacy_buff))
	legacy_buff.code = "legacy_test_buff"
	legacy_buff.title = "旧版战吼"
	legacy_buff.desc = "提升攻击力"
	legacy_buff.icon_path = "res://icon.svg"
	legacy_buff.prop = "attack_value"
	legacy_buff.value = 15.0
	legacy_buff.value_unit = 1 # VALUE
	legacy_buff.value_dir = 0 # POSITIVE
	legacy_buff.type = 1
	legacy_buff.cooldown = 10.0
	turret.buff_map[legacy_buff.code] = legacy_buff
	legacy_buff.apply(turret, turret)
	legacy_buff.change_state(1) # Cool_Down
	sig_bus.buff_enter.emit(legacy_buff, turret)
	await process_frame

	var buff_bar: GridContainer = camp_lvl.action_bar.buff_bar
	assert(buff_bar.get_child_count() >= 2)

	var svc_slot = null
	var leg_slot = null
	for child in buff_bar.get_children():
		var bs = child
		if bs == null or not bs.has_method(&"set_buff_snapshot"):
			continue
		assert(bs.mouse_entered.is_connected(bs._on_mouse_entered))
		assert(bs.mouse_exited.is_connected(bs._on_mouse_exited))
		if not bs.buff_snapshot.is_empty():
			svc_slot = bs
		elif is_instance_valid(bs.reference) and bs.reference.get_script() != null:
			leg_slot = bs
	assert(is_instance_valid(svc_slot) and is_instance_valid(leg_slot))

	var b_ind = main.buff_slot_indicator
	assert(is_instance_valid(b_ind))

	# Hover BuffService slot
	svc_slot.mouse_entered.emit()
	for _f in 4:
		await process_frame
	assert(b_ind.visible and is_equal_approx(b_ind.modulate.a, 1.0))
	assert(b_ind.title.text == "烈焰印记")
	assert(b_ind.meta.text.contains("x2/5"))
	assert(b_ind.duration.text.contains("剩余："))
	for expected_b in ["测试用状态效果", "攻击力 +35 [白字]", "命中率 +25.0% [绿字]", "禁止移动", "周期效果", "层数叠加"]:
		assert(b_ind.desc.text.contains(expected_b), "Buff indicator missing '%s'" % expected_b)

	svc_slot.mouse_exited.emit()
	await process_frame
	assert(not b_ind.visible)

	# Hover legacy Buff slot
	leg_slot.mouse_entered.emit()
	for _f in 4:
		await process_frame
	assert(b_ind.visible and is_equal_approx(b_ind.modulate.a, 1.0))
	assert(b_ind.title.text == "旧版战吼")
	assert(b_ind.desc.text.contains("提升攻击力"))
	assert(b_ind.desc.text.contains("攻击力 +15"))
	leg_slot.mouse_exited.emit()
	await process_frame
	assert(not b_ind.visible)

	# Re-hover BuffService slot and remove buff while hovered -> indicator hides
	svc_slot.mouse_entered.emit()
	for _f in 4:
		await process_frame
	assert(b_ind.visible)
	buff_svc.remove_group(turret, &"test_hover_buff")
	await process_frame
	assert(not b_ind.visible)

	for l in test_leases:
		attr_svc.release(l)

	# 4. Verify hit_chance vs evasion_chance, legacy_evasion_rolls, and blind
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
	assert(is_equal_approx(resolver.effective_miss_chance(1.0, 0.5), 0.5))
	assert(is_equal_approx(resolver.effective_miss_chance(1.5, 0.5), 0.0))
	assert(is_equal_approx(resolver.effective_miss_chance(0.0, 0.0), 1.0))

	var hit_attacker = load("res://Scripts/base/BaseUnit.gd").new()
	var eva_target = load("res://Scripts/base/BaseUnit.gd").new()
	eva_target.max_health = 1000.0
	eva_target.health = 1000.0
	eva_target.evasion_chance = 0.5

	hit_attacker.hit_chance = 1.5
	for _i in 15:
		var r_hit = resolver.resolve(dmg_ctx_cls.new(hit_attacker, eva_target, 10.0), false, true)
		assert(not r_hit.missed, "150% hit_chance should never miss against 50% evasion")

	eva_target.evasion_chance = 0.0
	eva_target.runtime.legacy_evasion_rolls[1] = load("res://Scripts/utils/ProbabilityController.gd").new(1.0)
	hit_attacker.hit_chance = 2.0
	var r_leg = resolver.resolve(dmg_ctx_cls.new(hit_attacker, eva_target, 10.0), false, true)
	assert(not r_leg.missed, "200% hit_chance should counter 100% legacy_evasion_roll")
	eva_target.runtime.legacy_evasion_rolls.clear()

	hit_attacker.hit_chance = 0.0
	var r_blind = resolver.resolve(dmg_ctx_cls.new(hit_attacker, eva_target, 10.0), false, true)
	assert(r_blind.missed, "0% hit_chance should always miss")
	hit_attacker.free()
	eva_target.free()

	main.queue_free()
	await process_frame
	print("unit_and_buff_hover_indicator_smoke: ALL PASSED")
	quit(0)
