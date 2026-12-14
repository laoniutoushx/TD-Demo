class_name ExtraAttackEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

@export var ally_search_radius: float = 0.0
@export var max_allies: int = 1
@export var damage_ratio: float = 0.5
@export var exclude_primary_target: bool = false


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ExtraAttackRuntime.new(self)


class _ExtraAttackRuntime extends EffectRuntime:
	var _def: ExtraAttackEffect

	func _init(p_def: ExtraAttackEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		var primary_target := ctx.get_target()
		var resolver := preload("res://System/damage_system/damage_resolver.gd")
		var dmg_ctx_cls := preload("res://System/damage_system/damage_ctx.gd")

		if _def.ally_search_radius <= 0.0:
			if not is_instance_valid(source):
				return
			var victim := _pick_enemy_for_attacker(source, primary_target if _def.exclude_primary_target else null)
			if not is_instance_valid(victim):
				return
			_fire_secondary(resolver, dmg_ctx_cls, source, victim, ctx)
			return

		var origin: Vector3 = ctx.origin_pos
		if is_instance_valid(source) and source is Node3D and (source as Node3D).is_inside_tree():
			origin = (source as Node3D).global_position
		var allies := _collect_nearby_allies(source, origin)
		var count := mini(_def.max_allies, allies.size())
		for i in count:
			var ally: Object = allies[i]
			var victim := _pick_enemy_for_attacker(ally, primary_target if _def.exclude_primary_target else null)
			if is_instance_valid(victim):
				_fire_secondary(resolver, dmg_ctx_cls, ally, victim, ctx)

	func _fire_secondary(resolver, dmg_ctx_cls, attacker: Object, victim: Object, ctx: ExecutionContext) -> void:
		var atk: float = float(attacker.call(&"roll_attack_damage")) if attacker.has_method(&"roll_attack_damage") else (float(attacker.get(&"attack_value")) if attacker.get(&"attack_value") != null else 0.0)
		var tier_bonus := 0.10 * float(ctx.derived_attack_tier() - 1)
		var ratio := minf(_def.damage_ratio, 0.45) + tier_bonus
		var hit = dmg_ctx_cls.new(attacker, victim, atk * ratio)
		hit.is_secondary = true
		hit.hit_role = &"secondary"
		ctx.apply_lineage_to_damage(hit)
		if attacker.get(&"shell_damage_mult") != null:
			hit.shell_multiplier = float(attacker.get(&"shell_damage_mult"))
		resolver.resolve(hit)

	func _collect_nearby_allies(exclude_unit: Object, origin: Vector3) -> Array:
		var result: Array = []
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return result
		var radius_sq := _def.ally_search_radius * _def.ally_search_radius
		for node in (loop as SceneTree).get_nodes_in_group("selectable_units"):
			if not is_instance_valid(node) or node == exclude_unit or not (node is Node3D):
				continue
			if node.has_method(&"is_alive") and not node.call(&"is_alive"):
				continue
			if node.get(&"player_group") == null or int(node.get(&"player_group")) != 0:
				continue
			if node.get(&"attack_value") == null or float(node.get(&"attack_value")) <= 0.0:
				continue
			var pos: Vector3 = WorldPose.position_of(node)
			if Vector2(pos.x - origin.x, pos.z - origin.z).length_squared() <= radius_sq:
				result.append(node)
		return result

	func _pick_enemy_for_attacker(attacker: Object, excluded: Object) -> Object:
		var origin: Vector3 = (attacker as Node3D).global_position if (attacker is Node3D and (attacker as Node3D).is_inside_tree()) else Vector3.ZERO
		var atk_range: float = float(attacker.get(&"attack_range")) if attacker.get(&"attack_range") != null else 18.0
		var index := SkillSystem.mixed_enemy_index(atk_range)
		if index != null:
			return index.nearest_planar_enemy(origin, atk_range, SpatialUnitIndex.ANY_TEAM, excluded)
		var range_sq := atk_range * atk_range
		var best: Object = null
		var best_dist_sq := INF
		for node in SkillSystem.query_enemies_or_all(origin, atk_range, true):
			if not is_instance_valid(node) or node == excluded or not (node is Node3D):
				continue
			if node.has_method(&"is_alive") and not node.call(&"is_alive"):
				continue
			var pos: Vector3 = WorldPose.position_of(node)
			var dsq := Vector2(pos.x - origin.x, pos.z - origin.z).length_squared()
			if dsq <= range_sq and dsq < best_dist_sq:
				best_dist_sq = dsq
				best = node
		return best
