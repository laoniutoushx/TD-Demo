class_name PathPullEffect
extends EffectDefinition

enum Mode {
	PULL_TO_CENTER,
	PUSH_BACK,
}

@export var mode: Mode = Mode.PULL_TO_CENTER
@export var distance_m: float = 2.0
@export var boss_immune: bool = true


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _PathPullRuntime.new(self)


class _PathPullRuntime extends EffectRuntime:
	var _def: PathPullEffect

	func _init(p_def: PathPullEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var target := ctx.get_target()
		if not is_instance_valid(target):
			return
		if target.has_method(&"is_alive") and not target.call(&"is_alive"):
			return
		if _is_immune(target):
			return
		var mover: Variant = target.get(&"_mover")
		if mover == null or not mover.has_method(&"set_progress_distance"):
			return
		var current_dist: float = float(mover.progress)
		var new_dist: float = current_dist
		if _def.mode == Mode.PUSH_BACK:
			new_dist = maxf(0.0, current_dist - _def.distance_m)
		else:
			var center_dist: float = float(ctx.source_snapshot.get("pull_center_progress", current_dist))
			var diff: float = center_dist - current_dist
			new_dist = current_dist + clampf(diff, -_def.distance_m, _def.distance_m)
		mover.call(&"set_progress_distance", maxf(0.0, new_dist))

	func _is_immune(target: Object) -> bool:
		var immune_tags: Variant = target.get(&"immune_tags")
		if immune_tags is Array and (&"control" in immune_tags or &"pull" in immune_tags):
			return true
		if _def.boss_immune:
			var clazz: Variant = target.get(&"clazz")
			var tags: Variant = clazz.get(&"tags") if clazz != null else null
			if tags is Array and &"boss" in tags:
				return true
		return false
