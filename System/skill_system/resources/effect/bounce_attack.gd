class_name BounceAttack extends Node3D

var _lease: CombatTypes.Lease = null
var _unit: BaseUnit = null


func action(skill_context: SkillContext) -> void:
	var skill: Skill = skill_context.skill
	var source_unit: BaseUnit = skill_context.source
	if not is_instance_valid(source_unit) or not source_unit.is_alive() or not is_instance_valid(skill):
		return
	_release_lease()
	_unit = source_unit
	var delta := float(skill.value) - float(source_unit.base_bounce_times)
	if is_instance_valid(SystemUtil.buff_system):
		_lease = SystemUtil.buff_system.attribute_service.acquire_modifier(
			source_unit, &"bounce_times", CombatTypes.ModOp.FLAT_ADD, delta
		)
	if not tree_exiting.is_connected(_release_lease):
		tree_exiting.connect(_release_lease, CONNECT_ONE_SHOT)


func _release_lease() -> void:
	if _lease != null and _lease.is_valid() and is_instance_valid(SystemUtil.buff_system):
		SystemUtil.buff_system.attribute_service.release(_lease)
	_lease = null
	_unit = null
