extends SceneTree

class FocusProbe extends Node:
	var hovered := 0
	var selected := PackedInt64Array()
	var anchors := PackedFloat32Array()
	var levels := {}

	func set_world_focus(handle: int, handles: PackedInt64Array) -> void:
		hovered = handle
		selected = handles.duplicate()

	func set_world_anchors(values: PackedFloat32Array) -> void:
		anchors = values

	func set_world_level(handle: int, value: int) -> bool:
		levels[handle] = value
		return true

var _created := 0
var _released := 0
var _failed := false


func _initialize() -> void:
	call_deferred("_run")


func _check(test: bool, detail: String) -> void:
	if not test:
		push_error("M4_PROXY_FAILED " + detail)
		_failed = true


func _adapter(_handle: int, spec: int) -> Node3D:
	_check(spec == 1, "unexpected spec")
	_created += 1
	var node := Node3D.new()
	node.set_script(load("res://tests/m4_proxy_unit.gd"))
	return node


func _release(unit: Node, handle: int) -> void:
	_check(is_instance_valid(unit) and handle != 0, "invalid release")
	_released += 1


func _run() -> void:
	if not ClassDB.class_exists(&"TDCombatWorld"):
		var directory := "native-flight-stage" if "--stage" in OS.get_cmdline_user_args() else "native-flight"
		GDExtensionManager.load_extension(ProjectSettings.globalize_path("res://.godot/%s/flight_step.gdextension" % directory))
	if not ClassDB.class_exists(&"TDCombatWorld"):
		push_error("Missing native world")
		quit(1)
		return
	var world: Variant = ClassDB.instantiate(&"TDCombatWorld")
	var spec := PackedFloat64Array()
	spec.resize(20)
	spec[0] = 100
	spec[2] = 1
	spec[15] = 1
	_check(world.start_session(99, 1100), "start")
	_check(world.register_specs(1, spec, PackedFloat64Array(), PackedFloat64Array()), "specs")
	_check(world.set_path(PackedVector3Array([Vector3.ZERO, Vector3(0, 0, -80)]),
		PackedVector3Array([Vector3.RIGHT, Vector3.RIGHT]), PackedFloat32Array([0, 80])), "path")
	var ids := PackedInt32Array()
	var progress := PackedFloat64Array()
	var lanes := PackedFloat64Array()
	ids.resize(1000)
	ids.fill(1)
	progress.resize(1000)
	progress.fill(10)
	lanes.resize(1000)
	lanes.fill(50)
	for i in 32:
		lanes[i] = 0.0
	var handles: PackedInt64Array = world.spawn_batch(ids, 1, progress, lanes)
	_check(handles.size() == 1000, "spawn")
	var level := Node3D.new()
	root.add_child(level)
	var camera := Camera3D.new()
	level.add_child(camera)
	camera.position = Vector3(0, 14, 4)
	camera.look_at(Vector3(0, 1, -10))
	var picker = load("res://Scripts/utils/RTSPicker.gd")
	var pool = load("res://System/unit_system/combat_proxy_pool.gd").new()
	level.add_child(pool)
	_check(picker.ProxyPool.for_camera(camera) == null, "disabled pool published")
	var boxes: Array[AABB] = [AABB(Vector3(-1, 0, -1), Vector3(2, 2, 2))]
	_check(pool.configure(world, _adapter, _release, boxes, Vector2.ZERO, 1), "configuration")
	var bars := FocusProbe.new()
	level.add_child(bars)
	pool.bind_health_bars(bars, PackedFloat32Array([2.0]))
	var player = load("res://Player/player_controller.tscn").instantiate()
	level.add_child(player)
	await process_frame
	var center := camera.unproject_position(Vector3(0, 1, -10))
	var area := Rect2(center - Vector2(10, 10), Vector2(20, 20))
	_check(_created == 0 and pool.get_child_count() == 0, "eager proxy allocation")
	var ally = _adapter(0, 1)
	level.add_child(ally)
	ally.global_position = Vector3(0, 0, -10)
	_check(picker.pick_units_in_rect(camera, area) == [ally] and _created == 1, "friendly preference")
	var context = picker.pick_action_context(camera, center, 0)
	var first: Variant = context.unit
	_check(is_instance_valid(first) and pool.handle_of(first) == handles[0] and _created == 2, "one action in overlapping crowd")
	_check(not first.is_in_group(&"selectable_units") and first.has_meta(&"_world_proxy"), "duplicate registration")
	_check(picker.pick_turret_hover(camera, center, 0) == first and _created == 2, "smart turret hover")
	ally.queue_free()
	player.refresh_selection_units({first.get_instance_id(): first}, first.global_position, 0)
	player.update_hover_state(center)
	await process_frame
	_check(bars.hovered == handles[0] and bars.selected == handles.slice(0, 1) and bars.anchors[0] == 2.0, "focus handoff")
	_check(pool.acquire(handles[0], &"legacy") == first and _created == 2, "shared lease")
	player.refresh_selection_units({}, Vector3.ZERO, 0)
	player.update_hover_state(Vector2(2, 2))
	await process_frame
	_check(is_instance_valid(first) and bars.hovered == 0 and bars.selected.is_empty(), "lost legacy lease")
	world.advance_motion(0.5)
	await process_frame
	await process_frame
	_check(first.global_position.is_equal_approx(world.position_at(handles[0])), "stale position")
	pool.release_scope(&"legacy")
	await process_frame
	_check(not is_instance_valid(first) and _released == 1, "unreleased facade")
	pool.metrics(true)
	var all: Array = picker.pick_units_in_rect(camera, area)
	_check(all.size() == 32 and pool.handle_of(all.back()) == handles[31], "rectangle and ordering")
	var box: Variant = player.selection_box
	box.start_screen_pos = area.position
	box.end_screen_pos = area.end
	box.gesture_state = box.GestureState.DRAGGING
	var selected: Dictionary = box._query_selection()
	box.gesture_state = box.GestureState.IDLE
	_check(selected.values() == all, "SelectionBox omitted handle")
	player.refresh_selection_units(selected, all[0].global_position, 0)
	await process_frame
	_check(bars.selected == handles.slice(0, 32) and pool.get_child_count() == 32, "rectangle lost proxies")
	player.refresh_selection_units({all[0].get_instance_id(): all[0]}, all[0].global_position, 0)
	player.update_hover_state(center)
	await process_frame
	_check(pool.get_child_count() == 1 and world.metrics().node_free == 1000, "materialized permanent nodes")
	var metrics: Dictionary = pool.metrics()
	_check(metrics.active == 1 and metrics.peak_active == 32 and metrics.peak_nodes == 32
		and metrics.created - metrics.released == 1, "proxy peak accounting")
	var old_id: int = all[0].get_instance_id()
	world.retire_batch(handles.slice(0, 1))
	var replacement: PackedInt64Array = world.spawn_batch(ids.slice(0, 1), 1, progress.slice(0, 1), lanes.slice(0, 1))
	_check(pool.acquire(handles[0], &"legacy") == null and replacement[0] != handles[0], "stale generation accepted")
	await process_frame
	await process_frame
	_check(not is_instance_id_valid(old_id) and player._selection_ids.is_empty() and player._current_hovered_target == null, "dead focus retained")
	var next: Variant = pool.acquire(replacement[0], &"near")
	_check(next.get_instance_id() != old_id, "stale wrapper reused")
	pool.retire(replacement[0])
	pool.retire(replacement[0])
	var target = pool.acquire_tick(handles[1])
	var token: WeakRef = load("res://System/combat/unit_reference.gd").retain(target)
	pool.metrics(true)
	await process_frame
	await process_frame
	metrics = pool.metrics()
	_check(token.get_ref() == target and metrics.retained == 1 and metrics.retained_owners.get("combat_reference") == 1
		and metrics.owners.get("no_buff") == 1 and metrics.owners.get("no_scope") == 1, "delayed target lost")
	token = null
	await process_frame
	await process_frame
	_check(not is_instance_valid(target), "delayed target held after token expiry")
	pool.acquire(handles[1], &"legacy")
	level.queue_free()
	await process_frame
	_check(_released == _created - 1 and not has_group(picker.ProxyPool.GROUP), "release count at teardown")
	world.end_session()
	_check_geometry()
	_check_damage_keys()
	await _check_real_adapter()
	await _check_mixed_roster()
	if not _failed:
		print("M4_MIXED_ROSTER_OK")
		print("M4_PROXY_OK")
	quit(1 if _failed else 0)


