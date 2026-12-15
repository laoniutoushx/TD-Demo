extends SceneTree
## Deterministic, renderer-independent World load. Do not use for FPS certification.
const COUNT := 1000
const STEPS := 600
const DT := 1.0 / 60.0
const BURST := 90
const LIFE := 10000.0
var _ids := PackedInt32Array()
var _offset := PackedFloat64Array()
var _progress := PackedFloat64Array()
var _centers := PackedVector3Array()
var _events := []
var _world: Variant
var _rng := RandomNumberGenerator.new()
var _next_target := 0
var _kill: RefCounted


func _damage(category: int, base: float) -> RefCounted:
	var cmd: RefCounted = ClassDB.instantiate(&"TDDamageCommand")
	cmd.category = category
	cmd.base = base
	cmd.armor_floor = 0.15
	return cmd


func _initialize() -> void:
	if not OS.is_debug_build():
		printerr("This contract uses GDScript assertions. Run it with the development executable.")
		quit(2)
		return
	var folder := "native-flight-stage" if "--stage" in OS.get_cmdline_user_args() else "native-flight"
	var desc := ProjectSettings.globalize_path("res://.godot/%s/flight_step.gdextension" % folder)
	if not GDExtensionManager.is_extension_loaded(desc):
		GDExtensionManager.load_extension(desc)
	if not ClassDB.class_exists(&"TDCombatWorld"):
		push_error("Missing TDCombatWorld")
		quit(2)
		return
	_kill = _damage(3, 20000)
	call_deferred("_run")


func _open(id: int) -> Variant:
	var w: Variant = ClassDB.instantiate(&"TDCombatWorld")
	assert(ClassDB.get_parent_class(&"TDCombatWorld") == &"RefCounted")
	assert(not w.has_method(&"apply_damage_span"))
	assert(w.start_session(id, COUNT + 32))
	var enemy := PackedFloat64Array([LIFE, 0, 1, 10, .25, 30, 20, 0, 0, 0, .1, .25, .1, 0, 1, 1, 1, 0, 1, 8])
	var modifiers := PackedFloat64Array([1, 2, .5, 0, 24, 0, 5, 0])
	# Timed slow, stun, presence aura and an explicitly script-only definition.
	var buffs := PackedFloat64Array([1, 0, .1, 0, 2, 1, 0, 64, 0, 1,
		2, 0, .05, 0, 4, 1, 32, 0, 0, 0, 3, 1, 0, 0, 2, 1, 0, 0, 1, 1,
		4, 2, 0, 0, 4, 1, 0, 16, 2, 0, 5, 0, .05, 0, 0, 1, 32, 0, 0, 0, 6, 0, .25, 0, 3, 1, 0, 64, 0, 1])
	assert(not w.register_specs(2, enemy, buffs, modifiers))
	assert(w.register_specs(1, enemy, buffs, modifiers))
	assert(not w.supports_buff(4))
	assert(w.set_path(PackedVector3Array([Vector3.ZERO, Vector3.BACK*40, Vector3.BACK*100]),
		PackedVector3Array([Vector3.RIGHT, Vector3.RIGHT, Vector3.RIGHT]), PackedFloat32Array([0, 40, 100])))
	return w


func _record(h: int, serial: int, _hp: float, _shell: float, _shield: float, _critical: bool, _broken: bool, killed: bool, _outcome: int) -> void:
	_events.append([h, serial, killed])
	if killed:
		assert(not _world.alive(h))
		assert(not _world.query_radius(Vector3.ZERO, 100, true).has(h))
		if _next_target:
			var child := _next_target
			_next_target = 0
			_world.submit_damage_batch(PackedInt64Array([child]), _kill, _rng, _record)


