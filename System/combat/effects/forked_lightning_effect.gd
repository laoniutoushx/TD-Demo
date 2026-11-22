extends EffectDefinition

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ForkedLightningRuntime.new()


class _ForkedLightningRuntime extends EffectRuntime:
	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		var skill := ctx.source_snapshot.get("skill") as Skill
		var source_unit := ctx.get_source() as BaseUnit
		var primary_target := ctx.get_target() as BaseUnit
		if not is_instance_valid(source_unit) or not is_instance_valid(primary_target):
			return

		var max_targets := 4
		var cone_angle_deg := 120.0
		var vfx_name := "forked_lightning"
		var preset_path := ""
		if is_instance_valid(skill) and skill.value_ext is Dictionary:
			max_targets = maxi(1, int(skill.value_ext.get("max_targets", 4)))
			cone_angle_deg = float(skill.value_ext.get("cone_angle_deg", 120.0))
			vfx_name = str(skill.value_ext.get("vfx_name", "forked_lightning"))
			preset_path = str(skill.value_ext.get("lightning_preset", ""))

		var sys_util := _get_autoload(^"SystemUtil")
		var common_util := _get_autoload(^"CommonUtil")
		var unit_sys: Object = sys_util.get(&"unit_system") if is_instance_valid(sys_util) else null
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null

		var candidates: Array = unit_sys.call(&"get_units_in_range", source_unit, skill.match_range, BaseUnit.ARMOR_TYPE_ENUM.ENEMY) if is_instance_valid(unit_sys) and is_instance_valid(skill) else []
		var hit_targets: Array = select_fork_targets(source_unit, primary_target, candidates, max_targets, cone_angle_deg)
		if hit_targets.is_empty():
			return

		var fire_pos: Node3D = null
		if is_instance_valid(common_util):
			for fp in common_util.call(&"get_fire_pos", source_unit):
				if is_instance_valid(fp) and fp is Node3D:
					fire_pos = fp
					break

		var vfx: Node3D = null
		if is_instance_valid(vfx_sys):
			vfx = vfx_sys.call(&"create_vfx", vfx_name, VFXSystem.VFX_TYPE.RUNNING)
			if vfx != null:
				(vfx_sys as Node).add_child(vfx)
				if not preset_path.is_empty() and vfx.has_method("apply_preset") and ResourceLoader.exists(preset_path):
					var preset_res = ResourceLoader.load(preset_path)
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
					target.add_child(sparks)
					sparks.position.y = target._height * 0.5
					if sparks.has_method("play"):
						sparks.call("play")
			if is_instance_valid(dmg_sys):
				dmg_sys.call(&"skill_damage", skill, source_unit, target)

		RTS_CTRL.add_trauma(0.18, primary_target.global_position)
		if is_instance_valid(common_util):
			common_util.call(&"play_audio", primary_target, "闪电链_爱给网_aigei_com", -4)

		if vfx != null:
			if vfx.has_method("play"):
				vfx.call("play")
			var wait_dur := float(vfx.call("get_total_duration")) if vfx.has_method("get_total_duration") else 0.55
			var loop := Engine.get_main_loop()
			if loop is SceneTree:
				var vfx_ref: WeakRef = weakref(vfx)
				(loop as SceneTree).create_timer(wait_dur).timeout.connect(func() -> void:
					var v := vfx_ref.get_ref() as Node3D
					if is_instance_valid(v):
						if is_instance_valid(vfx_sys):
							vfx_sys.call(&"recycle_vfx", v)
						else:
							v.queue_free()
				)

	static func select_fork_targets(source_unit: Node, primary_target: Node, candidates: Array, max_targets: int, cone_angle_deg: float) -> Array:
		var result: Array = []
		if not is_instance_valid(primary_target):
			return result
		result.append(primary_target)
		if max_targets <= 1 or not is_instance_valid(source_unit):
			return result
		var s_pos: Vector3 = source_unit.global_position
		var p_pos: Vector3 = primary_target.global_position
		var fwd_2d := Vector2(p_pos.x - s_pos.x, p_pos.z - s_pos.z)
		fwd_2d = Vector2(1.0, 0.0) if fwd_2d.length_squared() < 1e-6 else fwd_2d.normalized()
		var cos_half := cos(deg_to_rad(clampf(cone_angle_deg, 10.0, 360.0) * 0.5))
		var in_cone: Array[Dictionary] = []
		var out_cone: Array[Dictionary] = []
		var seen_ids := {primary_target.get_instance_id(): true}
		for c in candidates:
			if not is_instance_valid(c):
				continue
			var cid: int = c.get_instance_id()
			if seen_ids.has(cid) or (c.has_method("is_alive") and not c.is_alive()):
				continue
			seen_ids[cid] = true
			var c_pos: Vector3 = c.global_position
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
			result.append(item["unit"])
		for item in out_cone:
			if result.size() >= max_targets:
				break
			result.append(item["unit"])
		return result

static func select_fork_targets(source_unit: Node, primary_target: Node, candidates: Array, max_targets: int, cone_angle_deg: float) -> Array:
	return _ForkedLightningRuntime.select_fork_targets(source_unit, primary_target, candidates, max_targets, cone_angle_deg)
