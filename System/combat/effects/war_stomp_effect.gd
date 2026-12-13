class_name WarStompEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var windup_duration: float = 0.35
@export var total_duration: float = 1.60
@export var radius: float = 9.5
@export var damage_amount: float = 220.0
@export var attack_multiplier: float = 0.0
@export var stun_duration: float = 2.0
@export var stun_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _WarStompRuntime.new(self)


class _WarStompRuntime extends EffectRuntime:
	var _def: WarStompEffect
	var _ctx: ExecutionContext
	var _source: BaseUnit
	var _center: Vector3 = Vector3.ZERO
	var _elapsed: float = 0.0
	var _stomped: bool = false
	var _vfx: Node3D = null

	func _init(p_def: WarStompEffect) -> void:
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
		_center = _source.global_position
		_elapsed = 0.0
		_stomped = false

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys) and is_instance_valid(_source.get_parent()):
			_vfx = vfx_sys.call(&"create_vfx", "war_stomp", VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(_vfx):
				_source.get_parent().add_child(_vfx)
				_vfx.global_position = _center
				if _vfx.has_method(&"configure"):
					_vfx.call(&"configure", _def.radius)
				if _vfx.has_method(&"reset_effect"):
					_vfx.call(&"reset_effect")

	func advance(delta: float) -> void:
		if disposed:
			return
		_elapsed += delta
		if not _stomped and is_instance_valid(_source):
			_center = _source.global_position
			if is_instance_valid(_vfx):
				_vfx.global_position = _center

		if is_instance_valid(_vfx) and _vfx.has_method(&"set_stage_state"):
			_vfx.call(&"set_stage_state", _elapsed)

		if not _stomped and _elapsed >= _def.windup_duration:
			_stomped = true
			_apply_stomp()

		if _elapsed >= _def.total_duration:
			_cleanup_vfx()
			dispose()

	static var _dmg_ctx_cls: Script = null
	static var _dmg_res_cls: Script = null

	func _apply_stomp() -> void:
		if not is_instance_valid(_source):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
		if _dmg_ctx_cls == null:
			_dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
		if _dmg_res_cls == null:
			_dmg_res_cls = load("res://System/damage_system/damage_resolver.gd")
		var dmg_ctx_cls := _dmg_ctx_cls
		var r_sq := _def.radius * _def.radius

		for node in SkillSystem.query_enemies_or_all(_center, _def.radius, true):
			if not is_instance_valid(node) or not (node is BaseUnit):
				continue
			var enemy := node as BaseUnit
			if not enemy.is_alive() or enemy.player_group == _source.player_group:
				continue
			var pos: Vector3 = WorldPose.position_of(enemy)
			if Vector2(pos.x - _center.x, pos.z - _center.z).length_squared() <= r_sq:
				var atk_val := float(_source.get(&"attack_value")) if _source.get(&"attack_value") != null else 0.0
				var total_dmg := _def.damage_amount + atk_val * _def.attack_multiplier
				var dctx: Variant = dmg_ctx_cls.new(_source, enemy, total_dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				if _ctx != null:
					_ctx.apply_lineage_to_damage(dctx)
				_dmg_res_cls.apply_combat_context_defaults(dctx, _source)
				var hit_ok: bool = enemy.take_skill_damage(dctx)
				if hit_ok and enemy.is_alive():
					if _def.stun_buff != null and buff_svc != null:
						buff_svc.acquire(_def.stun_buff, _source, enemy)
					# Spawn classic spinning golden stun stars halo above stunned enemy
					if is_instance_valid(vfx_sys) and (not vfx_sys.has_method(&"admit_repeated_cue") or bool(vfx_sys.call(&"admit_repeated_cue", &"stun_stars", 16))):
						var stars: Node3D = vfx_sys.call(&"create_vfx", "stun_stars", VFXSystem.VFX_TYPE.RUNNING) as Node3D
						if is_instance_valid(stars):
							WorldPose.attach_visual(enemy, stars)
							if stars.has_method(&"attach_above_unit"):
								stars.call(&"attach_above_unit", enemy, _def.stun_duration)
							else:
								stars.position = Vector3(0.0, maxf(1.8, enemy._height + 0.55), 0.0)
								if stars.has_method(&"play_for"):
									stars.call(&"play_for", _def.stun_duration)

		RTS_CTRL.add_trauma(0.32, _center)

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
