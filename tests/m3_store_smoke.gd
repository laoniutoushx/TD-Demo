extends SceneTree

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const Store = preload("res://System/unit_system/enemy_pose_store.gd")


func _initialize() -> void:
	call_deferred("_run")


func _check_vitals() -> void:
	var a = ClassDB.instantiate(&"TDCombatWorld")
	var b = ClassDB.instantiate(&"TDCombatWorld")
	assert(a.start_session(101, 2) and b.start_session(102, 2))
	var row = load("res://System/combat/unit_runtime.gd").new()
	row.health = 50.25
	row.armor_shell_remaining = 70.0
	row.shield_remaining = 14.0
	row.bind_vitals(a)
	var first: int = row.vitals_handle
	var second: int = a.attach(100.0)
	assert(a.valid(first) and a.health(first) == 50.25)
	var hits := PackedInt64Array([first, second, first, second, first])
	var amounts := PackedFloat64Array([0.125, 90.0, 20.0, 10.0, 1.0])
	assert(a.commit_prefix(hits, amounts) == 3)
	assert(row.health == 30.125 and a.health(second) == 10.0)
	assert(row.defense_mask == 3 and a.shell_at(first) == 70.0)
	a.set_shell(first, 0.0)
	row.shield_remaining = 5.25
	assert(row.defense_mask == 2 and a.shield_at(first) == 5.25)
	row.bind_vitals(b)
	assert(row.armor_shell_remaining == 0.0 and row.shield_remaining == 5.25)
	assert(not a.valid(first) and row.health == 30.125)
	var recycled: int = a.attach(70.0)
	assert(recycled != first and not a.set_health(first, 0.0) and not a.retire(first))
	assert(a.commit_prefix(hits, amounts) == 0 and a.health(recycled) == 70.0)
	assert(a.commit_prefix(PackedInt64Array([recycled]), amounts) == 0)
	assert(a.commit_prefix(PackedInt64Array([recycled]), PackedFloat64Array([NAN])) == 0)
	row.health = 0.125
	assert(b.health(row.vitals_handle) == 0.125)
	row.bind_vitals(null)
	assert(row.health == 0.125 and row.vitals_handle == 0 and row.defense_mask == 2 and row.shield_remaining == 5.25)
	assert(a.retire(second) and a.retire(recycled))
	for index in 4096:
		var id: int = a.attach(index + 1.0)
		assert(a.valid(id) and a.health(id) == index + 1.0 and not a.valid(first))
		assert(a.retire(id) and not a.retire(id))
	assert(a.capacity_growths() == 0)
	print("M4_NATIVE_VITALS_OK")


func _assert_damage_tags(svc: BuffService, actor: Node) -> void:
	var expected: Array[StringName] = []
	var counts := {}
	for buff in svc.get_active_buff_snapshots(actor):
		expected.append(buff.group_key)
		counts[buff.group_key] = buff.stacks
		for tag in buff.tags:
			if tag not in expected:
				expected.append(tag)
	var tags: Array[StringName] = []
	var stacks := {}
	svc.capture_damage_tags(actor.get_instance_id(), tags, stacks)
	assert(tags == expected and counts == stacks)