func _contracts() -> void:
	_world = _open(1)
	var ids := PackedInt32Array([1,1,1])
	var offsets := PackedFloat64Array([0,0,0])
	var handles: PackedInt64Array = _world.spawn_batch(ids, 1, PackedFloat64Array([1,2,3]), offsets)
	assert(handles.size() == 3 and _world.query_radius(Vector3.BACK*2,1,true) == handles)
	var first := handles[0]
	var middle := handles[1]
	var last := handles[2]
	var other: Variant = _open(2)
	var peers: PackedInt64Array = other.spawn_batch(ids, 1, offsets, offsets)
	assert(not other.valid(first) and not _world.valid(peers[0]))
	other.end_session()
	assert(not other.valid(peers[0]) and other.attach(1) == 0)
	var one := PackedInt64Array([middle])
	var slow: PackedInt64Array = _world.submit_buff_batch(one, first, 1, -1)
	assert(slow[0] > 0 and _world.speed_at(middle) == .5)
	var stop: PackedInt64Array = _world.submit_buff_batch(one, first, 2, .05)
	var stop2: PackedInt64Array = _world.submit_buff_batch(one, first, 2, .075)
	_world.advance_motion(DT)
	assert(_world.position_at(middle).z == 2)
	_world.advance_status(.05)
	assert(_world.control_mask(middle) == 32 and not _world.release_buff(stop[0]))
	_world.advance_status(.025)
	assert(_world.control_mask(middle) == 0 and not _world.release_buff(stop2[0]))
	_world.advance_status(.025)
	assert(_world.speed_at(middle) == 1 and not _world.release_buff(slow[0]))
	var expired: int = _world.metrics().expirations
	_world.advance_status(0.1)
	assert(expired == 3 and _world.metrics().expirations == expired)
	assert(_world.reconcile_aura(first,3,1.3,-1,1))
	assert(_world.reconcile_aura(first,3,1.3,-1,1))
	assert(_world.active_lease_count() == 2 and _world.metrics().zone_stay == 2)
	assert(_world.armor_at(middle) == 15 and _world.armor_at(last) == 10)
	_world.remove_aura(first,3)
	assert(_world.active_lease_count() == 0 and _world.armor_at(middle) == 10)
	var aura: PackedInt64Array = _world.submit_buff_batch(one, first, 3, -1)
	assert(aura[0] > 0 and _world.armor_at(middle) == 15)
	var hit := _damage(2, 100)
	var invalid := _damage(2, 100)
	invalid.crit_chance = .7
	invalid.elite_multiplier = NAN
	var initial_rng := _rng.state
	var snapshot = _world.snapshot(middle)
	assert(_world.submit_damage_batch(one, invalid, _rng, _record) == -1)
	assert(_rng.state == initial_rng and _events.is_empty() and _world.snapshot(middle) == snapshot)
	assert(_world.submit_damage_batch(one, hit,_rng,Callable()) == 1)
	assert(_world.health(middle) == LIFE - 25 and _world.shell_at(middle) == 0)
	var pure := _damage(3, 0)
	pure.percent = .01
	assert(_world.submit_damage_batch(one,pure,_rng,Callable()) == 1 and _world.health(middle) == LIFE - 115)
	_world.set_view(first, true)
	_world.bind_observers(first, 91, 8, true, true)
	assert(_world.observer_mask(first) == 8)
	_world.set_view(first, false)
	_next_target = last
	assert(_world.submit_damage_batch(handles, _kill, _rng, _record) == 2)
	assert(_events == [[first,3,true],[last,4,true],[middle,5,true]])
	assert(not _world.release_buff(aura[0]))
	assert(_world.drain_deaths() == PackedInt64Array([first,last,middle]))
	assert(_world.retire_batch(handles) == 3 and _world.retire_batch(handles) == 0)
	var fresh: PackedInt64Array = _world.spawn_batch(ids,1,offsets,offsets)
	assert(fresh != handles and not _world.valid(first))
	for h in fresh:
		assert(_world.observer_mask(h) == -1)
	var saved := _rng.state
	hit.crit_chance = 0.5
	assert(_world.submit_damage_batch(handles,hit,_rng,Callable()) == 0 and _rng.state == saved)
	var comparison := RandomNumberGenerator.new()
	comparison.state = saved
	var rolled := comparison.randf()
	assert(_world.submit_damage_batch(PackedInt64Array([fresh[0]]),hit,_rng,Callable()) == 1)
	assert(_rng.state == comparison.state and rolled >= 0.0)
	assert(_world.metrics().growths == 0 and _world.metrics().reused == 3)
	_world.end_session()
	print("M4_WORLD_CONTRACTS_OK")


