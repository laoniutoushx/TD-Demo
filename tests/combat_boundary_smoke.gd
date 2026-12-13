extends SceneTree

const HIT_SOUND := "击中 拳头 打击 重击 01_爱给网_aigei_com"

class PhysicsLaunchProbe extends Node:
	var launch: Callable

	func _physics_process(_delta: float) -> void:
		set_physics_process(false)
		launch.call()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	var util := load("res://Scripts/utils/CommonUtil.gd")
	var tower = main.unit_system.create_unit(load("res://Unit/turret/resources/prototype_repeater.tres"), 0)
	level.turret_manager.add_child(tower)
	tower.position = Vector3.ZERO
	tower.set_physics_process(false)
	tower.projectile_speed = 10000.0
	tower.bounce_distance = 6.0
	var definition := load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var first = main.unit_system.create_unit(definition, 1)
	var second = main.unit_system.create_unit(definition, 1)
	for unit in [first, second]:
		level.add_child(unit)
		unit.set_physics_process(false)
		unit._sim_active = false
		unit.max_health = 10000.0
		unit.health = unit.max_health
	first.position = Vector3(4.0, 0.0, 0.0)
	second.position = Vector3(7.0, 0.0, 0.0)
	main.skill_system.spatial_index.update_unit(&"enemy", first)
	main.skill_system.spatial_index.update_unit(&"enemy", second)
	await physics_frame
	if "--native-flight-step" in OS.get_cmdline_user_args():
		assert(main.barrage_system.native_flight_step_enabled())
		var kernel: RefCounted = main.barrage_system._native_flight
		var empty: Array = kernel.call(&"step", PackedVector3Array(), PackedVector3Array(), PackedFloat64Array(), PackedFloat64Array(), PackedFloat64Array(), 0.1)
		assert(empty.size() == 3 and empty[0].is_empty())
		var endpoints := PackedVector3Array([Vector3.ZERO, Vector3.RIGHT * 4.0, Vector3.FORWARD])
		var starts := PackedVector3Array([Vector3.ZERO, Vector3.ZERO, Vector3.ZERO])
		var rows: Array = kernel.call(&"step", starts, endpoints, PackedFloat64Array([0.0, 0.0, 0.5]), PackedFloat64Array([1.0, 8.0, 2.0]), PackedFloat64Array([4.0, 2.0, 0.0]), 0.25)
		assert(rows[0][1].is_equal_approx(Vector3(2.0, 0.5, 0.0)))
		assert(rows[1][1] == 0.5 and rows[2] == PackedByteArray([1, 0, 1]))
	if "--managed-skill-projectiles" in OS.get_cmdline_user_args():
		var projectile_script := load("res://System/skill_system/domain/SkillProjectile.gd")
		var ordered_hits: Array[int] = []
		for index in 3:
			var skill_projectile = projectile_script.acquire_or_new()
			level.turret_manager.add_child(skill_projectile)
			skill_projectile.configure(tower, first, null, 10000.0)
			assert(skill_projectile._managed_ticket != 0 and not skill_projectile.is_physics_processing())
			skill_projectile.hit.connect(func(_victim: Object) -> void: ordered_hits.append(index))
		for tick in 3:
			await physics_frame
		assert(ordered_hits == [0, 1, 2])
		var launch_ticks: Array[int] = []
		var probe := PhysicsLaunchProbe.new()
		probe.launch = func() -> void:
			for managed in [false, true]:
				main.barrage_system.managed_skill_projectiles_enabled = managed
				var skill_projectile = projectile_script.acquire_or_new()
				level.turret_manager.add_child(skill_projectile)
				skill_projectile.configure(tower, first, null, 10000.0)
				skill_projectile.hit.connect(func(_victim: Object) -> void: launch_ticks.append(Engine.get_physics_frames()))
		root.add_child(probe)
		root.move_child(probe, main.get_index())
		for tick in 4:
			await physics_frame
		assert(launch_ticks.size() == 2 and launch_ticks[0] == launch_ticks[1],
			"Managed and legacy projectiles must first hit on the same physics tick: %s" % [launch_ticks])
		probe.queue_free()
	var mark: Marker3D = util.get_fire_pos(tower)[0]
	var damage = main.damage_system
	if main.barrage_system.missile_multimesh_enabled:
		var saved_speed: float = tower.projectile_speed
		tower.projectile_speed = 0.1
		assert(main.barrage_system.launch_flight(tower, tower.global_position, second, mark, Callable()))
		var visual: Node3D = main.barrage_system._flights.back().visual
		var body: MeshInstance3D = visual.get_node("SM_Bullet_07_Bullets_M_0")
		var trail: GPUParticles3D = visual.get_node("RibbonTrail")
		assert(not body.visible and trail.emitting)
		await process_frame
		await process_frame
		var batches: Array = main.barrage_system._missile_batches.values()
		assert(batches.size() == 1 and batches[0].node.multimesh.visible_instance_count == 1)
		main.barrage_system.reset_session()
		tower.projectile_speed = saved_speed
	var resolver := load("res://System/damage_system/damage_resolver.gd")
	var roles: Dictionary = {}
	resolver.damage_trace = func(hit: Dictionary) -> void:
		roles.get_or_add(hit["attack_id"], []).append(hit["role"])
	var completed := [0]
	var on_complete := func() -> void: completed[0] += 1
	tower.bounce_times = 0
	assert(damage._launch_attack(tower, first, mark, "none", &"primary", on_complete))
	for tick in 20:
		await physics_frame
	assert(completed[0] == 1 and roles.get("none") == ["primary"],
		"primary completion must fire once: count=%d, hits=%s" % [completed[0], roles])

	assert(damage._launch_attack(tower, first, mark, "bounce", &"primary", on_complete))
	tower.bounce_times = 1
	for tick in 20:
		await physics_frame
	assert(completed[0] == 2 and roles.get("bounce") == ["primary", "bounce"],
		"completion waits for both the primary and the bounce: %s" % [roles])
	resolver.damage_trace = Callable()
	tower.bounce_times = 0
	var arrival_order: Array[int] = []
	var arrival_ticks: Array[int] = []
	for index in 3:
		assert(damage._launch_attack(tower, second, mark, "ordered_%d" % index, &"primary",
			func() -> void:
				arrival_order.append(index)
				arrival_ticks.append(Engine.get_physics_frames())
		))
	for tick in 20:
		await physics_frame
		if arrival_order.size() == 3:
			break
	assert(arrival_order == [0, 1, 2], "Same-step hit order changed: %s" % [arrival_order])
	assert(arrival_ticks[0] == arrival_ticks[2], "Expected all three hits in one physics tick: %s" % [arrival_ticks])

	var start_round: int = tower.runtime.attack_counter
	var inside: Vector3 = Vector3.RIGHT * (tower.attack_range - 0.01)
	assert(damage.attack_delay(tower) > 0.0)
	for offset in [0.1, 1.51]:
		second.global_position = tower.global_position + inside
		assert(tower.can_fire_at(second))
		damage.action(tower, second)
		second.global_position = tower.global_position + Vector3.RIGHT * (tower.attack_range + offset)
		assert(not tower.can_fire_at(second))
		for tick in 24:
			await physics_frame
		assert(tower.runtime.attack_counter == start_round + 1)
	second.position = Vector3(7.0, 0.0, 0.0)

	assert(damage._launch_attack(tower, first, mark, "leave", &"primary", on_complete))
	level.remove_child(first)
	await physics_frame
	await physics_frame
	assert(completed[0] == 3)
	first.free()

	var port = main.skill_system.presentation_port
	var cue = load("res://System/combat/presentation_definition.gd").new()
	var effect := Node3D.new()
	cue.vfx = PackedScene.new()
	cue.vfx.pack(effect)
	effect.free()
	cue.attach_point = &"world"
	var ctx = load("res://System/combat/execution_context.gd").new()
	ctx.origin_pos = Vector3.ONE
	var old: Dictionary = port.emit(cue, ctx)
	var old_record: Dictionary = port._handles[old["id"]]
	var vfx: Node3D = old_record["vfx_ref"].get_ref()
	main.vfx_system.recycle_vfx(vfx)
	var current: Dictionary = port.emit(cue, ctx)
	assert(port._handles[current["id"]]["vfx_ref"].get_ref() == vfx)
	port.update(old, {&"position": Vector3.ZERO})
	port.stop(old)
	assert(vfx.global_position == Vector3.ONE and not vfx.has_meta(&"vfx_pooled"))
	port.stop(current)
	var types := load("res://System/combat/combat_types.gd")
	var world_sparks: Node3D = main.vfx_system.create_vfx("hit_sparks", null, true)
	assert(world_sparks.get_parent() == main.vfx_system and world_sparks.is_inside_tree())
	var sparks_generation: int = main.vfx_system.vfx_generation(world_sparks)
	main.vfx_system.recycle_vfx(world_sparks)
	assert(world_sparks.get_parent() == main.vfx_system and not world_sparks.visible)
	assert(main.vfx_system.create_vfx("hit_sparks", null, true) == world_sparks)
	assert(main.vfx_system.vfx_generation(world_sparks) > sparks_generation)
	main.vfx_system.recycle_vfx(world_sparks)
	assert(main.vfx_system.create_vfx("hit_sparks", null) == world_sparks)
	assert(world_sparks.get_parent() == null)
	main.vfx_system.recycle_vfx(world_sparks)

	var lightning_targets: Array = []
	for index in 25:
		var unit = main.unit_system.create_unit(definition, 1)
		level.add_child(unit)
		unit.set_physics_process(false)
		unit._sim_active = false
		unit.max_health = 10000.0
		unit.health = unit.max_health
		unit.global_position = Vector3(8.0 + index, 0.0, 0.0)
		main.skill_system.spatial_index.update_unit(&"enemy", unit)
		lightning_targets.append(unit)
	var bolt_frames: Dictionary = {}
	var bolt_nodes: Array[Node3D] = []
	var record_bolt := func(node: Node3D, key: String, _pool_hit: bool) -> void:
		if key == "vfx_sky_lightning_running":
			bolt_nodes.append(node)
			var frame := Engine.get_process_frames()
			bolt_frames[frame] = int(bolt_frames.get(frame, 0)) + 1
	main.vfx_system.pressure_vfx_acquired.connect(record_bolt)
	var lightning_script := load("res://System/combat/effects/sky_lightning_strike_effect.gd")
	var lightning = lightning_script.new()
	lightning.strike_mode = lightning_script.StrikeMode.ALL_ENEMIES
	lightning.audio_impact = ""
	var lightning_context = load("res://System/combat/execution_context.gd").create_for_cast(ctx.session_id, 0, tower)
	var lightning_runtime = lightning.create_runtime(lightning_context)
	lightning_runtime.start(lightning_context)
	lightning_runtime = null
	assert(bolt_frames.is_empty() and lightning_targets[0].health < lightning_targets[0].max_health)
	# The captured impact position must still play if the target leaves before its cue.
	lightning_targets.pop_back().free()
	for frame in 4:
		await process_frame
	main.vfx_system.pressure_vfx_acquired.disconnect(record_bolt)
	assert(bolt_frames.values() == [12, 12, 2], "Expected all 26 bolts across three frames: %s" % [bolt_frames])
	var bolt_meshes: Dictionary = {}
	var bolt_materials: Dictionary = {}
	for bolt in bolt_nodes:
		var ribbon: MeshInstance3D = bolt.get_node("BoltMesh")
		bolt_meshes[ribbon.mesh] = true
		bolt_materials[ribbon.material_override] = true
	assert(bolt_meshes.size() == 6 and bolt_materials.size() == 1)
	for mesh: ArrayMesh in bolt_meshes:
		var geometry := mesh.surface_get_arrays(0)
		# Two planes, each with 24 main segments plus four seven-segment branches.
		assert(geometry[Mesh.ARRAY_VERTEX].size() == 416)
		var indices: PackedInt32Array = geometry[Mesh.ARRAY_INDEX]
		assert(indices.size() == 624 and indices[623] == 415)
	for unit in lightning_targets:
		unit.free()

	if DisplayServer.get_name() != "headless":
		var nova = main.vfx_system.create_vfx("frost_nova", 1, true)
		assert(is_instance_valid(nova))
		var ring: MultiMesh = nova._ring_mm.multimesh
		var initial_shards: Array[Transform3D] = []
		for index in ring.instance_count:
			initial_shards.append(ring.get_instance_transform(index))
		nova._position_ring_spikes(3.0, 1.0)
		assert(ring.instance_count == 30)
		for index in ring.instance_count:
			var actual := ring.get_instance_transform(index)
			assert(actual.basis.is_equal_approx(initial_shards[index].basis))
			assert(actual.origin.is_equal_approx(initial_shards[index].origin * 3.0))
		main.vfx_system.recycle_vfx(nova)

	var buff_service = main.buff_system.buff_service
	var refresh = load("res://System/combat/buff_definition.gd").new()
	refresh.buff_id = &"expiry_heap_fixture"
	refresh.stacking = types.StackingPolicy.REFRESH
	refresh.lifetime_mode = types.LifetimeMode.TIMED
	refresh.duration = 0.5
	var initial_heap_size: int = buff_service.pending_timer_count()
	for source in 20:
		buff_service.acquire(refresh, source, tower)
	for repeat in 100:
		buff_service.acquire(refresh, 0, tower)
	assert(buff_service.pending_timer_count() == initial_heap_size + 20)
	buff_service.advance(0.6)
	assert(not buff_service.has_active_group(tower, refresh.buff_id))

	cue.end_mode = types.CueEndMode.FADE
	old = port.emit(cue, ctx)
	port.stop(old)
	main.vfx_system.recycle_vfx(vfx)
	current = port.emit(cue, ctx)
	await create_timer(0.55).timeout
	assert(vfx.is_inside_tree() and not vfx.has_meta(&"vfx_pooled"))
	cue.end_mode = types.CueEndMode.ON_STOP
	port.stop(current)

	cue.end_mode = types.CueEndMode.FADE
	cue.vfx = load("res://VFX/building/vfx_construction_circle.tscn")
	old = port.emit(cue, ctx)
	var circle: Node3D = port._handles[old["id"]]["vfx_ref"].get_ref()
	port.stop(old)
	main.vfx_system.recycle_vfx(circle)
	current = port.emit(cue, ctx)
	assert(port._handles[current["id"]]["vfx_ref"].get_ref() == circle)
	await create_timer(0.55).timeout
	assert(is_instance_valid(circle) and circle.is_inside_tree())
	assert(circle.outer_decal.modulate.a > 0.0)
	port.stop(current)

	cue.vfx = load("res://VFX/weather/vfx_ice_storm_area.tscn")
	old = port.emit(cue, ctx)
	var storm: Node3D = port._handles[old["id"]]["vfx_ref"].get_ref()
	port.stop(old)
	main.vfx_system.recycle_vfx(storm)
	current = port.emit(cue, ctx)
	assert(port._handles[current["id"]]["vfx_ref"].get_ref() == storm)
	await create_timer(2.5).timeout
	assert(is_instance_valid(storm) and storm.is_inside_tree())
	port.stop(current)

	cue.end_mode = types.CueEndMode.ON_STOP
	var wav := AudioStreamWAV.new()
	wav.mix_rate = 8000
	var silence := PackedByteArray()
	silence.resize(8000)
	wav.data = silence
	cue.vfx = null
	cue.audio = wav
	old = port.emit(cue, ctx)
	old_record = port._handles[old["id"]]
	var listener: AudioStreamPlayer3D = old_record["audio_ref"].get_ref()
	listener.finished.emit()
	port._audio_last_ms.clear()
	current = port.emit(cue, ctx)
	assert(port._handles[current["id"]]["audio_ref"].get_ref() == listener)
	port.stop(old)
	assert(listener.stream == wav and listener.is_inside_tree())
	port.stop(current)

	cue.end_mode = types.CueEndMode.FADE
	port._audio_last_ms.clear()
	old = port.emit(cue, ctx)
	listener = port._handles[old["id"]]["audio_ref"].get_ref()
	port.stop(old)
	listener.finished.emit()
	port._audio_last_ms.clear()
	cue.end_mode = types.CueEndMode.ON_STOP
	current = port.emit(cue, ctx)
	assert(port._handles[current["id"]]["audio_ref"].get_ref() == listener)
	await create_timer(0.45).timeout
	assert(listener.stream == wav and is_zero_approx(listener.volume_db))
	port.stop(current)

	var detached := Node3D.new()
	ctx.target_ref = weakref(detached)
	cue.attach_point = &"head"
	port._audio_last_ms.clear()
	assert(port.emit(cue, ctx).is_empty() and port._audio_last_ms.is_empty())
	main.config.sound_volume = 1.0
	util.reset_sfx_voices()
	util.play_audio(detached, HIT_SOUND)
	assert(util._sfx_active.is_empty() and util._sfx_throttle.is_empty())
	level.add_child(detached)
	util.play_audio(detached, HIT_SOUND)
	assert(util._sfx_active.size() == 1)
	level.remove_child(detached)
	assert(util._sfx_active.is_empty())
	detached.free()

	var sounds := [HIT_SOUND, "施法", "fire-ball", "building-placing",
		"musket_fire_4", "魔法击中-YS070510_爱给网_aigei_com"]
	for sound in sounds:
		for attempt in 5:
			util._sfx_throttle.erase(sound)
			util.play_audio(second, sound)
		assert(util._sfx_counts.get(sound) == 4)
	util.play_audio(second, "VIP升级_爱给网_aigei_com")
	assert(util._sfx_active.size() == 24 and not util._sfx_counts.has("VIP升级_爱给网_aigei_com"))

	util.reset_sfx_voices()
	util.play_audio(second, HIT_SOUND)
	assert(util._sfx_active.size() == 1)
	var timeout := Time.get_ticks_msec() + 5000
	while not util._sfx_active.is_empty() and Time.get_ticks_msec() < timeout:
		await process_frame
	assert(util._sfx_active.is_empty(), "finished audio releases its voice")

	util.reset_sfx_voices()
	util.play_audio(second, HIT_SOUND)
	assert(util._sfx_active.size() == 1)
	assert(damage._launch_attack(tower, second, mark, "finish", &"primary", on_complete))
	main.level_controller.finish_battle(false)
	assert(completed[0] == 4 and util._sfx_active.is_empty())
	util.play_audio(second, HIT_SOUND)
	assert(util._sfx_active.size() == 1)
	await main.level_controller.return_to_menu()
	assert(util._sfx_active.is_empty())
	var restarted = main.level_controller.start_prototype()
	util.play_audio(restarted, HIT_SOUND)
	assert(util._sfx_active.size() == 1)
	await main.level_controller.restart_current_level()
	assert(util._sfx_active.is_empty())
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	print("COMBAT_BOUNDARY_OK")
	quit()