func _check_damage_keys() -> void:
	var util := root.get_node("SystemUtil")
	var original: Variant = util.floating_text_system
	var text = load("res://Components/floating_text/FloatingTextSystem.tscn").instantiate()
	var damage = load("res://System/damage_system/damage_ctx.gd")
	root.add_child(text)
	var h := (312 << 32) + 24
	var first = text.spawn_damage_key(-h, Vector3.ZERO, 4.0)
	for _i in 2:
		var unit := Node3D.new()
		unit.set_meta(&"_world_proxy", h)
		_check(text.spawn_damage(unit, Vector3.ZERO, 3.0) == first, "damage key changed with proxy")
		unit.free()
	var crit = text.spawn_damage_key(-h, Vector3.ZERO, 2.0, damage.DamageType.SPELL_CRITICAL)
	text._process(0.001)
	_check(first.accumulated_value == 10.0 and text._bucket_channels.get(-h) == 17
		and text._fan_ids.is_empty() and text._target_fan_slots.has(-h), "generation fan lost")
	var later = text.spawn_damage_key(-(h + (1 << 32)), Vector3.ZERO, 5.0)
	_check(later != first, "reused row merged generations")
	text._recycle_instance(first)
	_check(text._target_fan_slots.has(-h), "fan lost before last channel")
	text._recycle_instance(crit)
	_check(not text._target_fan_slots.has(-h) and not text._bucket_channels.has(-h), "orphan native fan")
	text.reset_session()
	util.floating_text_system = original
	text.free()


