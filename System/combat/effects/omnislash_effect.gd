class_name OmnislashEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const DamageCtxScript = preload("res://System/damage_system/damage_ctx.gd")
const DamageResolverScript = preload("res://System/damage_system/damage_resolver.gd")
const AFTERIMAGE_MAT_PATH := "res://Asserts/shared/shader/3d/omnislash_afterimage_mat.tres"
const AFTERIMAGE_MATERIAL = preload(AFTERIMAGE_MAT_PATH)

@export var base_slashes: int = 6
@export var max_slashes: int = 12
@export var base_interval: float = 0.24
@export var bounce_radius: float = 8.5
@export var damage_multiplier: float = 1.25
@export var flat_bonus: float = 55.0
@export var afterimage_lifetime: float = 0.24
@export var invuln_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _OmnislashRuntime.new(self)


class _OmnislashRuntime extends EffectRuntime:
	var _def: OmnislashEffect

	func _init(p_def: OmnislashEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		if not is_instance_valid(source) or not (source is Node3D) or not (source as Node3D).is_inside_tree():
			return
		var target := ctx.get_target()
		if not is_instance_valid(target) or (target.has_method(&"is_alive") and not target.call(&"is_alive")):
			target = _OmnislashZone._find_next_target((source as Node3D).global_position, _def.bounce_radius, null, source)
		if not is_instance_valid(target):
			return

		var zone := _OmnislashZone.new(_def, ctx, source, target)
		var ticker := _resolve_ticker()
		if ticker != null:
			ticker.register_zone(zone, 1)
			zone.begin()
		else:
			zone.begin()
			zone.cancel(&"no_ticker")

	func _resolve_ticker() -> CombatTicker:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"skill_system") != null:
				return su.get(&"skill_system").get(&"combat_ticker") as CombatTicker
		return null