func _impact_contract() -> void:
	var w: Variant = _open(8)
	var hs: PackedInt64Array = w.spawn_batch(PackedInt32Array([1]), 1, PackedFloat64Array([2]), PackedFloat64Array([0]))
	var h := hs[0]
	var view := Node.new()
	view.add_user_signal(&"health_changed")
	view.add_user_signal(&"hud_state_changed")
	root.add_child(view)
	var tid := view.get_instance_id()
	w.set_view(h, true)
	var callbacks := []
	w.bind_observers(h, tid, 0, false, false)
	assert(w.bind_view_inputs(h, 8, tid, callbacks, {}, {}))
	var token: int = w.submit_buff_batch(hs, 31, 6, .25, true)[0]
	assert(token and w.bind_ordered_lease(token, 31, 201))
	var leases := {31: {"ordered_token": token, "target_id": tid, "source_key": 201,
		"duration": .25, "expires_at": .25, "expire_gen": 1}}
	var timeline: Variant = ClassDB.instantiate(&"TDBuffTimeline")
	assert(timeline.schedule(.25, 31, 1, true, leases))
	var request: Variant = ClassDB.instantiate(&"TDImpactRefreshRequest")
	var result: Variant = ClassDB.instantiate(&"TDImpactRefreshResult")
	w.advance_status(.125)
	request.begin(8, 201, 6, .25, .125)
	request.append_target(h, tid, 31, token)
	request.append_target(h, tid, 31, token)
	request.append_target(h, tid, 31, token + 1)
	callbacks.append(true)
	assert(w.refresh_impact_span(request, result, timeline, leases) == 0)
	assert(leases[31].expire_gen == 1)
	callbacks.clear()
	assert(w.refresh_impact_span(request, result, timeline, leases) == 2)
	assert(result.blocked_at() == 2 and result.blocked_reason() == &"lease")
	assert(result.generation(1) == 2 and result.deadline(0) == .375 and timeline.size() == 1)
	w.set_view(h, false)
	w.set_view(h, true)
	assert(w.refresh_impact_span(request, result, timeline, leases) == 0)
	assert(leases[31].expire_gen == 2)
	view.free()
	w.end_session()
	print("M4_IMPACT_OK")


func _ordered_expiry_contract() -> void:
	var w: Variant = _open(7)
	var hs: PackedInt64Array = w.spawn_batch(PackedInt32Array([1]), 1, PackedFloat64Array([2]), PackedFloat64Array([0]))
	var first: PackedInt64Array = w.submit_buff_batch(hs, 0, 5, 0.05, true)
	assert(first[0] and w.ordered_lease_count() == 1)
	assert(w.bind_ordered_lease(first[0], 31, 201))
	assert(not w.bind_ordered_lease(first[0], 31, 202))
	assert(w.bind_ordered_lease(first[0], 32, 202))
	assert(w.bind_ordered_lease(first[0], 33, 203))
	assert(w.remove_ordered_owner(first[0], 33) == 31)
	assert(w.remove_ordered_owner(first[0], 33) == -1)
	assert(w.remove_ordered_owner(first[0], 31) == 32)
	assert(w.ordered_lease_id(first[0]) == 32 and w.metrics().standalone_deadlines == 0)
	w.advance_status(0.05)
	# Numeric state must survive until the ordered expiry effect has run.
	assert(w.control_mask(hs[0]) == 32 and w.metrics().expirations == 0)
	assert(w.renew_ordered_buff(first[0], 0.2))
	w.advance_status(0.05)
	assert(w.release_ordered_buff(first[0], false))
	assert(w.metrics().expirations == 0 and w.control_mask(hs[0]) == 0)
	var second: PackedInt64Array = w.submit_buff_batch(hs, 0, 5, 0.05, true)
	assert(second[0] != first[0] and not w.renew_ordered_buff(first[0], 1.0))
	assert(w.ordered_lease_id(first[0]) == 0 and not w.bind_ordered_lease(first[0], 33, 203))
	w.advance_status(0.1)
	assert(w.release_ordered_buff(second[0], true))
	assert(w.metrics().expirations == 1 and w.ordered_lease_count() == 0)
	assert(not w.release_ordered_buff(second[0], true))
	w.end_session()
	print("M4_ORDERED_EXPIRY_OK")


