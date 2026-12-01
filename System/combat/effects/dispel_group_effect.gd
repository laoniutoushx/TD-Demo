extends EffectDefinition

enum TargetScope {
	TARGET,
	ALL_ALLIES,
}

@export var group_ids: Array[StringName] = []
@export var target_scope: TargetScope = TargetScope.TARGET


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _DispelGroupRuntime.new(self)


class _DispelGroupRuntime extends EffectRuntime:
	var _def: EffectDefinition

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	func _resolve_buff_service(ctx: ExecutionContext) -> BuffService:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx != null and bctx.get(&"buff_service") != null:
			return bctx.get(&"buff_service") as BuffService
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"buff_system") != null:
				return su.get(&"buff_system").get(&"buff_service") as BuffService
		return null

	func _resolve_allies(ctx: ExecutionContext) -> Array:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx != null and bctx.has_method(&"get_active_allies"):
			return bctx.call(&"get_active_allies")
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
			if is_instance_valid(sos) and sos.get(&"main") != null:
				var lc: Variant = sos.get(&"main").get(&"level_controller")
				var lvl: Variant = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
				if is_instance_valid(lvl) and lvl.get(&"combat_context") != null:
					return lvl.get(&"combat_context").call(&"get_active_allies")
		return []

	func start(ctx: ExecutionContext) -> void:
		var bs := _resolve_buff_service(ctx)
		if bs == null:
			return
		var groups: Array = _def.get(&"group_ids")
		if groups.is_empty():
			return
		var scope_val: int = int(_def.get(&"target_scope"))
		if scope_val == TargetScope.ALL_ALLIES:
			for ally in _resolve_allies(ctx):
				if is_instance_valid(ally):
					for g in groups:
						bs.remove_group(ally, StringName(g))
		else:
			var target := ctx.get_target()
			if is_instance_valid(target):
				for g in groups:
					bs.remove_group(target, StringName(g))
