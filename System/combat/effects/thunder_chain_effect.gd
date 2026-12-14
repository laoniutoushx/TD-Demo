extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var on_hit_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ThunderChainRuntime.new(self)


class _ThunderChainRuntime extends EffectRuntime:
	var _def: Resource = null
	var _skill: Skill
	var _src_u: BaseUnit
	var _tgt_u: BaseUnit
	var _damaged_units: Array = []
	var _visited_refs: Array[WeakRef] = []
	var _waves_left: int = 0
	var _interval: float = 0.1
	var _accum: float = 0.0

	func _init(p_def: Resource = null) -> void:
		_def = p_def

	func is_sustained() -> bool:
		return true

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_skill = ctx.get_snapshot_node("skill") as Skill
		_src_u = ctx.get_source() as BaseUnit
		_tgt_u = ctx.get_target() as BaseUnit
		if not is_instance_valid(_skill) or not is_instance_valid(_src_u) or not is_instance_valid(_tgt_u):
			return
		var snap_wave: int = int(ctx.source_snapshot.get("wave_count", 0))
		_waves_left = maxi(1, snap_wave if snap_wave > 0 else _skill.wave)
		if ctx.source_snapshot.has("wave_interval") and float(ctx.source_snapshot["wave_interval"]) >= 0.0:
			_interval = float(ctx.source_snapshot["wave_interval"])
		else:
			_interval = _skill.internal_time if _skill.internal_time > 0.0 else 0.1
		_step_chain(true)
		_waves_left -= 1
		if _interval <= 0.0:
			while _waves_left > 0:
				_step_chain(false)
				_waves_left -= 1
		if _waves_left <= 0:
			_visited_refs.clear()

	func advance(delta: float) -> void:
		if _waves_left <= 0 or disposed or not is_instance_valid(_skill):
			_visited_refs.clear()
			return
		_accum += delta
		while _accum >= _interval and _waves_left > 0:
			_accum -= _interval
			_step_chain(false)
			_waves_left -= 1
		if _waves_left <= 0:
			_visited_refs.clear()

	func dispose() -> void:
		_visited_refs.clear()
		super.dispose()

	func _step_chain(is_first: bool) -> void:
		if not is_instance_valid(_src_u) or not is_instance_valid(_skill):
			_waves_left = 0
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var unit_sys: Object = sys_util.get(&"unit_system") if is_instance_valid(sys_util) else null
		var fire_pos: Node3D = null
		if is_first:
			if _src_u.has_meta(&"_world_proxy"):
				_visited_refs.append(preload("res://System/combat/unit_reference.gd").retain(_src_u))
			for fp in CommonUtil.get_fire_pos(_src_u):
				if is_instance_valid(fp) and fp is Node3D:
					fire_pos = fp
					break
		else:
			if not is_instance_valid(_tgt_u) or not is_instance_valid(unit_sys):
				_waves_left = 0
				return
			_src_u = _tgt_u
			var next_target: BaseUnit
			var skills: Variant = sys_util.get(&"skill_system")
			if is_instance_valid(skills) and skills.spatial_index.has_handles():
				var team: int = _get_autoload(^"SOS").main.player_controller.player_group_idx
				next_target = skills.spatial_index.nearest_unhit_enemy(WorldPose.position_of(_src_u), _skill.match_range, team, _damaged_units)
			else:
				var candidates: Array = unit_sys.call(&"get_units_in_range", _src_u, _skill.match_range, BaseUnit.ARMOR_TYPE_ENUM.ENEMY)
				next_target = pick_nearest_unhit(_src_u, candidates, _damaged_units)
			if next_target == null:
				_waves_left = 0
				return
			_tgt_u = next_target

		if _tgt_u.has_meta(&"_world_proxy"):
			_visited_refs.append(preload("res://System/combat/unit_reference.gd").retain(_tgt_u))
		_damaged_units.append(_tgt_u)
		_damaged_units.append(_src_u)
		var vfx_system: Variant = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var show_arc: bool = is_instance_valid(vfx_system) and vfx_system.admit_repeated_cue(&"chain_lightning", 16)
		_spawn_arc(_src_u, _tgt_u, fire_pos, show_arc)
		if show_arc and is_instance_valid(_tgt_u):
			CommonUtil.play_audio(_tgt_u, "闪电链_爱给网_aigei_com", -5)

	func _spawn_arc(src_u: BaseUnit, tgt_u: BaseUnit, fire_pos: Node3D, show_arc: bool) -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null

		var vfx_name := "chain_lightning"
		var preset_path := ""
		if is_instance_valid(_skill) and _skill.value_ext is Dictionary:
			vfx_name = str(_skill.value_ext.get("vfx_name", "chain_lightning"))
			preset_path = str(_skill.value_ext.get("lightning_preset", ""))

		var vfx: Node3D = null
		if show_arc and is_instance_valid(vfx_sys):
			vfx = vfx_sys.call(&"create_vfx", vfx_name, VFXSystem.VFX_TYPE.RUNNING, true)
			if vfx == null and vfx_name != "laser":
				vfx = vfx_sys.call(&"create_vfx", "laser", VFXSystem.VFX_TYPE.RUNNING, true)
			if vfx != null:
				if not preset_path.is_empty() and vfx.has_method("apply_preset"):
					var preset_res := SkillSystem.lightning_preset(preset_path)
					if preset_res != null:
						vfx.call("apply_preset", preset_res)
				if vfx.has_method("set_line_by_unit"):
					vfx.call("set_line_by_unit", src_u, tgt_u, fire_pos)

		if show_arc and is_instance_valid(vfx_sys) and is_instance_valid(tgt_u):
			var sparks: Node3D = vfx_sys.call(&"create_vfx", "hit_sparks", null)
			if is_instance_valid(sparks):
				WorldPose.attach_visual(tgt_u, sparks)
				sparks.position.y = tgt_u._height * 0.5
				if sparks.has_method("play"):
					sparks.call("play")
		if show_arc and is_instance_valid(tgt_u):
			RTS_CTRL.add_trauma(0.12, WorldPose.position_of(tgt_u))
		var dmg_caster: BaseUnit = _skill.unit if (is_instance_valid(_skill) and is_instance_valid(_skill.unit)) else src_u
		if is_instance_valid(dmg_caster) and is_instance_valid(tgt_u) and is_instance_valid(dmg_sys):
			dmg_sys.call(&"skill_damage", _skill, dmg_caster, tgt_u)
		if _def != null and _def.get(&"on_hit_buff") != null and is_instance_valid(tgt_u) and tgt_u.is_alive():
			var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
			var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
			if buff_svc != null:
				var caster_ref: Object = _skill.unit if (is_instance_valid(_skill) and is_instance_valid(_skill.unit)) else src_u
				buff_svc.acquire(_def.get(&"on_hit_buff") as BuffDefinition, caster_ref, tgt_u)

		if vfx == null:
			return
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return
		var dur := float(vfx.call("get_total_duration")) if vfx.has_method("get_total_duration") and vfx.has_method("play") else 0.5
		if vfx.has_method("play"):
			vfx.call("play")
		if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"schedule_recycle"):
			vfx_sys.call(&"schedule_recycle", vfx, dur)

	static func pick_nearest_unhit(origin_unit: Node, candidates: Array, hit_list: Array) -> BaseUnit:
		var hit_ids := {}
		for u in hit_list:
			if is_instance_valid(u):
				hit_ids[u.get_instance_id()] = true
		var best: BaseUnit = null
		var best_dist_sq := INF
		var origin_pos: Vector3 = WorldPose.position_of(origin_unit)
		for c in candidates:
			if not is_instance_valid(c) or hit_ids.has(c.get_instance_id()):
				continue
			if c.has_method("is_alive") and not c.is_alive():
				continue
			var d_sq := origin_pos.distance_squared_to(WorldPose.position_of(c))
			if d_sq < best_dist_sq:
				best_dist_sq = d_sq
				best = c
		return best

static func pick_nearest_unhit(origin_unit: Node, candidates: Array, hit_list: Array) -> BaseUnit:
	return _ThunderChainRuntime.pick_nearest_unhit(origin_unit, candidates, hit_list)
