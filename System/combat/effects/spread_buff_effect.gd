class_name SpreadBuffEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

@export var buff_definition: BuffDefinition = null
@export var buff_resource_path: String = ""
@export var radius: float = 6.0
@export var max_targets: int = 2


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _SpreadBuffRuntime.new(self)


class _SpreadBuffRuntime extends EffectRuntime:
	var _def: SpreadBuffEffect

	func _init(p_def: SpreadBuffEffect) -> void:
		_def = p_def

	func _resolve_buff_service(ctx: ExecutionContext) -> BuffService:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx != null and bctx.has_method(&"resolve_buff_service"):
			var resolved: BuffService = bctx.call(&"resolve_buff_service") as BuffService
			if resolved != null:
				return resolved
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"buff_system") != null:
				return su.get(&"buff_system").get(&"buff_service") as BuffService
		return null

	func start(ctx: ExecutionContext) -> void:
		var bdef: BuffDefinition = _def.buff_definition
		if bdef == null and not _def.buff_resource_path.is_empty():
			bdef = ResourceLoader.load(_def.buff_resource_path) as BuffDefinition
		if bdef == null:
			return
		var bs := _resolve_buff_service(ctx)
		if bs == null:
			return
		var target := ctx.get_target()
		var origin: Vector3 = ctx.target_pos
		if origin == Vector3.ZERO and is_instance_valid(target) and target is Node3D and (target as Node3D).is_inside_tree():
			origin = WorldPose.position_of(target)
		var source := ctx.get_source()
		var applied := 0
		var index := SkillSystem.mixed_enemy_index(_def.radius)
		var excluded := int(target.get_meta(&"_world_proxy", 0)) if is_instance_valid(target) else 0
		var members := index.query_radius_members(&"enemy", origin, _def.radius, false) if index != null else SkillSystem.query_enemies_or_all(origin, _def.radius, false)
		for member in members:
			if applied >= _def.max_targets:
				break
			var e: Variant = member
			if member is int:
				if member == excluded or not index._world.alive(member) or index.handle_position(member).distance_to(origin) > _def.radius:
					continue
				if bs.try_handle_status(member, bdef, source if is_instance_valid(source) else self, ctx.source_snapshot) != null:
					applied += 1
					continue
				e = index.resolve_member(member, &"spread_recipient")
			if not is_instance_valid(e) or e == target or not (e is BaseUnit):
				continue
			if not (e as BaseUnit).is_alive() or not (e as Node3D).is_inside_tree():
				continue
			if WorldPose.position_of(e).distance_to(origin) <= _def.radius:
				bs.acquire(bdef, source if is_instance_valid(source) else self, e, ctx.source_snapshot)
				applied += 1
