class_name StarfallEffect
extends EffectDefinition

const BatchHits = preload("res://System/combat/combat_batch_kernel.gd")
static var batch_starfall := "--batch-starfall" in OS.get_cmdline_user_args()

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var impact_start_time: float = 1.90
@export var impact_end_time: float = 2.90
@export var total_duration: float = 4.40
@export var radius: float = 9.5
@export var wave_damage: float = 140.0
@export var primary_bonus_damage: float = 220.0
@export var wave_interval: float = 0.32


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _StarfallRuntime.new(self)


class _StarfallRuntime extends EffectRuntime:
	var _def: StarfallEffect
	var _ctx: ExecutionContext
	var _source: BaseUnit
	var _center: Vector3 = Vector3.ZERO
	var _elapsed: float = 0.0
	var _wave_accum: float = 0.0
	var _primary_hit_done: bool = false
	var _vfx: Node3D = null

	func _init(p_def: StarfallEffect) -> void:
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
		var t_unit := ctx.get_target() as BaseUnit
		if is_instance_valid(t_unit):
			_center = WorldPose.position_of(t_unit)
		elif ctx.target_pos != Vector3.ZERO:
			_center = ctx.target_pos
		else:
			_center = _source.global_position
		_elapsed = 0.0
		_wave_accum = 0.0
		_primary_hit_done = false

		var enemy_offsets: Array[Vector3] = []
		var r_sq := _def.radius * _def.radius
		for node in SkillSystem.query_enemies_or_all(_center, _def.radius, true):
			if is_instance_valid(node) and node is BaseUnit:
				var e := node as BaseUnit
				if e.is_alive() and e.player_group != _source.player_group:
					var pos: Vector3 = WorldPose.position_of(e)
					if Vector2(pos.x - _center.x, pos.z - _center.z).length_squared() <= r_sq:
						enemy_offsets.append(pos - _center)

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys) and is_instance_valid(_source.get_parent()):
			_vfx = vfx_sys.call(&"create_vfx", "starfall", VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(_vfx):
				_source.get_parent().add_child(_vfx)
				if _vfx.has_method(&"configure"):
					_vfx.call(&"configure", _source.global_position, _center, _def.radius, enemy_offsets)
				if _vfx.has_method(&"reset_effect"):
					_vfx.call(&"reset_effect")

	func advance(delta: float) -> void:
		if disposed:
			return
		_elapsed += delta
		if is_instance_valid(_vfx) and _vfx.has_method(&"set_stage_state"):
			_vfx.call(&"set_stage_state", _elapsed)

		if _elapsed >= _def.impact_start_time and _elapsed <= _def.impact_end_time + 0.05:
			if not _primary_hit_done:
				_primary_hit_done = true
				_deal_starfall_wave(true)
			_wave_accum += delta
			var iv := maxf(0.12, _def.wave_interval)
			while _wave_accum >= iv:
				_wave_accum -= iv
				_deal_starfall_wave(false)

		if _elapsed >= _def.total_duration:
			_cleanup_vfx()
			dispose()

	static var _dmg_ctx_cls: Script = null

	func _deal_starfall_wave(include_primary_bonus: bool) -> void:
		if not is_instance_valid(_source):
			return
		if _dmg_ctx_cls == null:
			_dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
		var dmg_ctx_cls := _dmg_ctx_cls
		var r_sq := _def.radius * _def.radius
		var nearest: BaseUnit = null
		var nearest_d2 := INF
		var in_zone: Array[BaseUnit] = []
		for node in SkillSystem.query_enemies_or_all(_center, _def.radius, true):
			if not is_instance_valid(node) or not (node is BaseUnit):
				continue
			var enemy := node as BaseUnit
			if not enemy.is_alive() or enemy.player_group == _source.player_group:
				continue
			var pos: Vector3 = WorldPose.position_of(enemy)
			var d2 := Vector2(pos.x - _center.x, pos.z - _center.z).length_squared()
			if d2 <= r_sq:
				in_zone.append(enemy)
				if d2 < nearest_d2:
					nearest_d2 = d2
					nearest = enemy

		if StarfallEffect.batch_starfall and _ctx != null and not in_zone.is_empty() and is_instance_valid(SystemUtil.buff_system):
			var batch := BatchHits.new(_ctx, _source, _def.wave_damage, SystemUtil.buff_system.buff_service)
			var assign_amount := func(enemy: BaseUnit) -> void:
				batch._damage = _def.wave_damage + (_def.primary_bonus_damage if (include_primary_bonus and enemy == nearest) else 0.0)
			batch.submit(in_zone, null, assign_amount, func(_unit): pass, true)
			RTS_CTRL.add_trauma(0.28 if include_primary_bonus else 0.12, _center)
			return
		for enemy in in_zone:
			var dmg := _def.wave_damage + (_def.primary_bonus_damage if (include_primary_bonus and enemy == nearest) else 0.0)
			var dctx: Variant = dmg_ctx_cls.new(_source, enemy, dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
			if _ctx != null:
				_ctx.apply_lineage_to_damage(dctx)
			enemy.take_skill_damage(dctx)

		RTS_CTRL.add_trauma(0.28 if include_primary_bonus else 0.12, _center)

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
