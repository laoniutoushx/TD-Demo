class_name ImpaleLineEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var max_distance: float = 18.0
@export var line_width: float = 3.2
@export var travel_duration: float = 0.55
@export var knockup_height: float = 2.6
@export var knockup_duration: float = 0.55
@export var flat_damage: float = 95.0
@export var attack_multiplier: float = 2.8
@export_enum("AUTO", "PHYSICAL", "MAGICAL", "PURE") var damage_category: int = 2
@export var can_crit: bool = false
@export var can_spell_crit: bool = true
@export var pierces_magic_immune: bool = false
@export var stun_buff: BuffDefinition = null
@export var spike_vfx: PackedScene = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ImpaleLineRuntime.new(self)


class _ImpaleLineRuntime extends EffectRuntime:
	var _def: ImpaleLineEffect
	var _ctx: ExecutionContext
	var _source: Variant = null
	var _origin: Vector3 = Vector3.ZERO
	var _dir: Vector3 = Vector3.FORWARD
	var _elapsed: float = 0.0
	var _prev_z: float = 0.0
	var _hit_ids: Dictionary = {}
	var _knockups: Array[Dictionary] = []  # {"unit": WeakRef, "elapsed": float}
	var _vfx_nodes: Array[Node3D] = []
	var _last_spike_z: float = -2.0

	func _init(p_def: ImpaleLineEffect) -> void:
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
		_origin = (_source as Node3D).global_position
		var aim_pos: Vector3 = ctx.target_pos
		var t_unit := ctx.get_target()
		if is_instance_valid(t_unit) and t_unit is Node3D:
			aim_pos = WorldPose.position_of(t_unit)
		var d := Vector3(aim_pos.x - _origin.x, 0.0, aim_pos.z - _origin.z)
		_dir = d.normalized() if d.length_squared() > 0.01 else Vector3.FORWARD
		_elapsed = 0.0
		_prev_z = 0.0
		_last_spike_z = -2.0
		_hit_ids.clear()
		_knockups.clear()
		# Immediate initial sweep at origin
		_sweep_corridor(-0.5, 2.5)
		_prev_z = 2.5

	func advance(delta: float) -> void:
		if disposed or delta <= 0.0:
			return
		_elapsed += delta
		var t := clampf(_elapsed / maxf(0.05, _def.travel_duration), 0.0, 1.0)
		var cur_z := lerpf(0.0, _def.max_distance, t)
		if cur_z > _prev_z:
			_sweep_corridor(_prev_z, cur_z)
			_prev_z = cur_z
		_spawn_spikes_up_to(cur_z)
		_update_knockups(delta)
		var total_dur := maxf(_def.travel_duration, _def.knockup_duration) + 0.15
		if _elapsed >= total_dur:
			_cleanup_all()
			dispose()

	func _spawn_spikes_up_to(cur_z: float) -> void:
		if _def.spike_vfx == null or not is_instance_valid(_source) or not (_source is Node):
			return
		var parent: Node = (_source as Node).get_parent()
		if not is_instance_valid(parent):
			return
		while _last_spike_z + 2.4 <= cur_z and _last_spike_z + 2.4 <= _def.max_distance:
			_last_spike_z += 2.4
			var spike := _def.spike_vfx.instantiate() as Node3D
			if is_instance_valid(spike):
				parent.add_child(spike)
				spike.global_position = _origin + _dir * _last_spike_z
				_vfx_nodes.append(spike)

	func _sweep_corridor(z_prev: float, z_cur: float) -> void:
		if not is_instance_valid(_source):
			return
		var buff_svc := _get_buff_service()
		var dmg_ctx_cls := preload("res://System/damage_system/damage_ctx.gd")
		var dmg_res_cls := preload("res://System/damage_system/damage_resolver.gd")
		var right := Vector3(-_dir.z, 0.0, _dir.x)
		var half_w := _def.line_width * 0.5
		var src_group: int = int(_source.get(&"player_group")) if _source.get(&"player_group") != null else 0
		var src_atk: float = float(_source.get(&"attack_value")) if _source.get(&"attack_value") != null else 0.0
		var total_dmg := _def.flat_damage + src_atk * _def.attack_multiplier
		var seg_center := _origin + _dir * ((z_prev + z_cur) * 0.5)
		var seg_radius := absf(z_cur - z_prev) * 0.5 + half_w + 2.0

		var index := SkillSystem.mixed_enemy_index(seg_radius)
		for member in SkillSystem.sweep_members(index, seg_center, seg_radius):
			if not member is int and (not is_instance_valid(member) or not member is Node3D \
					or not member.has_method(&"is_alive") or not member.is_alive()):
				continue
			var uid: int = -member if member is int else preload("res://System/combat/unit_reference.gd").hit_key(member)
			if _hit_ids.has(uid):
				continue
			var pos: Vector3 = index.handle_position(member) if member is int else WorldPose.position_of(member)
			var rel := pos - _origin
			var proj_z := rel.x * _dir.x + rel.z * _dir.z
			var proj_x := absf(rel.x * right.x + rel.z * right.z)
			if proj_z >= (z_prev - 1.2) and proj_z <= (z_cur + 1.0) and proj_x <= half_w:
				var node: Object = index.resolve_member(member, &"impale_line") if member is int else member
				if node == null or (member is int and not bool(node.call(&"is_alive"))):
					continue
				if node.get(&"player_group") != null and int(node.get(&"player_group")) == src_group:
					continue
				if node.has_method(&"is_targetable") and not bool(node.call(&"is_targetable")):
					continue
				_hit_ids[uid] = true
				var dctx: Variant = dmg_ctx_cls.new(_source, node, total_dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				dctx.damage_category = int(_def.damage_category)
				dctx.can_crit = _def.can_crit
				dctx.can_spell_crit = _def.can_spell_crit
				dctx.pierces_magic_immune = _def.pierces_magic_immune
				dctx.hit_role = &"impale"
				if _ctx != null:
					_ctx.apply_lineage_to_damage(dctx)
				dmg_res_cls.apply_combat_context_defaults(dctx, _source)
				var hit_ok := false
				if node.has_method(&"take_skill_damage"):
					hit_ok = bool(node.call(&"take_skill_damage", dctx))
				if hit_ok and bool(node.call(&"is_alive")):
					if _def.stun_buff != null and buff_svc != null:
						buff_svc.acquire(_def.stun_buff, _source, node)
					if _def.knockup_height > 0.0 and node.get(&"v_offset") != null:
						_knockups.append({"unit": preload("res://System/combat/unit_reference.gd").retain(node), "elapsed": 0.0})
					RTS_CTRL.add_trauma(0.10, WorldPose.position_of(node))

	func _update_knockups(delta: float) -> void:
		var k_dur := maxf(0.1, _def.knockup_duration)
		for i in range(_knockups.size() - 1, -1, -1):
			var entry: Dictionary = _knockups[i]
			var u: Variant = (entry["unit"] as WeakRef).get_ref()
			if not is_instance_valid(u) or (u.has_method(&"is_alive") and not bool(u.call(&"is_alive"))):
				if is_instance_valid(u) and u.get(&"v_offset") != null:
					u.set(&"v_offset", 0.0)
				_knockups.remove_at(i)
				continue
			entry["elapsed"] = float(entry["elapsed"]) + delta
			var p := clampf(float(entry["elapsed"]) / k_dur, 0.0, 1.0)
			if p >= 1.0:
				u.set(&"v_offset", 0.0)
				_knockups.remove_at(i)
			else:
				u.set(&"v_offset", sin(PI * p) * _def.knockup_height)

	func _cleanup_all() -> void:
		for entry in _knockups:
			var u: Variant = (entry["unit"] as WeakRef).get_ref()
			if is_instance_valid(u) and u.get(&"v_offset") != null:
				u.set(&"v_offset", 0.0)
		_knockups.clear()
		for v in _vfx_nodes:
			if is_instance_valid(v):
				v.queue_free()
		_vfx_nodes.clear()

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup_all()
