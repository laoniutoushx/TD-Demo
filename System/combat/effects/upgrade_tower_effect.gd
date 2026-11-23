extends EffectDefinition


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _UpgradeTowerRuntime.new()


class _UpgradeTowerRuntime extends EffectRuntime:
	var _elapsed := 0.0
	var _duration := 1.0
	var _finished := false
	var _generation: int = 0
	var _source_unit: BaseUnit
	var _skill: Skill
	var _unit_res: BaseUnitResource
	var _vfx_nodes: Array[Node3D] = []

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			return (loop as SceneTree).root.get_node_or_null(node_name)
		return null

	func start(ctx: ExecutionContext) -> void:
		_source_unit = ctx.get_source() as BaseUnit
		_skill = ctx.source_snapshot.get("skill") as Skill
		if not is_instance_valid(_source_unit) or not _source_unit.is_alive() or not is_instance_valid(_skill) or _skill.skill_meta_res == null:
			_finished = true
			return
		_unit_res = _skill.skill_meta_res.building_res
		if _unit_res == null:
			_finished = true
			return
		_generation = ctx.session_id
		_duration = maxf(_skill.building_level_up_time, 0.05)

		_source_unit.set(&"is_upgrading", true)
		if _source_unit.has_method(&"change_state"):
			_source_unit.call(&"change_state", Turret.TurretState.FREEZEING)

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys):
			var circle: Node3D = vfx_sys.call(&"create_vfx", "leveling_up_circle", VFXSystem.VFX_TYPE.RUNNING)
			if is_instance_valid(circle):
				_source_unit.add_child(circle)
				_vfx_nodes.append(circle)
			var arrow: Node3D = vfx_sys.call(&"create_vfx", "leveling_up_arrow", VFXSystem.VFX_TYPE.RUNNING)
			if is_instance_valid(arrow):
				_source_unit.add_child(arrow)
				arrow.position = Vector3(arrow.position.x, _source_unit._height, arrow.position.z)
				_vfx_nodes.append(arrow)

	func advance(delta: float) -> void:
		if _finished or disposed or not is_instance_valid(_source_unit):
			return
		_elapsed += delta
		var sos := _get_autoload(^"SOS")
		var main_node: Object = sos.get(&"main") if is_instance_valid(sos) else null
		if is_instance_valid(main_node):
			var lc: Object = main_node.get(&"level_controller")
			var scene: Object = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
			var action_bar: Object = scene.get(&"action_bar") if is_instance_valid(scene) else null
			if is_instance_valid(action_bar) and is_instance_valid(action_bar.get(&"active_unit")) and action_bar.get(&"active_unit") == _source_unit:
				var bar: Object = action_bar.get(&"progress_util_bar")
				if is_instance_valid(bar):
					bar.call(&"update_util_bar", maxf(0.0, _duration - _elapsed), _duration)
		if _elapsed >= _duration:
			_on_finished()

	func _on_finished() -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var sos := _get_autoload(^"SOS")
		var skill_sys: Object = sys_util.get(&"skill_system") if is_instance_valid(sys_util) else null
		if disposed or not is_instance_valid(skill_sys) or not bool(skill_sys.call(&"_session_valid", _generation, _source_unit)) or not _source_unit.is_alive():
			_restore_source_unit()
			return

		var main_node: Object = sos.get(&"main") if is_instance_valid(sos) else null
		var unit_sys: Object = sys_util.get(&"unit_system") if is_instance_valid(sys_util) else null
		var item_sys: Object = sys_util.get(&"item_system") if is_instance_valid(sys_util) else null
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var lc: Object = main_node.get(&"level_controller") if is_instance_valid(main_node) else null
		var scene: Object = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
		var pc: Object = main_node.get(&"player_controller") if is_instance_valid(main_node) else null
		var manager: Object = scene.get(&"turret_manager") if is_instance_valid(scene) else null
		if not is_instance_valid(unit_sys) or not is_instance_valid(scene) or not is_instance_valid(pc) or not is_instance_valid(manager):
			_restore_source_unit()
			return

		var unit_inst: Turret = unit_sys.call(&"create_unit", _unit_res, int(pc.get(&"player_group_idx")))
		if not is_instance_valid(unit_inst):
			_restore_source_unit()
			return

		_finished = true
		print("升级完成，替换单位")
		manager.add_child(unit_inst)
		unit_inst.global_position = _source_unit.global_position
		unit_inst.unit_uid = _source_unit.unit_uid
		if _source_unit.max_health > 0.0 and unit_inst.max_health > 0.0:
			var hp_ratio := clampf(_source_unit.health / _source_unit.max_health, 0.01, 1.0)
			unit_inst.health = unit_inst.max_health * hp_ratio
		if is_instance_valid(item_sys):
			item_sys.call(&"transfer_all", _source_unit, unit_inst)

		var combat_ctx: Variant = scene.get(&"combat_context")
		if combat_ctx != null and combat_ctx.has_method(&"transfer_unit_state"):
			combat_ctx.call(&"transfer_unit_state", _source_unit, unit_inst)

		var old_level: Object = unit_sys.call(&"get_component_from_unit", _source_unit, BaseUnitResource.COMPONENT_SYSTEM.LEVEL)
		var new_level: Object = unit_sys.call(&"get_component_from_unit", unit_inst, BaseUnitResource.COMPONENT_SYSTEM.LEVEL)
		if is_instance_valid(old_level) and is_instance_valid(new_level):
			for prop in ["level", "exp", "level_up_experience", "relife"]:
				new_level.set(prop, old_level.get(prop))

		# Inherit extra granted skills that do not exist in the upgraded tower's default skill_map
		for code in _source_unit.skill_map:
			var old_skill: Skill = _source_unit.skill_map[code]
			if not unit_inst.skill_map.has(code) and is_instance_valid(old_skill) and old_skill.skill_meta_res != null:
				if not CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, old_skill.effect_type):
					if is_instance_valid(skill_sys) and skill_sys.has_method(&"grant_skill"):
						skill_sys.call(&"grant_skill", unit_inst, old_skill.skill_meta_res)

		for code in _source_unit.skill_map:
			if unit_inst.skill_map.has(code):
				var old_skill: Skill = _source_unit.skill_map[code]
				var new_skill: Skill = unit_inst.skill_map[code]
				if old_skill.cool_down_timer.time_left > 0 and old_skill.cooldown > 0:
					new_skill.current_state = Skill.SKILL_STATE.Cool_Down
					new_skill.cool_down_timer.start(maxf(0.001, old_skill.cool_down_timer.time_left / old_skill.cooldown * new_skill.cooldown))
					new_skill.cool_down_timer.timeout.connect(new_skill.change_state.bind(Skill.SKILL_STATE.Idle), CONNECT_ONE_SHOT)

		manager.call(&"replace_building", _source_unit, unit_inst)
		var was_selected := PlayerController.PlayerSelect.contains_unit(_source_unit)
		_source_unit.do_logical_death("upgrade")
		if was_selected:
			var selected_units := PlayerController.PlayerSelect.unit_map()
			selected_units.erase(_source_unit.get_instance_id())
			selected_units[unit_inst.get_instance_id()] = unit_inst
			pc.call(&"refresh_selection_units", selected_units, unit_inst.global_position, PlayerController.PLAYER_STATUS.DEFAULT)

		unit_inst.change_state(Turret.TurretState.IDLE)
		var action_bar: Object = scene.get(&"action_bar")
		if is_instance_valid(action_bar) and is_instance_valid(action_bar.get(&"progress_util_bar")):
			action_bar.get(&"progress_util_bar").call(&"close")

		if is_instance_valid(vfx_sys):
			var vfx: Node3D = vfx_sys.call(&"create_vfx", "level_up_tower", VFXSystem.VFX_TYPE.BURNING)
			if is_instance_valid(vfx):
				unit_inst.call_deferred("add_child", vfx)

	func _cleanup_vfx() -> void:
		for n in _vfx_nodes:
			if is_instance_valid(n):
				n.queue_free()
		_vfx_nodes.clear()

	func _restore_source_unit() -> void:
		_cleanup_vfx()
		if is_instance_valid(_source_unit) and _source_unit.is_alive():
			_source_unit.set(&"is_upgrading", false)
			if _source_unit.has_method(&"change_state"):
				_source_unit.call(&"change_state", Turret.TurretState.IDLE)
			var sos := _get_autoload(^"SOS")
			var main_node: Object = sos.get(&"main") if is_instance_valid(sos) else null
			var lc: Object = main_node.get(&"level_controller") if is_instance_valid(main_node) else null
			var scene: Object = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
			var action_bar: Object = scene.get(&"action_bar") if is_instance_valid(scene) else null
			if is_instance_valid(action_bar) and action_bar.get(&"active_unit") == _source_unit and is_instance_valid(action_bar.get(&"progress_util_bar")):
				action_bar.get(&"progress_util_bar").call(&"close")

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		if not _finished:
			_restore_source_unit()
