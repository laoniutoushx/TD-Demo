class_name RagePower extends Node3D


func action(skill_context: SkillContext) -> void:
	var skill: Skill = skill_context.skill
	var source_unit: BaseUnit = skill_context.source
	if not is_instance_valid(source_unit) or not source_unit.is_alive() or not is_instance_valid(skill):
		return
	if not is_instance_valid(SystemUtil.buff_system):
		return

	var mods: Array[AttributeModifierDef] = []
	var max_dur := 5.0
	for buff: Buff in skill.buff_map.values():
		if not is_instance_valid(buff):
			continue
		if buff.cooldown > 0.0:
			max_dur = maxf(max_dur, buff.cooldown)
		var mod := AttributeModifierDef.new()
		if buff.prop == "attack_speed":
			mod.attribute = &"attack_rate"
			mod.op = CombatTypes.ModOp.MULTIPLY
			var interval_delta := (buff.value / 100.0) * float(buff._value_dir)
			mod.value = 1.0 / maxf(0.1, 1.0 + interval_delta)
		else:
			mod.attribute = StringName(buff.prop)
			mod.op = CombatTypes.ModOp.PERCENT_ADD if buff.value_unit == BuffResource.VALUE_UNIT.PERCENT else CombatTypes.ModOp.FLAT_ADD
			mod.value = (buff.value / 100.0) * float(buff._value_dir) if buff.value_unit == BuffResource.VALUE_UNIT.PERCENT else buff.value * float(buff._value_dir)
		mods.append(mod)

	var rage_def := BuffDefinition.new()
	rage_def.buff_id = &"rage_power"
	rage_def.group_id = &"rage_power"
	rage_def.lifetime_mode = CombatTypes.LifetimeMode.TIMED
	rage_def.duration = max_dur
	rage_def.stacking = CombatTypes.StackingPolicy.REFRESH
	rage_def.modifiers = mods
	SystemUtil.buff_system.buff_service.acquire(rage_def, source_unit, source_unit)
