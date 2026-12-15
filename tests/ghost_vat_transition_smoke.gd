extends SceneTree

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")


func _initialize() -> void:
	call_deferred("_run")


func _check_capped(main, query, hits: Array) -> void:
	var svc = main.buff_system.buff_service
	var bundle = load("res://Content/buffs/enemy_auras/enemy_aura_speed_bundle.tres")
	var emitter = load("res://System/combat/effects/area_effect_emitter.gd").new()
	emitter.targets = bundle.aura_selector
	emitter.on_enter_damage_once = false
	emitter.on_enter_buff = bundle.aura_buff
	var ctx = load("res://System/combat/execution_context.gd").create_for_cast(1, 0, hits[0])
	var runtime = emitter.create_runtime(ctx)
	runtime._ctx = ctx
	runtime._query_buf = hits
	runtime._source = svc.prepare_source(runtime)
	var leases := []
	for actor in hits:
		leases.append(svc.acquire(bundle.aura_buff, runtime, actor, {}, runtime._source))
	var before: int = svc.active_lease_count()
	var observed := []
	var listener := func(actor, _buff, _group): observed.append(actor)
	svc.buff_updated.connect(listener)
	assert(runtime._quiet_prefix(query, 0, -INF, INF) == 0)
	runtime.notify_body_entered(hits[0])
	assert(observed == [hits[0]])
	svc.buff_updated.disconnect(listener)
	var second = hits[1]
	var original = second.immune_tags
	second.immune_tags = original.duplicate()
	second.immune_tags.append(&"enemy_aura")
	assert(runtime._quiet_prefix(query, 0, -INF, INF) == 1)
	assert(runtime._present_targets.keys() == [hits[0].get_instance_id()])
	second.immune_tags = original
	for connection in svc.buff_updated.get_connections():
		var owner = connection.callable.get_object()
		if owner.get_script() == load("res://Components/action_bar/action_bar.gd").BuffBarComponent:
			var previous = owner._action_bar.active_unit
			owner._action_bar.active_unit = second
			assert(runtime._quiet_prefix(query, 1, -INF, INF) == 1)
			owner._action_bar.active_unit = previous
	assert(runtime._quiet_prefix(query, 1, -INF, INF) == 3)
	assert(runtime._current_ids.values() == hits and runtime._present_targets.size() == 3)
	assert(svc.active_lease_count() == before)
	var key = bundle.aura_buff.group_id
	var index = svc._aura_members[key]
	svc.release(leases[1])
	assert(not index.refs.has(second.get_instance_id()))
	runtime._present_targets.clear()
	assert(runtime._quiet_prefix(query, 0, -INF, INF) == 1)
	for lease in [leases[0], leases[2]]:
		svc.release(lease)
	assert(not svc._aura_members.has(key) and index.refs.is_empty())
	print("M4_NATIVE_CAPPED_OK")


func _triangles(indices: PackedInt32Array) -> Dictionary:
	var histogram := {}
	for i in range(0, indices.size(), 3):
		var face := Vector3i(indices[i], indices[i + 1], indices[i + 2])
		histogram[face] = histogram.get(face, 0) + 1
	return histogram


