class_name FrostNovaEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var gather_duration: float = 0.60
@export var total_duration: float = 3.00
@export var radius: float = 7.5
@export var primary_damage: float = 260.0
@export var aoe_damage: float = 150.0
@export var primary_attack_multiplier: float = 0.0
@export var aoe_attack_multiplier: float = 0.0
@export var vfx_name: String = "frost_nova"
@export var impact_buff: BuffDefinition = null
@export var primary_freeze_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _FrostNovaRuntime.new(self)


class _FrostNovaRuntime extends EffectRuntime:
	var _def: FrostNovaEffect
	var _ctx: ExecutionContext
	var _source: BaseUnit
	var _primary_target: BaseUnit
	var _target_pos: Vector3 = Vector3.ZERO
	var _elapsed: float = 0.0
	var _detonated: bool = false
	var _vfx: Node3D = null
	var _configure_vfx: Callable
	var _advance_vfx: Callable


	func _init(p_def: FrostNovaEffect) -> void:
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
		_primary_target = ctx.get_target() as BaseUnit
		if is_instance_valid(_primary_target):
			_target_pos = WorldPose.position_of(_primary_target)
		else:
			_target_pos = ctx.target_pos
		_elapsed = 0.0
		_detonated = false

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys) and is_instance_valid(_source.get_parent()):
			_vfx = vfx_sys.call(&"create_vfx", _def.vfx_name, VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(_vfx):
				_source.get_parent().add_child(_vfx)
				if _vfx.has_method(&"configure"):
					_configure_vfx = Callable(_vfx, &"configure")
					_update_vfx_configuration()
				if _vfx.has_method(&"set_stage_state"):
					_advance_vfx = Callable(_vfx, &"set_stage_state")
				if _vfx.has_method(&"reset_effect"):
					_vfx.call(&"reset_effect")

	func advance(delta: float) -> void:
		if disposed:
			return
		_elapsed += delta
		if not _detonated and is_instance_valid(_primary_target) and _primary_target.is_alive():
			_target_pos = WorldPose.position_of(_primary_target)
			if is_instance_valid(_source) and _configure_vfx.is_valid():
				_update_vfx_configuration()

		if _advance_vfx.is_valid():
			_advance_vfx.call(_elapsed)

		if not _detonated and _elapsed >= _def.gather_duration:
			_detonated = true
			_apply_nova_damage()

		if _elapsed >= _def.total_duration:
			_cleanup_vfx()
			dispose()

	func _update_vfx_configuration() -> void:
		var caster_pos: Vector3 = _source.global_position
		_configure_vfx.call(caster_pos, _target_pos, _def.radius)

	static var _dmg_ctx_cls: Script = null
	static var _resolver_cls: Script = null

	func _apply_nova_damage() -> void:
		if not is_instance_valid(_source):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
		if _dmg_ctx_cls == null:
			_dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
		if _resolver_cls == null:
			_resolver_cls = load("res://System/damage_system/damage_resolver.gd")
		var dmg_ctx_cls := _dmg_ctx_cls
		var resolver := _resolver_cls
		var attack_value := _source.attack_value
		var r_sq := _def.radius * _def.radius

		var index := SkillSystem.mixed_enemy_index(_def.radius) if _source.player_group == 0 else null
		var primary := int(_primary_target.get_meta(&"_world_proxy", 0)) if is_instance_valid(_primary_target) else 0
		var batch: Variant
		for member in SkillSystem.sweep_members(index, _target_pos, _def.radius):
			var node: Variant = member
			if member is int:
				if not index._world.alive(member):
					continue
				var delta: Vector3 = index.handle_position(member) - _target_pos
				if Vector2(delta.x, delta.z).length_squared() > r_sq:
					continue
				if member != primary:
					if batch == null:
						batch = load("res://System/combat/observed_skill_batch.gd").new()
					var hit := DamageCtx.new(_source, null, _def.aoe_damage + attack_value * _def.aoe_attack_multiplier,
						DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
					if _ctx != null:
						_ctx.apply_lineage_to_damage(hit)
					resolver.apply_combat_context_defaults(hit, _source)
					if batch.wave_hit(index, member, hit, buff_svc, _def.impact_buff):
						continue
				node = index.resolve_member(member, &"nova_hit")
			if not is_instance_valid(node) or not (node is BaseUnit):
				continue
			var enemy := node as BaseUnit
			if not enemy.is_alive() or enemy.player_group == _source.player_group:
				continue
			var pos: Vector3 = WorldPose.position_of(enemy)
			if Vector2(pos.x - _target_pos.x, pos.z - _target_pos.z).length_squared() <= r_sq:
				var is_primary := enemy == _primary_target
				var dmg := (_def.primary_damage + attack_value * _def.primary_attack_multiplier) if is_primary else (_def.aoe_damage + attack_value * _def.aoe_attack_multiplier)
				var dctx: Variant = dmg_ctx_cls.new(_source, enemy, dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				if _ctx != null:
					_ctx.apply_lineage_to_damage(dctx)
				resolver.apply_combat_context_defaults(dctx, _source)
				var hit_ok: bool = enemy.take_skill_damage(dctx)
				if hit_ok and buff_svc != null and enemy.is_alive():
					if is_primary and _def.primary_freeze_buff != null:
						buff_svc.acquire(_def.primary_freeze_buff, _source, enemy)
					if _def.impact_buff != null:
						buff_svc.acquire(_def.impact_buff, _source, enemy)

		RTS_CTRL.add_trauma(0.24, _target_pos)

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