func _check_geometry() -> void:
	var factory = load("res://System/unit_system/combat_proxy_pool.gd")
	var models := 0
	var folder := "res://Unit/enemy/scenes"
	for file in DirAccess.get_files_at(folder):
		if not file.ends_with(".tscn"):
			continue
		var packed: PackedScene = load(folder.path_join(file))
		var actor: Variant = packed.instantiate()
		var geometry: Dictionary = factory._scene_geometry(packed)
		var expected: AABB = load("res://Scripts/utils/CommonUtil.gd").get_node_hierarchy_local_aabb(actor)
		_check(geometry.bounds == expected and actor.scale == geometry.scale, "authored geometry " + file)
		models += 1
		actor.free()
	_check(models > 0, "no authored geometry fixtures")


func _check_real_adapter() -> void:
	var context = load("res://System/combat/battle_context.gd").new(199, 311)
	var buffs = load("res://System/combat/buff_service.gd").new()
	context.set_buff_service(buffs)
	var world: Variant = ClassDB.instantiate(&"TDCombatWorld")
	context.world = world
	var catalog = load("res://System/combat/combat_spec_registry.gd").new()
	var source = load("res://Unit/enemy/resources/prototype_ash_cluster.tres").duplicate(false)
	source.slow_resist = 0.4
	_check(catalog.compile_resources([source]), "real catalog")
	context.combat_specs = catalog
	_check(world.start_session(context.session_id, 16), "real session")
	_check(world.register_specs(catalog.SCHEMA, catalog.enemy_rows, catalog.buff_rows, catalog.modifier_rows), "real specs")
	_check(world.set_path(PackedVector3Array([Vector3.ZERO, Vector3(0, 0, -20)]),
		PackedVector3Array([Vector3.RIGHT, Vector3.RIGHT]), PackedFloat32Array([0, 20])), "real path")
	var handles: PackedInt64Array = world.spawn_batch(PackedInt32Array([1]), 1,
		PackedFloat64Array([8]), PackedFloat64Array([0]))
	var permanent: int = world.attach(30.0)
	_check(world.bind_actor(permanent, 1, 1, false, false), "permanent binding")
	var level := Node3D.new()
	root.add_child(level)
	var bars := FocusProbe.new()
	level.add_child(bars)
	var driver = load("res://System/unit_system/enemy_simulation_manager.gd").new()
	driver.name = "EnemySimulationManager"
	driver.battle = context
	level.add_child(driver)
	_check(driver.register_handle(handles[0], "registered-id"), "identity registration")
	var pool = load("res://System/unit_system/combat_proxy_pool.gd").attach_level(level, context, Vector2.ZERO, bars)
	_check(pool != null and pool.get_child_count() == 0, "lazy real factory")
	var before: int = context.combat_rng.state
	var handle := handles[0]
	pool.set_level(handle, 17)
	_check(pool.acquire(permanent, &"bad") == null, "duplicate facade for permanent actor")
	var proxy = pool.acquire(handle, &"legacy")
	driver.register_enemy(proxy)
	_check(driver.live_count == 0 and driver.ordered_members == [handle] and proxy.unit_uid == "registered-id", "nested actor or wrong UID")
	_check(proxy.world_session == 199 and proxy.world_handle == handle and proxy.is_alive(), "wrong identity")
	_check(proxy.clazz == source and proxy.title == source.title and proxy.health == source.max_health, "missing stats")
	_check(proxy.get_unit_level() == 17 and bars.levels[handle] == 17, "wrong level")
	_check(not proxy.is_in_group(&"enemy") and not proxy.is_in_group(&"selectable_units") and not proxy.activate_combat(context), "duplicate actor")
	_check(not proxy.is_processing() and not proxy.is_physics_processing() and proxy.get_child_count() == 0, "heavy facade")
	_check(proxy.get_selection_aabb().is_equal_approx(pool.bounds_at(handle)) and bars.anchors[0] > 0, "missing bounds")
	var reference: Variant = source.model_path.instantiate()
	reference.aabb_scale = source.aabb_scale
	reference.aabb_height_scale = source.aabb_height_scale
	reference.refresh_selection_bounds()
	_check(reference._transformed_aabb == proxy._transformed_aabb, "AoE dimensions")
	_check(reference._height == proxy._height, "skill target dimensions")
	_check(reference._head_anchor_offset_y == proxy._head_anchor_offset_y, "head anchor")
	reference.free()
	world.set_health(handle, 25.0)
	world.advance_motion(0.5)
	await process_frame
	await process_frame
	_check(proxy.health == 25 and proxy.get_world_position() == world.position_at(handle), "stale authoritative state")
	var dispatched := []
	pool.set_command_handler(func(op: StringName, id: int, amount: Variant) -> bool:
		dispatched.append([op, id, amount])
		return true
	)
	proxy.heal(8)
	_check(dispatched == [[&"heal", handle, 8]] and world.health(handle) == 25, "duplicate healing")
	pool.release_scope(&"legacy")
	_check(not proxy.is_alive() and world.alive(handle), "release retired the actor")
	await process_frame
	var another = pool.acquire(handle, &"near")
	_check(another.get_unit_level() == 17 and context.combat_rng.state == before, "RNG or level changed")
	_check_observer_aliases(another, buffs, context.rules)
	var definition = load("res://System/combat/buff_definition.gd").new()
	definition.group_id = &"proxy_control"
	definition.buff_id = &"proxy_control"
	definition.duration = 10.0
	definition.controls.assign([&"CanMove"])
	var speed = load("res://System/combat/attribute_modifier_def.gd").new()
	speed.attribute = &"move_speed"
	speed.value = 0.5
	var resist = speed.duplicate()
	resist.attribute = &"magic_resistance"
	resist.op = 0
	resist.value = 0.20
	definition.modifiers.assign([speed, resist])
	var lease = buffs.acquire(definition, level, another)
	_check(lease.is_valid(), "script buff")
	_check(buffs.get_group_snapshot(another, &"proxy_control").duration == 2.5, "missing control cap")
	pool.metrics(true)
	pool.release(handle, &"near")
	await process_frame
	await process_frame
	var row: Dictionary = world.snapshot(handle)
	_check(pool.acquire_tick(handle) == another and another.is_alive(), "lost script lease")
	var owners: Dictionary = pool.metrics()
	_check(owners.retained_owners.get("target/proxy_control") == 1 and owners.retained_owners.get("control") == 1,
		"control lease accounting")
	_check(row.speed == source.move_speed * 0.5 and row.magic_resistance == 0.20 and row.control_mask == 32, "buff readback")
	_check(another.magic_resistance == 0.20 and another.move_speed == row.speed, "script/world ownership diverged")
	buffs.release(lease)
	row = world.snapshot(handle)
	_check(row.speed == source.move_speed and row.magic_resistance == 0.0 and row.control_mask == 0, "buff teardown")
	await process_frame
	await process_frame
	_check(not is_instance_valid(another) and world.valid(handle), "released script lease retained the facade")
	_check(pool.metrics().orphan_control_targets == 0, "orphan control tokens")
	buffs.advance(2.51)
	another = pool.acquire(handle, &"near")
	_check(not buffs.acquire(definition, level, another).is_valid(), "wrapper churn reset control resistance")
	buffs.advance(0.8)
	lease = buffs.acquire(definition, level, another)
	_check(lease.is_valid(), "control resistance did not end")
	buffs.release(lease)
	var slow = definition.duplicate()
	slow.buff_id = &"proxy_slow"
	slow.group_id = &"move_slow"
	slow.controls.clear()
	slow.modifiers.assign([speed])
	lease = buffs.acquire(slow, level, another)
	_check(lease.is_valid() and is_equal_approx(world.speed_at(handle), source.move_speed * 0.7), "slow immunity lost")
	buffs.release(lease)
	await _check_rolled_seeds(context, source, driver, pool)
	pool.release(handle, &"near")
	await process_frame
	another = pool.acquire_tick(handle)
	another.buff_map[&"fixture"] = true
	await process_frame
	await process_frame
	_check(is_instance_valid(another) and pool.metrics().owners.get("legacy_buff") == 1, "legacy Buff expired early")
	another.buff_map.clear()
	var control = buffs.control_service.acquire(another, &"CanMove")
	var target_id: int = another.get_instance_id()
	await process_frame
	await process_frame
	_check(control.is_valid() and is_instance_valid(another) and world.control_mask(handle) == 32, "direct control lost")
	world.end_session()
	another.heal(8)
	_check(not another.is_alive() and dispatched.size() == 1, "stale session command")
	pool.retire(handle)
	_check(buffs._hard_control_windows.is_empty(), "leaked resistance state")
	_check(not buffs.control_service._target_caps.has(target_id) and not buffs.control_service._targets.has(target_id),
		"stale direct control at retirement")
	buffs.control_service.release(control)
	level.queue_free()
	await process_frame