func _check_merged_surfaces(level: Node) -> void:
	var Batch = load("res://System/unit_system/crowd_vat.gd")
	for model in ["wolf", "demon"]:
		var actor := (load("res://Unit/enemy/scenes/%s.tscn" % model) as PackedScene).instantiate()
		var parts := actor.find_children("*", "MeshInstance3D", true, false)
		var body := parts[0] as MeshInstance3D
		var first := body.get_active_material(0) as StandardMaterial3D
		var merged: Array = Batch._merge_surfaces(parts, body, first)
		assert(not merged.is_empty(), model)
		var count := 0
		var index := 0
		for part: MeshInstance3D in parts:
			for s in part.mesh.get_surface_count():
				var raw := part.mesh.surface_get_arrays(s)
				for v in raw[Mesh.ARRAY_INDEX]:
					assert(merged[Mesh.ARRAY_INDEX][index] == count + v)
					index += 1
				if model == "wolf":
					var mat := part.get_active_material(s) as StandardMaterial3D
					var color := mat.albedo_color.srgb_to_linear()
					assert(merged[Mesh.ARRAY_TEX_UV][count] == Vector2(color.r, color.g))
					assert(is_equal_approx(merged[Mesh.ARRAY_TEX_UV2][count].x, color.b))
				count += raw[Mesh.ARRAY_VERTEX].size()
		assert(index == merged[Mesh.ARRAY_INDEX].size() and count == merged[Mesh.ARRAY_VERTEX].size())
		body.material_override = first
		assert(Batch._merge_surfaces(parts, body, first).is_empty())
		body.material_override = null
		var batch = Batch.new()
		level.add_child(batch)
		var definition = load("res://Unit/enemy/EnemyResource.gd").new()
		definition.anim_walk = "Walk" if model == "wolf" else "Flying_Idle"
		definition.anim_idle = "Idle" if model == "wolf" else "Flying_Idle"
		assert(batch._prepare_visual(actor, definition), model)
		assert(batch.multimesh.mesh.get_surface_count() == 1)
		assert(batch.multimesh.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX].size() == count)
		if "--vat-cache-order" in OS.get_cmdline_user_args():
			assert(batch.optimized_indices == index)
			assert(_triangles(merged[Mesh.ARRAY_INDEX]) == _triangles(batch.multimesh.mesh.surface_get_arrays(0)[Mesh.ARRAY_INDEX]))
		actor.free()
		batch.free()
		print("M4_MERGE_OK ", model, " ", count, " ", index)