func _check_control_pool() -> void:
	var service := ControlService.new()
	var a := Node.new()
	var b := Node.new()
	var events := []
	var noop := func(_cap, _allowed): pass
	var first := func(_cap, allowed): events.append(["a", allowed])
	var second := func(_cap, allowed): events.append(["b", allowed])
	service.register_unit_target(a, noop, first)
	var row = service._registered_units[a.get_instance_id()]
	var observer := func(_actor, _cap, allowed):
		if not allowed:
			service.clear_target(a.get_instance_id())
			service.register_unit_target(b, noop, second)
	service.control_changed.connect(observer, CONNECT_ONE_SHOT)
	var stale := service.acquire(a, &"CanMove")
	assert(service._registered_units[b.get_instance_id()] == row)
	assert(events.is_empty())
	assert(service.is_allowed(b, &"CanMove"))
	var move := service.acquire(b, &"CanMove")
	var cast := service.acquire(b, &"CanCast")
	service.release(stale)
	assert(not service.is_allowed(b, &"CanMove"))
	service.release(move)
	assert(service.is_allowed(b, &"CanMove") and not service.is_allowed(b, &"CanCast"))
	service.release(cast)
	assert(row.used == 0 and service.control_pool_growths == 0)
	# Release reentry also needs the original consumer when allowed stays true.
	var blocker := service.acquire(b, &"CanMove")
	service.retire_idle_target(b.get_instance_id())
	assert(service._registered_units.has(b.get_instance_id()))
	var on_release := func(_actor, _cap, allowed):
		if allowed:
			service.clear_target(b.get_instance_id())
			service.register_unit_target(a, noop, first)
	service.control_changed.connect(on_release, CONNECT_ONE_SHOT)
	service.release(blocker)
	assert(events.back() == ["b", true])
	assert(service._registered_units[a.get_instance_id()] == row)
	service.retire_idle_target(a.get_instance_id())
	var handles := ControlService.MovementLocks.new()
	handles.ids.resize(1)
	handles.generations.resize(1)
	var stale_id := 0
	var stale_generation := 0
	for cycle in 4096:
		var current := b if cycle % 2 else a
		service.register_unit_target(current, noop, noop)
		assert(service._registered_units[current.get_instance_id()] == row)
		service.acquire_registered(current, handles, 0, ControlService.MOVE_CAPABILITY)
		if stale_id != 0:
			service.release_movement(stale_id, stale_generation)
		assert(not service.is_allowed(current, &"CanMove"))
		stale_id = handles.ids[0]
		stale_generation = handles.generations[0]
		service.clear_target(current.get_instance_id())
	assert(service._bank_top == service._bank.size() and service._free_top == service._flat_targets.size())
	assert(service.control_pool_growths == 0)
	service.clear_all()
	a.free()
	b.free()
	print("M4_CONTROL_POOL_OK")


func _check_spatial_pool() -> void:
	var index = ClassDB.instantiate(&"TDSpatialQuery")
	var poses = ClassDB.instantiate(&"TDEnemyPoses")
	index.reserve_bindings(32)
	# Hash collisions with wraparound. Replace in a full table without growth.
	for i in 32:
		index.bind_row(3 + 64 * i, poses, i, 1)
	for iteration in 128:
		for i in 32:
			var id := 3 + 64 * ((i * 13 + iteration) % 32)
			assert(index.has_binding(id))
			index.bind_row(id, poses, i, iteration + 2)
			assert(index.has_binding(id))
			index.unbind_row(id)
			index.unbind_row(id)
			assert(not index.has_binding(id))
		for i in 32:
			index.bind_row(3 + 64 * i, poses, i, iteration + 3)
	assert(index.binding_growths() == 0)
	index.bind_row(2, poses, 0, 1)
	assert(index.binding_growths() == 1)
	for i in 32:
		assert(index.has_binding(3 + 64 * i))
	var actors := [Node.new(), Node.new(), Node.new(), Node.new(), Node.new()]
	var order := {}
	for i in actors.size():
		order[actors[i].get_instance_id()] = [3, 1, 1, 4, 2][i]
	var hits := actors.duplicate()
	index.order_hits(hits, order)
	assert(hits == [actors[1], actors[2], actors[4], actors[0], actors[3]])
	for actor in actors:
		actor.free()
	print("M4_SPATIAL_POOL_OK")