func _check_observer_aliases(unit, buffs, rules) -> void:
	var policy = load("res://System/combat/view_observation.gd")
	var bits: Dictionary = policy.bind()
	var before: int = policy.mask(unit, buffs, rules)
	var callbacks: Array = unit.take_damage_callback_list
	var shields: Dictionary = unit.runtime.temporary_shields
	var listener := func(): pass
	callbacks.append(listener)
	shields[-77] = 1.0
	unit.set_meta(&"magic_immune", true)
	unit.health_changed.connect(listener)
	var expected: int = bits.OBS_SIGNAL | bits.OBS_META_IMMUNE | bits.OBS_TEMP_SHIELD | bits.OBS_DAMAGE_CB
	_check(policy.mask(unit, buffs, rules) == (before | expected), "live observers through external aliases")
	unit.health_changed.disconnect(listener)
	unit.remove_meta(&"magic_immune")
	shields.erase(-77)
	callbacks.erase(listener)
	_check(policy.mask(unit, buffs, rules) == before, "observer cleanup")


func _check_rolled_seeds(context, source, driver, pool) -> void:
	var stats = load("res://System/combat/native_spawn_stats.gd").new()
	var world: Variant = context.world
	_check(stats.roll(source, 11, "魔抗", true, 0, 0, 2, [], context.rng), "seed fixture roll")
	stats.base_armor = 0.0
	stats.base_magic_resistance = 0.0
	stats.base_health_regen_pct = 0.0
	stats.fields[3] = 20.0
	stats.fields[4] = 0.10
	stats.fields[7] = 2.0
	stats.fields[8] = 0.01
	var h: int = world.spawn_resolved(1, 1, stats.fields, stats.base_speed, stats.evasion_chance, 1.0, 0.0, 0.0)
	_check(driver.register_handle(h, stats.unit_uid), "rolled seed registration")
	pool.set_spawn_stats(h, stats)
	stats.fields.fill(0.0)
	# A recreation can observe effective values after an aura has entered.
	# Seeding a zero baseline from these would apply the same modifier twice.
	world.sync_proxy_recovery(h, source.max_health * 1.28, 4.0, 0.05, 0.0)
	world.set_armor(h, 36.0)
	world.set_defense_stat(h, load("res://Scripts/base/BaseUnit.gd").DefenseField.RESIST, 0.25)
	for _i in 2:
		var unit = pool.acquire(h, &"near")
		_check(unit.base_max_health == source.max_health and unit.max_health == source.max_health * 1.28, "HP seed")
		_check(unit.armor_amount == 36.0 and unit.magic_resistance == 0.25, "effective defenses")
		if world.valid(h):
			_check(unit.health_recove_rate_factor == 4.0 and unit.health_regen_pct == 0.05, "effective recovery")
		for key in [&"max_health", &"armor_amount", &"magic_resistance", &"health_regen_pct", &"health_recove_rate_factor"]:
			unit.seed_aura_base(key)
		_check(unit.base_armor_amount == 20.0 and unit.base_magic_resistance == 0.10
			and unit.base_health_regen_pct == 0.01 and unit.base_health_recove_rate_factor == 2.0, "seeded from effective values")
		pool.release(h, &"near")
		await process_frame
	driver.unregister_handle(h)
	pool.retire(h)
	world.retire(h)


