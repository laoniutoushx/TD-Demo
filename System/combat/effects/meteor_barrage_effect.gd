extends EffectDefinition

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")
const BURN_DECAL_PATH = "res://VFX/scorch/vfx_burn_decal.tscn"
const CombatRng = preload("res://System/combat/combat_rng.gd")

@export var vfx_name: String = "fireball_another"
@export var audio_launch: String = "消防(Fire)_爱给网_aigei_com"
@export var audio_launch_vol: float = 0.5
@export var audio_impact: String = "火焰 爆炸 魔法 01_爱给网_aigei_com"
@export var audio_impact_vol: float = 0.6
@export var trauma: float = 0.18
@export var spawn_burn_decal: bool = true
@export var spawn_frost_decal: bool = false
@export var apply_slow_from_skill: bool = false
@export var impact_only_first_audio: bool = false
@export var fall_duration: float = 0.75
@export var fall_exponent: float = 2.0
@export var fall_slant_angle_deg: float = 0.0
@export var slant_jitter_deg: float = 0.0
@export var height_jitter: float = 0.0
@export var stagger_max_delay: float = 0.0
@export var wind_direction: Vector3 = Vector3(1.0, 0.0, 0.35)
@export var scale_random_range: Vector2 = Vector2(1.0, 1.0)
@export var spin_speed_range: Vector2 = Vector2.ZERO
@export var impact_buff: BuffDefinition = null
@export var area_vfx_name: String = ""
@export var attack_element_override: int = -1
@export var damage_multiplier: float = 0.0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _MeteorBarrageRuntime.new(self)