func _run() -> void:
	var descriptor := "res://.godot/native-flight/flight_step.gdextension"
	if "--stage" in OS.get_cmdline_user_args():
		descriptor = descriptor.replace("native-flight/", "native-flight-stage/")
	GDExtensionManager.load_extension(ProjectSettings.globalize_path(descriptor))
	_check_vitals()
	if CombatRuntime.has(&"unit-pool"):
		_check_control_pool()
		_check_spatial_pool()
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
	if "--inline-move-lease" in OS.get_cmdline_user_args():
		var controls := svc.control_service
		var locks := ControlService.MovementLocks.new()
		locks.ids.resize(2)
		locks.generations.resize(2)
		controls.acquire_movement(actor, locks, 0)
		controls.acquire_movement(actor, locks, 1)
		var stale := locks.generations[0]
		assert(locks.ids[0] >= ControlService.INLINE_MOVE_BASE and locks.ids[1] < ControlService.INLINE_MOVE_BASE)
		controls.release_movement(locks.ids[0], stale)
		assert(not controls.is_allowed(actor, &"CanMove"))
		controls.acquire_movement(actor, locks, 0)
		controls.release_movement(locks.ids[1], locks.generations[1])
		controls.release_movement(locks.ids[0], stale)
		assert(not controls.is_allowed(actor, &"CanMove"))
		controls.release_movement(locks.ids[0], locks.generations[0])
		assert(controls.is_allowed(actor, &"CanMove"))
		print("M4_INLINE_MOVE_OK")
	var first := svc.acquire(buff, source, actor, {}, prepared)
	if CombatRuntime.has(&"native-buff-timeline"):
		assert(svc._timeline != null and svc.pending_timer_count() == 1)
	assert(svc._timed.by_lease.has(first.id) and svc._groups.is_empty())
	assert(svc.get_group_stacks(actor, buff.buff_id) == 1)
	assert(svc.get_active_buff_snapshots(actor)[0].remaining == 1.0)
	_assert_damage_tags(svc, actor)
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
	_assert_damage_tags(svc, actor)
	var other := RefCounted.new()
	var c := svc.acquire(buff, other, actor, {}, svc.prepare_source(other))
	_assert_damage_tags(svc, actor)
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
	var stack := BuffDefinition.new()
	stack.buff_id = &"stack"
	stack.tags = [&"poison", &"slow"]
	stack.stacking = CombatTypes.StackingPolicy.STACK
	stack.max_stacks = 3
	stack.duration = 2.0
	var second := stack.duplicate() as BuffDefinition
	second.buff_id = &"slow"
	second.tags = [&"poison", &"other"]
	svc.acquire(stack, source, actor)
	svc.acquire(stack, other, actor)
	svc.acquire(second, other, actor)
	assert(svc.get_group_stacks(actor, &"stack") == 2)
	_assert_damage_tags(svc, actor)
	var nested := Node.new()
	root.add_child(nested)
	svc.acquire(second, other, nested)
	svc.acquire(stack, source, nested)
	svc.acquire(stack, other, nested)
	var cleanup_order := []
	var nested_clear := func(unit, key, _group):
		cleanup_order.append([unit, key])
		if unit == actor and key == &"stack":
			svc.clear_target(nested.get_instance_id())
	svc.buff_removed.connect(nested_clear)
	svc.clear_target(actor.get_instance_id())
	svc.buff_removed.disconnect(nested_clear)
	assert(cleanup_order == [[actor, &"stack"], [nested, &"slow"], [nested, &"stack"], [actor, &"slow"]])
	assert(svc._key_top == 0 and svc._lid_top == 0 and svc._trigger_top == 0)
	assert(svc.active_lease_count() == 0)
	nested.free()
	print("M4_CLEANUP_REENTRY_OK")
	print("M4_DAMAGE_TAGS_OK")
	var dying := Node.new()
	root.add_child(dying)
	svc.control_service.register_unit_target(dying, noop, noop)
	svc.acquire(buff, source, dying, {}, prepared)
	dying.free()
	assert(svc.active_lease_count() == 0 and svc.pending_timer_count() == 0)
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
	assert(svc.active_lease_count() == 0 and svc.pending_timer_count() == 0)
	var order := []
	svc.buff_removed.connect(func(target, _id, _key): order.append(target))
	for unit in batch:
		svc.acquire(buff, source, unit, {}, prepared)
	svc.advance(1.0)
	assert(order == batch and svc.pending_timer_count() == 0)
	order.clear()
	var aura := BuffDefinition.new()
	aura.buff_id = &"m4_test_aura"
	aura.lifetime_mode = CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
	aura.stacking = CombatTypes.StackingPolicy.STACK
	aura.controls = [&"CanMove"]
	var sources := _attach_auras(svc, aura, batch)
	var updates := []
	var observe := func(unit, _buff_id, _group): updates.append(unit)
	svc.buff_updated.connect(observe)
	assert(not svc.notify_full_stack(aura, prepared, batch[0], batch[0].get_instance_id()))
	var capped := svc.acquire(aura, source, batch[0], {}, prepared)
	assert(not capped.is_valid() and updates == [batch[0]])
	assert(svc.notify_full_stack(aura, prepared, batch[0], batch[0].get_instance_id()))
	assert(updates == [batch[0], batch[0]] and svc.active_lease_count() == batch.size())
	svc.buff_updated.disconnect(observe)
	print("M4_CAPPED_AURA_OK")
	if CombatRuntime.cpu_closure:
		assert(svc._lifetimes.owners.size() == 2 and svc._lifetimes.by_lease.size() == batch.size())
		var outer_frame = svc._lifetimes.begin()
		outer_frame.expired.append(42)
		var inner_frame = svc._lifetimes.begin()
		assert(inner_frame.expired.is_empty() and outer_frame.expired == [42])
		svc._lifetimes.finish(inner_frame)
		svc._lifetimes.finish(outer_frame)
	else:
		assert(svc._stack_sources.size() == 1 and svc._source_present_lids.size() == 64)
	svc.advance(0.1)
	assert(order.is_empty())
	sources.clear()
	svc.advance(0.1)
	assert(order == batch and svc._stack_sources.is_empty() and svc._source_leases.is_empty())
	assert(svc._lifetimes.by_lease.is_empty() and svc._lifetimes.owners.is_empty())
	print("M4_SHARED_AURA_OK")
	for unit in batch:
		unit.free()
	assert(svc.active_lease_count() == 0 and svc.pending_timer_count() == 0)
	actor.free()
	if CombatRuntime.has(&"native-buff-timeline"):
		var queue: RefCounted = ClassDB.instantiate(&"TDBuffTimeline")
		var times := PackedFloat64Array([1.0, 1.0])
		assert(not queue.insert_stuns_shared(PackedInt64Array([1, 1]), times, 2, 5, 0.0, true, {}))
		assert(not queue.insert_stuns_shared(PackedInt64Array([1, 2]), PackedFloat64Array([1.0, NAN]), 2, 5, 0.0, true, {}))
		assert(queue.size() == 0)
		assert(queue.insert_stuns_shared(PackedInt64Array([1, 2]), times, 2, 5, 0.0, true, {}))
		assert(queue.size() == 2)
		queue.cancel(6, {})
		assert(queue.size() == 1)
		queue.cancel(5, {})
		assert(queue.size() == 0)
		var oracle := _timeline_trace(false)
		var candidate := _timeline_trace(true)
		var migrated := _timeline_trace(true, 127)
		assert(not oracle.is_empty() and candidate == oracle and migrated == oracle)
		print("M4_TIMELINE_PARITY_OK ", candidate.size())
	print("M3_STORES_OK")
	call_deferred("_finish_stores")


