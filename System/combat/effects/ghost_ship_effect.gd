class_name GhostShipEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var spawn_back_offset: float = 12.0
@export var travel_duration: float = 1.6
@export var impact_radius: float = 7.5
@export var flat_damage: float = 180.0
@export var attack_multiplier: float = 4.2
@export_enum("AUTO", "PHYSICAL", "MAGICAL", "PURE") var damage_category: int = 2
@export var can_crit: bool = false
@export var can_spell_crit: bool = true
@export var pierces_magic_immune: bool = false
@export var stun_buff: BuffDefinition = null
@export var ship_vfx: PackedScene = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _GhostShipRuntime.new(self)


class _GhostShipRuntime extends EffectRuntime:
	var _def: GhostShipEffect
	var _ctx: ExecutionContext
	var _source: Variant = null
	var _start_pos: Vector3 = Vector3.ZERO
	var _impact_pos: Vector3 = Vector3.ZERO
	var _elapsed: float = 0.0
	var _crashed: bool = false
	var _vfx: Node3D = null

	func _init(p_def: GhostShipEffect) -> void:
		_def = p_def

	func is_sustained() -> bool:
		return true

	func _get_buff_service() -> BuffService:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return null
		var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(su) and is_instance_valid(su.get(&"buff_system")):
			return su.get(&"buff_system").get(&"buff_service") as BuffService
		return null

	func start(ctx: ExecutionContext) -> void:
		_ctx = ctx
		_source = ctx.get_source()
		if not is_instance_valid(_source) or not (_source is Node3D):
			return
		var src_pos: Vector3 = (_source as Node3D).global_position
		_impact_pos = ctx.target_pos
		var t_unit := ctx.get_target()
		if is_instance_valid(t_unit) and t_unit is Node3D:
			_impact_pos = WorldPose.position_of(t_unit)
		var d := Vector3(_impact_pos.x - src_pos.x, 0.0, _impact_pos.z - src_pos.z)
		var dir := d.normalized() if d.length_squared() > 0.01 else Vector3.FORWARD
		_start_pos = src_pos - dir * _def.spawn_back_offset
		_elapsed = 0.0
		_crashed = false
		if _def.ship_vfx != null:
			var parent: Node = (_source as Node).get_parent()
			if is_instance_valid(parent):
				_vfx = _def.ship_vfx.instantiate() as Node3D
				if is_instance_valid(_vfx):
					parent.add_child(_vfx)
					_vfx.global_position = _start_pos
					if (_impact_pos - _start_pos).length_squared() > 0.01:
						CommonUtil.safe_look_at(_vfx, _start_pos, _impact_pos)

	func advance(delta: float) -> void:
		if disposed or delta <= 0.0:
			return
		_elapsed += delta
		var dur := maxf(0.1, _def.travel_duration)
		var p := clampf(_elapsed / dur, 0.0, 1.0)
		if is_instance_valid(_vfx):
			_vfx.global_position = _start_pos.lerp(_impact_pos, p)
		if not _crashed and _elapsed >= dur:
			_crashed = true
			_crash_impact()
		if _elapsed >= dur + 0.35:
			_cleanup_vfx()
			dispose()

	static var _dmg_ctx_cls: Script = null
	static var _dmg_res_cls: Script = null

	func _crash_impact() -> void:
		if not is_instance_valid(_source):
			return
		var buff_svc := _get_buff_service()
		if _dmg_ctx_cls == null:
			_dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
		if _dmg_res_cls == null:
			_dmg_res_cls = load("res://System/damage_system/damage_resolver.gd")
		var dmg_ctx_cls := _dmg_ctx_cls
		var dmg_res_cls := _dmg_res_cls
		var r_sq := _def.impact_radius * _def.impact_radius
		var src_group: int = int(_source.get(&"player_group")) if _source.get(&"player_group") != null else 0
		var src_atk: float = float(_source.get(&"attack_value")) if _source.get(&"attack_value") != null else 0.0
		var total_dmg := _def.flat_damage + src_atk * _def.attack_multiplier

		var index := SkillSystem.mixed_enemy_index(_def.impact_radius)
		for member in SkillSystem.sweep_members(index, _impact_pos, _def.impact_radius):
			if member is int:
				if not index._world.is_node_free(member):
					continue
				var pos_h := index.handle_position(member)
				if Vector2(pos_h.x - _impact_pos.x, pos_h.z - _impact_pos.z).length_squared() > r_sq:
					continue
			var node: Variant = index.resolve_member(member, &"ship_impact") if member is int else member
			if not is_instance_valid(node) or not (node is Node3D) or not node.has_method(&"is_alive"):
				continue
			if not bool(node.call(&"is_alive")):
				continue
			if node.get(&"player_group") != null and int(node.get(&"player_group")) == src_group:
				continue
			if node.has_method(&"is_targetable") and not bool(node.call(&"is_targetable")):
				continue
			var pos: Vector3 = WorldPose.position_of(node)
			if Vector2(pos.x - _impact_pos.x, pos.z - _impact_pos.z).length_squared() <= r_sq:
				var dctx: Variant = dmg_ctx_cls.new(_source, node, total_dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				dctx.damage_category = int(_def.damage_category)
				dctx.can_crit = _def.can_crit
				dctx.can_spell_crit = _def.can_spell_crit
				dctx.pierces_magic_immune = _def.pierces_magic_immune
				dctx.hit_role = &"ghost_ship"
				if _ctx != null:
					_ctx.apply_lineage_to_damage(dctx)
				dmg_res_cls.apply_combat_context_defaults(dctx, _source)
				var hit_ok := false
				if node.has_method(&"take_skill_damage"):
					hit_ok = bool(node.call(&"take_skill_damage", dctx))
				if hit_ok and _def.stun_buff != null and buff_svc != null and bool(node.call(&"is_alive")):
					buff_svc.acquire(_def.stun_buff, _source, node)

		RTS_CTRL.add_trauma(0.24, _impact_pos)

	func _cleanup_vfx() -> void:
		if is_instance_valid(_vfx):
			_vfx.queue_free()
			_vfx = null

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup_vfx()
