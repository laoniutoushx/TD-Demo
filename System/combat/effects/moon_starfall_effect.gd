class_name MoonStarfallEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var duration: float = 20.0
@export var radius: float = 16.0
@export var strike_interval: float = 1.65
@export var first_strike_delay: float = 0.30
@export var impact_delay: float = 0.80
@export var strike_vfx_lifetime: float = 1.30
@export var strike_damage: float = 280.0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _MoonStarfallRuntime.new(self)


class _MoonStarfallRuntime extends EffectRuntime:
	var _def: MoonStarfallEffect
	var _ctx: ExecutionContext
	var _source: BaseUnit
	var _elapsed: float = 0.0
	var _next_strike_t: float = 0.30
	var _channel_vfx: Node3D = null
	var _active_strikes: Array[Dictionary] = [] # [{target_ref, vfx, elapsed, hit_done, last_pos}]
	var _rng := RandomNumberGenerator.new()

	func _init(p_def: MoonStarfallEffect) -> void:
		_def = p_def
		var combat_rng := preload("res://System/combat/combat_rng.gd")
		_rng.seed = combat_rng.current.randi() if combat_rng.current != null else randi()

	func is_sustained() -> bool:
		return true

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_ctx = ctx
		_source = ctx.get_source() as BaseUnit
		if not is_instance_valid(_source) or not _source.is_alive():
			return
		_elapsed = 0.0
		_next_strike_t = maxf(0.05, _def.first_strike_delay)
		_active_strikes.clear()

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys):
			_channel_vfx = vfx_sys.call(&"create_vfx", "moon_starfall_channel", VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(_channel_vfx):
				_source.add_child(_channel_vfx)
				if _channel_vfx.has_method(&"configure"):
					_channel_vfx.call(&"configure", _def.radius)
				if _channel_vfx.has_method(&"set_channel_state"):
					_channel_vfx.call(&"set_channel_state", 0.0, _def.duration)

	func advance(delta: float) -> void:
		if disposed:
			return
		var caster_ok := is_instance_valid(_source) and _source.is_alive()
		_elapsed += delta

		if caster_ok and is_instance_valid(_channel_vfx) and _channel_vfx.has_method(&"set_channel_state"):
			_channel_vfx.call(&"set_channel_state", _elapsed, _def.duration)

		# Periodically pick 1 random enemy in range X and summon a homing meteor
		if caster_ok and _elapsed < _def.duration - 0.5:
			while _elapsed >= _next_strike_t and _next_strike_t < _def.duration - 0.5:
				_next_strike_t += maxf(0.25, _def.strike_interval)
				_try_spawn_random_strike()

		# Advance all active falling / impacting meteors
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var keep: Array[Dictionary] = []
		for st in _active_strikes:
			var t: float = float(st["elapsed"]) + delta
			st["elapsed"] = t
			var ref: WeakRef = st["target_ref"]
			var tgt: BaseUnit = ref.get_ref() as BaseUnit if ref != null else null
			if is_instance_valid(tgt) and tgt.is_alive():
				st["last_pos"] = WorldPose.position_of(tgt)

			var svfx: Node3D = st["vfx"] as Node3D
			if is_instance_valid(svfx) and svfx.has_method(&"set_strike_time"):
				svfx.call(&"set_strike_time", t)

			# Deal SINGLE-TARGET damage right at meteor impact (t = 0.80s)
			if not bool(st["hit_done"]) and t >= _def.impact_delay:
				st["hit_done"] = true
				_deal_single_target_hit(tgt, st["last_pos"])

			if t < _def.strike_vfx_lifetime:
				keep.append(st)
			else:
				_recycle_strike_vfx(svfx, vfx_sys)
		_active_strikes = keep

		# End channel cleanly once duration finishes (or caster dies) and all in-flight strikes finish
		if (not caster_ok or _elapsed >= _def.duration) and _active_strikes.is_empty():
			_cleanup_all()
			dispose()
		elif not caster_ok or _elapsed >= _def.duration:
			_cleanup_channel_vfx()

	func _try_spawn_random_strike() -> void:
		if not is_instance_valid(_source):
			return
		var center: Vector3 = _source.global_position
		var r_sq := _def.radius * _def.radius
		var candidates: Array[BaseUnit] = []
		for node in SkillSystem.query_enemies_or_all(center, _def.radius, true):
			if not is_instance_valid(node) or not (node is BaseUnit):
				continue
			var enemy := node as BaseUnit
			if not enemy.is_alive() or enemy.player_group == _source.player_group:
				continue
			var pos: Vector3 = WorldPose.position_of(enemy)
			if Vector2(pos.x - center.x, pos.z - center.z).length_squared() <= r_sq:
				candidates.append(enemy)
		if candidates.is_empty():
			return

		var chosen: BaseUnit = candidates[_rng.randi_range(0, candidates.size() - 1)]
		var svfx: Node3D = null
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys) and is_instance_valid(_source.get_parent()):
			svfx = vfx_sys.call(&"create_vfx", "moon_starfall_strike", VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(svfx):
				_source.get_parent().add_child(svfx)
				# Slight natural variation in steep celestial descent angle (~18-24 deg off vertical)
				var sky_off := Vector3(
					_rng.randf_range(-5.0, -3.2),
					_rng.randf_range(15.5, 17.5),
					_rng.randf_range(-2.6, 1.4)
				)
				if svfx.has_method(&"configure"):
					svfx.call(&"configure", chosen, WorldPose.position_of(chosen), sky_off)
				if svfx.has_method(&"reset_effect"):
					svfx.call(&"reset_effect")

		_active_strikes.append({
			"target_ref": weakref(chosen),
			"vfx": svfx,
			"elapsed": 0.0,
			"hit_done": false,
			"last_pos": WorldPose.position_of(chosen),
		})

	func _deal_single_target_hit(target: BaseUnit, impact_pos: Vector3) -> void:
		if is_instance_valid(_source) and is_instance_valid(target) and target.is_alive():
			var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
			var dctx: Variant = dmg_ctx_cls.new(_source, target, _def.strike_damage, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
			if _ctx != null:
				_ctx.apply_lineage_to_damage(dctx)
			target.take_skill_damage(dctx)
		RTS_CTRL.add_trauma(0.16, impact_pos)

	func _recycle_strike_vfx(svfx: Node3D, vfx_sys: Object) -> void:
		if not is_instance_valid(svfx):
			return
		if svfx.has_method(&"stop_and_fade"):
			svfx.call(&"stop_and_fade")
		if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"recycle_vfx"):
			vfx_sys.call(&"recycle_vfx", svfx)
		else:
			svfx.queue_free()

	func _cleanup_channel_vfx() -> void:
		if not is_instance_valid(_channel_vfx):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if _channel_vfx.has_method(&"stop_and_fade"):
			_channel_vfx.call(&"stop_and_fade")
		if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"recycle_vfx"):
			vfx_sys.call(&"recycle_vfx", _channel_vfx)
		else:
			_channel_vfx.queue_free()
		_channel_vfx = null

	func _cleanup_all() -> void:
		_cleanup_channel_vfx()
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		for st in _active_strikes:
			_recycle_strike_vfx(st.get("vfx") as Node3D, vfx_sys)
		_active_strikes.clear()

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup_all()
