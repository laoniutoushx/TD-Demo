extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ScreamWaveRuntime.new()


class _ScreamWaveRuntime extends EffectRuntime:
	var _skill: Skill
	var _source: BaseUnit
	var _target_pos: Vector3
	var _waves_left: int = 0
	var _interval: float = 0.24
	var _accum: float = 0.0

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_skill = ctx.get_snapshot_node("skill") as Skill
		_source = ctx.get_source() as BaseUnit
		_target_pos = ctx.target_pos
		if not is_instance_valid(_skill) or not is_instance_valid(_source) or not _source.is_alive():
			return
		_waves_left = maxi(_skill.wave, maxi(1, _skill.level))
		_interval = clampf(_skill.internal_time if _skill.internal_time > 0.0 else 0.24, 0.15, 0.5)
		_spawn_wave()
		_waves_left -= 1

	func advance(delta: float) -> void:
		if _waves_left <= 0 or disposed or not is_instance_valid(_source) or not _source.is_alive():
			return
		_accum += delta
		while _accum >= _interval and _waves_left > 0:
			_accum -= _interval
			_spawn_wave()
			_waves_left -= 1

	func _spawn_wave() -> void:
		if not is_instance_valid(_source) or not _source.is_alive() or not is_instance_valid(_skill):
			return
		var parent_node := _source.get_parent()
		if not is_instance_valid(parent_node):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if not is_instance_valid(vfx_sys):
			return
		var vfx: Node3D = vfx_sys.call(&"create_vfx", "scream_wave_dota2", VFXSystem.VFX_TYPE.RUNNING, true)
		if vfx == null:
			return
		vfx.global_position = Vector3(_source.global_position.x, _source.global_position.y + 0.15, _source.global_position.z)
		if "max_distance" in vfx and _skill.range > 4.0:
			vfx.set(&"max_distance", clampf(_skill.range + 1.5, 10.0, 32.0))

		var flat_target := Vector3(_target_pos.x, vfx.global_position.y, _target_pos.z)
		if flat_target.distance_squared_to(vfx.global_position) > 0.001:
			vfx.look_at(flat_target, Vector3.UP)
			vfx.rotate_y(PI)
		else:
			vfx.global_rotation = Vector3(0.0, _source.global_rotation.y, 0.0)

		var hit_ids: Dictionary = {}
		var skill_ref: WeakRef = weakref(_skill)
		var src_ref: WeakRef = weakref(_source)
		if "hit_callback" in vfx:
			var on_hit := func(unit: BaseUnit) -> void:
				_on_unit_hit(unit, hit_ids, skill_ref, src_ref)
			vfx.set(&"hit_callback", on_hit)
		else:
			var area: Area3D = vfx.find_child("Area3D") as Area3D
			if is_instance_valid(area):
				var on_area_hit := func(a: Area3D) -> void:
					if is_instance_valid(a) and a.owner is BaseUnit:
						_on_unit_hit(a.owner as BaseUnit, hit_ids, skill_ref, src_ref)
				area.area_entered.connect(on_area_hit)
				vfx.tree_exiting.connect(func() -> void:
					if is_instance_valid(area) and area.area_entered.is_connected(on_area_hit):
						area.area_entered.disconnect(on_area_hit)
				, CONNECT_ONE_SHOT)

	func _on_unit_hit(target_unit: BaseUnit, hit_ids: Dictionary, skill_ref: WeakRef, src_ref: WeakRef) -> void:
		var src := src_ref.get_ref() as BaseUnit
		var sk := skill_ref.get_ref() as Skill
		if not is_instance_valid(target_unit) or not target_unit.is_alive() or not is_instance_valid(sk):
			return
		if is_instance_valid(src) and target_unit.player_group == src.player_group:
			return
		var uid := preload("res://System/combat/unit_reference.gd").hit_key(target_unit)
		if hit_ids.has(uid):
			return
		hit_ids[uid] = true
		var sys_util := _get_autoload(^"SystemUtil")
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(dmg_sys):
			dmg_sys.call(&"skill_damage", sk, src, target_unit)
		if is_instance_valid(vfx_sys):
			var impact: Node3D = vfx_sys.call(&"create_vfx", "scream_ball", VFXSystem.VFX_TYPE.DESTORY, true)
			if impact == null:
				impact = vfx_sys.call(&"create_vfx", "hit_sparks", null, true)
			if is_instance_valid(impact) and is_instance_valid(target_unit.get_parent()):
				impact.global_position = WorldPose.position_of(target_unit) + Vector3.UP * maxf(0.8, target_unit._height * 0.5)
