extends RefCounted

const HIDDEN_LAYER := 1 << 19

var hidden_category: String
var collecting := false
var rows: Dictionary = {}
var active: Dictionary = {}
var lights: Dictionary = {}
var registered_peak := 0
var unregistered_peak := 0
var unregistered_keys: Dictionary = {}


func _init(category: String) -> void:
	hidden_category = category


func _row(key: String) -> Dictionary:
	return rows.get_or_add(key, {"emitted": 0, "pool_hits": 0, "recycled": 0, "peak_active": 0})


func acquired(node: Node3D, key: String, hit: bool) -> void:
	var row := _row(key)
	if collecting:
		row["emitted"] += 1
		row["pool_hits"] += int(hit)
	active[node.get_instance_id()] = [weakref(node), key]
	_hide_geometry(node, key, "pooled")


func recycled(node: Node3D, key: String) -> void:
	active.erase(node.get_instance_id())
	if collecting:
		_row(key)["recycled"] += 1


func node_added(node: Node) -> void:
	if node is Light3D:
		lights[node.get_instance_id()] = weakref(node)
	if node is Node3D and not node.has_meta(&"vfx_key") and (node.scene_file_path.begins_with("res://VFX/") or node.scene_file_path.begins_with("res://Content/vfx/")):
		var parent := node.get_parent()
		while parent != null:
			if parent.has_meta(&"vfx_key") or parent.name == &"_VFXShaderWarmup":
				return
			parent = parent.get_parent()
		var key := "unclassified:" + node.scene_file_path
		if collecting:
			_row(key)["emitted"] += 1
		active[node.get_instance_id()] = [weakref(node), key]
		_hide_geometry(node, key, "unclassified")


func _hide_geometry(node: Node3D, key: String, category: String) -> void:
	if hidden_category != key and hidden_category != category:
		return
	if node is GeometryInstance3D or node is Decal:
		(node as VisualInstance3D).layers = HIDDEN_LAYER
	for child in node.find_children("*", "VisualInstance3D", true, false):
		if child is GeometryInstance3D or child is Decal:
			(child as VisualInstance3D).layers = HIDDEN_LAYER


func sample(registered_lights: Dictionary) -> void:
	var live_counts: Dictionary = {}
	for id in active.keys():
		var entry: Array = active[id]
		var node: Node3D = entry[0].get_ref()
		if not is_instance_valid(node):
			active.erase(id)
		elif node.is_inside_tree() and not node.is_queued_for_deletion():
			var key: String = entry[1]
			live_counts[key] = int(live_counts.get(key, 0)) + 1
	for key in live_counts:
		var row := _row(key)
		row["peak_active"] = maxi(row["peak_active"], live_counts[key])
	var registered := 0
	var unregistered := 0
	for id in lights.keys():
		var light: Light3D = lights[id].get_ref()
		if not is_instance_valid(light):
			lights.erase(id)
			continue
		if not light.is_inside_tree() or not light.is_visible_in_tree() or light.light_energy <= 0.0:
			continue
		var entry: Variant = null
		var ancestor := light as Node
		while ancestor != null and entry == null:
			entry = active.get(ancestor.get_instance_id())
			ancestor = ancestor.get_parent()
		if registered_lights.has(id):
			registered += 1
		elif entry != null:
			unregistered += 1
			var key: String = entry[1]
			unregistered_keys[key] = true
		else:
			continue
		if hidden_category == "lights":
			light.light_cull_mask = 0
	registered_peak = maxi(registered_peak, registered)
	unregistered_peak = maxi(unregistered_peak, unregistered)
