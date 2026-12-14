extends SceneTree

# A thousand candidates, one actor interleaved with equally close handles,
# reverse simulation order and many broad-phase false positives.
const COUNT := 1000
var world
var index
var pool
var actor
var caster
var ctx
var handles: PackedInt64Array
var hits: Array = []
var move_on_hit := false


class Battle extends RefCounted:
	var rng := RandomNumberGenerator.new()


func _initialize() -> void:
	call_deferred("_run")


func _make_node(_handle: int, _spec: int) -> Node3D:
	var unit := Node3D.new()
	unit.set_script(load("res://tests/m4_planar_unit.gd"))
	unit.set(&"record", _record)
	return unit


func _record(unit: Node) -> void:
	hits.append(load("res://System/combat/unit_reference.gd").hit_key(unit))
	if move_on_hit:
		move_on_hit = false
		world.set_route_distance(handles[3], 8., 0., 0.)


func _run() -> void:
	var util: Variant = root.get_node("SystemUtil")
	var skills = load("res://System/skill_system/SkillSystem.gd")
	util.skill_system = skills.new()
	index = util.skill_system.spatial_index
	pool = load("res://System/unit_system/combat_proxy_pool.gd").new()
	root.add_child(pool)
	world = ClassDB.instantiate(&"TDCombatWorld")
	actor = _make_node(0, 1)
	actor.player_group = 1
	actor.position = Vector3(2, 0, 0)
	root.add_child(actor)
	caster = _make_node(0, 1)
	caster.player_group = 0
	caster.attack_value = 10.
	root.add_child(caster)
	ctx = load("res://System/combat/execution_context.gd").create_for_cast(1, 1, caster, actor)
	var failure := ""
	if not _setup():
		failure = "setup"
	elif not _sweeps():
		failure = "sweep order or duplicate"
	elif not _random():
		failure = "random order or consumption"
	elif not _fork():
		failure = "fork order"
	elif not _nearest():
		failure = "nearest tie or exclusion"
	elif not await _arc_lifetime():
		failure = "arc endpoint lifetime"
	var created: int = pool.metrics().created
	if failure.is_empty() and created > 7:
		failure = "materialized rejected candidate"
	await process_frame
	await process_frame
	if failure.is_empty() and pool.metrics().active > 0:
		failure = "lingering proxy"
	if failure.is_empty():
		print("M4_WORLD_PLANAR_OK candidates=", COUNT + 1, " proxies=", created)
	else:
		push_error("%s hits=%s proxies=%s" % [failure, hits.slice(0, 12), created])
	index.clear()
	pool.free()
	world.end_session()
	actor.free()
	caster.free()
	util.skill_system.free()
	quit(0 if failure.is_empty() else 1)


func _arc_lifetime() -> bool:
	var arc = load("res://VFX/lightning_arc/LightningArcVFX.gd").new()
	arc.dynamic_light = false
	root.add_child(arc)
	arc.set_process(false)
	var source = index.resolve_member(handles[0])
	var fork = index.resolve_member(handles[1])
	var target = index.resolve_member(handles[2])
	arc.set_targets(source, [fork, target, actor])
	world.set_route_distance(handles[1], 6., 0., 0.)
	await process_frame
	await process_frame
	arc._refresh_unit_endpoints()
	var ok: bool = pool.metrics().active == 3 and arc._target_entries[0].last_world.x == 6.
	arc.set_line_by_unit(caster, target)
	await process_frame
	await process_frame
	ok = ok and pool.metrics().active == 1
	arc.set_line(Vector3.ZERO, Vector3.RIGHT)
	ok = ok and arc._proxy_tokens.is_empty()
	arc.set_line_by_unit(caster, target)
	arc.reset_for_pool()
	ok = ok and arc._proxy_tokens.is_empty() and arc._target_entries.is_empty()
	arc.free()
	return ok


func _setup() -> bool:
	var spec := PackedFloat64Array([100, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 9])
	if not world.start_session(173, COUNT) or not world.register_specs(1, spec, PackedFloat64Array(), PackedFloat64Array()):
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
	progress.fill(1.)
	lanes.resize(COUNT)
	lanes.fill(2.4)
	for i in 4:
		progress[i] = [2., 2., 3., 4.][i]
		lanes[i] = 0.
	handles = world.spawn_batch(ids, 1, progress, lanes)
	for i in COUNT:
		if i == 1:
			index.register_unit(&"enemy", actor)
		if not index.register_handle(handles[i], COUNT - i):
			return false
	return true