func _hud_projection_contract() -> void:
	var w: Variant = _open(6)
	var hs: PackedInt64Array = w.spawn_batch(PackedInt32Array([1]), 1, PackedFloat64Array([2]), PackedFloat64Array([0]))
	var inventory: Dictionary = load("res://tests/m4_render_inventory.gd").new().capture(root)
	assert(inventory.nodes > 0)
	var bars: Variant = ClassDB.instantiate(&"TDHudGeometry")
	var cam := Camera3D.new()
	root.add_child(cam)
	cam.position = Vector3(3, 9, 19)
	cam.look_at(Vector3.ZERO)
	cam.h_offset = 0.35
	cam.v_offset = -0.25
	var anchors := PackedFloat32Array([1.75])
	for mode in [Camera3D.PROJECTION_PERSPECTIVE, Camera3D.PROJECTION_ORTHOGONAL]:
		cam.projection = mode
		cam.size = 30.0
		bars.reset()
		var point: Vector3 = w.position_at(hs[0]) + Vector3.UP * anchors[0]
		var scale := clampf(21.0 / cam.global_position.distance_to(point), 0.78, 1.02)
		var pixel := (cam.unproject_position(point) - Vector2(48, 20) * scale).round()
		assert(bars.project_world(w, cam, root.get_visible_rect(), 0.0, hs[0], PackedInt64Array(), anchors) == 1)
		assert(bars.geometry(0)[1][0] == pixel)
	cam.rotate_y(PI)
	bars.reset()
	assert(bars.project_world(w, cam, root.get_visible_rect(), 0.0, hs[0], PackedInt64Array(), anchors) == 0)
	cam.free()
	w.end_session()
	print("M4_WORLD_PROJECTION_OK")


func _ordered_zone_contract() -> void:
	var w: Variant = _open(6)
	var hs: PackedInt64Array = w.spawn_batch(PackedInt32Array([1, 1, 1]), 1,
		PackedFloat64Array([0, 1, 2]), PackedFloat64Array([0, 0, 0]))
	var roster: Variant = ClassDB.instantiate(&"TDAuraRoster")
	var epoch: int = roster.begin_mixed_scan()
	var order := [hs[0], hs[1], hs[2]]
	var admitted := []
	w.set_view(hs[1], true)
	assert(w.enter_ordered_zone(roster, epoch, order, 0, 42, 1, .1, admitted) == 1)
	assert(admitted.size() == 2 and admitted[0] == hs[0] and admitted[1] != 0)
	roster.finish_mixed_scan(epoch)
	# A new scan invalidates the previous epoch.
	roster.begin_mixed_scan()
	assert(w.enter_ordered_zone(roster, epoch, order, 1, 42, 1, .1, admitted) == -1)
	w.set_view(hs[1], false)
	var other: Variant = ClassDB.instantiate(&"TDAuraRoster")
	epoch = other.begin_mixed_scan()
	assert(w.enter_ordered_zone(other, epoch, order, 0, 42, 1, .1, admitted) == 1)
	assert(admitted == [hs[0], 0])
	assert(w.enter_ordered_zone(other, epoch, order, 1, 42, 1, .1, admitted) == 3)
	assert(admitted.size() == 4 and w.active_lease_count() == 3)
	other.finish_mixed_scan(epoch)
	w.end_session()


