class_name EyeOfTheStormEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var duration: float = 10.0
@export var summon_duration: float = 0.45
@export var dissipate_duration: float = 1.1
@export var radius: float = 14.0
@export var strike_interval: float = 0.80
@export var strike_damage: float = 110.0
@export var cloud_height: float = 7.6
@export var cloud_vfx_name: String = "storm_cloud"
@export var bolt_vfx_name: String = "chain_lightning"
@export var impact_vfx_name: String = "storm_impact"
@export var audio_strike: String = "闪电链_爱给网_aigei_com"
@export var audio_vol: float = -5.0
@export var impact_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _EyeOfTheStormRuntime.new(self)


class _EyeOfTheStormRuntime extends EffectRuntime:
	var _def: EyeOfTheStormEffect
	var _ctx: ExecutionContext
	var _source: BaseUnit
	var _elapsed: float = 0.0
	var _strike_accum: float = 0.0
	var _first_strike_done: bool = false
	var _dissipate_started: bool = false
	var _cloud_vfx: Node3D = null
	var _tether_vfx: Node3D = null

	func _init(p_def: EyeOfTheStormEffect) -> void:
		_def = p_def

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
		_strike_accum = 0.0
		_first_strike_done = false
		_dissipate_started = false

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys) and is_instance_valid(_source.get_parent()):
			# Stage 1: Summon dark volumetric thundercloud overhead
			_cloud_vfx = vfx_sys.call(&"create_vfx", _def.cloud_vfx_name, VFXSystem.VFX_TYPE.RUNNING, true) as Node3D
			if is_instance_valid(_cloud_vfx):
				_cloud_vfx.global_position = _source.global_position + Vector3(0.0, _def.cloud_height, 0.0)
				if _cloud_vfx.has_method(&"reset_effect"):
					_cloud_vfx.call(&"reset_effect")
			# Stage 1: Blue-white energy tether bolt linking caster -> gathering storm cloud belly
			_tether_vfx = vfx_sys.call(&"create_vfx", _def.bolt_vfx_name, VFXSystem.VFX_TYPE.RUNNING, true) as Node3D
			if is_instance_valid(_tether_vfx):
				var caster_pos: Vector3 = _source.global_position + Vector3(0.0, maxf(1.0, _source._height * 0.6), 0.0)
				var cloud_belly: Vector3 = _source.global_position + Vector3(0.0, _def.cloud_height - 0.85, 0.0)
				_configure_bolt_vfx(_tether_vfx, caster_pos, cloud_belly, 0.13, 3, 1, 0.35, 0.22)
				if _tether_vfx.has_method(&"play"):
					_tether_vfx.call(&"play")
				if vfx_sys.has_method(&"schedule_recycle"):
					vfx_sys.call(&"schedule_recycle", _tether_vfx, maxf(0.45, _def.summon_duration + 0.1))

	func advance(delta: float) -> void:
		if disposed or not is_instance_valid(_source) or not _source.is_alive():
			_stop_cloud()
			dispose()
			return
		_elapsed += delta
		var cloud_world_pos: Vector3 = _source.global_position + Vector3(0.0, _def.cloud_height, 0.0)
		if is_instance_valid(_cloud_vfx):
			if _cloud_vfx.is_inside_tree() and not _cloud_vfx.has_meta(&"vfx_pooled"):
				_cloud_vfx.global_position = cloud_world_pos
			else:
				_cloud_vfx = null

		# Stage 1 (0.0 -> summon_duration): Gathering thundercloud + caster tether
		var sum_dur := maxf(0.05, _def.summon_duration)
		if _elapsed < sum_dur:
			if is_instance_valid(_cloud_vfx) and _cloud_vfx.has_method(&"set_stage_state"):
				_cloud_vfx.call(&"set_stage_state", 1, clampf(_elapsed / sum_dur, 0.0, 1.0))
			return

		# Stage 2: Cloud mature -> immediate precision strike on nearest enemy
		if not _first_strike_done:
			_first_strike_done = true
			if is_instance_valid(_cloud_vfx) and _cloud_vfx.has_method(&"set_stage_state"):
				_cloud_vfx.call(&"set_stage_state", 2, 1.0)
			_strike_target(true, 1.0)
			_strike_accum = 0.0

		# Stage 4: Final dissipate window -> closing slightly softer strike + cloud shrinks & breaks apart
		var diss_dur := minf(_def.dissipate_duration, _def.duration * 0.35)
		var diss_start := maxf(sum_dur + 0.2, _def.duration - diss_dur)
		if _elapsed >= diss_start:
			if not _dissipate_started:
				_dissipate_started = true
				_strike_target(false, 0.72)
				if is_instance_valid(_cloud_vfx) and _cloud_vfx.has_method(&"begin_dissipate"):
					_cloud_vfx.call(&"begin_dissipate", diss_dur)
			if _elapsed >= _def.duration:
				_cloud_vfx = null
				dispose()
			return

		# Stage 3: Sustained periodic precision strikes
		var interval := maxf(0.15, _def.strike_interval)
		_strike_accum += delta
		while _strike_accum >= interval and _elapsed < diss_start:
			_strike_accum -= interval
			_strike_target(false, 1.0)

	func _configure_bolt_vfx(
		bolt: Node3D,
		start_w: Vector3,
		end_w: Vector3,
		width: float,
		branches: int,
		branch_depth: int,
		hold_s: float,
		fade_s: float
	) -> void:
		if "core_color" in bolt:
			bolt.set(&"core_color", Color(2.1, 2.7, 3.6, 1.0))
		if "glow_color" in bolt:
			bolt.set(&"glow_color", Color(0.24, 0.62, 2.35, 1.0))
		if "branch_color" in bolt:
			bolt.set(&"branch_color", Color(0.85, 1.35, 3.4, 1.0))
		if "emission_energy" in bolt:
			bolt.set(&"emission_energy", 1.65)
		if "arc_lift" in bolt:
			bolt.set(&"arc_lift", 0.0)
		if "bolt_width" in bolt:
			bolt.set(&"bolt_width", width)
		if "jitter_amplitude" in bolt:
			bolt.set(&"jitter_amplitude", 0.62)
		if "branch_count" in bolt:
			bolt.set(&"branch_count", branches)
		if "branch_probability" in bolt:
			bolt.set(&"branch_probability", 0.92)
		if "branch_length_ratio" in bolt:
			bolt.set(&"branch_length_ratio", 0.54)
		if "branch_width_ratio" in bolt:
			bolt.set(&"branch_width_ratio", 0.65)
		if "max_branch_depth" in bolt:
			bolt.set(&"max_branch_depth", branch_depth)
		if "sub_arc_count" in bolt:
			bolt.set(&"sub_arc_count", 1)
		if "propagation_speed" in bolt:
			bolt.set(&"propagation_speed", 145.0)
		if "hold_duration" in bolt:
			bolt.set(&"hold_duration", hold_s)
		if "fade_duration" in bolt:
			bolt.set(&"fade_duration", fade_s)
		if "restrike_count" in bolt:
			bolt.set(&"restrike_count", 2)
		if bolt.has_method(&"set_line"):
			bolt.call(&"set_line", start_w, end_w)

	func _strike_target(prefer_nearest: bool, visual_strength: float) -> void:
		if not is_instance_valid(_source) or not _source.is_alive():
			return
		var center: Vector3 = _source.global_position
		var radius_sq := _def.radius * _def.radius
		var candidates: Array[BaseUnit] = []
		var nearest: BaseUnit = null
		var nearest_d2 := INF
		for node in SkillSystem.query_enemies_or_all(center, _def.radius, true):
			if not is_instance_valid(node) or not (node is BaseUnit):
				continue
			var enemy := node as BaseUnit
			if not enemy.is_alive() or enemy.player_group == _source.player_group:
				continue
			var pos: Vector3 = WorldPose.position_of(enemy)
			var d2 := Vector2(pos.x - center.x, pos.z - center.z).length_squared()
			if d2 <= radius_sq:
				candidates.append(enemy)
				if d2 < nearest_d2:
					nearest_d2 = d2
					nearest = enemy
		if candidates.is_empty():
			return

		var combat_rng := preload("res://System/combat/combat_rng.gd")
		var target: BaseUnit = nearest if (prefer_nearest and nearest != null) else candidates[combat_rng.range_int(0, candidates.size() - 1)]
		var target_pos: Vector3 = WorldPose.position_of(target) + Vector3(0.0, maxf(0.45, target._height * 0.45), 0.0)
		# Exit point biased slightly toward target inside the dark cloud belly for natural angle
		var horiz_dir := Vector3(target_pos.x - center.x, 0.0, target_pos.z - center.z)
		var horiz_off := horiz_dir.normalized() * minf(horiz_dir.length() * 0.28, 2.2) if horiz_dir.length_squared() > 0.01 else Vector3.ZERO
		var local_exit := Vector3(horiz_off.x + randf_range(-0.6, 0.6), -0.85, horiz_off.z + randf_range(-0.6, 0.6))
		var cloud_origin: Vector3 = center + Vector3(0.0, _def.cloud_height, 0.0) + local_exit

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null

		# Illuminate the dark 3D volumetric cloud from the exact bolt exit pocket!
		if is_instance_valid(_cloud_vfx) and _cloud_vfx.has_method(&"pulse_flash"):
			_cloud_vfx.call(&"pulse_flash", local_exit, visual_strength)

		if is_instance_valid(vfx_sys):
			# Main precision branching lightning bolt (LightningArcVFX with 2-level forks + muzzle/impact flares)
			var bolt: Node3D = vfx_sys.call(&"create_vfx", _def.bolt_vfx_name, VFXSystem.VFX_TYPE.RUNNING, true) as Node3D
			if is_instance_valid(bolt):
				_configure_bolt_vfx(bolt, cloud_origin, target_pos, 0.23 * visual_strength, 8, 2, 0.11, 0.28)
				if bolt.has_method(&"play"):
					bolt.call(&"play")
				var dur := float(bolt.call(&"get_total_duration")) if bolt.has_method(&"get_total_duration") else 0.55
				if vfx_sys.has_method(&"schedule_recycle"):
					vfx_sys.call(&"schedule_recycle", bolt, dur + 0.05)

			# Ground impact electric reflection & puddle ripple ring
			var impact: Node3D = vfx_sys.call(&"create_vfx", _def.impact_vfx_name, VFXSystem.VFX_TYPE.RUNNING, true) as Node3D
			if is_instance_valid(impact):
				impact.global_position = WorldPose.position_of(target)
				if impact.has_method(&"play"):
					impact.call(&"play", visual_strength)
				var imp_dur := float(impact.call(&"get_total_duration")) if impact.has_method(&"get_total_duration") else 0.55
				if vfx_sys.has_method(&"schedule_recycle"):
					vfx_sys.call(&"schedule_recycle", impact, imp_dur + 0.05)

			if vfx_sys.has_method(&"play_electro_shock"):
				vfx_sys.call(&"play_electro_shock", target, 0.4)

		var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
		var dctx: Variant = dmg_ctx_cls.new(_source, target, _def.strike_damage, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
		if _ctx != null:
			_ctx.apply_lineage_to_damage(dctx)
		var hit_ok: bool = target.take_skill_damage(dctx)
		if hit_ok and _def.impact_buff != null and buff_svc != null and target.is_alive():
			buff_svc.acquire(_def.impact_buff, _source, target)
		if not _def.audio_strike.is_empty():
			CommonUtil.play_audio(target, _def.audio_strike, _def.audio_vol)
		RTS_CTRL.add_trauma(0.10 * visual_strength, WorldPose.position_of(target))

	func _stop_cloud() -> void:
		if is_instance_valid(_cloud_vfx):
			if _cloud_vfx.has_method(&"stop_and_fade"):
				_cloud_vfx.call(&"stop_and_fade")
			else:
				_cloud_vfx.queue_free()
			_cloud_vfx = null

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_stop_cloud()
