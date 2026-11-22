extends EffectDefinition


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _CriticalHitRuntime.new()


class _CriticalHitRuntime extends EffectRuntime:
	func start(ctx: ExecutionContext) -> void:
		var source_unit := ctx.get_source() as BaseUnit
		var skill := ctx.source_snapshot.get("skill") as Skill
		if not is_instance_valid(source_unit) or not source_unit.is_alive() or not is_instance_valid(skill):
			return
		var key: int = skill.get_instance_id()
		source_unit.runtime.legacy_critical_rolls[key] = ProbabilityController.new(float(skill.value_ext.get("critical_chance", 0.0)))
		source_unit.runtime.legacy_critical_multipliers[key] = float(skill.value_ext.get("critical_multiplier", 2.0))

		var unit_ref: WeakRef = weakref(source_unit)
		var cleanup := func() -> void:
			var u := unit_ref.get_ref() as BaseUnit
			if is_instance_valid(u):
				u.runtime.legacy_critical_rolls.erase(key)
				u.runtime.legacy_critical_multipliers.erase(key)
		if not skill.tree_exiting.is_connected(cleanup):
			skill.tree_exiting.connect(cleanup, CONNECT_ONE_SHOT)
