extends SceneTree

var started: int = Time.get_ticks_msec()


func _initialize() -> void:
	call_deferred("_run")


func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - started > 120000:
		push_error("CLASSIC_VFX_REVIEW_TIMEOUT")
		quit(1)
	return false


func _save_shot(name: String) -> void:
	await process_frame
	await process_frame
	await process_frame
	var img: Image = root.get_texture().get_image()
	var path := ProjectSettings.globalize_path("res://.godot/classic_vfx_review/%s.png" % name)
	var err := img.save_png(path)
	print("[CAPTURE] %s -> err=%d size=%dx%d" % [name, err, img.get_width(), img.get_height()])


func _spawn_unit(main: Node, parent: Node, res_path: String, group_idx: int, pos: Vector3) -> Node3D:
	var res: Variant = load(res_path)
	var u: Node3D = main.unit_system.create_unit(res, group_idx)
	parent.add_child(u)
	u.global_position = pos
	u.set_physics_process(false)
	return u


func _run() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://.godot/classic_vfx_review"))
	root.size = Vector2i(1280, 720)

	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await create_timer(0.5).timeout

	var arena = main.level_controller.next_level("test_arena")
	await create_timer(0.5).timeout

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

	var we: WorldEnvironment = arena.get_node_or_null("WorldEnvironment") as WorldEnvironment
	if is_instance_valid(we) and we.environment != null:
		we.environment.ambient_light_energy = 0.28
		we.environment.glow_enabled = true
		we.environment.glow_intensity = 0.48
		we.environment.glow_bloom = 0.14
		we.environment.glow_hdr_threshold = 1.25
		if we.environment.sky != null and we.environment.sky.sky_material is ProceduralSkyMaterial:
			var sm := we.environment.sky.sky_material as ProceduralSkyMaterial
			sm.sky_top_color = Color(0.06, 0.10, 0.18, 1.0)
			sm.sky_horizon_color = Color(0.14, 0.19, 0.28, 1.0)

	arena._on_clear_ally_towers()
	var caster: Node3D = _spawn_unit(main, arena.turret_manager, "res://Unit/turret/resources/jingwei_armed_v004.tres", 0, Vector3(-5.0, 0.0, 0.0))
	var e1: Node3D = _spawn_unit(main, arena, "res://Unit/enemy/resources/bull.tres", 1, Vector3(4.0, 0.0, 0.0))
	var e2: Node3D = _spawn_unit(main, arena, "res://Unit/enemy/resources/demon.tres", 1, Vector3(7.0, 0.0, 2.5))
	var e3: Node3D = _spawn_unit(main, arena, "res://Unit/enemy/resources/demon.tres", 1, Vector3(2.0, 0.0, -3.0))

	var cam: Camera3D = arena.get_node("RayPickerCamera") as Camera3D
	var vfx_sys: Variant = main.vfx_system

	# 1. FROST NOVA (Stages 1, 2, 3)
	cam.global_position = Vector3(0.0, 11.5, 17.5)
	cam.look_at(Vector3(1.0, 0.8, 0.0), Vector3.UP)
	var fn: Node3D = vfx_sys.create_vfx("frost_nova", 1)
	arena.add_child(fn)
	fn.configure(caster.global_position, e1.global_position, 7.5)
	fn.reset_effect()
	fn.seek_preview(0.45)
	await _save_shot("01_frost_nova_s1_gather")
	fn.seek_preview(0.75)
	await create_timer(0.08).timeout
	await _save_shot("01_frost_nova_s2_detonate")
	fn.seek_preview(1.20)
	await create_timer(0.08).timeout
	await _save_shot("01_frost_nova_s3_peak")
	fn.stop_and_fade()
	vfx_sys.recycle_vfx(fn)

	# 2. THREE AURAS SIDE-BY-SIDE (Endurance, Unholy, Devotion)
	var u_left: Node3D = _spawn_unit(main, arena.turret_manager, "res://Unit/turret/resources/jingwei_armed_v004.tres", 0, Vector3(-7.5, 0.0, 0.0))
	var u_mid: Node3D = _spawn_unit(main, arena.turret_manager, "res://Unit/turret/resources/jingwei_armed_v004.tres", 0, Vector3(0.0, 0.0, 0.0))
	var u_right: Node3D = _spawn_unit(main, arena.turret_manager, "res://Unit/turret/resources/jingwei_armed_v004.tres", 0, Vector3(7.5, 0.0, 0.0))
	caster.visible = false; e1.visible = false; e2.visible = false; e3.visible = false
	cam.global_position = Vector3(0.0, 8.8, 16.0)
	cam.look_at(Vector3(0.0, 1.0, 0.0), Vector3.UP)
	var a0: Node3D = vfx_sys.create_vfx("classic_aura", 1); u_left.add_child(a0); a0.configure(0, 3.3, false); a0.seek_preview(0.8)
	var a1: Node3D = vfx_sys.create_vfx("classic_aura", 1); u_mid.add_child(a1); a1.configure(1, 3.3, false); a1.seek_preview(0.8)
	var a2: Node3D = vfx_sys.create_vfx("classic_aura", 1); u_right.add_child(a2); a2.configure(2, 3.3, false); a2.seek_preview(0.8)
	await create_timer(0.20).timeout
	await _save_shot("02_auras_trio")
	u_left.queue_free(); u_mid.queue_free(); u_right.queue_free()
	caster.visible = true; e1.visible = true; e2.visible = true; e3.visible = true

	# 3. BERSERK STRENGTH (Stages 2 & 3)
	caster.global_position = Vector3.ZERO
	e1.visible = false; e2.visible = false; e3.visible = false
	cam.global_position = Vector3(0.0, 5.2, 9.2)
	cam.look_at(Vector3(0.0, 1.5, 0.0), Vector3.UP)
	var bs: Node3D = vfx_sys.create_vfx("berserk_strength", 1)
	caster.add_child(bs)
	bs.bind_unit(caster)
	bs.seek_preview(0.72, 6.0)
	await create_timer(0.18).timeout
	await _save_shot("03_berserk_s2_infuse")
	bs.seek_preview(2.40, 6.0)
	await create_timer(0.18).timeout
	await _save_shot("03_berserk_s3_sustain")
	bs.stop_and_fade()
	vfx_sys.recycle_vfx(bs)

	# 3b. Verify Berserk Strength on selected classic_skills_test_tower (with RangeIndicator + FadedCircle3D visible!)
	caster.visible = false
	var test_tower: Node3D = _spawn_unit(main, arena.turret_manager, "res://Unit/turret/resources/classic_skills_test_tower.tres", 0, Vector3.ZERO)
	var ri := test_tower.get_node_or_null("RangeIndicator")
	if is_instance_valid(ri):
		ri.visible = true
	cam.global_position = Vector3(0.0, 9.5, 14.0)
	cam.look_at(Vector3(0.0, 1.2, 0.0), Vector3.UP)
	var bs_t: Node3D = vfx_sys.create_vfx("berserk_strength", 1)
	test_tower.add_child(bs_t)
	bs_t.bind_unit(test_tower)
	bs_t.seek_preview(0.72, 6.0)
	await create_timer(0.18).timeout
	await _save_shot("03_berserk_turret_selected")
	bs_t.stop_and_fade()
	vfx_sys.recycle_vfx(bs_t)
	test_tower.queue_free()
	caster.visible = true

	# 4. MAGNUS SHOCKWAVE (Stages 1, 3, 4)
	caster.global_position = Vector3(-8.5, 0.0, 0.0)
	e1.visible = true; e2.visible = true; e3.visible = true
	e1.global_position = Vector3(1.5, 0.0, 0.0)
	e2.global_position = Vector3(5.5, 0.0, 1.0)
	e3.global_position = Vector3(8.0, 0.0, -0.8)
	cam.global_position = Vector3(0.0, 10.5, 18.0)
	cam.look_at(Vector3(0.5, 0.8, 0.0), Vector3.UP)
	var sw: Node3D = vfx_sys.create_vfx("magnus_shockwave", 1)
	arena.add_child(sw)
	sw.configure(caster.global_position, Vector3(1.0, 0.0, 0.0), 18.0, 4.0)
	sw.reset_effect()
	sw.seek_preview(0.28)
	await _save_shot("04_shockwave_s1_charge")
	sw.seek_preview(1.05)
	await create_timer(0.10).timeout
	await _save_shot("04_shockwave_s3_push")
	sw.seek_preview(1.48)
	await _save_shot("04_shockwave_s4_trail")
	sw.stop_and_fade()
	vfx_sys.recycle_vfx(sw)

	# 5. WAR STOMP (Stages 2 & 3 + Stun Stars)
	caster.global_position = Vector3.ZERO
	e1.global_position = Vector3(5.2, 0.0, 1.5)
	e2.global_position = Vector3(-5.0, 0.0, 2.0)
	e3.global_position = Vector3(3.0, 0.0, -4.8)
	cam.global_position = Vector3(0.0, 10.5, 16.5)
	cam.look_at(Vector3(0.0, 0.8, 0.0), Vector3.UP)
	var ws: Node3D = vfx_sys.create_vfx("war_stomp", 1)
	arena.add_child(ws)
	ws.global_position = Vector3.ZERO
	ws.configure(9.5)
	ws.reset_effect()
	ws.seek_preview(0.52)
	await create_timer(0.08).timeout
	await _save_shot("05_war_stomp_s2_impact")
	var st1: Node3D = vfx_sys.create_vfx("stun_stars", 1); e1.add_child(st1); st1.position = Vector3(0, 2.3, 0); st1.play_for(3.0)
	var st2: Node3D = vfx_sys.create_vfx("stun_stars", 1); e2.add_child(st2); st2.position = Vector3(0, 2.3, 0); st2.play_for(3.0)
	ws.seek_preview(0.85)
	await create_timer(0.10).timeout
	await _save_shot("05_war_stomp_s3_peak_stun")
	ws.stop_and_fade()
	vfx_sys.recycle_vfx(ws)
	st1.queue_free(); st2.queue_free()

	# 6. STARFALL (Stages 1, 2, 3)
	caster.global_position = Vector3(-7.0, 0.0, 1.5)
	e1.global_position = Vector3(3.0, 0.0, 0.0)
	e2.global_position = Vector3(6.5, 0.0, 2.0)
	e3.global_position = Vector3(0.5, 0.0, -3.5)
	cam.global_position = Vector3(0.0, 10.5, 22.0)
	cam.look_at(Vector3(1.5, 4.2, 0.0), Vector3.UP)
	var sf: Node3D = vfx_sys.create_vfx("starfall", 1)
	arena.add_child(sf)
	sf.configure(caster.global_position, e1.global_position, 9.5, [Vector3(3.5, 0, 2.0), Vector3(-2.5, 0, -3.5)])
	sf.reset_effect()
	sf.seek_preview(0.75)
	await create_timer(0.10).timeout
	await _save_shot("06_starfall_s1_nebula")
	sf.seek_preview(1.35)
	await _save_shot("06_starfall_s2_lock")
	sf.seek_preview(1.96)
	await create_timer(0.08).timeout
	await _save_shot("06_starfall_s3_impact")
	sf.stop_and_fade()
	vfx_sys.recycle_vfx(sf)

	main.queue_free()
	await process_frame
	print("CLASSIC_VFX_REVIEW_DONE")
	quit(0)
