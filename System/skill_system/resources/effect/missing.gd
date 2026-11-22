class_name Missing extends Node3D


func action(skill_context: SkillContext) -> void:
	var skill: Skill = skill_context.skill
	var source_unit: BaseUnit = skill_context.source
	if not is_instance_valid(source_unit) or not source_unit.is_alive() or not is_instance_valid(skill):
		return

	var key: int = skill.get_instance_id()
	source_unit.runtime.legacy_evasion_rolls[key] = ProbabilityController.new(float(skill.value))

	var unit_ref: WeakRef = weakref(source_unit)
	var cleanup := func() -> void:
		var u := unit_ref.get_ref() as BaseUnit
		if is_instance_valid(u):
			u.runtime.legacy_evasion_rolls.erase(key)
	if not skill.tree_exiting.is_connected(cleanup):
		skill.tree_exiting.connect(cleanup, CONNECT_ONE_SHOT)


