extends EffectDefinition

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")
const BURN_DECAL_SCENE = preload("res://VFX/scorch/vfx_burn_decal.tscn")

@export var vfx_name: String = "fireball_another"
@export var audio_launch: String = "消防(Fire)_爱给网_aigei_com"
@export var audio_launch_vol: float = 0.5
@export var audio_impact: String = "火焰 爆炸 魔法 01_爱给网_aigei_com"
@export var audio_impact_vol: float = 0.6
@export var trauma: float = 0.18
@export var spawn_burn_decal: bool = true
@export var apply_slow_from_skill: bool = false
@export var impact_only_first_audio: bool = false
@export var fall_duration: float = 0.75


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _MeteorBarrageRuntime.new(self)


class _MeteorBarrageRuntime extends EffectRuntime:
	var _def: EffectDefinition
	var _skill: Skill
	var _source: BaseUnit
	var _target_pos: Vector3
	var _session_id: int = 0
	var _waves_left: int = 0
	var _wave_interval: float = 0.2
	var _wave_accum: float = 0.0
	var _pending_impacts: Array[Dictionary] = []

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_skill = ctx.source_snapshot.get("skill") as Skill
		_source = ctx.get_source() as BaseUnit
		_target_pos = ctx.target_pos
		_session_id = ctx.session_id
		if not is_instance_valid(_skill) or not is_instance_valid(_source):
			return
		_waves_left = maxi(1, _skill.wave)
		_wave_interval = _skill.internal_time if _skill.internal_time > 0.0 else 0.2
		_spawn_wave()
		_waves_left -= 1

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

		var fall_dur: float = float(_def.get(&"fall_duration"))
		for i in range(_pending_impacts.size() - 1, -1, -1):
			var item: Dictionary = _pending_impacts[i]
			item["elapsed"] = float(item["elapsed"]) + delta
			var t: float = clampf(float(item["elapsed"]) / fall_dur, 0.0, 1.0)
			var vfx: Node3D = item["vfx"] as Node3D
			var pt: Vector3 = item["point"]
			if is_instance_valid(vfx):
				vfx.global_position = Vector3(pt.x, lerpf(30.0, pt.y, t * t), pt.z)
			if t >= 1.0:
				_pending_impacts.remove_at(i)
				_trigger_impact(pt, vfx, int(item["idx"]))

	func _spawn_wave() -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var common_util := _get_autoload(^"CommonUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var launch_audio := str(_def.get(&"audio_launch"))
		if not launch_audio.is_empty() and is_instance_valid(common_util):
			common_util.call(&"play_audio", _source, launch_audio, float(_def.get(&"audio_launch_vol")))
		var count: int = maxi(1, _skill.init_num)
		var radius: float = _skill.range
		var parent_node := _source.get_parent() if is_instance_valid(_source) else null
		for idx in range(count):
			var angle := randf() * TAU
			var dist := randf() * radius
			var pt := _target_pos + Vector3(cos(angle) * dist, 0.0, sin(angle) * dist)
			var vfx: Node3D = vfx_sys.call(&"create_vfx", str(_def.get(&"vfx_name")), VFXSystem.VFX_TYPE.RUNNING) if is_instance_valid(vfx_sys) else null
			if is_instance_valid(vfx) and is_instance_valid(parent_node):
				parent_node.add_child(vfx)
				vfx.global_position = Vector3(pt.x, 30.0, pt.z)
			_pending_impacts.append({"point": pt, "vfx": vfx, "elapsed": 0.0, "idx": idx})

	func _trigger_impact(point: Vector3, vfx: Node3D, idx: int) -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var common_util := _get_autoload(^"CommonUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null

		RTS_CTRL.add_trauma(float(_def.get(&"trauma")), point)
		var hit_units: Array = dmg_sys.call(&"skill_range_damage", _skill, _source, point, _skill.damage_range) if is_instance_valid(dmg_sys) else []
		if is_instance_valid(common_util) and (not bool(_def.get(&"impact_only_first_audio")) or idx == 0):
			common_util.call(&"play_audio", _source, str(_def.get(&"audio_impact")), float(_def.get(&"audio_impact_vol")))

		if bool(_def.get(&"apply_slow_from_skill")) and is_instance_valid(buff_sys) and is_instance_valid(common_util):
			var bf = common_util.call(&"get_first_value", _skill.buff_map)
			var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService
			if bf != null and buff_svc != null:
				var ratio := clampf(1.0 - float(bf.value) / 100.0, 0.1, 1.0) if bf.value_unit == BuffResource.VALUE_UNIT.PERCENT else 0.5
				var mod := AttributeModifierDef.new()
				mod.attribute = &"move_speed"
				mod.op = CombatTypes.ModOp.MULTIPLY
				mod.value = ratio
				var slow_def := BuffDefinition.new()
				slow_def.buff_id = &"ice_storm_slow"
				slow_def.group_id = &"move_slow"
				slow_def.lifetime_mode = CombatTypes.LifetimeMode.TIMED
				slow_def.duration = bf.cooldown if bf.cooldown > 0.0 else 3.5
				slow_def.stacking = CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE
				slow_def.modifiers = [mod]
				slow_def.tags = [&"slow"]
				for au in hit_units:
					if is_instance_valid(au):
						buff_svc.acquire(slow_def, _source, au)

		if bool(_def.get(&"spawn_burn_decal")) and is_instance_valid(_source) and is_instance_valid(_source.get_parent()):
			var decal := BURN_DECAL_SCENE.instantiate()
			_source.get_parent().add_child(decal)
			decal.global_position = point

		if is_instance_valid(vfx) and is_instance_valid(vfx_sys):
			vfx_sys.call(&"recycle_vfx", vfx)

		if is_instance_valid(vfx_sys) and is_instance_valid(_source) and is_instance_valid(_source.get_parent()):
			var dest: Node3D = vfx_sys.call(&"create_vfx", str(_def.get(&"vfx_name")), VFXSystem.VFX_TYPE.DESTORY)
			if is_instance_valid(dest):
				_source.get_parent().add_child(dest)
				dest.global_position = point
				var loop := Engine.get_main_loop()
				if loop is SceneTree:
					var d_ref: WeakRef = weakref(dest)
					(loop as SceneTree).create_timer(1.0).timeout.connect(func() -> void:
						var d := d_ref.get_ref() as Node3D
						if is_instance_valid(d) and is_instance_valid(vfx_sys):
							vfx_sys.call(&"recycle_vfx", d)
					)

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
