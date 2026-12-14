extends EffectDefinition

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const WorldPose = preload("res://System/unit_system/world_pose.gd")
const UnitReference = preload("res://System/combat/unit_reference.gd")


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _TornadoFoxIRuntime.new()


class _TornadoFoxIRuntime extends EffectRuntime:
	var _batch := CombatRuntime.has(&"batch-skill-pulses")
	var _skill: Skill
	var _source: BaseUnit
	var _epochs_left: int = 0
	var _epoch_interval: float = 0.2
	var _accum: float = 0.0
	var _active_groups: Array[Dictionary] = []

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_skill = ctx.get_snapshot_node("skill") as Skill
		_source = ctx.get_source() as BaseUnit
		if not is_instance_valid(_skill) or not is_instance_valid(_source):
			return
		_epochs_left = maxi(1, _skill.epoch)
		_epoch_interval = _skill.internal_time if _skill.internal_time > 0.0 else 0.2
		_spawn_epoch()
		_epochs_left -= 1

	func advance(delta: float) -> void:
		if disposed or not is_instance_valid(_skill):
			return
		if _epochs_left > 0 and is_instance_valid(_source):
			_accum += delta
			while _accum >= _epoch_interval and _epochs_left > 0:
				_accum -= _epoch_interval
				_spawn_epoch()
				_epochs_left -= 1
		var sys_util := _get_autoload(^"SystemUtil")
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null
		var step_dur: float = maxf(0.05, _skill.start_time + _skill.internal_time + _skill.end_time)
		for i in range(_active_groups.size() - 1, -1, -1):
			var grp: Dictionary = _active_groups[i]
			grp["timer"] = float(grp["timer"]) + delta
			while float(grp["timer"]) >= step_dur and int(grp["waves_left"]) > 0:
				grp["timer"] = float(grp["timer"]) - step_dur
				grp["waves_left"] = int(grp["waves_left"]) - 1
				if _batch and is_instance_valid(dmg_sys) and dmg_sys.has_method(&"skill_damage_batch"):
					dmg_sys.call(&"skill_damage_batch", _skill, _source, grp.units)
				elif is_instance_valid(dmg_sys):
					for member in grp["units"]:
						var u: Variant = grp.index.resolve_member(member, &"tornado_fox_i") if member is int else member
						if is_instance_valid(u) and u.is_alive():
							dmg_sys.call(&"skill_damage", _skill, _source, u)
			if int(grp["waves_left"]) <= 0:
				var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
				_recycle_group_vfxs(grp["vfxs"], vfx_sys)
				_active_groups.remove_at(i)

	static var _active_funnel_count: int = 0
	const MAX_CONCURRENT_FUNNELS := 12

	static func _recycle_group_vfxs(vfxs: Array, vfx_sys: Object) -> void:
		for item in vfxs:
			var v_raw: Variant = item.get("vfx") if item is Dictionary else item
			var u_ref: Variant = item.get("unit") if item is Dictionary else null
			var u_obj: Variant = (u_ref as WeakRef).get_ref() if u_ref is WeakRef else null
			_active_funnel_count = maxi(0, _active_funnel_count - 1)
			if is_instance_valid(v_raw) and v_raw is Node3D:
				var v := v_raw as Node3D
				if is_instance_valid(u_obj) and u_obj is Node and (u_obj as Node).has_meta(&"_active_funnel_tornado"):
					if (u_obj as Node).get_meta(&"_active_funnel_tornado") == v:
						(u_obj as Node).remove_meta(&"_active_funnel_tornado")
				if is_instance_valid(vfx_sys) and v.has_meta(&"vfx_key"):
					vfx_sys.call(&"recycle_vfx", v)
				else:
					v.queue_free()

	func _spawn_epoch() -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var unit_sys: Object = sys_util.get(&"unit_system") if is_instance_valid(sys_util) else null
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var skills: Variant = sys_util.get(&"skill_system") if is_instance_valid(sys_util) else null
		var index: SpatialUnitIndex
		var units: Array = []
		if is_instance_valid(unit_sys):
			if is_instance_valid(skills) and skills.spatial_index.has_mixed_world():
				index = skills.spatial_index
				var player_team: int = SOS.main.player_controller.player_group_idx
				units = index.targetable_enemy_members(_source.global_position, _skill.range, player_team)
			else:
				units = unit_sys.call(&"get_units_in_range", _source, _skill.range, BaseUnit.ARMOR_TYPE_ENUM.ENEMY)
		if not units.is_empty() and is_instance_valid(_source):
			CommonUtil.play_audio(_source, "怪物攻击技能音效boss_skill18_爱给网_aigei_com", -10.0)
		var vfxs: Array = []
		if is_instance_valid(vfx_sys):
			for member in units:
				if _active_funnel_count >= MAX_CONCURRENT_FUNNELS:
					break
				var u: Variant = index.existing_proxy(member) if member is int else member
				if is_instance_valid(u):
					if not u.is_alive() or u.has_meta(&"_active_funnel_tornado"):
						continue
				elif not member is int:
					continue
				var vfx: Node3D = vfx_sys.call(&"create_vfx", "funnel_tornado", VFXSystem.VFX_TYPE.RUNNING)
				if not is_instance_valid(vfx):
					continue
				if member is int:
					u = index.resolve_member(member, &"tornado_fox_i")
				if not is_instance_valid(u) or not u.is_alive():
					vfx_sys.recycle_vfx(vfx)
					continue
				WorldPose.attach_visual(u, vfx)
				u.set_meta(&"_active_funnel_tornado", vfx)
				_active_funnel_count += 1
				vfxs.append({"vfx": vfx, "unit": UnitReference.retain(u)})
		_active_groups.append({
			"units": units,
			"index": index,
			"vfxs": vfxs,
			"waves_left": maxi(1, _skill.wave),
			"timer": 0.0,
		})

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		for grp in _active_groups:
			_recycle_group_vfxs(grp["vfxs"], vfx_sys)
		_active_groups.clear()
