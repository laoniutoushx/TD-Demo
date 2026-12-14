extends MultiMeshInstance3D
## Only rigid, settled loot. The original mesh keeps its picking bounds.
## Moving and highlighted chests use their own mesh until settled again.
var _slots := {}
var _poses: Array[Transform3D] = []
var _meshes: Array[MeshInstance3D] = []


static func accepts(model: MeshInstance3D) -> bool:
	if not model.is_visible_in_tree() or model.get_child_count() or model.mesh == null:
		return false
	if model.material_overlay or model.material_override or model.skin or model.get_blend_shape_count():
		return false
	for i in model.mesh.get_surface_count():
		if model.get_surface_override_material(i) != null:
			return false
	return true


static func for_mesh(parent: Node3D, model: MeshInstance3D) -> Variant:
	var key := "Loot_%d_%d_%d" % [model.mesh.get_instance_id(), model.layers, model.cast_shadow]
	var batch: Variant = parent.get_node_or_null(NodePath(key))
	if batch != null and not batch.is_queued_for_deletion():
		return batch
	batch = new()
	batch.name = key
	batch.layers = model.layers
	batch.cast_shadow = model.cast_shadow
	batch.multimesh = MultiMesh.new()
	batch.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	batch.multimesh.mesh = model.mesh
	parent.add_child(batch)
	return batch


func add_mesh(model: MeshInstance3D) -> void:
	var slot := _meshes.size()
	if slot == multimesh.instance_count:
		multimesh.instance_count = maxi(16, slot * 2)
		for i in slot:
			multimesh.set_instance_transform(i, _poses[i])
	_slots[model] = slot
	_meshes.append(model)
	_poses.append(global_transform.affine_inverse() * model.global_transform)
	multimesh.set_instance_transform(slot, _poses[slot])
	multimesh.visible_instance_count = slot + 1


func remove_mesh(model: MeshInstance3D) -> void:
	var slot: int = _slots.get(model, -1)
	if slot < 0:
		return
	var last := _meshes.size() - 1
	if slot != last:
		_meshes[slot] = _meshes[last]
		_slots[_meshes[slot]] = slot
		_poses[slot] = _poses[last]
		multimesh.set_instance_transform(slot, _poses[slot])
	_poses.pop_back()
	_meshes.pop_back()
	_slots.erase(model)
	multimesh.visible_instance_count = last
