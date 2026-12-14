extends SceneTree


func _initialize() -> void:
	var path := "res://.godot/native-flight/flight_step.gdextension"
	if "--stage" in OS.get_cmdline_user_args():
		path = path.replace("native-flight/", "native-flight-stage/")
	GDExtensionManager.load_extension(ProjectSettings.globalize_path(path))
	call_deferred("_run")


func _run() -> void:
	var bars = ClassDB.instantiate(&"TDHudGeometry")
	bars.add_bar(Vector2(1, 2), 1.0, Color.WHITE, 0.5, 0.7)
	assert(bars.geometry(0)[1][2] == Vector2(97, 22))
	assert(bars.geometry(1)[0].size() == 6)
	assert(bars.geometry(2)[1][2] == Vector2(57, 16.25))
	assert(bars.geometry(2)[3][2] == Vector2(0.5, 1))
	assert(bars.geometry(3)[0].size() == 12)
	bars.reset()
	bars.add_bar(Vector2.ZERO, 0.78, Color.WHITE, 1.0, 1.0)
	assert(bars.geometry(1).is_empty() and bars.geometry(3).is_empty())
	assert(bars.geometry(2)[1].size() == 4)
	print("M4_HUD_GEOMETRY_OK")
	var poses = ClassDB.instantiate(&"TDEnemyPoses")
	var kernel = ClassDB.instantiate(&"TDCorridor")
	var route := PackedVector3Array([Vector3.ZERO, Vector3(0, 0, 40)])
	var right := PackedVector3Array([Vector3.RIGHT, Vector3.RIGHT])
	assert(kernel.configure(route, right, PackedVector3Array([Vector3.BACK]), PackedFloat32Array([0, 40]), 40, 3))
	for i in 3:
		poses.write_pose(i, 7, Transform3D(Basis.IDENTITY, Vector3(0, 0, 1)), 1, 0)
		kernel.sync_row(i, 1, 2, 0, 1)
		assert(kernel.bind_motion(i, poses, i, Vector3.ONE, PackedFloat64Array([0, 9, 0.98, 2, 0, 2, 0, 0, 0, 1]), true) >= 0)
	assert(not poses.hold_range(1, 6, true))
	assert(poses.hold_range(1, 7, true))
	for tick in 30:
		assert(kernel.advance_sparse(1.0 / 60.0).is_empty())
		assert(kernel.commit_range(2, 0) == -1)
		assert(poses.distance_at(1) == 1.0 and poses.position_at(1) == Vector3.BACK)
	assert(is_equal_approx(poses.distance_at(0), 2.0))
	assert(poses.hold_range(1, 7, false))
	assert(kernel.advance_sparse(1.0 / 60.0).is_empty())
	assert(kernel.commit_range(2, 0) == -1)
	assert(is_equal_approx(poses.distance_at(1), 1.0 + 2.0 / 60.0))
	assert(absf(poses.resumed_speed_at(1).x - 2.0) < 0.001)
	# An aura's move_speed modifier, a live slow group that is masked by
	# haste, and an unaffected actor. The lease map remains live between
	# prediction and commit, even across the synchronous crisis callback.
	var world = ClassDB.instantiate(&"TDCombatWorld")
	assert(world.start_session(1, 3))
	var targets := [world.attach(100), world.attach(100), world.attach(100)]
	for i in 3:
		kernel.bind_actor(i, targets[i])
		world.set_armor(targets[i], 35)
		world.sync_speed(targets[i], 1 if i == 0 else 2, 2)
	world.set_slow_group(targets[1], true)
	for n in 12:
		assert(kernel.advance_sparse(1.0 / 60.0).is_empty())
		assert(world.commit_motion(kernel, 2, 0, targets, {}, {}, null, false, 3.5 / 60.0, false).x == -1)
	assert(is_equal_approx(world.armor_at(targets[0]), 34.3))
	assert(world.armor_at(targets[1]) == world.armor_at(targets[0]) and world.armor_at(targets[2]) == 35.0)
	assert(kernel.advance_sparse(1.0 / 60.0).is_empty())
	assert(world.commit_motion(kernel, 2, 0, targets, {}, {}, null, false, 3.5 / 60.0, true).x == 1)
	world.set_slow_group(targets[1], false)
	assert(world.commit_motion(kernel, 1, 0, targets, {}, {}, null, false, 3.5 / 60.0, true).x == 0)
	world.sync_speed(targets[0], 2, 2)
	assert(world.commit_motion(kernel, 0, 0, targets, {}, {}, null, false, 3.5 / 60.0, true).x == -1)
	assert(world.armor_at(targets[1]) == world.armor_at(targets[0]))
	world.end_session()
	print("M4_CONDITIONAL_SLOW_OK")
	assert(kernel.advance_sparse(1.0 / 60.0).is_empty())
	assert(poses.hold_range(1, 7, true))
	assert(kernel.commit_range(2, 0) == 1)
	poses.publish(1, 8, Transform3D.IDENTITY)
	assert(not poses.hold_range(1, 7, false))
	assert(not poses.hold_range(1, 8, false))
	print("M4_NATIVE_HOLDS_OK")
	quit()
