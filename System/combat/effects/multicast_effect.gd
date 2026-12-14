class_name MulticastEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const CombatRng = preload("res://System/combat/combat_rng.gd")

@export var threshold_4x: float = 0.15
@export var threshold_3x: float = 0.30
@export var threshold_2x: float = 0.75
@export var repeat_interval: float = 0.42
@export var excluded_skill_codes: Array[String] = ["mirror_image", "omnislash"]


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _MulticastRuntime.new(self)


class _MulticastRuntime extends EffectRuntime:
	var _def: MulticastEffect

	func _init(p_def: MulticastEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		if not is_instance_valid(source):
			return
		var payload := ctx.source_snapshot.get("event_payload") as CombatEventPayload
		if payload == null:
			return
		var skill_code := str(payload.meta.get("skill_code", ""))
		if skill_code in _def.excluded_skill_codes:
			return
		var orig_ctx := payload.meta.get("skill_context") as SkillContext
		if orig_ctx == null or orig_ctx.is_multicast_echo:
			return

		var total_casts := _roll_total_casts(source)
		if total_casts < 2:
			return

		_spawn_multicast_banner(source, total_casts)
		var zone := _MulticastRepeatZone.new(_def, orig_ctx, source, total_casts - 1, ctx.session_id)
		var ticker := _resolve_ticker()
		if ticker != null:
			ticker.register_zone(zone, 0)

	func _roll_total_casts(source: Object) -> int:
		if source.has_meta(&"_multicast_force_count"):
			return clampi(int(source.get_meta(&"_multicast_force_count")), 1, 4)
		var r := CombatRng.next_float()
		if r < _def.threshold_4x:
			return 4
		if r < _def.threshold_3x:
			return 3
		if r < _def.threshold_2x:
			return 2
		return 1

	func _spawn_multicast_banner(source: Object, total_casts: int) -> void:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return
		var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		var ft_sys: Object = su.get(&"floating_text_system") if is_instance_valid(su) else null
		if is_instance_valid(ft_sys) and source is Node3D and (source as Node3D).is_inside_tree():
			var pos: Vector3 = (source as Node3D).global_position
			var h: float = float(source.get(&"_height")) if source.get(&"_height") != null else 1.8
			ft_sys.call(&"spawn", Vector3(pos.x, pos.y + h + 0.5, pos.z), "多重施法 ×%d!" % total_casts, Color(1.0, 0.85, 0.22, 1.0), DamageCtx.DamageType.CRITICAL)

	func _resolve_ticker() -> CombatTicker:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"skill_system") != null:
				return su.get(&"skill_system").get(&"combat_ticker") as CombatTicker
		return null


class _MulticastRepeatZone extends RefCounted:
	var zone_key: String = ""
	var _def: MulticastEffect
	var _base_ctx: SkillContext
	var _source_ref: WeakRef
	var _repeats_left: int = 0
	var _echo_idx: int = 1
	var _accum: float = 0.0
	var _session_id: int = 0
	var _finished: bool = false

	func _init(p_def: MulticastEffect, orig_ctx: SkillContext, source: Object, repeats: int, session_id: int) -> void:
		_def = p_def
		_base_ctx = orig_ctx.snapshot()
		_source_ref = weakref(source)
		_repeats_left = repeats
		_session_id = session_id
		zone_key = "multicast:%d:%d" % [source.get_instance_id(), orig_ctx.release_id]

	func is_finished() -> bool:
		return _finished

	func advance(delta: float) -> void:
		if _finished:
			return
		if not _is_session_valid():
			_finished = true
			return
		var source: Object = _source_ref.get_ref() if _source_ref != null else null
		if not is_instance_valid(source) or not (source is Node3D) or not (source as Node3D).is_inside_tree():
			_finished = true
			return
		if source.has_method(&"is_alive") and not source.call(&"is_alive"):
			_finished = true
			return
		if not is_instance_valid(_base_ctx.skill):
			_finished = true
			return

		_accum += delta
		while _accum >= _def.repeat_interval and _repeats_left > 0 and not _finished:
			_accum -= _def.repeat_interval
			_repeats_left -= 1
			_fire_repeat(source)
			_echo_idx += 1
		if _repeats_left <= 0:
			_finished = true

	func cancel(_reason: StringName = &"cancelled") -> void:
		_finished = true

	func _fire_repeat(source: Object) -> void:
		var sk: Skill = _base_ctx.skill
		if not is_instance_valid(sk):
			_finished = true
			return
		var echo_ctx := _base_ctx.snapshot()
		echo_ctx.is_multicast_echo = true
		echo_ctx.multicast_index = _echo_idx
		echo_ctx.cost_paid = true

		# If TARGETED enemy died, retarget nearest alive enemy within release_distance; skip safely if none
		var is_targeted := (int(sk.release_type) & 1) != 0
		var needs_enemy := (int(sk.target_type) & 32) != 0
		if is_targeted and needs_enemy:
			if not _is_alive_enemy(echo_ctx.target):
				var max_range: float = sk.release_distance if sk.release_distance > 0.0 else 18.0
				var new_t := _find_nearest_enemy((source as Node3D).global_position, max_range, source)
				if not is_instance_valid(new_t):
					return
				echo_ctx.target = new_t as BaseUnit
				echo_ctx.target_position = WorldPose.position_of(new_t)

		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"skill_system") != null:
				su.get(&"skill_system").call(&"release", echo_ctx)

	func _is_session_valid() -> bool:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return false
		var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
		if not is_instance_valid(sos) or sos.get(&"main") == null:
			return false
		var lc: Variant = sos.get(&"main").get(&"level_controller")
		return is_instance_valid(lc) and bool(lc.get(&"battle_active")) and int(lc.get(&"session_id")) == _session_id

	static func _is_alive_enemy(u: Object) -> bool:
		if not is_instance_valid(u) or not (u is Node3D) or not (u as Node3D).is_inside_tree():
			return false
		if not u.has_method(&"is_alive") or not u.has_method(&"take_skill_damage"):
			return false
		return bool(u.call(&"is_alive"))

	static func _find_nearest_enemy(origin: Vector3, radius: float, source: Object) -> Object:
		var src_group: Variant = source.get(&"player_group") if is_instance_valid(source) else 0
		var index := SkillSystem.mixed_enemy_index(radius)
		if index != null:
			return index.nearest_planar_enemy(origin, radius, int(src_group) if src_group != null else SpatialUnitIndex.ANY_TEAM)
		var r_sq := radius * radius
		var best: Object = null
		var best_dsq := INF
		for node in SkillSystem.query_enemies_or_all(origin, radius, true):
			if not _is_alive_enemy(node):
				continue
			if src_group != null and node.get(&"player_group") == src_group:
				continue
			var pos: Vector3 = WorldPose.position_of(node)
			var dsq := Vector2(pos.x - origin.x, pos.z - origin.z).length_squared()
			if dsq <= r_sq and dsq < best_dsq:
				best_dsq = dsq
				best = node
		return best
