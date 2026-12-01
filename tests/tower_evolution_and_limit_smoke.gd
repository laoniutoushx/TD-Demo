extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var evo_svc = load("res://System/combat/tower_evolution_service.gd")
	var matrix = load("res://System/damage_system/damage_type_matrix.gd")
	var attr_svc = load("res://System/combat/attribute_service.gd").new()
	var turret_res = load("res://Unit/turret/TurretResource.gd").new()
	turret_res.clz_name = "tai_ji_stele"
	turret_res.max_instance_count = 1
	turret_res.tower_tier = 1
	turret_res.stage_names.assign(["凡器·镇魂石", "灵宝·太极镇魂碑", "仙器·混元破防碑", "神器·先天八卦碑"])

	# 1. Verify max_instance_count enforcement
	var existing_tower = load("res://Scripts/base/BaseUnit.gd").new()
	existing_tower.clazz = turret_res
	assert(evo_svc.can_build_tower(turret_res, []))
	assert(not evo_svc.can_build_tower(turret_res, [existing_tower]))

	# 2. Verify 4-stage evolution, star-3 bounce+1 & equip slot unlock, and star-2 element branch
	var main_res = load("res://Unit/turret/TurretResource.gd").new()
	main_res.tower_tier = 0
	main_res.can_branch_element_at_star2 = true
	var main_tower = load("res://Scripts/base/BaseUnit.gd").new()
	main_tower.clazz = main_res
	main_tower.attack_value = 25.0
	main_tower.base_attack_value = 25.0
	main_tower.bounce_times = 3
	main_tower.base_bounce_times = 3.0
	main_tower.runtime.strength = 10.0
	main_tower.runtime.growth_rates = {"str": 2.0, "agi": 1.0, "spi": 1.0, "con": 1.0}

	assert(not evo_svc.branch_attack_element(main_tower, matrix.AttackElementType.FIRE))
	assert(evo_svc.evolve_star(main_tower, attr_svc))  # 2 star
	assert(evo_svc.branch_attack_element(main_tower, matrix.AttackElementType.FIRE))
	assert(main_tower.attack_element_type == matrix.AttackElementType.FIRE)
	assert(evo_svc.evolve_star(main_tower, attr_svc))  # 3 star
	assert(main_tower.runtime.equip_slots_unlocked == 3)
	assert(main_tower.bounce_times == 4)

	# 3. Verify Lich-style devour (role validation + absorption) & Tower Fusion

	var fodder = load("res://Scripts/base/BaseUnit.gd").new()
	fodder.clazz = turret_res  # tower_tier = 1 (SUPPORT)
	fodder.runtime.strength = 10.0
	# Reject devouring another MAIN tower
	assert(not evo_svc.devour_support_tower(main_tower, main_tower, attr_svc, 0.40))
	var before_str: float = main_tower.runtime.strength
	assert(evo_svc.devour_support_tower(main_tower, fodder, attr_svc, 0.40))
	assert(is_equal_approx(main_tower.runtime.strength, before_str + 4.0))

	# 4. Verify fuse_towers
	var partner = load("res://Scripts/base/BaseUnit.gd").new()
	partner.runtime.strength = 20.0
	var pre_fuse_str: float = main_tower.runtime.strength
	assert(evo_svc.fuse_towers(main_tower, partner, matrix.AttackElementType.DIVINE, attr_svc))
	assert(main_tower.attack_element_type == matrix.AttackElementType.DIVINE)
	assert(main_tower.runtime.star_level == 4)
	assert(main_tower.runtime.strength > pre_fuse_str + 10.0)

	for l in main_tower.runtime._stat_leases:
		attr_svc.release(l)
	main_tower.runtime._stat_leases.clear()
	existing_tower.free()
	main_tower.free()
	fodder.free()
	partner.free()
	print("TOWER_EVOLUTION_AND_LIMIT_OK")
	quit(0)
