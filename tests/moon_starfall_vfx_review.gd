extends SceneTree

const OUT_DIR := "H:/Godot/Projects/TD-Demo/.godot/moon_starfall_review"


func _initialize() -> void:
	DirAccess.make_dir_recursive_absolute(OUT_DIR)
	call_deferred("_run")


func _save_shot(tag: String) -> void:
	for _i in range(4):
		await process_frame
	var img: Image = root.get_texture().get_image()
	if img != null:
		var p := "%s/%s.png" % [OUT_DIR, tag]
		var err := img.save_png(p)
		print("[CAPTURE] %s -> err=%d size=%dx%d" % [tag, err, img.get_width(), img.get_height()])


func _spawn_unit(main: Node, parent: Node, res_path: String, group_idx: int, pos: Vector3) -> Node3D:
	var res: Variant = load(res_path)
	var u: Node3D = main.unit_system.create_unit(res, group_idx)
	parent.add_child(u)
	u.set_physics_process(false)
	u.global_position = pos
	var hud := u.get_node_or_null("Hud")
	if is_instance_valid(hud):
		hud.visible = false
	var fc := u.get_node_or_null("FadedCircle3D")
	if is_instance_valid(fc):
		fc.visible = false
	var ri := u.get_node_or_null("RangeIndicator")
	if is_instance_valid(ri):
		ri.visible = false
	return u


func _run() -> void:
	root.size = Vector2i(1280, 720)
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await create_timer(0.45).timeout
	var arena = main.level_controller.next_level("test_arena")
	await create_timer(0.45).timeout

	for child in arena.get_children():
		if child is CanvasLayer:
			child.visible = false
	if is_instance_valid(arena.ui) and is_instance_valid(arena.ui.layer):
		arena.ui.layer.visible = false
	if is_instance_valid(arena.action_bar):
		arena.action_bar.hidden()
	if is_instance_valid(main.message_bar):
		main.message_bar.visible = false
		for mc in main.message_bar.get_children():
			if mc is CanvasLayer or mc is CanvasItem:
				mc.visible = false
	var rts = arena.get_node_or_null("RTSController")
	if is_instance_valid(rts):
		rts.edge_scroll_enabled = false
	var track = arena.get_node_or_null("Path3D/TrackVisual")
	if is_instance_valid(track):
		track.visible = false
	for child in arena.turret_manager.get_children():
		child.queue_free()
	var dlight: DirectionalLight3D = arena.get_node_or_null("DirectionalLight3D") as DirectionalLight3D
	if is_instance_valid(dlight):
		dlight.light_energy = 0.72
	var wenv: WorldEnvironment = arena.get_node_or_null("WorldEnvironment") as WorldEnvironment
	if is_instance_valid(wenv) and wenv.environment != null:
		wenv.environment.ambient_light_energy = 0.30
		wenv.environment.glow_enabled = true
		wenv.environment.glow_intensity = 0.50
		wenv.environment.glow_bloom = 0.14
		wenv.environment.glow_hdr_threshold = 1.25
		if wenv.environment.sky != null and wenv.environment.sky.sky_material is ProceduralSkyMaterial:
			var sm := wenv.environment.sky.sky_material as ProceduralSkyMaterial
			sm.sky_top_color = Color(0.05, 0.08, 0.16, 1.0)
			sm.sky_horizon_color = Color(0.10, 0.14, 0.24, 1.0)
	await process_frame

	var caster: Node3D = _spawn_unit(main, arena.turret_manager, "res://Unit/turret/resources/jingwei_armed_v004.tres", 0, Vector3(-6.0, 0.0, 0.0))
	var e1: Node3D = _spawn_unit(main, arena, "res://Unit/enemy/resources/bull.tres", 1, Vector3(3.0, 0.0, 0.0))
	var e2: Node3D = _spawn_unit(main, arena, "res://Unit/enemy/resources/demon.tres", 1, Vector3(7.5, 0.0, 3.2))
	var e3: Node3D = _spawn_unit(main, arena, "res://Unit/enemy/resources/demon.tres", 1, Vector3(6.0, 0.0, -4.0))

	var cam: Camera3D = arena.get_node("RayPickerCamera") as Camera3D
	var vfx_sys: Variant = main.vfx_system

	# Channel aura + range ring on caster
	var ch: Node3D = vfx_sys.create_vfx("moon_starfall_channel", 1)
	caster.add_child(ch)
	ch.configure(14.0)
	ch.set_channel_state(2.0, 20.0)

	# Shot 1: Wide view of Channel Aura + Range Ring + Enemies (Steps 1 & 2)
	cam.global_position = Vector3(-1.5, 14.5, 22.0)
	cam.look_at(Vector3(-1.0, 0.8, 0.0), Vector3.UP)
	await create_timer(0.20).timeout
	await _save_shot("msf_01_channel_range")

	# Spawn a single-target strike on e1 (with steep sky angle matching diagram Panel 4!)
	var st: Node3D = vfx_sys.create_vfx("moon_starfall_strike", 1)
	arena.add_child(st)
	st.configure(e1, e1.global_position, Vector3(-4.2, 16.0, -1.8))

	# Shot 2: t = 0.08s Target Lock Starlight Gather (Step 3 / t = 0.0s)
	cam.global_position = Vector3(-1.0, 8.2, 15.2)
	cam.look_at(Vector3(0.5, 2.2, 0.0), Vector3.UP)
	st.seek_preview(0.08)
	await _save_shot("msf_02_lock_star_t00")

	# Shot 3: t = 0.28s Sky Star Ignition (t = 0.2s)
	cam.global_position = Vector3(-1.0, 7.8, 21.5)
	cam.look_at(Vector3(0.8, 7.2, 0.0), Vector3.UP)
	st.seek_preview(0.28)
	await _save_shot("msf_03_sky_ignite_t02")

	# Shot 4: t = 0.62s Blazing Meteor Descent with Blue-Violet Fiery Tail (Step 4 / t = 0.6s)
	cam.global_position = Vector3(-1.5, 9.2, 18.5)
	cam.look_at(Vector3(0.5, 3.8, 0.0), Vector3.UP)
	st.seek_preview(0.62)
	await create_timer(0.08).timeout
	await _save_shot("msf_04_meteor_fall_t06")

	# Shot 5: t = 0.81s 5-Layer Impact Burst (Starburst Flash + Moonlight Ring + Shards + Hit Flash) (Step 5 / t = 0.8s)
	cam.global_position = Vector3(-1.0, 8.2, 15.2)
	cam.look_at(Vector3(0.5, 2.0, 0.0), Vector3.UP)
	st.seek_preview(0.81)
	await create_timer(0.08).timeout
	await _save_shot("msf_05_impact_burst_t08")

	# Shot 6: t = 1.00s Decay + Expanding Halo + Twinkling Star Shards (Step 6 / t = 1.0s)
	st.seek_preview(1.00)
	await create_timer(0.08).timeout
	await _save_shot("msf_06_decay_shards_t10")

	st.stop_and_fade()
	ch.stop_and_fade()
	vfx_sys.recycle_vfx(st)
	vfx_sys.recycle_vfx(ch)

	print("MOON_STARFALL_VFX_REVIEW_DONE")
	main.queue_free()
	await process_frame
	quit(0)
