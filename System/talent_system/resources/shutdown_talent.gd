extends Node3D


func action(talent_context: TalentContext) -> void:
	if not is_instance_valid(talent_context.source) or not is_instance_valid(talent_context.target):
		return
	var request := DamageCtx.new(
		talent_context.source, talent_context.target, talent_context.talent.value,
		DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL
	)
	request.skill = talent_context.talent
	talent_context.target.take_skill_damage(request)
