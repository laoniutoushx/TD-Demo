class_name SplashAreaEffect
extends EffectDefinition

@export var radius: float = 0.0
@export var exclude_primary_target: bool = false
@export var max_targets: int = 0
@export var required_tags: Array[StringName] = []
@export var target_selector: TargetSelector = null
@export var sub_effects: Array[EffectDefinition] = []


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _SplashAreaRuntime.new(self)


class _SplashAreaRuntime extends EffectRuntime:
	var _def: SplashAreaEffect

	func _init(p_def: SplashAreaEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		if _def.sub_effects.is_empty():
			return
		var source := ctx.get_source()
		var primary_target := ctx.get_target()
		var center: Vector3 = ctx.target_pos
		if is_instance_valid(primary_target) and primary_target is Node3D and (primary_target as Node3D).is_inside_tree():
			center = (primary_target as Node3D).global_position
		elif ctx.source_snapshot.has("event_payload"):
			var payload: Variant = ctx.source_snapshot["event_payload"]
			if payload != null and "position" in payload:
				center = payload.position

		var effective_radius: float = _def.radius
		if effective_radius <= 0.0 and is_instance_valid(source):
			var sr: Variant = source.get(&"splash_radius")
			if sr != null:
				effective_radius = float(sr)
		if effective_radius <= 0.0:
			return

		var candidates: Array = _collect_candidates(source, primary_target, center, effective_radius)
		if _def.target_selector != null:
			candidates = _def.target_selector.select(source, candidates)
		var limit: int = candidates.size() if _def.max_targets <= 0 else mini(_def.max_targets, candidates.size())
		for i in limit:
			var victim: Object = candidates[i]
			var sub_ctx := ExecutionContext.create_for_cast(ctx.session_id, ctx.cast_id, source, victim, center)
			sub_ctx.direction = ctx.direction
			sub_ctx.params = ctx.params.duplicate()
			sub_ctx.source_snapshot = ctx.source_snapshot.duplicate()
			for eff in _def.sub_effects:
				if eff is EffectDefinition:
					var rt := (eff as EffectDefinition).create_runtime(sub_ctx)
					if rt != null:
						rt.start(sub_ctx)
						rt.dispose()

	func _collect_candidates(source: Object, primary_target: Object, center: Vector3, effective_radius: float) -> Array:
		var result: Array = []
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return result
		var radius_sq := effective_radius * effective_radius
		var source_group: int = int(source.get(&"player_group")) if is_instance_valid(source) and source.get(&"player_group") != null else 0
		for node in (loop as SceneTree).get_nodes_in_group("enemy"):
			if not is_instance_valid(node) or not (node is Node3D):
				continue
			if _def.exclude_primary_target and node == primary_target:
				continue
			if node.has_method(&"is_alive") and not node.call(&"is_alive"):
				continue
			if node.get(&"player_group") != null and int(node.get(&"player_group")) == source_group:
				continue
			if not _matches_tags(node):
				continue
			var pos: Vector3 = (node as Node3D).global_position
			var dist_sq := Vector2(pos.x - center.x, pos.z - center.z).length_squared()
			if dist_sq <= radius_sq:
				result.append(node)
		return result

	func _matches_tags(node: Object) -> bool:
		if _def.required_tags.is_empty():
			return true
		var unit_tags: Variant = node.get(&"synergy_tags")
		var clazz: Variant = node.get(&"clazz")
		var res_tags: Variant = clazz.get(&"tags") if clazz != null else null
		for tag in _def.required_tags:
			var has_tag: bool = (unit_tags is Array and tag in unit_tags) or (res_tags is Array and tag in res_tags)
			if not has_tag:
				return false
		return true

