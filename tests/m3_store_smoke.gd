extends SceneTree

const Store = preload("res://System/unit_system/enemy_pose_store.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var descriptor := "res://.godot/native-flight/flight_step.gdextension"
	if "--stage" in OS.get_cmdline_user_args():
		descriptor = descriptor.replace("native-flight/", "native-flight-stage/")
	GDExtensionManager.load_extension(ProjectSettings.globalize_path(descriptor))
	var poses := Store.new()
	var actor := Node3D.new()
	root.add_child(actor)
	var slot := poses.attach(actor, 0)
	var rows: Variant = ClassDB.instantiate(&"TDCrowdBuffer")
	rows.allocate(1)
	rows.update(0, actor.get_instance_id(), 0.0, 1.0, false)
	rows.bind_pose(0, poses.native, slot, 1)
	poses.teleport(actor, slot, Transform3D(Basis.IDENTITY, Vector3(-0.5, 0, -8.1)), 7)
	assert(poses.cells[slot] == Vector2i(-1, -2))
	assert(rows.pack(0.0)[3] == -0.5)
	poses.publish(slot, Transform3D.IDENTITY, 8.0, 0.5)
	assert(poses.velocities[slot].x == 1.0 and poses.cells[slot] == Vector2i.ZERO)
	poses.release(slot, 1)
	assert(poses.attach(actor, 9) == slot)
	poses.release(slot, 1)
	rows.pack(0.0)
	assert(rows.count() == 0)
	var corridor: Variant = ClassDB.instantiate(&"TDCorridor")
	var path := PackedVector3Array([Vector3(-2, 0, 0), Vector3(8, 0, 0)])
	assert(corridor.configure(path, PackedVector3Array([Vector3.BACK, Vector3.BACK]),
		PackedVector3Array([Vector3.RIGHT]), PackedFloat32Array([0, 10]), 10, 1))
	poses.teleport(actor, slot, Transform3D(Basis.IDENTITY, path[0]), 0)
	corridor.sync_row(0, 0, 1, 0, 1)
	var revision: int = corridor.bind_motion(0, poses.native, slot, Vector3.ONE,
		PackedFloat64Array([0, 9, 0.98, 1, 0, 1]), true)
	assert(corridor.advance_sparse(1.0).is_empty())
	var motion: Vector3 = corridor.commit_quiet(0, revision)
	assert(is_equal_approx(motion.x, PI / 2) and motion.y == 1.0)
	assert(poses.native.pose(slot).origin == Vector3(-1, 0, 0))
	assert(corridor.advance_sparse(1.0) == PackedInt32Array([0]))
	assert(corridor.commit_quiet(0, revision + 1).z < 0)
	corridor.sync_row(0, 9, 1, 0, 1)
	assert(corridor.advance_sparse(1.0) == PackedInt32Array([0]))
	var svc := BuffService.new()
	svc.use_timed_store = true
	svc.control_service._flat_control = true
	var source := RefCounted.new()
	var prepared := svc.prepare_source(source)
	var buff := BuffDefinition.new()
	buff.buff_id = &"test_lock"
	buff.controls = [&"CanMove"]
	buff.duration = 1.0
	var noop := func(_name, _allowed): pass
	svc.control_service.register_unit_target(actor, noop, noop)
	var first := svc.acquire(buff, source, actor, {}, prepared)
	assert(svc._timed.by_lease.has(first.id) and svc._groups.is_empty())
	assert(svc.get_group_stacks(actor, buff.buff_id) == 1)
	assert(svc.get_active_buff_snapshots(actor)[0].remaining == 1.0)
	assert(svc._groups.is_empty())
	assert(not svc.control_service.is_allowed(actor, &"CanMove"))
	svc.release(first)
	assert(svc.control_service.is_allowed(actor, &"CanMove"))
	svc.acquire(buff, source, actor, {}, prepared)
	assert(svc.remove_group(actor, buff.buff_id) == 1)
	svc.acquire(buff, source, actor, {}, prepared)
	svc.advance(1.0)
	assert(svc.active_lease_count() == 0)
	var a := svc.acquire(buff, source, actor, {}, prepared)
	var b := svc.acquire(buff, source, actor, {}, prepared)
	assert(a.id == b.id and svc._timed.by_target.is_empty())
	var other := RefCounted.new()
	var c := svc.acquire(buff, other, actor, {}, svc.prepare_source(other))
	svc.release(a)
	assert(not svc.control_service.is_allowed(actor, &"CanMove"))
	svc.release(c)
	assert(svc.control_service.is_allowed(actor, &"CanMove"))
	var silence := buff.duplicate() as BuffDefinition
	silence.buff_id = &"test_silence"
	silence.controls = [&"CanCast"]
	var expired_source := Node.new()
	root.add_child(expired_source)
	svc.acquire(silence, expired_source, actor)
	expired_source.free()
	assert(not svc.control_service.is_allowed(actor, &"CanCast") and svc._groups.is_empty())
	svc.advance(1.0)
	assert(svc.control_service.is_allowed(actor, &"CanCast"))
	# Removing a just-applied row can recycle its slot before acquire returns.
	var reentered := [false]
	var release_during_apply := func(target, _id, key):
		if not reentered[0]:
			reentered[0] = true
			assert(svc.remove_group(target, key) == 1)
			svc.acquire(silence, source, target, {}, prepared)
	svc.buff_applied.connect(release_during_apply)
	var old := svc.acquire(buff, source, actor, {}, prepared)
	svc.buff_applied.disconnect(release_during_apply)
	svc.release(old)
	assert(svc.control_service.is_allowed(actor, &"CanMove"))
	assert(not svc.control_service.is_allowed(actor, &"CanCast"))
	svc.clear_target(actor.get_instance_id())
	assert(svc.active_lease_count() == 0 and svc.control_service.is_allowed(actor, &"CanCast"))
	var dying := Node.new()
	root.add_child(dying)
	svc.control_service.register_unit_target(dying, noop, noop)
	svc.acquire(buff, source, dying, {}, prepared)
	dying.free()
	assert(svc.active_lease_count() == 0 and svc._heap_times.is_empty())
	var batch: Array[Node] = []
	for i in 128:
		var unit := Node.new()
		root.add_child(unit)
		batch.append(unit)
		svc.control_service.register_unit_target(unit, noop, noop)
		svc.acquire(buff, source, unit, {}, prepared)
	assert(svc._timed.by_target.size() == 128)
	for unit in batch:
		assert(svc.remove_group(unit, buff.buff_id) == 1)
	assert(svc.active_lease_count() == 0 and svc._heap_times.is_empty())
	var order := []
	svc.buff_removed.connect(func(target, _id, _key): order.append(target))
	for unit in batch:
		svc.acquire(buff, source, unit, {}, prepared)
	svc.advance(1.0)
	assert(order == batch and svc._heap_times.is_empty())
	for unit in batch:
		unit.free()
	assert(svc.active_lease_count() == 0 and svc._heap_times.is_empty())
	actor.free()
	print("M3_STORES_OK")
	quit()