func _mixed_aura_contract() -> void:
	var w: Variant = _open(5)
	var hs: PackedInt64Array = w.spawn_batch(PackedInt32Array([1, 1, 1]), 1,
		PackedFloat64Array([0, 1, 2]), PackedFloat64Array([0, 0, 0]))
	var roster: Variant = ClassDB.instantiate(&"TDAuraRoster")
	var members := []
	var epoch: int = w.reconcile_mixed_aura(hs[0], 3, 8.0, roster, [], members)
	assert(epoch > 0 and w.metrics().zones == 1)
	var admitted := []
	var order := [hs[1], hs[2]]
	# A nested scan invalidates the outer continuation before the next row.
	var nested: int = w.reconcile_mixed_aura(hs[0], 3, 8.0, roster, [], [])
	assert(nested > epoch)
	assert(w.submit_mixed_buff_batch(hs[0], 3, epoch, order, 0, -1, 1, admitted) == 0)
	assert(admitted.is_empty() and w.active_lease_count() == 0)
	epoch = nested
	w.set_view(hs[2], true)
	assert(w.submit_mixed_buff_batch(hs[0], 3, epoch, order, 0, -1, 1, admitted) == 1)
	assert(admitted == [hs[1]] and w.armor_at(hs[1]) == 15 and w.armor_at(hs[2]) == 10)
	assert(w.active_lease_count() == 1 and w.mixed_lease_count() == 1)
	assert(w.enter_handle_aura(hs[2], 3, hs[0]))
	assert(w.mark_exit(hs[1]) and w.armor_at(hs[1]) == 15)
	assert(w.mark_exit(hs[0]) and w.armor_at(hs[2]) == 15)
	assert(w.leave_handle_aura(hs[1], 3) and w.armor_at(hs[1]) == 10)
	assert(w.retire(hs[0]) and w.armor_at(hs[2]) == 10)
	assert(w.mixed_lease_count() == 0 and w.active_lease_count() == 0 and w.metrics().zones == 0)
	assert(not w.enter_handle_aura(hs[1], 3, hs[0]))
	w.end_session()


func _captured_contract() -> void:
	var w: Variant = _open(4)
	var positions := PackedFloat64Array([0, 1, 2, 3, 4, 5, 6])
	var hs: PackedInt64Array = w.spawn_batch(PackedInt32Array([1,1,1,1,1,1,1]), 1, positions,
		PackedFloat64Array([0,0,0,0,0,0,0]))
	for h in hs:
		w.set_shield(h, 0)
	var command := _damage(3, 7)
	var request: RefCounted = ClassDB.instantiate(&"TDDamageSpanRequest")
	var result: RefCounted = ClassDB.instantiate(&"TDDamageSpanResult")
	w.set_view(hs[3], true)
	var order := Array(hs)
	order.append(self)
	var before := _rng.state
	request.prepare(command, _rng, order, {})
	request.area(Vector3.ZERO, 8, hs[1])
	request.resume(0, true, 0, 0)
	assert(w.resolve_span(request, result) == 3)
	assert(_rng.state == before and result.quiet_count == 2 and result.blocked == hs[3] and not result.has_hit)
	request.prepare(command, _rng, order, {})
	request.area(Vector3.ZERO, 8, 0)
	request.resume(3, false, hs[3], 0)
	var view_node := Node.new()
	view_node.add_user_signal(&"health_changed")
	view_node.add_user_signal(&"hud_state_changed")
	root.add_child(view_node)
	var view_id := view_node.get_instance_id()
	w.bind_observers(hs[3], view_id, 0, false, false)
	assert(not w.observe_view(request, hs[3], 4, view_id, 0, false, false))
	assert(w.bind_view_inputs(hs[3], 4, view_id, [], {}, {}))
	assert(w.observe_view(request, hs[3], 4, view_id, 0, false, false))
	assert(w.resolve_span(request, result) == 1)
	assert(result.handle == hs[3] and result.hp == 7 and not result.killed)
	w.set_health(hs[3], w.health(hs[3]) - result.hp)
	view_node.free()
	w.set_view(hs[5], true)
	request.prepare(command, _rng, order, {})
	request.area(Vector3.ZERO, 8, 0)
	request.resume(4, true, 0, 0)
	assert(w.resolve_span(request, result) == 1)
	assert(result.quiet_count == 1 and result.blocked == hs[5] and not result.has_hit)
	for i in hs.size():
		assert(w.health(hs[i]) == (LIFE if i in [1, 5, 6] else LIFE-7))
	w.set_view(hs[5], false)
	assert(w.set_health(hs[5], 4))
	request.prepare(command, _rng, order, {})
	request.area(Vector3.ZERO, 8, 0)
	request.resume(5, true, 0, 0)
	assert(w.resolve_span(request, result) == 1)
	assert(result.handle == hs[5] and result.killed and w.health(hs[5]) == 4 and w.health(hs[6]) == LIFE)
	w.set_health(hs[5], 0)
	w.confirm_lethal(hs[5])
	request.prepare(command, _rng, order, {})
	request.area(Vector3.ZERO, 5, 0)
	request.resume(6, true, 0, 0)
	assert(w.resolve_span(request, result) == 1)
	assert(w.health(hs[6]) == LIFE)
	w.end_session()
	print("M4_CAPTURED_DAMAGE_OK")


