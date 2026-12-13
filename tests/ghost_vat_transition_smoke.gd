extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	var native := "--native-crowd-buffer" in OS.get_cmdline_user_args()
	if native and not ClassDB.class_exists(&"TDCrowdBuffer"):
		var descriptor := "res://.godot/native-flight/flight_step.gdextension"
		if "--stage" in OS.get_cmdline_user_args():
			descriptor = descriptor.replace("native-flight/", "native-flight-stage/")
		GDExtensionManager.load_extension(ProjectSettings.globalize_path(descriptor))
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	await create_timer(0.5).timeout
	var units: Array[Node3D] = []
	var definition = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	for i in 104:
		var enemy = main.unit_system.create_unit(definition, 1)
		level.add_child(enemy)
		enemy._sim_active = "--pose-authority" in OS.get_cmdline_user_args()
		enemy.position = Vector3(i, 0, 0)
		units.append(enemy)
	var vat = load("res://tests/ghost_vat_probe.gd").new()
	level.add_child(vat)
	var ready: bool = vat.setup(units, root.get_camera_3d(), main.player_controller)
	assert(ready and vat._parked.size() == 8)
	if native:
		assert(vat.native_rows != null)
	var far: Array = vat._parked.keys()
	if native:
		var rows: PackedFloat32Array = vat.native_rows.pack(0.0)
		for i in far.size():
			var t: Transform3D = far[i].global_transform
			for row in 3:
				for col in 3:
					assert(is_equal_approx(rows[i * 16 + row * 4 + col], t.basis[col][row]))
				assert(is_equal_approx(rows[i * 16 + row * 4 + 3], t.origin[row]))
	if "--pose-authority" in OS.get_cmdline_user_args():
		var unit = far[0]
		assert(unit._mover.pose_authority)
		var original: Vector3 = unit.global_position
		var expected := Vector3(-8.25, 0.0, 12.5)
		unit._mover._sampled_steer = Vector3.RIGHT
		unit._mover.commit_sample(0.1, 1.0, 1.0, expected)
		assert(unit.global_position == original and unit.get_world_position() == expected)
		assert(unit.get_selection_aabb().get_center().distance_to(expected) < 5.0)
		assert(main.skill_system.spatial_index.query_radius(&"enemy", expected, 0.1).has(unit))
		assert(vat.native_rows.pack(0.0)[3] == expected.x)
		var picker = load("res://Scripts/utils/RTSPicker.gd")
		var camera := root.get_camera_3d()
		var saved := camera.global_transform
		var center: Vector3 = unit.get_selection_aabb().get_center()
		camera.look_at_from_position(center + Vector3(0, 10, 10), center)
		var point := camera.unproject_position(center)
		var only_unit := func(candidate): return candidate == unit
		assert(picker.pick_unit(camera, point, only_unit, 0.0) == unit)
		var box := Rect2(point - Vector2(50, 50), Vector2(100, 100))
		assert(picker.pick_units_in_rect(camera, box, only_unit, false).has(unit))
		camera.global_transform = saved
	for hit in 3:
		main.damage_system._under_attack_anim(far[0])
		vat._process(0.0)
		var data: PackedFloat32Array = vat.native_rows.pack(0.0) if native else vat.buffer
		assert(vat._parked.has(far[0]) and data[15] == 1.0)
	assert(vat.flash_restores == 0 and vat.instance_flashes == 3)
	main.damage_system._process(0.11)
	vat._process(0.0)
	var after: PackedFloat32Array = vat.native_rows.pack(0.0) if native else vat.buffer
	assert(after[15] == 0.0 and vat._parked.has(far[0]))
	main.player_controller.hovered_target_changed.emit(far[0])
	if "--pose-authority" in OS.get_cmdline_user_args():
		assert(far[0].global_position == Vector3(-8.25, 0.0, 12.5))
	assert(far[0].has_node("Ghost2") and far[0]._ap != null)
	far[1].show_selected_circle()
	vat._process(0.0)
	assert(far[1].has_node("Ghost2"))
	var controls = main.buff_system.buff_service.control_service
	var lock = controls.acquire(far[2], &"CanMove")
	assert(not controls.is_allowed(far[2], &"CanMove"))
	if "--vat-controls" in OS.get_cmdline_user_args():
		assert(vat._controlled.has(far[2]) and not far[2].has_node("Ghost2"))
		vat._on_hover(far[2])
		assert(not vat._controlled.has(far[2]))
	assert(far[2].has_node("Ghost2"))
	controls.release(lock)
	assert(controls.is_allowed(far[2], &"CanMove"))
	far[3].do_logical_death()
	assert(far[3].has_node("Ghost2") and not far[3].is_alive())
	vat._process(0.0)
	assert(vat.multimesh.visible_instance_count == 4)
	main.player_controller.hovered_target_changed.emit(null)
	far[1].hide_selected_circle()
	var view = root.get_camera_3d()
	var original_eye: Vector3 = view.global_position
	view.global_position = far[4].get_world_position()
	vat._update_tiers(false)
	assert(far[4].has_node("Ghost2"))
	view.global_position = original_eye
	vat.free()
	for unit in units:
		if is_instance_valid(unit) and unit.is_alive():
			assert(unit.has_node("Ghost2") and not unit._mover.pose_authority)
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	print("GHOST_VAT_TRANSITIONS_OK")
	quit()
