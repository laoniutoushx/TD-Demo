class_name Recovery extends Node3D

const ModifyUnitPool = preload("res://System/combat/effects/modify_unit_pool_effect.gd")


func action(skill_context: SkillContext) -> void:
	var skill: Skill = skill_context.skill
	var source_unit: BaseUnit = skill_context.source
	if not is_instance_valid(source_unit) or not source_unit.is_alive() or not is_instance_valid(skill):
		return
	if not is_instance_valid(SystemUtil.buff_system):
		return

	var period: float = skill.internal_time if skill.internal_time > 0.0 else 1.0
	for buff: Buff in skill.buff_map.values():
		if not is_instance_valid(buff):
			continue
		var effect := ModifyUnitPool.new()
		effect.mana_pool = buff.prop != "health_recove_rate_factor"
		effect.percent_of_current = buff.value_unit == BuffResource.VALUE_UNIT.PERCENT
		effect.amount = buff.value * float(buff._value_dir)

		var definition := BuffDefinition.new()
		definition.buff_id = StringName(buff.code) if buff.code != "" else &"recovery"
		definition.group_id = StringName("recovery_%d_%s" % [skill.get_instance_id(), buff.code])
		definition.lifetime_mode = CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
		definition.stacking = CombatTypes.StackingPolicy.REFRESH
		definition.period = period
		definition.periodic_effects.append(effect)
		SystemUtil.buff_system.buff_service.acquire(definition, skill, source_unit)

