class_name MagnusShockwaveEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var charge_duration: float = 0.35
@export var travel_duration: float = 0.95
@export var total_duration: float = 1.80
@export var max_distance: float = 18.0
@export var wave_width: float = 3.8
@export var damage_amount: float = 240.0
@export var impact_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _MagnusShockwaveRuntime.new(self)


class _MagnusShockwaveRuntime extends EffectRuntime:
	var _def: MagnusShockwaveEffect
	var _ctx: ExecutionContext
	var _source: BaseUnit
	var _origin: Vector3 = Vector3.ZERO
	var _dir: Vector3 = Vector3.FORWARD
	var _elapsed: float = 0.0
	var _prev_z: float = 0.0
	var _hit_ids: Dictionary = {}
	var _vfx: Node3D = null

	func _init(p_def: MagnusShockwaveEffect) -> void:
		_def = p_def

	func is_sustained() -> bool:
		return true

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_ctx = ctx
		_source = ctx.get_source() as BaseUnit
		if not is_instance_valid(_source):
			return
		_origin = _source.global_position
		var aim_pos: Vector3 = ctx.target_pos
		var t_unit := ctx.get_target() as BaseUnit
		if is_instance_valid(t_unit):
			aim_pos = WorldPose.position_of(t_unit)
		var d := Vector3(aim_pos.x - _origin.x, 0.0, aim_pos.z - _origin.z)
		_dir = d.normalized() if d.length_squared() > 0.01 else Vector3.FORWARD
		_elapsed = 0.0
		_prev_z = 0.0
		_hit_ids.clear()

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys) and is_instance_valid(_source.get_parent()):
			_vfx = vfx_sys.call(&"create_vfx", "magnus_shockwave", VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(_vfx):
				_source.get_parent().add_child(_vfx)
				if _vfx.has_method(&"configure"):
					_vfx.call(&"configure", _origin, _dir, _def.max_distance, _def.wave_width)
				if _vfx.has_method(&"reset_effect"):
					_vfx.call(&"reset_effect")

	func advance(delta: float) -> void:
		if disposed:
			return
		_elapsed += delta
		if is_instance_valid(_vfx) and _vfx.has_method(&"set_stage_state"):
			_vfx.call(&"set_stage_state", _elapsed)

		if _elapsed >= _def.charge_duration and _elapsed <= _def.charge_duration + _def.travel_duration + 0.05:
			var t := clampf((_elapsed - _def.charge_duration) / maxf(0.1, _def.travel_duration), 0.0, 1.0)
			var cur_z := lerpf(0.0, _def.max_distance, t)
			_check_line_hits(_prev_z, cur_z)
			_prev_z = cur_z

		if _elapsed >= _def.total_duration:
			_cleanup_vfx()
			dispose()

	func _check_line_hits(z_prev: float, z_cur: float) -> void:
		if not is_instance_valid(_source):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
		var dmg_ctx_cls := preload("res://System/damage_system/damage_ctx.gd")
		var right := Vector3(-_dir.z, 0.0, _dir.x)
		var half_w := _def.wave_width * 0.65
		var seg_center := _origin + _dir * ((z_prev + z_cur) * 0.5)
		var seg_radius := absf(z_cur - z_prev) * 0.5 + half_w + 2.0

		var index := SkillSystem.mixed_enemy_index(seg_radius)
		var batch: Variant
		for member in SkillSystem.sweep_members(index, seg_center, seg_radius):
			if not member is int and (not is_instance_valid(member) or not member is BaseUnit or not member.is_alive()):
				continue
			var uid: int = -member if member is int else preload("res://System/combat/unit_reference.gd").hit_key(member)
			if _hit_ids.has(uid):
				continue
			var pos: Vector3 = index.handle_position(member) if member is int else WorldPose.position_of(member)
			var rel := pos - _origin
			var proj_z := rel.x * _dir.x + rel.z * _dir.z
			var proj_x := absf(rel.x * right.x + rel.z * right.z)
			if proj_z >= (z_prev - 1.5) and proj_z <= (z_cur + 1.2) and proj_x <= half_w:
				var dctx: Variant = dmg_ctx_cls.new(_source, null, _def.damage_amount, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				if _ctx != null:
					_ctx.apply_lineage_to_damage(dctx)
				if member is int and _source.player_group == 0:
					if batch == null:
						batch = load("res://System/combat/observed_skill_batch.gd").new()
					_hit_ids[uid] = true
					if batch.wave_hit(index, member, dctx, buff_svc, _def.impact_buff):
						RTS_CTRL.add_trauma(0.10, pos)
						continue
					_hit_ids.erase(uid)
				var enemy: BaseUnit = index.resolve_member(member, &"magnus_shockwave") if member is int else member
				if enemy == null or (member is int and not enemy.is_alive()) or enemy.player_group == _source.player_group:
					continue
				_hit_ids[uid] = true
				dctx.target = enemy
				var hit_ok: bool = enemy.take_skill_damage(dctx)
				if hit_ok and _def.impact_buff != null and buff_svc != null and enemy.is_alive():
					buff_svc.acquire(_def.impact_buff, _source, enemy)
				RTS_CTRL.add_trauma(0.10, WorldPose.position_of(enemy))

	func _cleanup_vfx() -> void:
		if is_instance_valid(_vfx):
			var sys_util := _get_autoload(^"SystemUtil")
			var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
			if _vfx.has_method(&"stop_and_fade"):
				_vfx.call(&"stop_and_fade")
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"recycle_vfx"):
				vfx_sys.call(&"recycle_vfx", _vfx)
			else:
				_vfx.queue_free()
			_vfx = null

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup_vfx()
