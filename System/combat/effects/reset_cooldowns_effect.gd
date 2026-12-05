extends EffectDefinition


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return ResetCooldownRuntime.new()


class ResetCooldownRuntime extends EffectRuntime:
	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source() as BaseUnit
		if not is_instance_valid(source) or not source.is_inside_tree():
			return
		for node in source.get_tree().get_nodes_in_group("friend"):
			var tower := node as Turret
			if not is_instance_valid(tower) or not tower.is_alive():
				continue
			for skill: Skill in tower.skill_map.values():
				if skill.charge_capacity > 0:
					skill.restore_charge()
				elif skill.current_state != Skill.SKILL_STATE.Idle and is_instance_valid(skill.cool_down_timer):
					skill.cool_down_timer.timeout.emit()
					skill.cool_down_timer.stop()
