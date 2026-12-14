extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")
const UnitReference = preload("res://System/combat/unit_reference.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var max_targets: int = 4
@export var cone_angle_deg: float = 120.0
@export var vfx_name: String = "forked_lightning"
@export var lightning_preset: String = ""
@export var audio_impact: String = "闪电链_爱给网_aigei_com"
@export var audio_impact_vol: float = -4.0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ForkedLightningRuntime.new(self)


class _ForkedLightningRuntime extends EffectRuntime:
	var _def: EffectDefinition

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		var skill := ctx.get_snapshot_node("skill") as Skill
		var source_unit := ctx.get_source() as BaseUnit
		var primary_target := ctx.get_target() as BaseUnit
		if not is_instance_valid(source_unit) or not is_instance_valid(primary_target):
			return

		var eff_max_targets: int = maxi(1, int(_def.get(&"max_targets")))
		var eff_cone_deg: float = float(_def.get(&"cone_angle_deg"))
		var eff_vfx_name: String = str(_def.get(&"vfx_name"))
		var eff_preset: String = str(_def.get(&"lightning_preset"))
		if is_instance_valid(skill) and skill.value_ext is Dictionary:
			if skill.value_ext.has("max_targets"):
				eff_max_targets = maxi(1, int(skill.value_ext.get("max_targets", eff_max_targets)))
			if skill.value_ext.has("cone_angle_deg"):
				eff_cone_deg = float(skill.value_ext.get("cone_angle_deg", eff_cone_deg))
			if skill.value_ext.has("vfx_name"):
				eff_vfx_name = str(skill.value_ext.get("vfx_name", eff_vfx_name))
			if skill.value_ext.has("lightning_preset"):
				eff_preset = str(skill.value_ext.get("lightning_preset", eff_preset))

		var sys_util := _get_autoload(^"SystemUtil")
		var unit_sys: Object = sys_util.get(&"unit_system") if is_instance_valid(sys_util) else null
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null

		var match_rng: float = float(ctx.source_snapshot.get("skill_match_range", skill.match_range if is_instance_valid(skill) else 10.0))
		var index := SkillSystem.mixed_enemy_index(match_rng)
		var candidates: Array = []
		if is_instance_valid(unit_sys) and eff_max_targets > 1:
			if index != null:
				candidates = index.targetable_enemy_members(source_unit.global_position, match_rng, SOS.main.player_controller.player_group_idx)
			else:
				candidates = unit_sys.call(&"get_units_in_range", source_unit, match_rng, BaseUnit.ARMOR_TYPE_ENUM.ENEMY)
		var hit_targets: Array = select_fork_targets(source_unit, primary_target, candidates, eff_max_targets, eff_cone_deg, index)
		if hit_targets.is_empty():
			return

		var fire_pos: Node3D = null
		for fp in CommonUtil.get_fire_pos(source_unit):
			if is_instance_valid(fp) and fp is Node3D:
				fire_pos = fp
				break

		var vfx: Node3D = null
		if is_instance_valid(vfx_sys):
			vfx = vfx_sys.call(&"create_vfx", eff_vfx_name, VFXSystem.VFX_TYPE.RUNNING, true)
			if vfx != null:
				if not eff_preset.is_empty() and vfx.has_method("apply_preset"):
					var preset_res := SkillSystem.lightning_preset(eff_preset)
					if preset_res != null:
						vfx.call("apply_preset", preset_res)
				if vfx.has_method("set_targets"):
					vfx.call("set_targets", source_unit, hit_targets, fire_pos)
				elif vfx.has_method("set_line_by_unit"):
					vfx.call("set_line_by_unit", source_unit, primary_target, fire_pos)

		for target in hit_targets:
			if not is_instance_valid(target):
				continue
			if is_instance_valid(vfx_sys):
				var sparks: Node3D = vfx_sys.call(&"create_vfx", "hit_sparks", null)
				if is_instance_valid(sparks):
					WorldPose.attach_visual(target, sparks)
					sparks.position.y = target._height * 0.5
					if sparks.has_method("play"):
						sparks.call("play")
			if is_instance_valid(dmg_sys):
				dmg_sys.call(&"skill_damage", skill, source_unit, target)

		RTS_CTRL.add_trauma(0.18, WorldPose.position_of(primary_target))
		var aud := str(_def.get(&"audio_impact"))
		if not aud.is_empty():
			CommonUtil.play_audio(primary_target, aud, float(_def.get(&"audio_impact_vol")))

		if vfx != null:
			if vfx.has_method("play"):
				vfx.call("play")
			var wait_dur := float(vfx.call("get_total_duration")) if vfx.has_method("get_total_duration") else 0.55
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"schedule_recycle"):
				vfx_sys.call(&"schedule_recycle", vfx, wait_dur)

	static func select_fork_targets(source_unit: Node, primary_target: Node, candidates: Array, max_targets: int,
			cone_angle_deg: float, index: SpatialUnitIndex = null) -> Array:
		var result: Array = []
		if not is_instance_valid(primary_target):
			return result
		result.append(primary_target)
		if max_targets <= 1 or not is_instance_valid(source_unit):
			return result
		var s_pos: Vector3 = source_unit.global_position
		var p_pos: Vector3 = WorldPose.position_of(primary_target)
		var fwd_2d := Vector2(p_pos.x - s_pos.x, p_pos.z - s_pos.z)
		fwd_2d = Vector2(1.0, 0.0) if fwd_2d.length_squared() < 1e-6 else fwd_2d.normalized()
		var cos_half := cos(deg_to_rad(clampf(cone_angle_deg, 10.0, 360.0) * 0.5))
		var in_cone: Array[Dictionary] = []
		var out_cone: Array[Dictionary] = []
		var seen_ids := {UnitReference.hit_key(primary_target): true}
		for c in candidates:
			if not c is int and not is_instance_valid(c):
				continue
			var cid: int = -c if c is int else UnitReference.hit_key(c)
			if seen_ids.has(cid) or (not c is int and c.has_method("is_alive") and not c.is_alive()):
				continue
			seen_ids[cid] = true
			var c_pos: Vector3 = index.handle_position(c) if c is int else WorldPose.position_of(c)
			var dir_2d := Vector2(c_pos.x - s_pos.x, c_pos.z - s_pos.z)
			var entry := {"unit": c, "dist_sq": p_pos.distance_squared_to(c_pos)}
			if dir_2d.length_squared() < 1e-6 or dir_2d.normalized().dot(fwd_2d) >= cos_half:
				in_cone.append(entry)
			else:
				out_cone.append(entry)
		in_cone.sort_custom(func(a, b): return a["dist_sq"] < b["dist_sq"])
		out_cone.sort_custom(func(a, b): return a["dist_sq"] < b["dist_sq"])
		for item in in_cone:
			if result.size() >= max_targets:
				break
			result.append(index.resolve_member(item.unit, &"forked_lightning") if item.unit is int else item.unit)
		for item in out_cone:
			if result.size() >= max_targets:
				break
			result.append(index.resolve_member(item.unit, &"forked_lightning") if item.unit is int else item.unit)
		return result

static func select_fork_targets(source_unit: Node, primary_target: Node, candidates: Array, max_targets: int, cone_angle_deg: float) -> Array:
	return _ForkedLightningRuntime.select_fork_targets(source_unit, primary_target, candidates, max_targets, cone_angle_deg)
