extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var host := Node3D.new()
	root.add_child(host)
	host.set_script(load("res://System/item_system/ItemSystem.gd"))
	var scene: PackedScene = load("res://System/item_system/resources/treasure_chest.tscn")
	var chests := []
	for i in 19:
		var chest: Variant = scene.instantiate()
		host.add_child(chest)
		chest.position = Vector3(i, 0, 1)
		chest.get_node("AnimationPlayer").advance(10.0)
		chests.append(chest)
	await process_frame
	await process_frame
	var first: Variant = chests[0]
	assert(not first._batches.is_empty())
	var batch: Variant = first._batches[0][0]
	assert(batch.multimesh.visible_instance_count >= 19)
	var count: int = batch.multimesh.visible_instance_count
	var unit_count: int = first._batches.size()
	var bounds: AABB = first.get_selection_aabb()
	assert(bounds.size.length_squared() > 0.0)
	var mesh: MeshInstance3D = first.get_outline_meshes()[0]
	mesh.material_overlay = StandardMaterial3D.new()
	await process_frame
	assert(mesh.is_visible_in_tree() and batch.multimesh.visible_instance_count < count)
	mesh.material_overlay = null
	first.get_outline_meshes()
	await process_frame
	assert(batch.multimesh.visible_instance_count == count)
	first.hide()
	await process_frame
	assert(batch.multimesh.visible_instance_count < count)
	first.show()
	first.position = Vector3(33, 0, 1)
	await process_frame
	await process_frame
	assert(batch.multimesh.visible_instance_count == count)
	assert(first.get_selection_aabb().position.is_equal_approx(bounds.position + Vector3(33, 0, 0)))
	chests[4].free()
	assert(batch.multimesh.visible_instance_count < count)
	for model in batch._meshes:
		var transform: Transform3D = batch._poses[batch._slots[model]]
		if RenderingServer.get_rendering_device() != null:
			assert(transform.is_equal_approx(batch.multimesh.get_instance_transform(batch._slots[model])))
		assert((batch.global_transform * transform).is_equal_approx(model.global_transform))
	host.free()
	print("M4_GROUND_LOOT_OK meshes=", unit_count)
	print("M4_GROUND_LOOT_DONE")
	quit()
