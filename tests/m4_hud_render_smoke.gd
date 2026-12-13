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
	hud._native_hud = false
	hud._hud_geometry = null
	var reference := await _capture(canvas, hud, "reference")
	hud._native_hud = true
	var candidate := await _capture(canvas, hud, "native")
	if hud._hud_geometry == null or hud._enemy_draws.size() != 48 or reference.get_used_rect().size.x < 500:
		push_error("Missing visible actors or native HUD")
		quit(1)
		return
	var a := reference.get_data()
	var b := candidate.get_data()
	if a.size() != b.size() or a.size() != 960 * 540 * 4:
		push_error("Unexpected HUD capture format")
		quit(1)
		return
	var changed := 0
	var peak := 0
	for i in a.size():
		var error := absi(a[i] - b[i])
		if error > 0:
			changed += 1
			peak = maxi(peak, error)
	print("M4_HUD_DIFF channels=", changed, " max=", peak)
	paused = false
	canvas.queue_free()
	await main.level_controller.return_to_menu()
	# A textured triangle can round a sampled channel one UNORM8 step
	# differently. Report exact parity separately from this visual bound.
	var exact := changed == 0
	var visual := peak <= 1 and changed * 100000 <= a.size()
	if visual:
		print("M4_HUD_VISUAL_OK exact=", exact)
	quit(0 if (exact if "--strict-pixels" in OS.get_cmdline_user_args() else visual) else 1)


func _capture(canvas: SubViewport, hud: Control, label: String) -> Image:
	hud.queue_redraw()
	await RenderingServer.frame_post_draw
	var result := canvas.get_texture().get_image()
	result.save_png("res://.godot/m4-hud-%s.png" % label)
	return result