func _sweeps() -> bool:
	var ring = load("res://System/combat/effects/plasma_field_effect.gd").new()
	ring.ring_thickness = .2
	var pulse = ring.create_runtime(ctx)
	pulse.start(ctx)
	move_on_hit = true
	pulse._check_ring_hits(Vector3.ZERO, 3., 4., true)
	if hits != [-handles[2]] or pool.metrics().created != 1:
		return false
	world.set_route_distance(handles[3], 4., 0., 0.)
	pulse._check_ring_hits(Vector3.ZERO, 3., 4., true)
	pulse._check_ring_hits(Vector3.ZERO, 3., 4., true)
	pulse._check_ring_hits(Vector3.ZERO, 4., 3., false)
	pulse.dispose()
	if hits != [-handles[2], -handles[3], -handles[2], -handles[3]]:
		return false
	var line := [-handles[0], actor.get_instance_id(), -handles[1], -handles[2], -handles[3]]
	hits.clear()
	var wave = load("res://System/combat/effects/magnus_shockwave_effect.gd").new()
	wave.wave_width = .2
	var shock = wave.create_runtime(ctx)
	shock.start(ctx)
	shock._check_line_hits(1., 4.)
	shock._check_line_hits(1., 4.)
	shock.dispose()
	if hits != line:
		return false
	hits.clear()
	var impale = load("res://System/combat/effects/impale_line_effect.gd").new()
	impale.line_width = .2
	impale.knockup_height = 0.
	var spikes = impale.create_runtime(ctx)
	spikes.start(ctx)
	spikes._sweep_corridor(1., 4.)
	spikes._sweep_corridor(1., 4.)
	spikes.dispose()
	if hits != line:
		return false
	hits.clear()
	var fan = load("res://System/combat/effects/fan_cleave_effect.gd").new()
	fan.cone_angle_deg = 20.
	fan.create_runtime(ctx).start(ctx)
	return hits == [-handles[0], -handles[1], -handles[2], -handles[3]] and pool.metrics().created == 4


func _random() -> bool:
	hits.clear()
	var battle := Battle.new()
	ctx.params.battle_context = battle
	var oracle := RandomNumberGenerator.new()
	oracle.seed = 887
	battle.rng.seed = oracle.seed
	# Keep the exact trigger roll and full Fisher-Yates shuffle. An
	# untargetable row is omitted here but remains eligible for storms.
	world.sync_proxy_control(handles[0], 8)
	oracle.randf()
	var shuffled := Array(handles.slice(1))
	for i in range(shuffled.size() - 1, 0, -1):
		var pick := oracle.randi_range(0, i)
		var temp: int = shuffled[i]
		shuffled[i] = shuffled[pick]
		shuffled[pick] = temp
	var custom = load("res://System/combat/effects/custom_formula_random_strike_effect.gd").new()
	custom.trigger_chance = 1.
	custom.flat_damage = 10.
	custom.create_runtime(ctx).start(ctx)
	if hits != [-shuffled[0], -shuffled[1]] or battle.rng.state != oracle.state:
		return false
	hits.clear()
	var storm = load("res://System/combat/effects/eye_of_the_storm_effect.gd").new().create_runtime(ctx)
	storm._source = caster
	var combat_rng = load("res://System/combat/combat_rng.gd")
	combat_rng.current = battle.rng
	var ordered := Array(handles)
	ordered.insert(1, actor)
	var member: Variant = ordered[oracle.randi_range(0, ordered.size() - 1)]
	storm._strike_target(false, 1.)
	combat_rng.current = null
	world.sync_proxy_control(handles[0], 0)
	return hits == [-member if member is int else actor.get_instance_id()] and battle.rng.state == oracle.state


func _fork() -> bool:
	var fork = load("res://System/combat/effects/forked_lightning_effect.gd")
	var primary = index.resolve_member(handles[0])
	var members: Array = index.targetable_enemy_members(Vector3.ZERO, 9., 0)
	var selected: Array = fork._ForkedLightningRuntime.select_fork_targets(caster, primary, members, 4, 30., index)
	var reference: Array = fork.select_fork_targets(caster, primary,
		[primary, actor, index.resolve_member(handles[1]), index.resolve_member(handles[2]), index.resolve_member(handles[3])], 4, 30.)
	return selected == reference and selected.count(primary) == 1


func _nearest() -> bool:
	var h0 = index.resolve_member(handles[0])
	world.sync_proxy_control(handles[0], 8)
	hits.clear()
	var battle := Battle.new()
	var combat_rng = load("res://System/combat/combat_rng.gd")
	combat_rng.current = battle.rng
	var state: int = battle.rng.state
	var storm = load("res://System/combat/effects/eye_of_the_storm_effect.gd").new().create_runtime(ctx)
	storm._source = caster
	storm._strike_target(true, 1.)
	combat_rng.current = null
	if hits != [-handles[0]] or state != battle.rng.state:
		return false
	var echo = load("res://System/combat/effects/multicast_effect.gd")
	if echo._MulticastRepeatZone._find_nearest_enemy(Vector3.ZERO, 9., caster) != h0:
		return false
	var slash = load("res://System/combat/effects/omnislash_effect.gd")
	if slash._OmnislashZone._find_next_target(Vector3.ZERO, 9., h0, caster) != actor:
		return false
	var extra = load("res://System/combat/effects/extra_attack_effect.gd").new().create_runtime(ctx)
	caster.attack_range = 9.
	if extra._pick_enemy_for_attacker(caster, h0) != actor:
		return false
	var last = index.resolve_member(handles[3])
	return index.nearest_planar_enemy(Vector3(4,0,0), .1, 0, last, true) == last \
		and index.nearest_planar_enemy(Vector3(4,0,0), .1, 0, last) == null \
		and index.nearest_planar_enemy(Vector3.ZERO, 9., 1) == null
