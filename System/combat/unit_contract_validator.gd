extends RefCounted

const FIRE_POS_SCRIPT_SUFFIX := "fire_pos_cmp.gd"
const FIRE_POS_SCENE_SUFFIX := "fire_pos_cmp.tscn"
const HUD_SCENE_SUFFIX := "hud.tscn"


static func _collect_scene_contract_info(scene: PackedScene, prefix: String, out: Dictionary, depth: int = 0) -> void:
	if scene == null or depth > 6:
		return
	var state := scene.get_state()
	if state == null:
		return
	for i in state.get_node_count():
		var node_name := str(state.get_node_name(i))
		var full_name := node_name if prefix.is_empty() else "%s/%s" % [prefix, node_name]
		var inst_scene: PackedScene = state.get_node_instance(i)
		var inst_path := inst_scene.resource_path if inst_scene != null else ""
		var script_path := ""
		var fire_proj: Variant = null
		var has_fire_proj_prop := false
		for p_idx in state.get_node_property_count(i):
			var pname := state.get_node_property_name(i, p_idx)
			var pval: Variant = state.get_node_property_value(i, p_idx)
			if pname == &"script" and pval is Script:
				script_path = (pval as Script).resource_path
			elif pname == &"fire_poses" and depth == 0 and i == 0:
				out["has_root_fire_poses"] = true
				out["root_fire_poses"] = pval
			elif pname == &"hud" and depth == 0 and i == 0:
				out["root_hud_prop"] = pval
			elif pname == &"fire_projectile":
				has_fire_proj_prop = true
				fire_proj = pval
			elif pname == &"libraries" and pval is Dictionary:
				var anim_set: Dictionary = out["anim_names"]
				for lib in (pval as Dictionary).values():
					if lib is AnimationLibrary:
						for aname in (lib as AnimationLibrary).get_animation_list():
							anim_set[StringName(aname)] = true
		var is_fire_pos := script_path.ends_with(FIRE_POS_SCRIPT_SUFFIX) or inst_path.ends_with(FIRE_POS_SCENE_SUFFIX)
		if is_fire_pos:
			var fp_entry: Dictionary = {
				"node": full_name,
				"has_projectile": has_fire_proj_prop and fire_proj != null,
			}
			out["fire_pos_nodes"].append(fp_entry)
		if node_name == "Hud" or inst_path.ends_with(HUD_SCENE_SUFFIX):
			out["has_hud_node"] = true
		if inst_scene != null:
			_collect_scene_contract_info(inst_scene, full_name, out, depth + 1)


static func validate_packed_scene_contract(scene: PackedScene, unit_res: Resource, path: String, diag: CombatCompiler.Diagnostics) -> void:
	if scene == null or unit_res == null or diag == null:
		return
	var info := {
		"has_root_fire_poses": false,
		"root_fire_poses": null,
		"root_hud_prop": null,
		"has_hud_node": false,
		"fire_pos_nodes": [],
		"anim_names": {},
	}
	_collect_scene_contract_info(scene, "", info)
	var scene_path := scene.resource_path

	if unit_res is TurretResource:
		if info["has_root_fire_poses"]:
			var arr: Variant = info["root_fire_poses"]
			if arr is Array:
				for idx in (arr as Array).size():
					var item: Variant = (arr as Array)[idx]
					var empty_np := item is NodePath and (item as NodePath).is_empty()
					if item == null or empty_np:
						diag.add_error(
							"%s::model_path" % path,
							"Scene '%s' has null/empty entry in fire_poses[%d]" % [scene_path, idx]
						)
		var fp_nodes: Array = info["fire_pos_nodes"]
		if fp_nodes.is_empty():
			diag.add_error(
				"%s::model_path" % path,
				"Turret scene '%s' must contain at least one FirePosCmp node" % scene_path
			)
		else:
			var any_proj := false
			for fp_e in fp_nodes:
				if bool((fp_e as Dictionary).get("has_projectile", false)):
					any_proj = true
					break
			if not any_proj:
				diag.add_error(
					"%s::model_path" % path,
					"Turret scene '%s' FirePosCmp missing fire_projectile" % scene_path
				)
		var root_hud: Variant = info["root_hud_prop"]
		var has_root_hud := root_hud is NodePath and not (root_hud as NodePath).is_empty()
		if not has_root_hud and not bool(info["has_hud_node"]):
			diag.add_error(
				"%s::model_path" % path,
				"Turret scene '%s' missing Hud node/binding" % scene_path
			)
	elif unit_res is EnemyResource:
		var anims: Dictionary = info["anim_names"]
		if not anims.is_empty():
			for prop in [&"anim_idle", &"anim_run", &"anim_walk", &"anim_death"]:
				var clip := String(unit_res.get(prop)).strip_edges()
				if not clip.is_empty() and not anims.has(StringName(clip)):
					diag.add_error(
						"%s::%s" % [path, String(prop)],
						"Animation '%s' not found in scene '%s'" % [clip, scene_path]
					)


