extends SceneTree

# Exercise the actual compact query and target merge with the same Enemy
# facade used by the picking tests. Count every materialized candidate.
const COUNT := 1000
var _created := 0


class Tower extends Node3D:
	var attack_range := 20.
	var player_group := 0

	func _target_score(unit: Variant, first: bool) -> float:
		if first:
			return unit.remaining_path_distance()
		var v: Vector3 = unit.get_world_position() - global_position
		return Vector2(v.x, v.z).length_squared()

	func can_fire_at(unit: Variant) -> bool:
		return unit.player_group != player_group and unit.is_targetable()

	func _best_candidate(candidates: Array, first: bool) -> Variant:
		var best: Variant
		for unit in candidates:
			if can_fire_at(unit) and (not best or _target_score(unit, first) < _target_score(best, first)):
				best = unit
		return best


func _initialize() -> void:
	call_deferred("_run")


func _make_node(_handle: int, _spec: int) -> Node3D:
	_created += 1
	var node := Node3D.new()
	node.set_script(load("res://tests/m4_proxy_unit.gd"))
	return node


func _run() -> void:
	var index = load("res://System/unit_system/spatial_unit_index.gd").new()
	var world = ClassDB.instantiate(&"TDCombatWorld")
	var pool = load("res://System/unit_system/combat_proxy_pool.gd").new()
	root.add_child(pool)
	var tower := Tower.new()
	root.add_child(tower)
	var actor: Variant = _make_node(0, 1)
	actor.player_group = 1
	actor.position = Vector3(.5, 0, 0)
	actor.set_meta(&"_sim_order", 2)
	root.add_child(actor)
	_created = 0
	var ok := _test(index, world, pool, tower, actor)
	index.clear()
	pool.free()
	actor.free()
	tower.free()
	world.end_session()
	if ok:
		print("M4_WORLD_TARGETS_OK candidates=", COUNT, " proxies=", _created)
	else:
		push_error("Native/mixed targeting failed, proxies created " + str(_created))
	quit(0 if ok else 1)