func _check_mixed_roster() -> void:
	var context = load("res://System/combat/battle_context.gd").new(201, 91)
	var world: Variant = ClassDB.instantiate(&"TDCombatWorld")
	context.world = world
	_check(world.start_session(context.session_id, 16), "mixed session")
	var spec := PackedFloat64Array([100, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 8])
	# CanCast blocked alone leaves WALKING. Disabling CanMove additionally
	# transitions to STUN, whether or not the debuff is called a stun.
	var buffs := PackedFloat64Array([1, 0, 1, 0, 4, 1, 64, 0, 0, 0, 2, 0, 1, 0, 4, 1, 32, 0, 0, 0])
	_check(world.register_specs(1, spec, buffs, PackedFloat64Array()), "mixed specs")
	_check(world.set_path(PackedVector3Array([Vector3.ZERO, Vector3(0, 0, -20)]),
		PackedVector3Array([Vector3.RIGHT, Vector3.RIGHT]), PackedFloat32Array([0, 20])), "mixed path")
	var h: PackedInt64Array = world.spawn_batch(PackedInt32Array([1, 1]), 1,
		PackedFloat64Array([8, 6]), PackedFloat64Array([0, 1]))
	var level := Node3D.new()
	root.add_child(level)
	var driver = load("res://System/unit_system/enemy_simulation_manager.gd").new()
	driver.battle = context
	level.add_child(driver)
	var a: Variant = _adapter(0, 1)
	var b: Variant = _adapter(0, 1)
	level.add_child(a)
	level.add_child(b)
	a.unit_uid = "source"
	b.unit_uid = "target"
	b.max_health = 100
	b.health = 100
	b.current_state = b.EnemyState.WALKING
	b.global_position = world.position_at(h[0])
	var identity_before: int = b._uid_rng.state
	driver.register_enemy(a)
	_check(not driver.register_handle(h[0], ""), "accepted missing UID")
	_check(driver.register_handle(h[0], "target"), "rejected handle")
	driver.register_enemy(b)
	driver.register_enemy(a)
	_check(driver.live_count == 2 and driver.ordered_members == [a, h[0], b], "mixed admission order")
	var pressure = load("res://System/combat/combat_pressure_metrics.gd")
	var proof = load("res://tests/m4_event_proof.gd").new()
	var classic = load("res://tests/m4_event_proof.gd").new()
	proof.seed_roster(driver)
	pressure.proof = proof
	_check(driver.register_handle(h[1], "other"), "live admission")
	_check(not driver.register_handle(h[1], "bad") and proof.unit(h[1]) == "other", "duplicate or missing identity")
	_check(driver.ordered_members == [a, h[0], b, h[1]], "interleaved order")
	var rows: PackedFloat64Array = proof.ordered_state_rows(driver)
	_check(rows.size() == 40 and rows.slice(10, 20) == rows.slice(20, 30), "native bytes differ from actor")
	var single := h.slice(0, 1)
	world.submit_buff_batch(single, 0, 1, 1.0)
	rows = proof.ordered_state_rows(driver)
	_check(rows[15] == b.EnemyState.WALKING and rows[16] == 64, "non-movement control changed FSM")
	world.submit_buff_batch(single, 0, 2, 1.0)
	rows = proof.ordered_state_rows(driver)
	_check(rows[15] == b.EnemyState.STUN and rows[16] == 96, "movement mask lost")
	world.advance_status(1.1)
	rows = proof.ordered_state_rows(driver)
	_check(rows[15] == b.EnemyState.WALKING and rows[16] == 0, "expiry left stale state")
	var buff = load("res://System/combat/buff_definition.gd").new()
	buff.buff_id = &"test"
	var payload = load("res://System/combat/combat_event_payload.gd").new()
	payload.source = a
	payload.target = b
	payload.event_id = 91
	payload.parent_event_id = 82
	classic.hit(a, b, 3.5, true)
	classic.lease(81, b.get_instance_id(), a.get_instance_id(), buff, 3.25)
	classic.event(&"hit_test", payload)
	classic.rule(&"rule_test", payload)
	classic.removed(81)
	classic.end_step()
	proof.hit(a, h[0], 3.5, true)
	proof.world_lease(81, h[0], a, buff, 3.25)
	proof.world_event(&"hit_test", 91, 82, a, h[0])
	proof.world_rule(&"rule_test", 91, a, h[0])
	proof.removed(81)
	proof.end_step()
	_check(classic._hashes == proof._hashes and classic._records == proof._records, "event bytes differ from actor")
	driver.unregister_enemy(a)
	_check(driver.ordered_members == [h[1], h[0], b] and driver._enemies[0] == b and b._sim_row == 0, "cross-type swap")
	world.retire_batch(h.slice(1))
	_check(driver.unregister_handle(h[1]) and not driver.unregister_handle(h[1]), "generation removal")
	_check(driver.ordered_members == [b, h[0]] and proof.unit(h[1]) == "other", "late source identity")
	var next: PackedInt64Array = world.spawn_batch(PackedInt32Array([1]), 1, PackedFloat64Array([6]), PackedFloat64Array([1]))
	_check(driver.register_handle(next[0], "next") and not driver.unregister_handle(h[1]), "recycled handle")
	_check(proof.unit(next[0]) == "next" and proof.unit(h[1]) == "other", "identity alias")
	driver.unregister_handle(h[0])
	driver.unregister_enemy(b)
	_check(driver.ordered_members == [next[0]] and driver.live_count == 0, "actor/handle cleanup")
	_check(driver.unregister_handle(next[0]) and driver.ordered_members.is_empty(), "leaked mixed member")
	var roster: Dictionary = driver.roster_metrics()
	_check(roster.members == 0 and roster.actor_admissions == 2 and roster.actor_retirements == 2
		and roster.handle_admissions == 3 and roster.handle_retirements == 3, "mixed lifecycle accounting")
	_check(b._uid_rng.state == identity_before, "registration advanced identity RNG")
	pressure.proof = null
	world.end_session()
	level.queue_free()
	await process_frame