func _check_cohort(main, level, units, far) -> void:
	var tower = main.unit_system.create_unit(load("res://Unit/turret/resources/prototype_repeater.tres"), 0)
	level.turret_manager.add_child(tower)
	tower.spell_crit_chance = 0.0
	tower.damage_dealt_mult = 1.0
	var battle = level.combat_context
	var cast = load("res://System/combat/execution_context.gd").create_for_cast(battle.session_id, 2, tower)
	var buffs = main.buff_system.buff_service
	var controls = buffs.control_service
	var status = load("res://System/combat/buff_definition.gd").new()
	status.buff_id = &"cohort_test"
	status.duration = 1.5
	status.controls.append(&"CanMove")
	var base = load("res://Scripts/base/BaseUnit.gd")
	var kernel = load("res://System/combat/combat_batch_kernel.gd").new(cast, tower, 10.0, buffs)
	var typed = Array(far, TYPE_OBJECT, &"Node", base)
	var monitor: Callable = battle.damage_monitor
	battle.damage_monitor = Callable()
	var text = root.get_node("SystemUtil").floating_text_system
	for i in 8:
		text.spawn_damage(units[i], Vector3.ZERO, 3.0)
	for unit in far:
		unit.max_health = 10000.0
		unit.health = 10000.0
		unit.magic_resistance = 0.0
		unit.damage_taken_mult = 1.0
	var serial: int = battle._event_serial
	var noop := func(_target): pass
	var common = load("res://Scripts/utils/CommonUtil.gd")
	common._sfx_throttle[base.DAMAGE_CONTACT_AUDIO] = Time.get_ticks_msec()
	kernel.submit(typed, status, noop, noop, true)
	print("COHORT_SAMPLE ", kernel._strike_hits, " ", kernel._cohort_hits, " ", battle._event_serial - serial)
	assert(kernel._strike_hits > 0 and kernel._cohort_hits > 0)
	if CombatRuntime.has(&"native-stun-insert"):
		assert(kernel._inserted > 0)
	assert(battle._event_serial - serial == 2 * far.size())
	for unit in far:
		assert(unit.health == 9990.0 and not controls.is_allowed(unit, &"CanMove"))
		assert(unit.current_state == unit.EnemyState.STUN)
	var other = controls.acquire(far[4], &"CanMove")
	var releases := []
	var observe := func(unit, cap, allowed):
		if cap == &"CanMove" and allowed:
			releases.append(unit)
	controls.control_changed.connect(observe)
	buffs.advance(2.0)
	assert(not controls.is_allowed(far[4], &"CanMove") and releases.size() == far.size() - 1)
	controls.release(other)
	controls.control_changed.disconnect(observe)
	for unit in far:
		assert(unit.current_state == unit.EnemyState.WALKING)
	assert(releases.back() == far[4])
	if CombatRuntime.has(&"native-stun-resume"):
		assert(buffs._timed.resumed_count == 0)
		var path = load("res://System/movement/baked_path_data.gd").for_path3d(level.get_node("Path3D"))
		var manager = far[6]._sim_manager_ref.get_ref()
		for i in range(4, 8):
			far[i]._mover.set_baked_path(path)
		for i in 5:
			manager._physics_process(1.0 / 60.0)
		assert(far[6]._mover.range_bound)
		kernel = load("res://System/combat/combat_batch_kernel.gd").new(cast, tower, 10.0, buffs)
		kernel.submit(typed, status, noop, noop, true)
		other = controls.acquire(far[4], &"CanMove")
		buffs.advance(2.0)
		assert(not controls.is_allowed(far[4], &"CanMove"))
		controls.release(other)
		print("M4_RESUMED ", buffs._timed.resumed_count)
		assert(buffs._timed.resumed_count >= 3 and buffs._timed.by_lease.is_empty())
		for unit in far:
			unit.sync_actor_pose()
			unit._mover.restore_motion()
			assert(unit.current_state == unit.EnemyState.WALKING)
	if CombatRuntime.has(&"native-stun-insert"):
		buffs.advance(4.0)
		var observed := []
		far[5].health_changed.connect(func(_unit, _amount):
			observed.append([controls.is_allowed(far[2], &"CanMove"), controls.is_allowed(far[6], &"CanMove")])
		, CONNECT_ONE_SHOT)
		var repeated = typed.duplicate()
		repeated.insert(4, far[2])
		var hp: float = far[2].health
		kernel = load("res://System/combat/combat_batch_kernel.gd").new(cast, tower, 10.0, buffs)
		kernel.submit(repeated, status, noop, noop, true)
		assert(observed == [[false, true]] and far[2].health == hp - 20.0)
		assert(buffs.active_lease_count() == far.size())
		buffs.advance(2.0)
		assert(buffs.active_lease_count() == 0 and buffs._timed.free_count == buffs._timed._next_row)
		assert(buffs._timed.cohort_crowds.count(null) == buffs._timed.cohort_crowds.size())
		assert(buffs._timed.cohort_actors.count(null) == buffs._timed.cohort_actors.size())
		for unit in far:
			assert(controls.is_allowed(unit, &"CanMove"))
		print("M4_COHORT_REENTRY_OK")
	battle.damage_monitor = monitor
	text.reset_session()
	tower.queue_free()
	print("M4_COHORT_OK")


