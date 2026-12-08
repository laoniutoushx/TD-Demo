extends EffectDefinition


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return ResetCooldownRuntime.new()


class ResetCooldownRuntime extends EffectRuntime:
	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source() as BaseUnit
		if not is_instance_valid(source) or not source.is_inside_tree():
			return
		var allies: Array = []
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
			var bctx: Object = null
			if is_instance_valid(sos) and sos.get(&"main") != null:
				var lc: Variant = sos.get(&"main").get(&"level_controller")
				var lvl: Variant = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
				bctx = lvl.get(&"combat_context") as Object if is_instance_valid(lvl) else null
			allies = bctx.call(&"get_active_allies") if is_instance_valid(bctx) and bctx.has_method(&"get_active_allies") else source.get_tree().get_nodes_in_group("friend")
		for node in allies:
			var tower := node as Turret
			if not is_instance_valid(tower) or not tower.is_alive():
				continue
			for skill: Skill in tower.skill_map.values():
				if skill.charge_capacity > 0:
					skill.restore_charge()
				elif skill.current_state != Skill.SKILL_STATE.Idle and is_instance_valid(skill.cool_down_timer):
					skill.cool_down_timer.timeout.emit()
					skill.cool_down_timer.stop()
