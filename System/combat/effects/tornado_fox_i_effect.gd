extends EffectDefinition


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _TornadoFoxIRuntime.new()


class _TornadoFoxIRuntime extends EffectRuntime:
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
		_skill = ctx.source_snapshot.get("skill") as Skill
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
				if is_instance_valid(dmg_sys):
					for u in grp["units"]:
						if is_instance_valid(u) and u.is_alive():
							dmg_sys.call(&"skill_damage", _skill, _source, u)
			if int(grp["waves_left"]) <= 0:
				for v in grp["vfxs"]:
					if is_instance_valid(v):
						v.queue_free()
				_active_groups.remove_at(i)

	func _spawn_epoch() -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var unit_sys: Object = sys_util.get(&"unit_system") if is_instance_valid(sys_util) else null
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var units: Array = unit_sys.call(&"get_units_in_range", _source, _skill.range, BaseUnit.ARMOR_TYPE_ENUM.ENEMY) if is_instance_valid(unit_sys) else []
		var vfxs: Array = []
		if is_instance_valid(vfx_sys):
			for u in units:
				if is_instance_valid(u) and u.is_alive():
					var vfx: Node3D = vfx_sys.call(&"create_vfx", "funnel_tornado", VFXSystem.VFX_TYPE.RUNNING)
					if is_instance_valid(vfx):
						u.add_child(vfx)
						vfxs.append(vfx)
		_active_groups.append({
			"units": units,
			"vfxs": vfxs,
			"waves_left": maxi(1, _skill.wave),
			"timer": 0.0,
		})

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		for grp in _active_groups:
			for v in grp["vfxs"]:
				if is_instance_valid(v):
					v.queue_free()
		_active_groups.clear()