static func validate_bound_unit(unit: Object) -> Array[String]:
	var errs: Array[String] = []
	if not is_instance_valid(unit):
		errs.append("Unit instance is invalid")
		return errs

	var clz_v: Variant = unit.get(&"clazz")
	var res_path: String = clz_v.resource_path if clz_v is Resource else ""
	var scene_path: String = str(unit.get(&"scene_file_path")) if unit.get(&"scene_file_path") != null else ""
	var pre_errs: Variant = unit.get(&"_contract_binding_errors")
	if pre_errs is Array:
		for e in pre_errs:
			errs.append(str(e))

	var is_builder := str(unit.get(&"clz_name")) == "jingwei_builder" or unit.has_meta(&"jingwei_roster")
	if unit is Turret and not is_builder and clz_v is TurretResource:
		var fp_list: Variant = unit.get(&"fire_poses")
		var valid_fps: Array = []
		if fp_list is Array:
			for idx in (fp_list as Array).size():
				var fp: Variant = (fp_list as Array)[idx]
				if not is_instance_valid(fp):
					errs.append("fire_poses[%d] is null or freed" % idx)
				else:
					valid_fps.append(fp)
		var fp_map: Variant = unit.get(&"fire_poses_map")
		if valid_fps.is_empty() or not (fp_map is Dictionary) or (fp_map as Dictionary).is_empty():
			errs.append("Turret has no valid FirePosCmp bound in fire_poses_map")
		else:
			var has_proj := false
			for fp in valid_fps:
				if fp.get(&"fire_projectile") != null:
					has_proj = true
					break
			if not has_proj:
				errs.append("Bound FirePosCmp has null fire_projectile")
		if not is_instance_valid(unit.get(&"hud")):
			errs.append("Turret missing valid Hud node")

	if unit is Enemy and clz_v is EnemyResource:
		var ap: AnimationPlayer = unit.get(&"_ap") as AnimationPlayer
		var at: AnimationTree = unit.get(&"_at") as AnimationTree
		var uses_tree := is_instance_valid(at) and at.active
		if is_instance_valid(ap) and not uses_tree:
			for prop in [&"anim_idle", &"anim_death"]:
				var clip := str(unit.get(prop)).strip_edges()
				if not clip.is_empty() and not ap.has_animation(clip):
					errs.append("%s='%s' missing in AnimationPlayer" % [String(prop), clip])
			var walk_clip := str(unit.get(&"anim_walk")).strip_edges()
			var run_clip := str(unit.get(&"anim_run")).strip_edges()
			if not walk_clip.is_empty() and not ap.has_animation(walk_clip):
				errs.append("anim_walk='%s' missing in AnimationPlayer" % walk_clip)
			if not run_clip.is_empty() and not ap.has_animation(run_clip):
				errs.append("anim_run='%s' missing in AnimationPlayer" % run_clip)

	for msg in errs:
		push_error("[UnitContract] resource=%s scene=%s -> %s" % [res_path, scene_path, msg])
	return errs
