extends SceneTree

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var descriptor := "res://.godot/native-flight/flight_step.gdextension"
	GDExtensionManager.load_extension(ProjectSettings.globalize_path(descriptor))
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	await create_timer(0.5).timeout
	var canvas := SubViewport.new()
	canvas.size = Vector2i(960, 540)
	canvas.own_world_3d = true
	canvas.transparent_bg = true
	canvas.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	root.add_child(canvas)
	var camera := Camera3D.new()
	camera.cull_mask = 0
	canvas.add_child(camera)
	var hud = load("res://Components/health_bar/screen_health_bars.gd").new()
	canvas.add_child(hud)
	await process_frame
	await process_frame
	hud.set_process(false)
	var resource = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var actors := []
	for i in 48:
		var actor = main.unit_system.create_unit(resource, 1)
		level.add_child(actor)
		actor.position = Vector3((i % 8 - 3.5) * 4, (i / 8 - 2.5) * 2.5, -21 - (i % 3) * 2)
		actor.max_health = 1000
		actor.health = [1, 25, 500, 750, 950, 970][i % 6]
		actors.append(actor)
	paused = true
	hud.states.clear()
	for actor in actors:
		hud.register_unit(actor)
		var state = hud.states[actor.get_instance_id()]
		state.trail_ratio = minf(1.0, state.hp_ratio + 0.2)
	hud._on_hovered_target_changed(actors[2])
	var first := await _compare(canvas, hud, "plain", 1)
	var next := false
	if first:
		# Match 1920x1080 in the project's stretched canvas. Mix all digits
		# with selected, hovered and priority enemies in compact mode.
		canvas.oversampling_override = 1.40625
		for i in actors.size():
			var state = hud.states[actors[i].get_instance_id()]
			state.level = [1, 10, 24, 36, 57, 89, 123, 456][i % 8]
			state.is_priority_enemy = (i % 8 == 0)
			state.is_selected = (i == 3)
			state.reconcile(hud._ally_group, 1)
		next = await _compare(canvas, hud, "scaled", 8)
	var detached := await _world_smoke(canvas, hud) if first and hud._atlas != null else false
	paused = false
	canvas.queue_free()
	await main.level_controller.return_to_menu()
	if first and next and detached:
		print("M4_HUD_DIGIT_ATLAS_OK")
	quit(0 if first and next and detached else 1)


func _world_smoke(canvas: SubViewport, hud) -> bool:
	var world = ClassDB.instantiate(&"TDCombatWorld")
	var specs := PackedFloat64Array()
	specs.resize(40)
	for i in 2:
		specs[i * 20] = 100.0
		specs[i * 20 + 6] = 50.0
		specs[i * 20 + 15] = 1 + i
		specs[i * 20 + 16] = 1.0
	if not world.start_session(100, 64) or not world.register_specs(1, specs, PackedFloat64Array(), PackedFloat64Array()):
		return false
	if not world.set_path(PackedVector3Array([Vector3(-14, 0, -22), Vector3(14, 0, -22)]),
			PackedVector3Array([Vector3.UP, Vector3.UP]), PackedFloat32Array([0, 28])):
		return false
	var ids := PackedInt32Array()
	var progress := PackedFloat64Array()
	var offsets := PackedFloat64Array()
	for i in 40:
		ids.append(2 if i == 0 else 1)
		progress.append(4.0 * (i % 8))
		offsets.append(3.0 * (i / 8 - 2))
	var handles: PackedInt64Array = world.spawn_batch(ids, 1, progress, offsets)
	if handles.size() != 40:
		return false
	hud.states.clear()
	hud._world = world
	hud.set_world_anchors(PackedFloat32Array([1.5, 1.8]))
	await _capture(canvas, hud, "world-hidden")
	if hud._world_visible != 0 or not hud.set_world_level(handles[1], 15):
		return false
	# Shield damage alone is enough to reveal a bar. In a crowd, only
	# priority, hovered or selected rows show full HP labels.
	var hit: RefCounted = ClassDB.instantiate(&"TDDamageCommand")
	hit.category = 1
	hit.base = 1
	if world.submit_damage_batch(handles, hit, null, Callable()) != handles.size():
		return false
	hud.set_world_focus(handles[1], PackedInt64Array([handles[2]]))
	await _capture(canvas, hud, "world-focus")
	var before: Vector2i = hud._hud_geometry.atlas_counts()
	if hud._world_visible != handles.size() or not hud.states.is_empty() or before != Vector2i(145, 3):
		push_error("World HUD coverage failed: %d bars, %s glyphs/values" % [hud._world_visible, before])
		return false
	# A replacement cannot inherit focus, trail damage or level from a
	# retired slot, even if the old UI handle remains selected.
	var stale := handles[1]
	if world.retire_batch(PackedInt64Array([stale])) != 1:
		return false
	var fresh: PackedInt64Array = world.spawn_batch(PackedInt32Array([1]), 1, PackedFloat64Array([4]), PackedFloat64Array([-6]))
	if fresh.size() != 1 or hud.set_world_level(stale, 99) or world.submit_damage_batch(fresh, hit, null, Callable()) != 1:
		return false
	await _capture(canvas, hud, "world-reused")
	var after: Vector2i = hud._hud_geometry.atlas_counts()
	world.end_session()
	await _capture(canvas, hud, "world-closed")
	var ok: bool = after == Vector2i(122, 2) and hud._world_visible == 0
	print("M4_HUD_WORLD ", ok, " initial=", before, " reused=", after)
	return ok


func _compare(canvas: SubViewport, hud, scenario: String, value_lines: int) -> bool:
	hud._native_hud = false
	hud._hud_geometry = null
	var suffix := "" if scenario == "plain" else "-" + scenario
	var reference := await _capture(canvas, hud, "reference" + suffix)
	hud._native_hud = true
	hud._prepare_geometry()
	for frame in 6:
		await RenderingServer.frame_post_draw
		if hud._atlas != null:
			break
	if hud._atlas == null or hud._hud_geometry == null or reference.get_used_rect().size.x < 500:
		push_error("Missing visible actors or native digit atlas")
		return false
	var candidate := await _capture(canvas, hud, "native" + suffix)
	var counts: Vector2i = hud._hud_geometry.atlas_counts()
	print("M4_HUD_ATLAS ", scenario, " scale=", hud._atlas_scale, " glyphs=", counts.x, " values=", counts.y)
	if hud._enemy_draws.size() != 48 or counts.x <= 96 or counts.y != value_lines:
		push_error("Incomplete numeric atlas coverage")
		return false
	var a := reference.get_data()
	var b := candidate.get_data()
	if a.size() != b.size() or a.size() != 960 * 540 * 4:
		push_error("Unexpected HUD capture format")
		return false
	var changed := 0
	var peak := 0
	for i in a.size():
		var error := absi(a[i] - b[i])
		if error > 0:
			changed += 1
			peak = maxi(peak, error)
	print("M4_HUD_DIFF channels=", changed, " max=", peak)
	# A textured triangle can round a sampled channel one UNORM8 step
	# differently. Report exact parity separately from this visual bound.
	var exact := changed == 0
	var visual := peak <= 1 and changed * 100000 <= a.size()
	if visual:
		print("M4_HUD_VISUAL_OK exact=", exact)
	return exact if "--strict-pixels" in OS.get_cmdline_user_args() else visual


func _capture(canvas: SubViewport, hud: Control, label: String) -> Image:
	hud.queue_redraw()
	await RenderingServer.frame_post_draw
	var result := canvas.get_texture().get_image()
	result.save_png("res://.godot/m4-hud-%s.png" % label)
	return result
