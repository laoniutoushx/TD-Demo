extends EffectDefinition


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ResetPopulationGraceRuntime.new()


class _ResetPopulationGraceRuntime extends EffectRuntime:
	func start(ctx: ExecutionContext) -> void:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx != null and bctx.has_method(&"reset_population_grace"):
			bctx.call(&"reset_population_grace")
			return
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
			if is_instance_valid(sos) and sos.get(&"main") != null:
				var lc: Variant = sos.get(&"main").get(&"level_controller")
				var lvl: Variant = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
				if is_instance_valid(lvl) and lvl.get(&"wave_manager") != null:
					var pop_svc: Variant = lvl.get(&"wave_manager").get(&"population_service")
					if pop_svc != null and pop_svc.has_method(&"reset_grace"):
						pop_svc.call(&"reset_grace")
