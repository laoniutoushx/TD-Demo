class_name PathPullEffect
extends EffectDefinition

enum Mode {
	PULL_TO_CENTER,
	PUSH_BACK,
}

@export var mode: Mode = Mode.PULL_TO_CENTER
@export var distance_m: float = 2.0
@export var boss_immune: bool = true
@export var boss_distance_scale := 1.0
@export var aoe_radius: float = 0.0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _PathPullRuntime.new(self)


class _PathPullRuntime extends EffectRuntime:
	var _def: PathPullEffect

	func _init(p_def: PathPullEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		if _def.aoe_radius > 0.0:
			var loop := Engine.get_main_loop()
			if not (loop is SceneTree):
				return
			var origin: Vector3 = ctx.target_pos
			var src := ctx.get_source()
			if origin == Vector3.ZERO and is_instance_valid(src) and src is Node3D and (src as Node3D).is_inside_tree():
				origin = (src as Node3D).global_position
			var r_sq := _def.aoe_radius * _def.aoe_radius
			for e in (loop as SceneTree).get_nodes_in_group("enemy"):
				if not is_instance_valid(e) or not (e is Node3D) or not (e as Node3D).is_inside_tree():
					continue
				var pos: Vector3 = (e as Node3D).global_position
				var dx := pos.x - origin.x
				var dz := pos.z - origin.z
				if dx * dx + dz * dz <= r_sq:
					_apply_to_target(e, ctx)
			return
		_apply_to_target(ctx.get_target(), ctx)

	func _apply_to_target(target: Object, ctx: ExecutionContext) -> void:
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
			var clazz: Variant = target.get(&"clazz")
			var scale := _def.boss_distance_scale if clazz != null and clazz.get(&"is_boss") == true else 1.0
			new_dist = maxf(0.0, current_dist - _def.distance_m * scale)
		else:
			var center_dist: float = current_dist
			if ctx.source_snapshot.has("pull_center_progress"):
				center_dist = float(ctx.source_snapshot["pull_center_progress"])
			elif ctx.target_pos != Vector3.ZERO and mover.has_method(&"get_baked_path"):
				var bp: Variant = mover.call(&"get_baked_path")
				if bp != null and bp.has_method(&"get_closest_distance"):
					center_dist = float(bp.call(&"get_closest_distance", ctx.target_pos))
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
