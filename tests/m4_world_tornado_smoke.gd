extends SceneTree

# A cast freezes eligibility at each epoch but rechecks lifetime per wave.
# Run the live spatial index and proxy pool with ordered damage / VFX sinks.
const COUNT := 24


func _initialize() -> void:
	call_deferred("_run")


func _make_node(_handle: int, _spec: int) -> Node3D:
	var node := Node3D.new()
	node.set_script(load("res://tests/m4_proxy_unit.gd"))
	return node


func _run() -> void:
	var util: Variant = root.get_node("SystemUtil")
	var sos: Variant = root.get_node("SOS")
	var sinks = load("res://tests/m4_tornado_sinks.gd")
	util.damage_system = sinks.Damage.new()
	util.vfx_system = sinks.Visuals.new()
	util.skill_system = load("res://System/skill_system/SkillSystem.gd").new()
	util.unit_system = load("res://System/unit_system/UnitSystem.gd").new()
	sos.main = load("res://main.gd").new()
	sos.main.player_controller = load("res://Player/player_controller.gd").new()
	sos.main.player_controller.player_group_idx = 0
	var caster: Variant = _make_node(0, 1)
	caster.player_group = 0
	root.add_child(caster)
	var actor: Variant = _make_node(0, 1)
	actor.player_group = 1
	root.add_child(actor)
	var skill = load("res://System/skill_system/domain/Skill.gd").new()
	skill.range = 10
	skill.wave = 2
	skill.epoch = 2
	skill.start_time = 0.
	skill.end_time = 0.
	skill.internal_time = .25
	var ctx = load("res://System/combat/execution_context.gd").create_for_cast(1, 1, caster)
	ctx.source_snapshot.skill = weakref(skill)
	var ok := true
	for batch in [true, false]:
		var pool = load("res://System/unit_system/combat_proxy_pool.gd").new()
		root.add_child(pool)
		var world = ClassDB.instantiate(&"TDCombatWorld")
		var runtime = load("res://System/combat/effects/tornado_fox_i_effect.gd").new().create_runtime(ctx)
		runtime._batch = batch
		ok = await _test(world, pool, util, actor, runtime, ctx)
		runtime.dispose()
		util.skill_system.spatial_index.clear()
		pool.free()
		world.end_session()
		if not ok:
			push_error("Tornado snapshot failed, batch=%s hits=%s" % [batch, util.damage_system.hits])
			break
	for node in [skill, actor, caster, sos.main.player_controller, sos.main, util.unit_system,
			util.skill_system, util.damage_system, util.vfx_system]:
		node.free()
	sos.main = null
	if ok:
		print("M4_WORLD_TORNADO_OK ordered_hits=90 epochs=2 vfx=12 modes=2 delayed=5")
	quit(0 if ok else 1)


