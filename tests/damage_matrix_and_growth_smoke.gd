extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var context = load("res://System/damage_system/damage_ctx.gd")
	var matrix = load("res://System/damage_system/damage_type_matrix.gd")
	var attr_svc = load("res://System/combat/attribute_service.gd").new()

	# 1. Verify 7x7 DamageTypeMatrix multipliers
	assert(is_equal_approx(matrix.get_multiplier(matrix.AttackElementType.METAL, matrix.DefenseElementType.WOOD), 1.35))
	assert(is_equal_approx(matrix.get_multiplier(matrix.AttackElementType.METAL, matrix.DefenseElementType.FIRE), 0.75))
	assert(is_equal_approx(matrix.get_multiplier(matrix.AttackElementType.DIVINE, matrix.DefenseElementType.HERO), 1.00))
	assert(is_equal_approx(matrix.get_multiplier(matrix.AttackElementType.NORMAL, matrix.DefenseElementType.HERO), 0.65))

	# 2. Verify DamageResolver applies matrix + armor_min_damage_ratio
	var wood_target = load("res://Scripts/base/BaseUnit.gd").new()
	wood_target.max_health = 500.0
	wood_target.health = 500.0
	wood_target.use_layered_defense = true
	wood_target.armor_amount = 50.0
	wood_target.defense_element_type = matrix.DefenseElementType.WOOD

	var metal_hit = context.new(null, wood_target, 100.0)
	metal_hit.attack_element_type = matrix.AttackElementType.METAL
	metal_hit.armor_min_damage_ratio = 0.15
	var res1 = resolver.resolve(metal_hit)
	# 100 * 1.35 = 135; WC3 50 armor => 1/(1+0.06*50) = 0.25 => 135 * 0.25 = 33.75
	assert(is_equal_approx(res1.health_damage, 33.75), "Expected 33.75, got %s" % res1.health_damage)

	wood_target.armor_amount = 200.0
	var heavy_armor_hit = context.new(null, wood_target, 20.0)
	heavy_armor_hit.attack_element_type = matrix.AttackElementType.NORMAL
	heavy_armor_hit.armor_min_damage_ratio = 0.15
	var res2 = resolver.resolve(heavy_armor_hit)
	# 20 * 0.90 = 18; WC3 200 armor => 1/13 < 0.15 floor => 18 * 0.15 = 2.7
	assert(is_equal_approx(res2.health_damage, 2.7), "Expected 2.7, got %s" % res2.health_damage)

	# 3. Verify BaseUnitResource 4-stat random roll + EXP level growth + AttributeService sync
	var res_tpl = load("res://Scripts/base/BaseUnitResource.gd").new()
	res_tpl.attack_value = 20.0
	res_tpl.strength_range = Vector2(10.0, 12.0)
	res_tpl.agility_range = Vector2(8.0, 10.0)
	res_tpl.spirit_range = Vector2(6.0, 8.0)
	res_tpl.constitution_range = Vector2(7.0, 9.0)
	res_tpl.growth_rate_ranges = {
		"str": Vector2(2.0, 2.0),
		"agi": Vector2(1.5, 1.5),
		"spi": Vector2(1.0, 1.0),
		"con": Vector2(1.5, 1.5),
	}

	var tower = load("res://Scripts/base/BaseUnit.gd").new()
	tower.attack_value = 20.0
	tower.base_attack_value = 20.0
	tower.attack_rate = 1.0
	tower.base_attack_rate = 1.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	tower.runtime.roll_initial_attributes(res_tpl, rng)
	assert(tower.runtime.strength >= 10.0 and tower.runtime.strength <= 12.0)
	var pre_str: float = tower.runtime.strength
	var gained: int = tower.runtime.grant_exp(100.0)
	assert(gained == 1 and is_equal_approx(tower.runtime.strength, pre_str + 2.0))
	tower.runtime.sync_attribute_leases(tower, attr_svc)
	assert(tower.attack_value > 20.0, "AttributeService should reflect strength bonus")
	tower.runtime.apply_star_growth(2.5)
	assert(tower.runtime.star_level == 2)

	for l in tower.runtime._stat_leases:
		attr_svc.release(l)
	tower.runtime._stat_leases.clear()
	wood_target.free()
	tower.free()
	print("DAMAGE_MATRIX_AND_GROWTH_OK")
	quit(0)
