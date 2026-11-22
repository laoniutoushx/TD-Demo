class_name ScriptActionEffect
extends EffectDefinition

var action_callable: Callable = Callable()


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ScriptActionRuntime.new(self)


class _ScriptActionRuntime extends EffectRuntime:
	var _def: ScriptActionEffect

	func _init(p_def: ScriptActionEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var src := ctx.get_source()
		if not is_instance_valid(src):
			return
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(sys_util):
				var fts: Variant = sys_util.get(&"floating_text_system")
				var title: String = str(ctx.source_snapshot.get("skill_title", ""))
				if is_instance_valid(fts) and not title.is_empty() and src is Node3D:
					var h: float = float(src.get(&"_height")) if src.get(&"_height") != null else 1.0
					fts.call(&"spawn", Vector3((src as Node3D).global_position.x, h, (src as Node3D).global_position.z), title, Color.GREEN_YELLOW)
		if _def.action_callable.is_valid():
			_def.action_callable.call()