class _MeteorBarrageRuntime extends EffectRuntime:
	static var _batch_impacts := CombatRuntime.has(&"batch-impacts")
	var _def: EffectDefinition
	var _skill: Skill
	var _source: BaseUnit
	var _target_pos: Vector3
	var _session_id: int = 0
	var _waves_left: int = 0
	var _wave_interval: float = 0.2
	var _wave_accum: float = 0.0
	var _pending_impacts: Array[Dictionary] = []
	var _area_vfx: Node3D = null
	var _snap_init_num: int = 1
	var _snap_range: float = 5.0
	var _snap_damage_range: float = 2.0
	var _snap_value: float = 0.0
	var _snap_target_type: int = 0
	var _snap_slow_ratio: float = 0.5
	var _snap_slow_duration: float = 3.5

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	func is_sustained() -> bool:
		return true

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_skill = ctx.get_snapshot_node("skill") as Skill
		_source = ctx.get_source() as BaseUnit
		_target_pos = ctx.target_pos
		_session_id = ctx.session_id
		if not is_instance_valid(_skill) or not is_instance_valid(_source):
			return
		var snap: Dictionary = ctx.source_snapshot
		var snap_wave: int = int(snap.get("wave_count", 0))
		_waves_left = maxi(1, snap_wave if snap_wave > 0 else _skill.wave)
		if snap.has("wave_interval") and float(snap["wave_interval"]) >= 0.0:
			_wave_interval = float(snap["wave_interval"])
		else:
			_wave_interval = _skill.internal_time if _skill.internal_time > 0.0 else 0.2
		_snap_init_num = maxi(1, int(snap.get("skill_init_num", _skill.init_num)))
		_snap_range = float(snap.get("skill_range", _skill.range))
		_snap_damage_range = float(snap.get("skill_damage_range", _skill.damage_range))
		var dmg_mult := float(_def.get(&"damage_multiplier"))
		if dmg_mult > 0.0:
			var base_dmg := maxf(float(snap.get("base_damage", 0.0)), float(snap.get("skill_value", _skill.value)))
			_snap_value = base_dmg * dmg_mult
		else:
			_snap_value = float(snap.get("skill_value", _skill.value))
		_snap_target_type = int(snap.get("skill_target_type", _skill.target_type))
		if not _skill.buff_map.is_empty():
			var bf = _skill.buff_map.values()[0]
			if bf != null:
				_snap_slow_ratio = clampf(1.0 - float(bf.value) / 100.0, 0.1, 1.0) if bf.value_unit == BuffResource.VALUE_UNIT.PERCENT else 0.5
				_snap_slow_duration = bf.cooldown if bf.cooldown > 0.0 else 3.5
		_spawn_area_vfx()
		_spawn_wave()
		_waves_left -= 1
		if _wave_interval <= 0.0:
			while _waves_left > 0:
				_spawn_wave()
				_waves_left -= 1

	func _spawn_area_vfx() -> void:
		var area_name := str(_def.get(&"area_vfx_name"))
		if area_name.is_empty():
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var parent_node := _source.get_parent() if is_instance_valid(_source) else null
		if not is_instance_valid(vfx_sys) or not is_instance_valid(parent_node):
			return
		var area_node: Node3D = vfx_sys.call(&"create_vfx", area_name, null, true) as Node3D
		if is_instance_valid(area_node):
			area_node.global_position = _target_pos
			if area_node.has_method(&"set_storm_radius"):
				area_node.call(&"set_storm_radius", _skill.range)
			if area_node.has_method(&"reset_effect"):
				area_node.call(&"reset_effect")
			_area_vfx = area_node

	func _stop_area_vfx() -> void:
		if is_instance_valid(_area_vfx):
			if _area_vfx.has_method(&"stop_and_fade"):
				_area_vfx.call(&"stop_and_fade")
			else:
				_area_vfx.queue_free()
			_area_vfx = null

	func advance(delta: float) -> void:
		if disposed or not is_instance_valid(_skill):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var skill_sys: Object = sys_util.get(&"skill_system") if is_instance_valid(sys_util) else null
		var sess_ok: bool = is_instance_valid(skill_sys) and bool(skill_sys.call(&"_session_valid", _session_id, _source))
		if not sess_ok:
			_cleanup_pending()
			_waves_left = 0
			return

		if _waves_left > 0:
			_wave_accum += delta
			while _wave_accum >= _wave_interval and _waves_left > 0:
				_wave_accum -= _wave_interval
				_spawn_wave()
				_waves_left -= 1

		var fall_dur: float = maxf(0.05, float(_def.get(&"fall_duration")))
		var fall_exp: float = maxf(0.5, float(_def.get(&"fall_exponent")))
		for i in range(_pending_impacts.size() - 1, -1, -1):
			var item: Dictionary = _pending_impacts[i]
			var delay_left: float = float(item.get("delay", 0.0))
			var vfx: Node3D = item["vfx"] as Node3D
			if delay_left > 0.0:
				delay_left -= delta
				item["delay"] = delay_left
				if delay_left <= 0.0 and is_instance_valid(vfx):
					vfx.visible = true
					if vfx.has_method(&"reset_effect"):
						vfx.call(&"reset_effect")
				continue
			item["elapsed"] = float(item["elapsed"]) + delta
			var t: float = clampf(float(item["elapsed"]) / fall_dur, 0.0, 1.0)
			var start_pt: Vector3 = item["start"]
			var pt: Vector3 = item["point"]
			if is_instance_valid(vfx):
				vfx.global_position = start_pt.lerp(pt, pow(t, fall_exp))
				var spin_deg: float = float(item.get("spin_deg", 0.0))
				if absf(spin_deg) > 0.01:
					vfx.rotate_object_local(Vector3.UP, deg_to_rad(spin_deg) * delta)
			if t >= 1.0:
				_pending_impacts.remove_at(i)
				_trigger_impact(pt, vfx, int(item["idx"]))
		if _waves_left <= 0 and _pending_impacts.is_empty():
			_stop_area_vfx()

	func _spawn_wave() -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var launch_audio := str(_def.get(&"audio_launch"))
		if not launch_audio.is_empty():
			CommonUtil.play_audio(_source, launch_audio, float(_def.get(&"audio_launch_vol")))
		var count: int = _snap_init_num
		var radius: float = _snap_range
		var parent_node := _source.get_parent() if is_instance_valid(_source) else null
		var base_slant: float = float(_def.get(&"fall_slant_angle_deg"))
		var slant_jit: float = maxf(0.0, float(_def.get(&"slant_jitter_deg")))
		var h_jit: float = maxf(0.0, float(_def.get(&"height_jitter")))
		var max_delay: float = maxf(0.0, float(_def.get(&"stagger_max_delay")))
		var wind_dir: Vector3 = _def.get(&"wind_direction") as Vector3
		var wind_horiz := Vector3(wind_dir.x, 0.0, wind_dir.z)
		if wind_horiz.length_squared() < 0.0001:
			wind_horiz = Vector3(1.0, 0.0, 0.0)
		else:
			wind_horiz = wind_horiz.normalized()
		var scale_range: Vector2 = _def.get(&"scale_random_range") as Vector2
		var spin_range: Vector2 = _def.get(&"spin_speed_range") as Vector2
		var c_rng := CombatRng.current
		for idx in range(count):
			var angle := (c_rng.randf() if c_rng != null else randf()) * TAU
			var dist := (c_rng.randf() if c_rng != null else randf()) * radius
			var pt := _target_pos + Vector3(cos(angle) * dist, 0.0, sin(angle) * dist)
			var start_y := 30.0 + (c_rng.randf_range(-h_jit, h_jit) if c_rng != null else randf_range(-h_jit, h_jit))
			var slant_deg := clampf(base_slant + (c_rng.randf_range(-slant_jit, slant_jit) if c_rng != null else randf_range(-slant_jit, slant_jit)), 0.0, 45.0)
			var slant_offset := -wind_horiz * (start_y * tan(deg_to_rad(slant_deg)))
			var start_pt := Vector3(pt.x, start_y, pt.z) + slant_offset
			var delay := (c_rng.randf() if c_rng != null else randf()) * max_delay if max_delay > 0.0 else 0.0
			var spin_lo := minf(spin_range.x, spin_range.y)
			var spin_hi := maxf(spin_range.x, spin_range.y)
			var spin_mag := c_rng.randf_range(spin_lo, spin_hi) if c_rng != null else randf_range(spin_lo, spin_hi)
			var spin_sign := 1.0 if ((c_rng.randf() if c_rng != null else randf()) > 0.5) else -1.0
			var spin_deg := spin_mag * spin_sign
			var vfx: Node3D = vfx_sys.call(&"create_vfx", str(_def.get(&"vfx_name")), VFXSystem.VFX_TYPE.RUNNING, true) if is_instance_valid(vfx_sys) else null
			if is_instance_valid(vfx) and is_instance_valid(parent_node):
				var up_vec := (start_pt - pt).normalized()
				var ref_fwd := Vector3.FORWARD if absf(up_vec.dot(Vector3.FORWARD)) < 0.95 else Vector3.RIGHT
				var right_vec := up_vec.cross(ref_fwd).normalized()
				var fwd_vec := right_vec.cross(up_vec).normalized()
				var basis_aligned := Basis(right_vec, up_vec, fwd_vec).rotated(up_vec, (c_rng.randf() if c_rng != null else randf()) * TAU)
				var s_lo := minf(scale_range.x, scale_range.y)
				var s_hi := maxf(scale_range.x, scale_range.y)
				var s := c_rng.randf_range(s_lo, s_hi) if c_rng != null else randf_range(s_lo, s_hi)
				vfx.global_transform = Transform3D(basis_aligned.scaled(Vector3.ONE * s), start_pt)
				if delay > 0.0:
					vfx.visible = false
				elif vfx.has_method(&"reset_effect"):
					vfx.call(&"reset_effect")
			_pending_impacts.append({"start": start_pt, "point": pt, "vfx": vfx, "elapsed": 0.0, "delay": delay, "spin_deg": spin_deg, "idx": idx})

	static var _slow_def_cache: Dictionary = {}

	static func _get_cached_slow_def(ratio: float, dur: float) -> BuffDefinition:
		var ckey := "%d:%d" % [roundi(ratio * 10000.0), roundi(dur * 1000.0)]
		var cached: Variant = _slow_def_cache.get(ckey)
		if cached is BuffDefinition:
			return cached as BuffDefinition
		var mod := AttributeModifierDef.new()
		mod.attribute = &"move_speed"
		mod.op = CombatTypes.ModOp.MULTIPLY
		mod.value = ratio
		var slow_def := BuffDefinition.new()
		slow_def.buff_id = &"ice_storm_slow"
		slow_def.group_id = &"move_slow"
		slow_def.lifetime_mode = CombatTypes.LifetimeMode.TIMED
		slow_def.duration = dur
		slow_def.stacking = CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE
		slow_def.modifiers = [mod]
		slow_def.tags = [&"slow"]
		_slow_def_cache[ckey] = slow_def
		return slow_def

	func _trigger_impact(point: Vector3, vfx: Node3D, idx: int) -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null

		RTS_CTRL.add_trauma(float(_def.get(&"trauma")), point)
		var elem_ov := int(_def.get(&"attack_element_override"))
		var hit_units: Array = []
		if CpuDetail.active: CpuDetail.push("meteor_range")
		if _batch_impacts and dmg_sys is DamageSystem and dmg_sys.get_script() == DamageSystem:
			hit_units = dmg_sys.skill_range_damage(_skill, _source, point, _snap_damage_range, _snap_value, elem_ov, true)
		elif is_instance_valid(dmg_sys):
			hit_units = dmg_sys.call(&"skill_range_damage", _skill, _source, point, _snap_damage_range, _snap_value, elem_ov)
		if CpuDetail.active: CpuDetail.pop()
		if CpuDetail.active: CpuDetail.push("meteor_audio")
		if not bool(_def.get(&"impact_only_first_audio")) or idx == 0:
			CommonUtil.play_audio(_source, str(_def.get(&"audio_impact")), float(_def.get(&"audio_impact_vol")))
		if CpuDetail.active: CpuDetail.pop()

		if CpuDetail.active: CpuDetail.push("meteor_buff")
		var explicit_buff: BuffDefinition = _def.get(&"impact_buff") as BuffDefinition
		if (explicit_buff != null or bool(_def.get(&"apply_slow_from_skill"))) and is_instance_valid(buff_sys):
			var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService
			if buff_svc != null:
				var slow_def: BuffDefinition = explicit_buff
				if slow_def == null:
					slow_def = _get_cached_slow_def(_snap_slow_ratio, _snap_slow_duration)
				if _batch_impacts:
					buff_svc.acquire_impact_batch(slow_def, _source, hit_units, SkillSystem.mixed_enemy_index(_snap_damage_range))
				else:
					for au in hit_units:
						if is_instance_valid(au):
							buff_svc.acquire(slow_def, _source, au)
		if CpuDetail.active: CpuDetail.pop()

		if CpuDetail.active: CpuDetail.push("meteor_vfx")
		if bool(_def.get(&"spawn_burn_decal")):
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"spawn_burn_scorch"):
				vfx_sys.call(&"spawn_burn_scorch", point)
			elif is_instance_valid(_source) and is_instance_valid(_source.get_parent()):
				var decal := (load(BURN_DECAL_PATH) as PackedScene).instantiate()
				_source.get_parent().add_child(decal)
				decal.global_position = point

		if is_instance_valid(vfx) and is_instance_valid(vfx_sys):
			vfx_sys.call(&"recycle_vfx", vfx)

		if is_instance_valid(vfx_sys) and is_instance_valid(_source) and is_instance_valid(_source.get_parent()):
			var dest: Node3D = vfx_sys.call(&"create_vfx", str(_def.get(&"vfx_name")), VFXSystem.VFX_TYPE.DESTORY, true)
			if is_instance_valid(dest):
				dest.global_position = point
				if vfx_sys.has_method(&"schedule_recycle"):
					vfx_sys.call(&"schedule_recycle", dest, 1.0)
		if CpuDetail.active: CpuDetail.pop()

	func _cleanup_pending() -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		for item in _pending_impacts:
			var vfx: Node3D = item["vfx"] as Node3D
			if is_instance_valid(vfx):
				if is_instance_valid(vfx_sys):
					vfx_sys.call(&"recycle_vfx", vfx)
				else:
					vfx.queue_free()
		_pending_impacts.clear()

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup_pending()
		_stop_area_vfx()
