extends RefCounted

var models := {}
var errors := []
var references := 0
var waves := 0
var inject := false


func scan(negative_test: bool) -> Dictionary:
	inject = negative_test
	errors = ContentValidator.scan_project().errors.duplicate()
	var files: Array[String] = []
	ContentValidator._collect_tres("res://Content", files)
	ContentValidator._collect_tres("res://Unit/enemy/resources", files)
	files.sort()
	for path in files:
		var resource := load(path)
		if resource == null:
			errors.append({"path": path, "message": "resource failed to load"})
		elif resource is WaveResource:
			waves += 1
			for i in resource.enemy_spawner_resource.size():
				var entry: EnemySpawnerResource = resource.enemy_spawner_resource[i]
				if entry == null:
					errors.append({"path": path, "message": "empty spawner at %d" % i})
					continue
				if not is_finite(entry.spawn_interval) or entry.spawn_interval < 0 or not is_finite(entry.spawn_start_delay) or entry.spawn_start_delay < 0:
					errors.append({"path": path, "message": "invalid spawn timing at %d" % i})
				_check(entry.enemy_resource, "%s[%d]" % [path, i])
		elif resource is ItemResource and not resource.has_runtime_effect():
			errors.append({"path": path, "message": "item missing runtime effect"})
		elif resource is EnemyResource:
			_check(resource, path)
	var dependencies := _dependencies(files)
	var terrain_uids := {}
	for path in dependencies:
		if not path.ends_with(".hterrain"):
			continue
		var uid := ResourceUID.text_to_id(FileAccess.get_file_as_string(path + ".uid").strip_edges())
		if uid < 0 or not ResourceUID.has_id(uid) or ResourceUID.get_id_path(uid) != path:
			errors.append({"path": path, "message": "terrain UID mismatch"})
		else:
			terrain_uids[path] = str(uid)
	if waves == 0 or models.is_empty() or inject:
		errors.append({"message": "incomplete inventory"})
	return {"errors": errors, "files": files.size(), "waves": waves, "references": references, "models": models,
		"dependencies": dependencies, "terrain_uids": terrain_uids}


func _collect_scene_roots(folder: String, pending: Array[String]) -> void:
	var dir := DirAccess.open(folder)
	if dir == null:
		errors.append({"path": folder, "message": "missing scene root"})
		return
	for file in dir.get_files():
		if file.get_extension() in ["tscn", "scn"]:
			pending.append(folder.path_join(file))
	for child in dir.get_directories():
		if not child.begins_with("."):
			_collect_scene_roots(folder.path_join(child), pending)


# Enumerate serialized dependencies once, even for shared or cyclic resources.
# Scripts themselves are tracked, dynamic loads require gameplay coverage.
func _dependencies(roots: Array[String]) -> Array[String]:
	var pending := roots.duplicate()
	pending.append("res://Main.tscn")
	pending.append_array(ResourceManager.COMBAT_PATHS)
	# These scenes are also opened by path and registry, outside Content.
	for folder in ["res://Levels", "res://Player", "res://Components"]:
		_collect_scene_roots(folder, pending)
	var seen := {}
	var paths: Array[String] = []
	while not pending.is_empty():
		var path: String = pending.pop_back()
		if seen.has(path):
			continue
		seen[path] = true
		paths.append(path)
		if path.get_extension() in ["gd", "cs"]:
			continue
		for raw in ResourceLoader.get_dependencies(path):
			var parts := raw.split("::")
			var dependency: String = parts[-1]
			if not dependency.begins_with("res://") and parts[0].begins_with("uid://"):
				var id := ResourceUID.text_to_id(parts[0])
				if ResourceUID.has_id(id):
					dependency = ResourceUID.get_id_path(id)
			if dependency.begins_with("res://"):
				pending.append(dependency)
			else:
				errors.append({"path": path, "message": "unresolved dependency " + raw})
	paths.sort()
	return paths


func _check(unit: EnemyResource, path: String) -> void:
	if unit == null or unit.model_path == null:
		errors.append({"path": path, "message": "missing enemy or model"})
		return
	references += 1
	var key := "%s@%s" % [unit.model_path.resource_path, unit.animation_player_path]
	if not models.has(key):
		var actor := unit.model_path.instantiate()
		if actor == null:
			errors.append({"path": path, "message": "cannot instantiate " + key})
			return
		var ap := actor.get_node_or_null(unit.animation_player_path) as AnimationPlayer if not unit.animation_player_path.is_empty() else CommonUtil.get_first_node_by_node_type(actor, Constants.AnimationPlayer_CLZ) as AnimationPlayer
		var surfaces := 0
		var bones := 0
		var meshes := []
		var vertex_count := 0
		var triangles := 0
		var textures := {}
		for mesh in actor.find_children("*", "MeshInstance3D", true, false):
			if mesh.mesh != null:
				var geometry: Mesh = mesh.mesh
				surfaces += geometry.get_surface_count()
				var materials := []
				for index in geometry.get_surface_count():
					var arrays := geometry.surface_get_arrays(index)
					var positions: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
					vertex_count += positions.size()
					var indices: int = arrays[Mesh.ARRAY_INDEX].size() if arrays[Mesh.ARRAY_INDEX] != null else positions.size()
					if geometry is ArrayMesh and geometry.surface_get_primitive_type(index) == Mesh.PRIMITIVE_TRIANGLES:
						triangles += indices / 3
					var material: Material = mesh.get_active_material(index)
					materials.append(material.get_class() if material != null else "none")
					if material is BaseMaterial3D and material.albedo_texture != null:
						var tex: Texture2D = material.albedo_texture
						textures[tex.resource_path] = [tex.get_width(), tex.get_height()]
				meshes.append({"path": str(actor.get_path_to(mesh)), "materials": materials,
					"binds": mesh.skin.get_bind_count() if mesh.skin else 0})
		for skeleton in actor.find_children("*", "Skeleton3D", true, false):
			bones += skeleton.get_bone_count()
		models[key] = {"surfaces": surfaces, "bones": bones, "meshes": meshes,
			"vertices": vertex_count, "triangles": triangles, "albedo_textures": textures,
			"player": str(actor.get_path_to(ap)) if ap else "", "motion_pairs": [],
			"clips": Array(ap.get_animation_list()) if ap else []}
		actor.free()
	if models[key].vertices == 0 or models[key].surfaces == 0:
		errors.append({"path": path, "model": key, "message": "empty geometry"})
	var pair := [unit.anim_walk, unit.anim_idle]
	if pair not in models[key].motion_pairs:
		models[key].motion_pairs.append(pair)
	var clips: Array = models[key].clips
	for prop in [&"anim_idle", &"anim_run", &"anim_walk", &"anim_death", &"anim_attack", &"anim_release"]:
		var clip := str(unit.get(prop))
		if inject and prop == &"anim_walk":
			clip = "__invalid_walk__"
			inject = false
		if not clip.is_empty() and clip not in clips:
			errors.append({"path": path, "model": key, "message": "%s missing %s" % [prop, clip]})