func _run() -> void:
	_impact_contract()
	_ordered_expiry_contract()
	_hud_projection_contract()
	_ordered_zone_contract()
	_mixed_aura_contract()
	_captured_contract()
	_rng.seed = 20260401
	_contracts()
	if "--bench" not in OS.get_cmdline_user_args():
		quit()
		return
	_world = _open(3)
	for group in 10:
		_centers.append(Vector3.BACK*(4+9*group))
		for i in 100:
			_ids.append(1)
			_offset.append((i%5-2)*.2)
			_progress.append(4+9*group+(i/5)*.02)
	var samples := PackedInt64Array()
	var commands := [_damage(1, 12), _damage(2, 15), _damage(3, 10)]
	commands[0].penetration = .12
	commands[1].penetration = .1
	commands[1].crit_chance = .25
	commands[1].crit_multiplier = 1.5
	var casts := 0
	var dead := PackedInt64Array()
	var handles := PackedInt64Array()
	for tick in range(-BURST, STEPS):
		var phase := posmod(tick,BURST)
		var start := Time.get_ticks_usec()
		if phase == 0:
			handles = _world.spawn_batch(_ids,1,_progress,_offset)
			assert(handles.size() == COUNT)
		_world.advance_motion(DT)
		for tower in 30:
			var group := tower % 10
			var targets: PackedInt64Array = _world.query_radius(_centers[group],3.0,true)
			assert(targets.size() == 100)
			if tower < 10:
				assert(_world.reconcile_aura(handles[group*100],3,3.0,-1,1))
			if tower < 10 and phase % 15 == 0:
				_world.submit_buff_batch(targets,handles[group*100],1,-1)
			var hit: RefCounted = _kill if phase == BURST-1 and tower >= 20 else commands[tower/10]
			casts += _world.submit_damage_batch(targets, hit, _rng, Callable())
		_world.advance_status(DT)
		if phase == BURST-1:
			dead = _world.drain_deaths()
			assert(dead.size() == COUNT and _world.retire_batch(dead) == COUNT)
		if tick >= 0:
			samples.append(Time.get_ticks_usec()-start)
	var totals: Dictionary = _world.metrics()
	assert(totals.zone_scans == (STEPS+BURST)*10 and totals.zones == COUNT)
	assert(casts == (STEPS+BURST)*3000 and totals.growths == 0 and totals.kills == 7000)
	samples.sort()
	var p95 := samples[ceili(STEPS * .95) - 1]
	var sum_us := 0
	for v in samples:
		sum_us += v
	print("M4_WORLD_BENCH ",JSON.stringify({"measured_steps":STEPS,"warmup":BURST,"hits_per_step":3000,
		"mean_us":float(sum_us)/STEPS,"p95_us":p95,"p99_us":samples[ceili(STEPS*.99)-1],"max_us":samples[-1],
		"totals_including_warmup":totals}))
	_world.end_session()
	quit(0 if p95 <= 1500 else 1)