func _finish_stores() -> void:
	# Release the test's local native stores before the extension shuts down.
	await process_frame
	quit()


func _timeline_trace(native: bool, switch_at := 0) -> Array:
	var svc := BuffService.new()
	svc._use_native_timeline = false
	var source := RefCounted.new()
	var actor := Node.new()
	root.add_child(actor)
	var defs: Array[BuffDefinition] = []
	var log := []
	var handles := []
	for i in 256:
		if i == switch_at:
			svc._use_native_timeline = native
		var buff := BuffDefinition.new()
		buff.buff_id = StringName("timeline_%d" % i)
		buff.duration = 0.25 * (1 + i % 7)
		buff.expire_before_periodic_tick = i % 2 == 1
		buff.period = 0.25
		buff.periodic_effects.append(Resource.new())
		defs.append(buff)
		handles.append(svc.acquire(buff, source, actor))
	assert((svc._timeline != null) == native and svc.pending_timer_count() == 512)
	var periodic := func(_target, definition, _context):
		log.append(["tick", definition.buff_id])
		if definition == defs[0]:
			svc.release(handles[2])
			svc.acquire(defs[4], source, actor)
			var extra := BuffDefinition.new()
			extra.buff_id = &"reentrant"
			extra.duration = 0.25
			svc.acquire(extra, source, actor)
	var removed := func(_target, id, _group): log.append(["removed", id])
	svc.periodic_triggered.connect(periodic)
	svc.buff_removed.connect(removed)
	for i in range(9, 256, 3):
		svc.release(handles[i])
	for i in range(10, 256, 6):
		svc._schedule_expire(handles[i].id, svc._leases[handles[i].id], 0.125)
	for i in range(11, 256, 6):
		svc._schedule_expire(handles[i].id, svc._leases[handles[i].id], 2.0)
	for i in 20:
		svc.advance(0.125)
		log.append(["counts", svc.pending_timer_count(), svc.active_lease_count()])
	assert(["tick", &"timeline_0"] in log and ["tick", &"timeline_2"] not in log)
	assert(["tick", &"timeline_7"] not in log and ["removed", &"reentrant"] in log)
	assert(svc.active_lease_count() == 0 and svc.pending_timer_count() == 0)
	if native:
		assert(svc._timeline.event_growths() == 0)
	svc.periodic_triggered.disconnect(periodic)
	svc.buff_removed.disconnect(removed)
	svc.acquire(defs[0], source, actor)
	svc.clear_all()
	assert(svc.pending_timer_count() == 0)
	actor.free()
	return log


func _attach_auras(svc: BuffService, aura: BuffDefinition, batch: Array[Node]) -> Array:
	var owner := RefCounted.new()
	var other_source := RefCounted.new()
	var aura_source := svc.prepare_source(owner)
	for i in batch.size():
		var handle := svc.acquire(aura, owner if i % 2 == 0 else other_source, batch[i], {}, aura_source if i % 2 == 0 else null)
		assert(handle.is_valid())
	return [owner, other_source]