func _test(index, world, pool, tower, actor) -> bool:
	var spec := PackedFloat64Array([100, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 9])
	var buffs := PackedFloat64Array([1, 0, 1, 0, 4, 1, 16, 0, 0, 0, 2, 0, 1, 0, 4, 1, 8, 0, 0, 0])
	if not world.start_session(174, COUNT) or not world.register_specs(1, spec, buffs, PackedFloat64Array()):
		return false
	if not world.set_path(PackedVector3Array([Vector3(-10,0,0), Vector3(90,0,0)]),
			PackedVector3Array([Vector3.UP, Vector3.UP]), PackedFloat32Array([0, 100])):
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
	progress.fill(11)
	lanes.resize(COUNT)
	progress[0] = 5
	progress[1] = 10
	progress[2] = 18
	progress[3] = 18
	lanes[1] = 5
	var handles: PackedInt64Array = world.spawn_batch(ids, 1, progress, lanes)
	for i in COUNT:
		if i == 1:
			index.register_unit(&"enemy", actor)
		if not index.register_handle(handles[i], COUNT + 1 - i):
			return false
	if index.register_handle(handles[0], 1) or index.has_any_in_radius(&"enemy", Vector3.ZERO, INF, true, 1):
		return false
	if not index.has_any_in_radius(&"enemy", Vector3.ZERO, .1, true, 0) or index.has_any_in_radius(&"enemy", Vector3.ZERO, .1, false, 0):
		return false
	var mixed: Array = index.query_radius_members(&"enemy", Vector3.ZERO, 9, true)
	if mixed.size() != COUNT + 1 or mixed.slice(0, 3) != [handles[0], actor, handles[1]]:
		return false
	var bucket: Array = index.query_radius_members(&"enemy", Vector3.ZERO, 9, true, [], false)
	if bucket.slice(0, 3) != [handles[0], handles[-1], handles[-2]] or bucket.slice(-4) != [handles[1], actor, handles[3], handles[2]]:
		return false
	if not _test_mixed_zone(index, world, handles, actor, bucket):
		return false
	var whole := []
	world.spatial_buckets(Vector3.ZERO, INF, true, [actor], true, whole)
	if whole.slice(0, 4) != [handles[0], actor, handles[1], handles[4]] or whole.slice(-2) != [handles[2], handles[3]]:
		return false
	if index.query_enemy_handles(Vector3.ZERO, 8, true, 4., 6.) != handles.slice(1,2) or index.handle_bounds(handles[1]).position.y != 5:
		return false
	if _created != 0:
		return false
	var first: Array = index.turret_targets(tower, 1, false, 1, [])
	if first.size() != 1 or pool.handle_of(first[0]) != handles[3] or _created != 1:
		return false
	world.submit_buff_batch(handles.slice(1, 2), 0, 1, 1.0)
	world.submit_buff_batch(handles.slice(3, 4), 0, 2, 1.0)
	var magical: Array = index.turret_targets(tower, 2, true, 1, [])
	if magical != [actor] or _created != 1:
		return false
	var nearest: Array = index.turret_targets(tower, 2, false, 1, [])
	if nearest.size() != 1 or pool.handle_of(nearest[0]) != handles[1] or _created != 2:
		return false
	var leaders: Array = index.turret_targets(tower, 1, false, 2, [])
	if leaders.size() != 2 or pool.handle_of(leaders[0]) != handles[2] or pool.handle_of(leaders[1]) != handles[-1]:
		return false
	var legacy: Array = index.turret_targets(tower, 0, false, 2, [])
	if legacy.size() != 2 or pool.handle_of(legacy[0]) != handles[0] or legacy[1] != actor or _created != 5:
		return false
	if index.first_skill_enemy(Vector3.ZERO, 2, 0, {"damage_category": 2}) != actor:
		return false
	var chain = load("res://System/combat/effects/thunder_chain_effect.gd").new().create_runtime(null)
	if chain == null or index.nearest_unhit_enemy(Vector3.ZERO, 8., 0, []) != actor:
		return false
	if index.nearest_unhit_enemy(Vector3(-5, 0, 0), 8., 0, [legacy[0]]) != actor:
		return false
	if index.nearest_unhit_enemy(Vector3(0, 5, 0), 8., 0, [actor]) != nearest[0]:
		return false
	# Equal-distance native candidates. Prefer registration,
	# not reverse simulation order, and do not allocate a single facade.
	if index.query_enemy_handles(Vector3.ZERO, 8, false, -INF, INF, 0, 1, 4, 2) != handles.slice(4, 6) or _created != 5:
		return false
	if index.first_bounce_enemy(Vector3.ZERO, 8, 0, actor.get_instance_id(), {-handles[0]: true}) != nearest[0]:
		return false
	if not _check_chain_references(chain, nearest[0], actor, handles[1]):
		return false
	world.sync_proxy_control(handles[2], 8)
	var blocked: PackedInt64Array = index.query_enemy_handles(Vector3.ZERO, 20., true, -INF, INF, 0, 1, 1, 1)
	if blocked != handles.slice(-1):
		return false
	var generation = ClassDB.instantiate(&"TDAuraRoster")
	var snapshot := []
	var center := Vector3(-5, 0, 0)
	var token: int = index.begin_mixed_zone(generation, center, .25, snapshot)
	if index.next_mixed_entry(generation, token, snapshot, 0, -INF, INF) != 0 or not generation.finish_mixed_scan(token).is_empty():
		return false
	if not index.unregister_handle(handles[0]) or world.retire_batch(handles.slice(0,1)) != 1:
		return false
	var fresh: PackedInt64Array = world.spawn_batch(PackedInt32Array([1]), 1, PackedFloat64Array([5]), PackedFloat64Array([0]))
	if index.register_handle(handles[0], 1) or not index.register_handle(fresh[0], 9999):
		return false
	token = index.begin_mixed_zone(generation, center, .25, snapshot)
	if snapshot != [fresh[0]] or index.next_mixed_entry(generation, token, snapshot, 0, -INF, INF) != 0:
		return false
	if generation.finish_mixed_scan(token) != [-handles[0]]:
		return false
	var final_members: Array = index.query_radius_members(&"enemy", Vector3.ZERO, 20)
	if final_members.size() != COUNT + 1 or final_members[0] != actor or final_members[-1] != fresh[0]:
		return false
	actor.position.x = 8.
	index.update_unit(&"enemy", actor)
	bucket = index.query_radius_members(&"enemy", Vector3.ZERO, 9, true, [], false)
	if bucket.slice(-6) != [handles[1], handles[-1], actor, handles[3], handles[2], fresh[0]]:
		return false
	# Occupy a fourth cell so this 2x2 neighborhood uses the narrow
	# X/Z traversal. The cell recreated last now comes first, and a
	# second query in one cell must not leak marks from the first.
	actor.position = Vector3(-12, 0, 9)
	index.update_unit(&"enemy", actor)
	bucket = index.query_radius_members(&"enemy", Vector3(-.5, 0, 0), 5.5, true, [], false)
	if bucket.size() != COUNT - 2 or bucket.slice(0, 2) != [fresh[0], handles[-2]] or bucket.slice(-2) != [handles[1], handles[-1]]:
		return false
	bucket = index.query_radius_members(&"enemy", Vector3(1, 0, 0), .25, true, [], false)
	if bucket.size() != COUNT - 4 or bucket.front() != handles[-2] or bucket.back() != handles[-1]:
		return false
	index.unregister_unit(&"enemy", actor)
	if not _test_rewind(index, world, nearest[0], handles[1]) or world.set_route_distance(handles[0], 70., 0., 0.):
		return false
	world.advance_motion(4.)
	bucket = index.query_radius_members(&"enemy", Vector3(10,0,0), 20, true, [], false)
	return bucket.size() == COUNT and bucket.has(fresh[0]) and not bucket.has(actor) and _created == 5


