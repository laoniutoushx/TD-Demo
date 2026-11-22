extends Node3D

const ResetCooldowns = preload("res://System/combat/effects/reset_cooldowns_effect.gd")


func action(talent_context: TalentContext) -> void:
	var session := SOS.main.level_controller.session_id
	var ctx := ExecutionContext.create_for_cast(session, 0, talent_context.source)
	var effect := ResetCooldowns.new().create_runtime(ctx)
	effect.start(ctx)
	effect.dispose()