func _check_preserved_range(unit, controls, level) -> void:
	var manager = unit._sim_manager_ref.get_ref()
	var mover = unit._mover
	var path = load("res://System/movement/baked_path_data.gd").for_path3d(level.get_node("Path3D"))
	mover.set_baked_path(path)
	for i in 5:
		manager._physics_process(1.0 / 60.0)
	assert(mover.range_bound)
	unit.health_recove_rate_factor += 1.0
	assert(mover.range_bound)
	if CombatRuntime.has(&"quiet-regen"):
		var stats = load("res://System/combat/combat_pressure_metrics.gd")
		var prior: bool = stats.enabled
		stats.enabled = true
		var initial: int = stats.counts.get(&"native_regen_ticks", 0)
		unit.max_health = 1000.0
		unit.health = 420.0
		unit.health_regen_pct = 0.035
		unit.health_recove_rate_factor = 12.0
		var expected_hp := 420.0
		for step in 8:
			expected_hp += (12.0 + 1000.0 * 0.035) * (1.0 / 60.0)
			manager._physics_process(1.0 / 60.0)
			assert(unit.health == expected_hp)
		assert(stats.counts.get(&"native_regen_ticks", 0) > initial)
		var observed := []
		unit.health_changed.connect(func(target, amount): observed.append([target.health, amount]), CONNECT_ONE_SHOT)
		manager._physics_process(1.0 / 60.0)
		assert(observed.size() == 1 and observed[0][0] == expected_hp and observed[0][1] < 0.0)
		unit.set_meta(&"regen_dispelled", true)
		expected_hp = unit.health
		manager._physics_process(1.0 / 60.0)
		assert(unit.health == expected_hp)
		unit.remove_meta(&"regen_dispelled")
		unit.health = 999.99
		manager._physics_process(1.0 / 60.0)
		assert(unit.health == 1000.0 and not manager._kernel._effects_slots.has(unit))
		stats.enabled = prior
		print("M4_QUIET_REGEN_OK")
	var crowd = unit.crowd_control_transition.get_object()
	if "--native-vat-tiers" in OS.get_cmdline_user_args():
		var eye := Vector3(2.5, 4.0, 13.0)
		var scores = crowd.native_rows.distance_scores(eye, crowd.units)
		assert(scores[crowd._slots[unit]] == eye.distance_squared_to(unit.get_world_position()))
		print("M4_NATIVE_TIER_DISTANCE_OK")
	var lock = controls.acquire(unit, &"CanMove")
	assert(mover._held_in_range)
	var pos: Vector3 = unit.get_world_position()
	var start: float = mover.pose_store.native.distance_at(mover.pose_slot)
	unit.move_speed *= 0.7
	manager._physics_process(1.0 / 60.0)
	assert(mover._held_in_range and unit.get_world_position() == pos)
	controls.release(lock)
	manager._physics_process(1.0 / 60.0)
	var expected := start + maxf(unit.move_speed, unit.base_move_speed * 0.35) / 60.0
	var query = root.get_node("SystemUtil").skill_system.spatial_index._native_query
	if CombatRuntime.has(&"native-first"):
		var result = query.first_candidates([unit], unit.get_script())
		assert(result != null and result[0] == [unit] and result[1] == unit.remaining_path_distance())
		assert(query.first_candidates([unit], null) == null)
	mover.restore_motion()
	if CombatRuntime.has(&"native-first"):
		assert(query.first_candidates([unit], unit.get_script()) == null)
		print("M4_FIRST_OK")
	assert(is_equal_approx(mover.progress, expected))
	print("M4_PRESERVED_RANGE_OK")