func _test(world, pool, util, actor, runtime, ctx) -> bool:
	var index = util.skill_system.spatial_index
	var damage = util.damage_system
	damage.hits.clear()
	damage.batches = 0
	damage.raw_handles = 0
	util.vfx_system.recycled = 0
	var spec := PackedFloat64Array([100, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 9])
	if not world.start_session(1, COUNT) or not world.register_specs(1, spec, PackedFloat64Array(), PackedFloat64Array()):
		return false
	if not world.set_path(PackedVector3Array([Vector3.ZERO, Vector3.RIGHT * 100]),
			PackedVector3Array([Vector3.BACK, Vector3.BACK]), PackedFloat32Array([0, 100])):
		return false
	var boxes: Array[AABB] = [AABB(Vector3(-1, 0, -1), Vector3(2, 3, 2))]
	if not pool.configure(world, _make_node, Callable(), boxes, Vector2(0, 6), 1) or not index.bind_world(world, pool):
		return false
	var ids := PackedInt32Array()
	var progress := PackedFloat64Array()
	var lanes := PackedFloat64Array()
	ids.resize(COUNT)
	ids.fill(1)
	progress.resize(COUNT)
	progress.fill(3.)
	progress[22] = 40.
	lanes.resize(COUNT)
	var handles: PackedInt64Array = world.spawn_batch(ids, 1, progress, lanes)
	var expected := []
	var members := []
	for i in COUNT:
		if i == 1:
			index.register_unit(&"enemy", actor)
			expected.append(actor.get_instance_id())
			members.append(actor)
		if not index.register_handle(handles[i], i + 1):
			return false
		if i < 22:
			expected.append(-handles[i])
			members.append(handles[i])
	world.sync_proxy_control(handles[23], 8)
	runtime.start(ctx)
	if runtime._active_groups.size() != 1 or runtime._active_groups[0].units != members:
		return false
	await process_frame
	await process_frame
	if pool.metrics().created != 11 or pool.metrics().active != 11:
		return false
	# Out-of-range and untargetable changes must not perturb a captured cohort.
	world.set_route_distance(handles[5], 50., 0., 0.)
	world.sync_proxy_control(handles[6], 8)
	world.set_route_distance(handles[22], 3., 0., 0.)
	world.sync_proxy_control(handles[23], 0)
	# A new, overlapping epoch fires first. It captures the new eligibility
	# while the older epoch keeps its original registration-ordered members.
	var newer := expected.duplicate()
	newer.erase(-handles[5])
	newer.erase(-handles[6])
	newer.append(-handles[22])
	newer.append(-handles[23])
	runtime.advance(.25)
	if damage.hits != newer + expected:
		return false
	await process_frame
	await process_frame
	if pool.metrics().active != 11:
		return false
	# The newly born occupant of the same slot is absent from wave two.
	if not index.unregister_handle(handles[18]) or world.retire_batch(handles.slice(18, 19)) != 1:
		return false
	var fresh: PackedInt64Array = world.spawn_batch(ids.slice(0, 1), 1, progress.slice(0, 1), lanes.slice(0, 1))
	if fresh[0] == handles[18] or not index.register_handle(fresh[0], 100):
		return false
	expected.erase(-handles[18])
	newer.erase(-handles[18])
	damage.hits.clear()
	runtime.advance(.25)
	await process_frame
	await process_frame
	var ok: bool = damage.hits == newer + expected and damage.batches == (4 if runtime._batch else 0) \
		and damage.raw_handles == (88 if runtime._batch else 0) \
		and util.vfx_system.recycled == 12 and pool.metrics().active == 0 \
		and not actor.has_meta(&"_active_funnel_tornado") and runtime._active_groups.is_empty()
	if ok and runtime._batch:
		return await _test_delayed(index, pool, ctx, handles)
	return ok


func _test_delayed(index, pool, ctx, handles) -> bool:
	# Independent consumers must each keep the selected, unbuffed target
	# alive after the query's temporary borrow ends, then release it.
	var before: int = pool.metrics().created
	var caster = ctx.get_source()
	var skill = ctx.get_snapshot_node("skill")
	var lock = load("res://System/combat/effects/time_lock_effect.gd")
	var phantom = lock._TimeLockPhantomZone.new(lock.new(), ctx, caster, index.resolve_member(handles[0]))
	var slash = load("res://System/combat/effects/omnislash_effect.gd")
	var zone = slash._OmnislashZone.new(slash.new(), ctx, caster, index.resolve_member(handles[1]))
	var casts = load("res://System/skill_system/domain/SkillContext.gd")
	var echo = casts.new(skill, index.resolve_member(handles[2]), caster, Vector3.ZERO).snapshot()
	var cast = load("res://System/combat/execution_context.gd").create_for_cast(1, 2, caster, index.resolve_member(handles[3]))

	var moon = load("res://System/combat/effects/moon_starfall_effect.gd").new()
	moon.radius = 10.
	var strike = moon.create_runtime(ctx)
	var roster: Array = index.query_radius_members(&"enemy", Vector3.ZERO, moon.radius, true)
	var rng := RandomNumberGenerator.new()
	# Select a fifth, distinct handle. The other four were picked above.
	var pick := 0
	for fixed_seed in range(101, 111):
		rng.seed = fixed_seed
		pick = rng.randi_range(0, roster.size() - 1)
		if pick >= 5:
			break
	if pick < 5:
		return false
	strike._rng.seed = rng.seed
	strike.start(ctx)
	strike._try_spawn_random_strike()
	rng.randf_range(-5., -3.2)
	rng.randf_range(15.5, 17.5)
	rng.randf_range(-2.6, 1.4)
	await process_frame
	await process_frame
	var ok: bool = pool.metrics().created - before == 5 and pool.metrics().active == 5 and strike._rng.state == rng.state \
		and pool.handle_of(phantom._target_ref.get_ref()) == handles[0] \
		and pool.handle_of(zone._next_target_ref.get_ref()) == handles[1] \
		and pool.handle_of(echo.target) == handles[2] and pool.handle_of(cast.get_target()) == handles[3] \
		and pool.handle_of(strike._active_strikes[0].target_ref.get_ref()) == roster[pick]
	strike.dispose()
	phantom = null
	zone = null
	echo = null
	cast = null
	await process_frame
	await process_frame
	return ok and pool.metrics().active == 0
