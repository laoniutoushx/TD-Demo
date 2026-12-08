extends SceneTree

const HIT_SOUND := "击中 拳头 打击 重击 01_爱给网_aigei_com"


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
	var mark: Marker3D = util.get_fire_pos(tower)[0]
	var damage = main.damage_system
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

	var buff_service = main.buff_system.buff_service
	var refresh = load("res://System/combat/buff_definition.gd").new()
	refresh.buff_id = &"expiry_heap_fixture"
	refresh.stacking = types.StackingPolicy.REFRESH
	refresh.lifetime_mode = types.LifetimeMode.TIMED
	refresh.duration = 0.5
	var initial_heap_size: int = buff_service._heap_times.size()
	for source in 20:
		buff_service.acquire(refresh, source, tower)
	for repeat in 100:
		buff_service.acquire(refresh, 0, tower)
	assert(buff_service._heap_times.size() == initial_heap_size + 20)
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