func _check_death_bank(main, level, definition) -> void:
	var batch = load("res://System/unit_system/crowd_vat.gd").new()
	level.add_child(batch)
	assert(batch.prepare_model(definition, main.player_controller, 1))
	assert(batch._death_rows != null, "Expected a non-looping bone-only death clip")
	var actor = main.unit_system.create_unit(definition, 1)
	level.add_child(actor)
	actor.global_position = Vector3(70.0, 1.0, 30.0)
	actor._sim_active = true
	actor._ap.play(definition.anim_walk)
	assert(batch.attach_actor(actor) and batch.park_actor(actor))
	var ref_pose: Transform3D = actor.get_world_transform()
	ref_pose.origin += Vector3(2, 1, 3)
	actor.teleport(ref_pose)
	var observed := []
	actor.logical_death.connect(func(dead): observed.append(dead.global_transform))
	actor.do_logical_death()
	assert(observed == [ref_pose] and not actor.is_alive())
	assert(actor.crowd_death_finish.is_valid() and batch._death_count == 1)
	var completed := []
	var signal_name := "physic_dead:" + str(actor.get_instance_id())
	actor.connect(signal_name, func(dead): completed.append(dead))
	assert(actor.get_animation_controller().get_active_semantic() == &"death")
	var rig = batch._parked[actor]
	var old_player := rig.get_node(batch._player_path) as AnimationPlayer
	if CombatRuntime.has(&"unit-pool"):
		old_player.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_MANUAL
		old_player.speed_scale = 3.0
	var old_id: int = actor.get_instance_id()
	var old_reference := preload("res://System/combat/unit_reference.gd").of(actor)
	batch.release_actor(actor)
	var replacement
	if CombatRuntime.has(&"unit-pool"):
		assert(batch._rig_count == 1)
		assert(old_player.callback_mode_process == batch._initial_mode and old_player.speed_scale == 1.0)
		replacement = main.unit_system.create_unit(definition, 1)
		assert(batch.pool_hits == 1 and batch._rig_count == 0)
		assert(old_reference.get_ref() == actor)
		assert(preload("res://System/combat/unit_reference.gd").of(actor) == old_reference)
		assert(preload("res://System/combat/unit_reference.gd").of(replacement) != old_reference)
		var contact = load("res://System/damage_system/damage_ctx.gd").new(actor, replacement, 1.0)
		assert(contact._source_ref == old_reference and contact._target_ref == preload("res://System/combat/unit_reference.gd").of(replacement))
		assert(replacement.get_node(batch._visual_path) == rig and replacement.get_instance_id() != old_id)
		assert(replacement.has_node("AttackedScope/CollisionShape3D") and replacement.has_node("LevelComp"))
		level.add_child(replacement)
		assert(replacement.is_inside_tree() and replacement.is_alive() and replacement._ap != null)
		replacement._sim_active = true
		replacement._ap.play(definition.anim_walk)
		assert(batch.attach_actor(replacement) and batch.park_actor(replacement))
		assert(batch._death_count == 1 and batch._free_count == 0)
	batch._process(batch._death_length * 0.5)
	assert(actor.visible and batch._death_visual.multimesh.visible_instance_count == 1)
	var packed: PackedFloat32Array = batch._death_rows.pack(batch._clock)
	assert(is_equal_approx(packed[12], 0.5) and packed[14] == 2.0)
	batch._process(batch._death_length * 0.5)
	assert(not actor.visible and not actor.crowd_death_finish.is_valid())
	assert(completed == [actor] and actor._crowd_retire_timer == null)
	assert(actor.get_animation_controller().is_dead_locked())
	assert(batch._death_visual.multimesh.visible_instance_count == 0 and batch._death_count == 0 and batch._death_actors[0] == null)
	if replacement != null:
		assert(replacement.is_alive() and replacement.visible)
		replacement.do_logical_death()
		assert(batch._death_count == 1)
		batch.release_actor(replacement)
		batch._process(batch._death_length)
		assert(not replacement.visible and batch._rig_count == 1 and batch._death_count == 0)
		print("M4_UNIT_POOL_OK")
	assert(batch._free_count == 1)
	batch.free()
	print("M4_VAT_DEATH_OK")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	var native := CombatRuntime.has(&"native-crowd-buffer")
	if native and not ClassDB.class_exists(&"TDCrowdBuffer"):
		var descriptor := "res://.godot/native-flight/flight_step.gdextension"
		if "--stage" in OS.get_cmdline_user_args():
			descriptor = descriptor.replace("native-flight/", "native-flight-stage/")
		GDExtensionManager.load_extension(ProjectSettings.globalize_path(descriptor))
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	if CombatRuntime.has(&"merge-vat-surfaces"):
		_check_merged_surfaces(level)
	await create_timer(0.5).timeout
	var units: Array[Node3D] = []
	var definition = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	if CombatRuntime.has(&"vat-deaths"):
		_check_death_bank(main, level, definition)
	for i in 104:
		var enemy = main.unit_system.create_unit(definition, 1)
		level.add_child(enemy)
		enemy._sim_active = CombatRuntime.has(&"pose-authority")
		enemy.position = Vector3(i, 0, 0)
		units.append(enemy)
	if CombatRuntime.has(&"sparse-hud"):
		var hud = get_first_node_in_group("screen_health_bars")
		var sampled = units[0]
		var id: int = sampled.get_instance_id()
		sampled.max_health = 1000
		sampled.health = 620
		hud._process(1.0)
		var state = hud.states[id]
		assert(state.visible_in_hud and state.hp_text == "620 / 1000" and is_equal_approx(state.trail_ratio, 0.62))
		assert(hud._visible_ids.has(id) and not hud._active_ids.has(id))
		sampled.health = 300
		hud._process(0.1)
		assert(hud._active_ids.has(id) and state.hp_text == "300 / 1000")
		hud._process(1.0)
		assert(not hud._active_ids.has(id) and hud._visible_ids.has(id))
		sampled.health = 1000
		hud._process(1.0)
		assert(not hud._visible_ids.has(id))
		print("M4_SPARSE_HUD_OK")
	var text_system = root.get_node("SystemUtil").floating_text_system
	text_system.reset_session()
	var first = text_system.spawn_damage(units[0], Vector3.ZERO, 3.0)
	for i in range(1, 8):
		assert(text_system.spawn_damage(units[i], Vector3.ZERO, 3.0) != null)
	assert(text_system.spawn_damage(units[8], Vector3.ZERO, 3.0) == null)
	assert(text_system.spawn_damage(units[0], Vector3.ZERO, 7.0) == first)
	assert(first.accumulated_value == 10.0)
	var damage = load("res://System/damage_system/damage_ctx.gd")
	assert(text_system.spawn_damage(units[8], Vector3.ZERO, 4.0, damage.DamageType.SPELL_CRITICAL) != null)
	var first_id: int = units[0].get_instance_id()
	var second = text_system.spawn_damage(units[0], Vector3.ZERO, 4.0, damage.DamageType.SPELL_CRITICAL)
	assert(second != null and text_system._bucket_channels[first_id] == (1 | 16))
	text_system._recycle_instance(first)
	assert(not text_system.normal_damage_saturated(first_id))
	text_system._recycle_instance(second)
	assert(text_system._target_fan_slots.has(first_id) and text_system.normal_damage_saturated(first_id))
	text_system.reset_session()
	assert(text_system._bucket_channels.is_empty())
	assert(text_system._fan_ids.is_empty() and text_system._active_buckets.is_empty())
	print("M4_DAMAGE_TEXT_BUDGET_OK")
	var vat = load("res://System/unit_system/crowd_vat.gd").new()
	level.add_child(vat)
	var ready: bool = vat.setup(units, root.get_camera_3d(), main.player_controller)
	assert(ready and vat._parked.size() == 8)
	if native:
		assert(vat.native_rows != null)
	if CombatRuntime.has(&"packed-vat-tiers"):
		var original_large: Dictionary = vat._large.duplicate()
		for modulus in [1, 7, 109]:
			var scores := {}
			for i in units.size():
				scores[units[i]] = float((i * 47) % modulus)
			vat._packed_tiers = false
			vat._select_near(units.duplicate(), scores)
			var reference: Dictionary = vat._large.duplicate()
			vat._packed_tiers = true
			vat._select_near(units.duplicate(), scores)
			assert(reference == vat._large and vat._large.size() == 96)
		vat._large = original_large
		print("M4_VAT_TIERS_OK")
	var far: Array = vat._parked.keys()
	if CombatRuntime.has(&"quiet-strikes"):
		_check_cohort(main, level, units, far)
	if native:
		var rows: PackedFloat32Array = vat.native_rows.pack(0.0)
		for i in far.size():
			var t: Transform3D = far[i].global_transform
			for row in 3:
				for col in 3:
					assert(is_equal_approx(rows[i * 16 + row * 4 + col], t.basis[col][row]))
				assert(is_equal_approx(rows[i * 16 + row * 4 + 3], t.origin[row]))
	if CombatRuntime.has(&"pose-authority"):
		var unit = far[0]
		assert(unit._mover.pose_authority)
		var original: Vector3 = unit.global_position
		var expected := Vector3(-8.25, 1.0, 12.5)
		unit._mover._sampled_steer = Vector3.RIGHT
		unit._mover.commit_sample(0.1, 1.0, 1.0, expected)
		assert(unit.global_position == original and unit.get_world_position() == expected)
		assert(unit.get_selection_aabb().get_center().distance_to(expected) < 5.0)
		assert(main.skill_system.spatial_index.query_radius(&"enemy", expected, 0.1).has(unit))
		if CombatRuntime.has(&"native-spatial"):
			var index = main.skill_system.spatial_index
			var query = index._native_query
			if CombatRuntime.has(&"native-overlap"):
				var present := {unit.get_instance_id(): true, far[2].get_instance_id(): true}
				var current := {}
				var hits := [unit, far[1], far[2]]
				assert(query.overlap_prefix(hits, 0, 0.5, 1.5, present, current) == 1)
				assert(current.has(unit.get_instance_id()))
				var next_id: int = far[2].get_instance_id()
				var y: float = far[2].get_world_position().y
				assert(query.overlap_prefix(hits, 2, y + 1.0, y + 2.0, present, current) == 3)
				assert(query.departures(present, current) == [next_id])
				print("M4_OVERLAP_PREFIX_OK")
				if CombatRuntime.has(&"fused-aura"):
					var buckets := [[far[2], far[1], unit]]
					var tail := []
					current.clear()
					assert(not query.collect_aura(buckets, expected, INF, -INF, INF, present, current, tail))
					assert(current.keys() == [unit.get_instance_id()] and tail == [far[1], far[2]])
					# A first entry callback can move the last member above the cylinder.
					var saved: Vector3 = far[2].get_world_position()
					var move_after_entry := func():
						far[2]._mover.commit_sample(0.1, 1.0, 1.0, saved + Vector3.UP * 8)
					move_after_entry.call()
					assert(query.overlap_prefix(tail, 1, -INF, y + 1.0, present, current) == 2)
					assert(query.departures(present, current) == [next_id])
					far[2]._mover.commit_sample(0.1, 1.0, 1.0, saved)
					current.clear()
					tail.clear()
					var complete := present.duplicate()
					complete[far[1].get_instance_id()] = true
					assert(query.collect_aura(buckets, expected, INF, -INF, INF, complete, current, tail))
					assert(tail.is_empty() and current.is_empty())
					assert(not query.collect_aura([[far[1], unit]], expected, INF, -INF, INF, complete, current, tail))
					assert(query.departures(complete, current) == [next_id])
					print("M4_FUSED_AURA_OK")
					if CombatRuntime.has(&"aura-roster"):
						var roster = ClassDB.instantiate(&"TDAuraRoster")
						assert(roster.begin_scan() == 0)
						for hit in hits:
							assert(roster.touch(hit.get_instance_id()))
							assert(not roster.touch(hit.get_instance_id()))
						assert(roster.begin_scan() == 3)
						assert(query.collect_aura(buckets, expected, INF, -INF, INF, {}, {}, [], roster))
						assert(roster.finish_scan().is_empty())
						assert(roster.begin_scan() == 3)
						assert(not query.collect_aura([[unit]], expected, INF, -INF, INF, {}, {}, [], roster))
						assert(roster.finish_scan() == [far[1].get_instance_id(), next_id])
						assert(roster.begin_scan() == 1)
						for id in range(1, 2049):
							assert(roster.touch(id))
						assert(roster.finish_scan() == [unit.get_instance_id()])
						assert(roster.begin_scan() == 2048)
						for id in range(2, 2049, 2):
							assert(not roster.touch(id))
						assert(roster.finish_scan() == range(1, 2049, 2))
						roster.clear()
						assert(roster.begin_scan() == 0)
						print("M4_AURA_ROSTER_OK")
				if CombatRuntime.has(&"native-capped-aura"):
					_check_capped(main, query, hits)
			assert(query != null)
			if "--native-bursts" in OS.get_cmdline_user_args():
				var actors := [far[2], unit, far[1], units[3]]
				var script = unit.get_script()
				var radius: float = far[1].get_world_position().distance_to(expected)
				var ordered := actors.filter(func(u): return u.get_world_position().distance_to(expected) <= radius)
				assert(query.burst_targets(actors, expected, radius, PackedByteArray([1,1,1,1]), script) == ordered)
				assert(query.burst_targets(actors, expected, radius, PackedByteArray([0,0,0,0]), script) == [])
				assert(query.burst_targets([unit, level], expected, radius, PackedByteArray([1,1]), script) == null)
				print("M4_NATIVE_BURST_OK")
			for probe in [expected, original, Vector3.ZERO, Vector3(50, 5, 2)]:
				for radius in [0.0, 1.0, 8.0, 17.5, 120.0]:
					for planar in [false, true]:
						var actual: Array = index.query_radius_unordered(&"enemy", probe, radius, planar)
						index._native_query = null
						var reference: Array = index.query_radius_unordered(&"enemy", probe, radius, planar)
						index._native_query = query
						assert(actual == reference)
			for point in [Vector3.ZERO, Vector3(55, 0, 0)]:
				var sorted: Array = index.query_radius(&"enemy", point, 120.0, true)
				index._native_query = null
				assert(sorted.size() > 16 and sorted == index.query_radius(&"enemy", point, 120.0, true))
				index._native_query = query
			print("M4_NATIVE_SPATIAL_OK")
		assert(vat.native_rows.pack(0.0)[3] == expected.x)
		if CombatRuntime.has(&"native-shadows"):
			var director = level.get_node("CrowdVisualDirector")
			var shadows: PackedFloat32Array = director._shadow_rows.pack_shadows()
			var found := false
			for i in director._shadow_rows.count():
				if shadows[i * 12 + 3] == expected.x and shadows[i * 12 + 11] == expected.z:
					found = true
			assert(found)
			var visible_count: int = director._shadow_rows.count()
			unit.hide()
			director._shadow_rows.pack_shadows()
			assert(director._shadow_rows.count() == visible_count - 1)
			unit.show()
			print("M4_SHADOW_POSE_OK")
		var visual := Node3D.new()
		var place := preload("res://System/unit_system/world_pose.gd")
		place.attach_visual(unit, visual)
		assert(visual.global_position == expected)
		var follower = level.get_node("CrowdVisualDirector")
		assert(follower._follow_counts.has(unit))
		visual.free()
		assert(not follower._follow_counts.has(unit))
		print("M4_ATTACHED_VISUAL_OK")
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
	if CombatRuntime.has(&"pose-authority"):
		assert(far[0].global_position == Vector3(-8.25, 1.0, 12.5))
	assert(far[0].has_node("Ghost2") and far[0]._ap != null)
	far[1].show_selected_circle()
	vat._process(0.0)
	assert(far[1].has_node("Ghost2"))
	var controls = main.buff_system.buff_service.control_service
	var lock = controls.acquire(far[2], &"CanMove")
	assert(not controls.is_allowed(far[2], &"CanMove"))
	if CombatRuntime.has(&"vat-controls"):
		assert(vat._controlled.has(far[2]) and not far[2].has_node("Ghost2"))
		vat._on_hover(far[2])
		assert(not vat._controlled.has(far[2]))
	assert(far[2].has_node("Ghost2"))
	controls.release(lock)
	assert(controls.is_allowed(far[2], &"CanMove"))
	if CombatRuntime.has(&"preserve-ranges"):
		_check_preserved_range(far[6], controls, level)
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