func _test_mixed_zone(index, world, handles, actor, expected) -> bool:
	var roster = ClassDB.instantiate(&"TDAuraRoster")
	var members := []
	var epoch: int = index.begin_mixed_zone(roster, Vector3.ZERO, 9, members)
	if not epoch or members != expected:
		return false
	for i in members.size():
		if index.next_mixed_entry(roster, epoch, members, i, 0., 5.) != i:
			return false
	if not roster.finish_mixed_scan(epoch).is_empty() or not roster.mixed_scan_valid(epoch):
		return false
	# No leases issued (all capped). They are still present on the next scan.
	epoch = index.begin_mixed_zone(roster, Vector3.ZERO, 9, members)
	if index.next_mixed_entry(roster, epoch, members, 0, 0., 0.) != members.size():
		return false
	if roster.finish_mixed_scan(epoch) != [-handles[1]]:
		return false
	epoch = index.begin_mixed_zone(roster, Vector3.ZERO, 9, members)
	var cursor: int = index.next_mixed_entry(roster, epoch, members, 0, 0., 5.)
	if cursor != members.size() - 4:
		return false
	# Enter callback sends the upcoming actor and handle above the cylinder.
	actor.position.y = 8.
	world.set_route_distance(handles[3], 18., 0., 6.)
	if index.next_mixed_entry(roster, epoch, members, cursor + 1, 0., 5.) != members.size():
		return false
	if roster.finish_mixed_scan(epoch) != [actor.get_instance_id(), -handles[3]]:
		return false
	actor.position.y = 0.
	world.set_route_distance(handles[3], 18., 0., 0.)
	var nested: int = index.begin_mixed_zone(roster, Vector3.ZERO, 9, members)
	if index.next_mixed_entry(roster, epoch, members, 0, 0., 5.) != -1 or not roster.finish_mixed_scan(epoch).is_empty():
		return false
	roster.clear()
	return not roster.mixed_scan_valid(nested) and _created == 0


func _check_chain_references(chain, target, actor, handle: int) -> bool:
	var reference = load("res://System/combat/unit_reference.gd")
	if reference.hit_key(target) != -handle or reference.hit_key(actor) != actor.get_instance_id() or reference.is_retained(target):
		return false
	var skill = load("res://System/skill_system/domain/Skill.gd").new()
	var cast = load("res://System/skill_system/domain/SkillContext.gd").new(skill, target, actor, Vector3.ZERO)
	var ctx = load("res://System/combat/execution_context.gd").create_for_cast(1, 1, actor, target)
	ctx.source_snapshot.skill = weakref(skill)
	ctx.source_snapshot.wave_count = 5
	ctx.source_snapshot.wave_interval = .2
	var ok: bool = reference.is_retained(target) and cast._target_ref == ctx.target_ref
	chain.start(ctx)
	cast.target = null
	ctx.target_ref = null
	ok = ok and reference.is_retained(target)
	chain.dispose()
	skill.free()
	return ok and not reference.is_retained(target)


func _test_rewind(index, world, proxy, handle: int) -> bool:
	# Reproduce two spells targeting across a cell boundary in one dispatch.
	var path = load("res://System/movement/baked_path_data.gd").new()
	path.points = PackedVector3Array([Vector3(-10, 0, 0), Vector3(90, 0, 0)])
	path.cum_lengths = PackedFloat32Array([0, 100])
	path.total_length = 100.
	proxy._mover.bind_world_route(proxy, world, handle, path)
	var ctx = load("res://System/combat/execution_context.gd").new()
	var effect = load("res://System/combat/effects/path_pull_effect.gd").new()
	effect.mode = 1 # PUSH_BACK
	effect.distance_m = 3.5
	effect.create_runtime(ctx)._apply_to_target(proxy, ctx)
	var pos := Vector3(-3.5, 5., 0.)
	if world.position_at(handle) != pos or proxy.global_position != pos or proxy.progress != 6.5:
		return false
	if index.query_radius_members(&"enemy", pos, .1, true, [], false) != [handle]:
		return false
	if index.query_enemy_handles(pos, .1, true) != PackedInt64Array([handle]) or not index.query_enemy_handles(Vector3.ZERO, .1, true).is_empty():
		return false
	effect.mode = 0 # PULL_TO_CENTER
	ctx.target_pos = Vector3(90, 0, 0)
	effect.create_runtime(ctx)._apply_to_target(proxy, ctx)
	if proxy.progress != 10. or proxy.progress_ratio != .1:
		return false
	proxy.progress_ratio = .02
	proxy.v_offset = .5
	proxy.h_offset = 2.
	if world.position_at(handle) != Vector3(-8, 2.5, 0):
		return false
	proxy.progress = 10.
	proxy.h_offset = 5.
	proxy.v_offset = 0.
	return world.position_at(handle) == Vector3(0, 5, 0)
