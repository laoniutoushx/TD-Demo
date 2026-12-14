extends RefCounted
## Snapshot after trace closure. Counts of in-tree render sources explain
## which resources scale with population. These are not GPU draw calls:
## frustum/occlusion, batching and shadow passes belong to the renderer.
var _by_scene := {}
var _by_class := {}
var _total := 0


func capture(root: Node) -> Dictionary:
	_walk(root, "runtime")
	return {"nodes": _total, "classes": _by_class, "sources": _by_scene}


func _walk(node: Node, source: String) -> void:
	_total += 1
	var cls := node.get_class()
	_by_class[cls] = int(_by_class.get(cls, 0)) + 1
	if not node.scene_file_path.is_empty():
		source = node.scene_file_path
	elif node.has_meta(&"_world_proxy"):
		source = "runtime/proxy"
	elif node.get_script() != null and node.get_script() is Script:
		var path: String = node.get_script().resource_path
		if path != "":
			source = path
	if node is Timer:
		_row(source).timers += 1
		if not node.is_stopped():
			_row(source).running_timers += 1
	elif node is PhysicalBoneSimulator3D:
		_row(source).bone_simulators += 1
	elif node is VisualInstance3D:
		_record(node, source)
	elif node is Control and node.is_visible_in_tree():
		_row(source).controls += 1
	for child in node.get_children(true):
		_walk(child, source)


func _row(source: String) -> Dictionary:
	if not _by_scene.has(source):
		_by_scene[source] = {"timers": 0, "running_timers": 0, "bone_simulators": 0, "hidden": 0, "meshes": 0, "surfaces": 0, "shadow_casters": 0,
			"batches": 0, "instances": 0, "emitters": 0, "emitting": 0,
			"array_triangles": 0, "shadow_triangles": 0, "particle_capacity": 0, "lights": 0, "shadow_lights": 0,
			"labels": 0, "other": 0, "controls": 0}
	return _by_scene[source]


# Full-resolution triangle budget before frustum, occlusion and engine LOD.
# Read lengths only. Never download vertex buffers from the renderer.
func _array_budget(row: Dictionary, node: GeometryInstance3D, mesh: Mesh, copies: int) -> void:
	if not mesh is ArrayMesh:
		return
	var array_mesh := mesh as ArrayMesh
	for i in array_mesh.get_surface_count():
		if array_mesh.surface_get_primitive_type(i) != Mesh.PRIMITIVE_TRIANGLES:
			continue
		var indices := array_mesh.surface_get_array_index_len(i)
		var count := indices if indices > 0 else array_mesh.surface_get_array_len(i)
		var triangles := int(count / 3) * copies
		row.array_triangles += triangles
		if node.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
			row.shadow_triangles += triangles


func _record(node: VisualInstance3D, source: String) -> void:
	var row := _row(source)
	if not node.is_visible_in_tree():
		row.hidden += 1
		return
	if node is GeometryInstance3D and node.cast_shadow != GeometryInstance3D.SHADOW_CASTING_SETTING_OFF:
		row.shadow_casters += 1
	if node is MeshInstance3D:
		row.meshes += 1
		if node.mesh != null:
			row.surfaces += node.mesh.get_surface_count()
			_array_budget(row, node, node.mesh, 1)
	elif node is MultiMeshInstance3D:
		row.batches += 1
		var mm: MultiMesh = node.multimesh
		if mm != null:
			row.instances += mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count
			if mm.mesh != null:
				row.surfaces += mm.mesh.get_surface_count()
				_array_budget(row, node, mm.mesh, mm.visible_instance_count if mm.visible_instance_count >= 0 else mm.instance_count)
	elif node is GPUParticles3D or node is CPUParticles3D:
		row.emitters += 1
		row.emitting += int(node.emitting)
		row.particle_capacity += node.amount
	elif node is Light3D:
		row.lights += 1
		row.shadow_lights += int(node.shadow_enabled)
	elif node is Label3D:
		row.labels += 1
	else:
		row.other += 1


# Opt-in only. Tree transitions include pooled nodes that return to play.
var _live := {}
var _counts := {}
var _samples := {}


func watch(tree: SceneTree) -> void:
	tree.node_added.connect(_entered)
	tree.node_removed.connect(_left)
	_scan(tree.root)
	checkpoint("initial")


func _scan(node: Node) -> void:
	_entered(node)
	for child in node.get_children(true):
		_scan(child)


func _entered(node: Node) -> void:
	if not (node is Timer or node is OmniLight3D or node is Label3D or node is PhysicalBoneSimulator3D):
		return
	var parent := node.get_parent()
	var script := parent.get_script() as Script
	var source := script.resource_path if script != null else parent.get_class()
	var key := node.get_class() + " / " + source
	if not _counts.has(key):
		_counts[key] = {"entered": 0, "exited": 0, "peak": 0, "live": 0, "max_residence_ms": 0}
	var row: Dictionary = _counts[key]
	row.entered += 1
	row.live += 1
	row.peak = maxi(row.peak, row.live)
	_live[node.get_instance_id()] = [key, Time.get_ticks_msec()]


func _left(node: Node) -> void:
	var id := node.get_instance_id()
	if not _live.has(id):
		return
	var entry: Array = _live[id]
	var row: Dictionary = _counts[entry[0]]
	row.live -= 1
	row.exited += 1
	row.max_residence_ms = maxi(row.max_residence_ms, Time.get_ticks_msec() - entry[1])
	_live.erase(id)


func checkpoint(label: String) -> void:
	var now := Time.get_ticks_msec()
	for entry in _live.values():
		var row: Dictionary = _counts[entry[0]]
		row.max_residence_ms = maxi(row.max_residence_ms, now - entry[1])
	_samples[label] = _counts.duplicate(true)


func save_lifetimes(path: String) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("Unable to write M4 lifetime inventory")
		return
	file.store_string(JSON.stringify(_samples, "  "))
	file.close()