class _OmnislashZone extends RefCounted:
	var zone_key: String = ""
	var _def: OmnislashEffect
	var _ctx: ExecutionContext
	var _source_ref: WeakRef
	var _next_target_ref: WeakRef
	var _home_pos: Vector3 = Vector3.ZERO
	var _home_basis: Basis = Basis.IDENTITY
	var _last_slash_pos: Vector3 = Vector3.ZERO
	var _slashes_remaining: int = 0
	var _interval: float = 0.24
	var _accum: float = 0.0
	var _finished: bool = false
	var _cleaned_up: bool = false
	var _afterimages: Array[Dictionary] = []
	var _session_id: int = 0
	var _buff_service: BuffService = null

	func _init(p_def: OmnislashEffect, p_ctx: ExecutionContext, source: Object, first_target: Object) -> void:
		_def = p_def
		_ctx = p_ctx
		_session_id = p_ctx.session_id
		_source_ref = weakref(source)
		_next_target_ref = preload("res://System/combat/unit_reference.gd").retain(first_target)
		zone_key = "omnislash:%d" % source.get_instance_id()
		var s3d := source as Node3D
		_home_pos = s3d.global_position
		_home_basis = s3d.global_basis
		_last_slash_pos = _home_pos
		var rate: float = float(source.get(&"attack_rate")) if source.get(&"attack_rate") != null else 1.0
		var extra_slashes := clampi(int(floor(maxf(0.0, rate - 1.0) * 1.5)), 0, maxi(0, _def.max_slashes - _def.base_slashes))
		_slashes_remaining = clampi(_def.base_slashes + extra_slashes, 1, _def.max_slashes)
		_interval = maxf(0.05, clampf(_def.base_interval / clampf(0.75 + rate * 0.25, 0.75, 2.0), 0.14, 0.32))
		_buff_service = _resolve_buff_service()

	func begin() -> void:
		var source := _get_source()
		if not is_instance_valid(source):
			_cleanup(&"invalid_source")
			return
		if source.has_signal(&"tree_exiting") and not source.tree_exiting.is_connected(_on_source_exiting):
			source.tree_exiting.connect(_on_source_exiting, CONNECT_ONE_SHOT)
		if source.has_signal(&"logical_death") and not source.logical_death.is_connected(_on_source_dead):
			source.logical_death.connect(_on_source_dead, CONNECT_ONE_SHOT)
		if _def.invuln_buff != null and _buff_service != null:
			_buff_service.acquire(_def.invuln_buff, source, source)
		_perform_slash(true)

	func _on_source_exiting() -> void:
		_cleanup(&"source_exiting")

	func _on_source_dead(_u: Variant = null) -> void:
		_cleanup(&"source_dead")

	func is_finished() -> bool:
		return _finished

	func advance(delta: float) -> void:
		if _finished:
			return
		if not _is_session_valid():
			_cleanup(&"session_invalid")
			return
		var source := _get_source()
		if not is_instance_valid(source) or not (source is Node3D) or not (source as Node3D).is_inside_tree():
			_cleanup(&"source_lost")
			return
		if source.has_method(&"is_alive") and not source.call(&"is_alive"):
			_cleanup(&"source_dead")
			return
		var remaining := maxf(0.0, delta)
		while remaining > 0.0 and not _finished:
			if _slashes_remaining > 0:
				var step := minf(remaining, maxf(0.0, _interval - _accum))
				if step > 0.0:
					_advance_afterimages(step)
					_accum += step
					remaining -= step
				if _accum + 0.0001 >= _interval:
					_accum = maxf(0.0, _accum - _interval)
					_perform_slash(false)
			else:
				_advance_afterimages(remaining)
				remaining = 0.0
				if _afterimages.is_empty():
					_cleanup(&"completed")
		if not _finished and _slashes_remaining <= 0 and _afterimages.is_empty():
			_cleanup(&"completed")

	func cancel(reason: StringName = &"cancelled") -> void:
		_cleanup(reason)

	func _perform_slash(is_first: bool) -> void:
		var source := _get_source()
		if not is_instance_valid(source) or not (source is Node3D) or not (source as Node3D).is_inside_tree():
			_cleanup(&"source_lost")
			return
		if source.has_method(&"is_alive") and not source.call(&"is_alive"):
			_cleanup(&"source_dead")
			return
		var target: Object = null
		if is_first:
			target = _next_target_ref.get_ref() if _next_target_ref != null else null
			if not _is_alive_enemy(target):
				target = _find_next_target(_last_slash_pos, _def.bounce_radius, null, source)
		else:
			var prev_t: Object = _next_target_ref.get_ref() if _next_target_ref != null else null
			target = _find_next_target(_last_slash_pos, _def.bounce_radius, prev_t, source)
		if not _is_alive_enemy(target):
			_slashes_remaining = 0
			_cleanup(&"no_targets")
			return

		_next_target_ref = preload("res://System/combat/unit_reference.gd").retain(target)
		var s3d := source as Node3D
		var target_position := WorldPose.position_of(target)
		_spawn_afterimage(s3d)

		var offset_dir := (s3d.global_position - target_position)
		offset_dir.y = 0.0
		if offset_dir.length_squared() < 0.01:
			offset_dir = Vector3(1.0, 0.0, 0.0)
		else:
			offset_dir = offset_dir.normalized()
		var slash_pos := target_position + offset_dir * 1.35
		slash_pos.y = _home_pos.y
		s3d.global_position = slash_pos
		var look_tgt := Vector3(target_position.x, slash_pos.y, target_position.z)
		if look_tgt.distance_squared_to(slash_pos) > 0.001:
			s3d.look_at(look_tgt, Vector3.UP)
		_last_slash_pos = target_position

		if source.has_method(&"play_attack_animation"):
			var anim_name: StringName = source.get(&"anim_attack") if source.get(&"anim_attack") != null else &"attack"
			source.call(&"play_attack_animation", anim_name, _interval)
		_spawn_slash_vfx(slash_pos, target)

		var atk: float = float(source.call(&"roll_attack_damage")) if source.has_method(&"roll_attack_damage") else (float(source.get(&"attack_value")) if source.get(&"attack_value") != null else float(_ctx.source_snapshot.get("base_damage", 30.0)))
		var dmg_val: float = atk * _def.damage_multiplier + _def.flat_bonus
		var dmg_ctx := DamageCtxScript.new(source, target as BaseUnit, dmg_val, DamageCtxScript.DamageType.NORMAL, DamageCtxScript.DamageSourceType.SKILL)
		dmg_ctx.damage_category = DamageCtxScript.DamageCategory.PHYSICAL
		dmg_ctx.can_crit = true
		dmg_ctx.can_spell_crit = false
		dmg_ctx.hit_role = &"omnislash_slash"
		if source.get(&"attack_element_type") != null:
			dmg_ctx.attack_element_type = int(source.get(&"attack_element_type"))
		if source.get(&"shell_damage_mult") != null:
			dmg_ctx.shell_multiplier = float(source.get(&"shell_damage_mult"))
		_ctx.apply_lineage_to_damage(dmg_ctx)
		DamageResolverScript.apply_combat_context_defaults(dmg_ctx, source)
		if target.has_method(&"take_skill_damage"):
			target.call(&"take_skill_damage", dmg_ctx)

		_slashes_remaining -= 1

	func _spawn_afterimage(source_node: Node3D) -> void:
		var parent := source_node.get_parent()
		if not is_instance_valid(parent):
			return
		var ghost_root := Node3D.new()
		ghost_root.name = "OmnislashAfterimage"
		parent.add_child(ghost_root)
		ghost_root.global_transform = source_node.global_transform
		for mesh in source_node.find_children("*", "MeshInstance3D", true, false):
			var src_mesh := mesh as MeshInstance3D
			if src_mesh == null or src_mesh.mesh == null:
				continue
			if src_mesh.name == "mesh_standing" or src_mesh.name == "ProjectionVolume" or src_mesh.is_in_group("range_indicator") or src_mesh.is_in_group("no_hologram"):
				continue
			var dup := MeshInstance3D.new()
			dup.mesh = src_mesh.mesh
			dup.material_override = AFTERIMAGE_MATERIAL
			ghost_root.add_child(dup)
			dup.global_transform = src_mesh.global_transform
		_afterimages.append({"node": ghost_root, "ttl": _def.afterimage_lifetime})

	func _advance_afterimages(delta: float) -> void:
		for i in range(_afterimages.size() - 1, -1, -1):
			var entry: Dictionary = _afterimages[i]
			entry["ttl"] = float(entry.get("ttl", 0.0)) - delta
			var node: Variant = entry.get("node")
			if float(entry["ttl"]) <= 0.0 or not is_instance_valid(node):
				if is_instance_valid(node):
					(node as Node).queue_free()
				_afterimages.remove_at(i)

	func _cleanup(_reason: StringName) -> void:
		if _cleaned_up:
			return
		_cleaned_up = true
		_finished = true
		var source := _get_source()
		if is_instance_valid(source):
			if source.has_signal(&"tree_exiting") and source.tree_exiting.is_connected(_on_source_exiting):
				source.tree_exiting.disconnect(_on_source_exiting)
			if source.has_signal(&"logical_death") and source.logical_death.is_connected(_on_source_dead):
				source.logical_death.disconnect(_on_source_dead)
			if source is Node3D and (source as Node3D).is_inside_tree():
				var s3d := source as Node3D
				s3d.global_position = _home_pos
				s3d.global_basis = _home_basis
			if _buff_service != null:
				_buff_service.remove_group(source, &"omnislash_invuln")
		for entry in _afterimages:
			var node: Variant = entry.get("node")
			if is_instance_valid(node):
				(node as Node).queue_free()
		_afterimages.clear()

	func _spawn_slash_vfx(pos: Vector3, target: Object) -> void:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return
		var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		var vfx_sys: Object = su.get(&"vfx_system") if is_instance_valid(su) else null
		if not is_instance_valid(vfx_sys):
			return
		var tp: Node3D = vfx_sys.call(&"create_vfx", "teleport", null)
		if is_instance_valid(tp):
			(vfx_sys as Node).add_child(tp)
			tp.global_position = pos + Vector3.UP * 0.4
			if tp.has_method(&"play"):
				tp.call(&"play")
			if vfx_sys.has_method(&"schedule_recycle"):
				vfx_sys.call(&"schedule_recycle", tp, 0.45)
		if is_instance_valid(target) and target is Node3D:
			var sparks: Node3D = vfx_sys.call(&"create_vfx", "hit_sparks", null)
			if is_instance_valid(sparks):
				WorldPose.attach_visual(target as Node, sparks)
				var h: float = float(target.get(&"_height")) if target.get(&"_height") != null else 1.2
				sparks.position = Vector3(0.0, h * 0.5, 0.0)
				if sparks.has_method(&"play"):
					sparks.call(&"play")
				if vfx_sys.has_method(&"schedule_recycle"):
					vfx_sys.call(&"schedule_recycle", sparks, 0.45)

	func _get_source() -> Object:
		return _source_ref.get_ref() if _source_ref != null else null

	func _is_session_valid() -> bool:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return false
		var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
		if not is_instance_valid(sos) or sos.get(&"main") == null:
			return false
		var lc: Variant = sos.get(&"main").get(&"level_controller")
		return is_instance_valid(lc) and bool(lc.get(&"battle_active")) and int(lc.get(&"session_id")) == _session_id

	func _resolve_buff_service() -> BuffService:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"buff_system") != null:
				return su.get(&"buff_system").get(&"buff_service") as BuffService
		return null

	static func _is_alive_enemy(u: Object) -> bool:
		if not is_instance_valid(u) or not (u is Node3D) or not (u as Node3D).is_inside_tree():
			return false
		if not u.has_method(&"is_alive") or not u.has_method(&"take_skill_damage"):
			return false
		return bool(u.call(&"is_alive"))

	static func _find_next_target(origin: Vector3, radius: float, prefer_not: Object, source: Object) -> Object:
		var src_group: Variant = source.get(&"player_group") if is_instance_valid(source) else 0
		var index := SkillSystem.mixed_enemy_index(radius)
		if index != null:
			var team := int(src_group) if src_group != null else SpatialUnitIndex.ANY_TEAM
			return index.nearest_planar_enemy(origin, radius, team, prefer_not, true)
		var r_sq := radius * radius
		var best_other: Object = null
		var best_other_dsq := INF
		var fallback_same: Object = null
		for node in SkillSystem.query_enemies_or_all(origin, radius, true):
			if not _is_alive_enemy(node):
				continue
			if src_group != null and node.get(&"player_group") == src_group:
				continue
			var pos: Vector3 = WorldPose.position_of(node)
			var d_sq := Vector2(pos.x - origin.x, pos.z - origin.z).length_squared()
			if d_sq > r_sq:
				continue
			if node == prefer_not:
				fallback_same = node
			elif d_sq < best_other_dsq:
				best_other_dsq = d_sq
				best_other = node
		return best_other if best_other != null else fallback_same
