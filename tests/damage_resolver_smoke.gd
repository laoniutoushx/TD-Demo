extends SceneTree

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var context = load("res://System/damage_system/damage_ctx.gd")
	var target = load("res://Scripts/base/BaseUnit.gd").new()
	target.max_health = 100.0
	target.health = 100.0
	target.use_layered_defense = true
	target.armor_shell_remaining = 12.0
	target.shield_remaining = 3.0

	var hit = context.new(null, target, 10.0)
	hit.shell_multiplier = 2.0
	var first = resolver.resolve(hit)
	var second = resolver.resolve(context.new(null, target, 5.0))
	var miss = resolver.resolve(context.new(null, target, 10.0, context.DamageType.MISS))
	var passed: bool = (
		first.shell_broken
		and is_equal_approx(first.shell_damage, 12.0)
		and is_equal_approx(first.shield_damage, 3.0)
		and is_equal_approx(first.health_damage, 1.0)
		and not second.shell_broken
		and is_equal_approx(second.health_damage, 5.0)
		and miss.missed
		and is_equal_approx(target.health, 94.0)
	)
	var source_unit = load("res://Scripts/base/BaseUnit.gd").new()
	var certainty = load("res://Scripts/utils/ProbabilityController.gd").new(1.0)
	source_unit.runtime.legacy_critical_rolls[1] = certainty
	source_unit.runtime.legacy_critical_multipliers[1] = 2.0
	var skill_hit = context.new(source_unit, target, 4.0, context.DamageType.NORMAL, context.DamageSourceType.SKILL)
	var ordinary = resolver.resolve(skill_hit)
	passed = not ordinary.critical and is_equal_approx(ordinary.health_damage, 4.0) and passed
	target.runtime.legacy_evasion_rolls[1] = certainty
	var dodged = context.new(source_unit, target, 4.0, context.DamageType.NORMAL, context.DamageSourceType.SKILL)
	dodged.can_crit = true
	dodged.can_miss = true
	var avoided = resolver.resolve(dodged)
	passed = avoided.missed and is_equal_approx(avoided.health_damage, 0.0) and passed
	target.runtime.legacy_evasion_rolls.clear()
	var critical = resolver.resolve(context.new(source_unit, target, 4.0))
	passed = critical.critical and is_equal_approx(critical.health_damage, 8.0) and passed
	source_unit.free()
	target.health = 94.0
	var queue = load("res://System/combat/battle_trigger_queue.gd").new()
	var fired: Array[int] = []
	for index in 6:
		passed = queue.enqueue(str(index), &"burn", 1, func() -> void: fired.append(index)) and passed
	passed = not queue.enqueue("0", &"burn", 1, func() -> void: fired.append(-1)) and passed
	passed = not queue.enqueue("recursive", &"burn", 9, func() -> void: fired.append(-1)) and passed
	queue.advance()
	passed = fired == [0, 1, 2, 3, 4] and queue.rejected == 3 and passed
	passed = queue.enqueue("5", &"burn", 1, func() -> void: fired.append(5)) and passed
	queue.advance()
	passed = fired == [0, 1, 2, 3, 4, 5] and passed
	var buff_service = load("res://System/combat/buff_service.gd").new()
	var burn = load("res://System/combat/prototype_burn.tres")
	for source_token in range(1, 4):
		buff_service.acquire(burn, source_token, target)
	buff_service.advance(3.0)
	passed = passed and is_equal_approx(target.health, 64.0)
	buff_service.advance(3.0)
	passed = passed and is_equal_approx(target.health, 64.0)
	var stepped_target = load("res://Scripts/base/BaseUnit.gd").new()
	stepped_target.max_health = 100.0
	stepped_target.health = 100.0
	stepped_target.use_layered_defense = true
	var hud_notified := [false]
	stepped_target.hud_state_changed.connect(func(_u) -> void: hud_notified[0] = true)
	stepped_target.armor_shell_remaining = 20.0
	passed = passed and hud_notified[0]
	var shell_hit = resolver.resolve(context.new(null, stepped_target, 5.0))
	passed = passed and is_equal_approx(shell_hit.shell_damage, 5.0) and is_equal_approx(shell_hit.health_damage, 0.0)
	stepped_target.armor_shell_remaining = 0.0
	for source_token in range(1, 4):
		buff_service.acquire(burn, source_token, stepped_target)
	for _frame in 185:
		buff_service.advance(1.0 / 60.0)
	passed = passed and is_equal_approx(stepped_target.health, 70.0)
	buff_service.clear_all()
	stepped_target.free()
	target.free()
	if passed:
		print("DAMAGE_RESOLVER_OK")
	else:
		push_error("Unexpected damage allocation or repeated shell break")
	quit(0 if passed else 1)
