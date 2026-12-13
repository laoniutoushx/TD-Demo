class_name BladeStormSpinEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var duration: float = 4.0
@export var tick_interval: float = 0.25
@export var radius: float = 7.5
@export var flat_damage: float = 35.0
@export var attack_multiplier: float = 0.55
@export_enum("AUTO", "PHYSICAL", "MAGICAL", "PURE") var damage_category: int = 1
@export var can_crit: bool = true
@export var can_spell_crit: bool = true
@export var pierces_magic_immune: bool = false
@export var spin_speed_rad: float = 18.0
@export var follow_source: bool = true
@export var on_hit_buff: BuffDefinition = null
@export var self_buff: BuffDefinition = null
@export var cyclone_vfx: PackedScene = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _BladeStormSpinRuntime.new(self)


class _BladeStormSpinRuntime extends EffectRuntime:
	var _def: BladeStormSpinEffect
	var _ctx: ExecutionContext
	var _source: Variant = null
	var _spin_node: Node3D = null
	var _orig_rot_y: float = 0.0
	var _has_orig_rot: bool = false
	var _center: Vector3 = Vector3.ZERO
	var _elapsed: float = 0.0
	var _tick_accum: float = 0.0
	var _self_buff_lease: CombatTypes.Lease = null
	var _vfx: Node3D = null

	func _init(p_def: BladeStormSpinEffect) -> void:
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
		_center = (_source as Node3D).global_position
		var top_var: Variant = _source.get(&"turret_top")
		_spin_node = (top_var as Node3D) if (top_var is Node3D and is_instance_valid(top_var)) else (_source as Node3D)
		if is_instance_valid(_spin_node):
			_orig_rot_y = _spin_node.rotation.y
			_has_orig_rot = true
		if _def.self_buff != null:
			var bs := _get_buff_service()
			if bs != null:
				_self_buff_lease = bs.acquire(_def.self_buff, _source, _source)
		if _def.cyclone_vfx != null and is_instance_valid(_source):
			var vfx := _def.cyclone_vfx.instantiate() as Node3D
			if is_instance_valid(vfx):
				(_source as Node3D).add_child(vfx)
				_vfx = vfx
		_elapsed = 0.0
		_tick_accum = 0.0
		# Immediate first slash tick on start
		_do_tick()

	func advance(delta: float) -> void:
		if disposed or delta <= 0.0:
			return
		if not is_instance_valid(_source) or (_source.has_method(&"is_alive") and not bool(_source.call(&"is_alive"))):
			_cleanup()
			dispose()
			return
		_elapsed += delta
		if is_instance_valid(_spin_node):
			_spin_node.rotation.y += _def.spin_speed_rad * delta
		if _def.follow_source and _source is Node3D:
			_center = (_source as Node3D).global_position
		var period := maxf(0.05, _def.tick_interval)
		_tick_accum += delta
		while _tick_accum >= period and _elapsed <= _def.duration + 0.001:
			_tick_accum -= period
			_do_tick()
		if _elapsed >= _def.duration:
			_cleanup()
			dispose()

	static var _dmg_ctx_cls: Script = null
	static var _dmg_res_cls: Script = null

	func _do_tick() -> void:
		if not is_instance_valid(_source):
			return
		var buff_svc := _get_buff_service()
		if _dmg_ctx_cls == null:
			_dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
		if _dmg_res_cls == null:
			_dmg_res_cls = load("res://System/damage_system/damage_resolver.gd")
		var dmg_ctx_cls := _dmg_ctx_cls
		var dmg_res_cls := _dmg_res_cls
		var r_sq := _def.radius * _def.radius
		var src_group: int = int(_source.get(&"player_group")) if _source.get(&"player_group") != null else 0
		var src_atk: float = float(_source.get(&"attack_value")) if _source.get(&"attack_value") != null else 0.0
		var total_dmg := _def.flat_damage + src_atk * _def.attack_multiplier

		for node in SkillSystem.query_enemies_or_all(_center, _def.radius, true):
			if not is_instance_valid(node) or not (node is Node3D) or not node.has_method(&"is_alive"):
				continue
			if not bool(node.call(&"is_alive")):
				continue
			if node.get(&"player_group") != null and int(node.get(&"player_group")) == src_group:
				continue
			if node.has_method(&"is_targetable") and not bool(node.call(&"is_targetable")):
				continue
			var pos: Vector3 = WorldPose.position_of(node)
			if Vector2(pos.x - _center.x, pos.z - _center.z).length_squared() <= r_sq:
				var dctx: Variant = dmg_ctx_cls.new(_source, node, total_dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				dctx.damage_category = int(_def.damage_category)
				dctx.can_crit = _def.can_crit
				dctx.can_spell_crit = _def.can_spell_crit
				dctx.pierces_magic_immune = _def.pierces_magic_immune
				dctx.hit_role = &"blade_storm"
				if _ctx != null:
					_ctx.apply_lineage_to_damage(dctx)
				dmg_res_cls.apply_combat_context_defaults(dctx, _source)
				var hit_ok := false
				if node.has_method(&"take_skill_damage"):
					hit_ok = bool(node.call(&"take_skill_damage", dctx))
				if hit_ok and _def.on_hit_buff != null and buff_svc != null and bool(node.call(&"is_alive")):
					buff_svc.acquire(_def.on_hit_buff, _source, node)

	func _cleanup() -> void:
		if _has_orig_rot and is_instance_valid(_spin_node):
			_spin_node.rotation.y = _orig_rot_y
		_has_orig_rot = false
		if _self_buff_lease != null and _self_buff_lease.is_valid():
			var bs := _get_buff_service()
			if bs != null:
				bs.release(_self_buff_lease)
		_self_buff_lease = null
		if is_instance_valid(_vfx):
			var loop := Engine.get_main_loop()
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil") if loop is SceneTree else null
			var vfx_sys: Object = su.get(&"vfx_system") if is_instance_valid(su) else null
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"recycle_vfx") and _vfx.has_meta(&"vfx_key"):
				vfx_sys.call(&"recycle_vfx", _vfx)
			else:
				_vfx.queue_free()
			_vfx = null

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup()
