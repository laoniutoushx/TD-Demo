extends SceneTree

var started: int = Time.get_ticks_msec()


func _initialize() -> void:
	call_deferred("_run")


func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - started > 90000:
		push_error("LIGHTNING_VFX_REVIEW_TIMEOUT")
		quit(1)
	return false


func _save_shot(name: String) -> void:
	await process_frame
	await process_frame
	await process_frame
	var img: Image = root.get_texture().get_image()
	var path := ProjectSettings.globalize_path("res://.godot/lightning_vfx_review/%s.png" % name)
	var err := img.save_png(path)
	print("[CAPTURE] %s -> err=%d size=%dx%d" % [name, err, img.get_width(), img.get_height()])


func _spawn_unit_at(main: Node, parent: Node, res_path: String, group_idx: int, pos: Vector3) -> Node3D:
	var res: Variant = load(res_path)
	var u: Node3D = main.unit_system.create_unit(res, group_idx)
	parent.add_child(u)
	u.global_position = pos
	u.set_physics_process(false)
	return u


func _run() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path("res://.godot/lightning_vfx_review"))
	root.size = Vector2i(1280, 720)

	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await create_timer(0.5).timeout

	var arena = main.level_controller.next_level("test_arena")
	await create_timer(0.5).timeout

	# Hide HUD layers for crisp unobstructed VFX review captures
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

	# Tune realistic moody dusk/night battle ambiance to match concept art lighting contrast
	var we: WorldEnvironment = arena.get_node_or_null("WorldEnvironment") as WorldEnvironment
	if is_instance_valid(we) and we.environment != null:
		we.environment.ambient_light_energy = 0.25
		we.environment.glow_enabled = true
		we.environment.glow_intensity = 0.48
		we.environment.glow_bloom = 0.14
		we.environment.glow_hdr_threshold = 1.25
		if we.environment.sky != null and we.environment.sky.sky_material is ProceduralSkyMaterial:
			var sm := we.environment.sky.sky_material as ProceduralSkyMaterial
			sm.sky_top_color = Color(0.06, 0.10, 0.18, 1.0)
			sm.sky_horizon_color = Color(0.14, 0.19, 0.28, 1.0)
	var dl: DirectionalLight3D = arena.get_node_or_null("DirectionalLight3D") as DirectionalLight3D
	if is_instance_valid(dl):
		dl.light_energy = 0.72
		dl.light_color = Color(0.75, 0.84, 1.0)

	# Clear default auto-spawned tower and place a dramatic hero-like unit + 3 enemies
	arena._on_clear_ally_towers()
	var caster: Node3D = _spawn_unit_at(main, arena.turret_manager, "res://Unit/turret/resources/jingwei_armed_v004.tres", 0, Vector3.ZERO)
	var enemy_a: Node3D = _spawn_unit_at(main, arena, "res://Unit/enemy/resources/demon.tres", 1, Vector3(9.5, 0.0, 2.5))
	var enemy_b: Node3D = _spawn_unit_at(main, arena, "res://Unit/enemy/resources/demon.tres", 1, Vector3(-10.5, 0.0, 3.0))
	var enemy_c: Node3D = _spawn_unit_at(main, arena, "res://Unit/enemy/resources/bull.tres", 1, Vector3(6.2, 0.0, -5.5))

	var cam: Camera3D = arena.get_node("RayPickerCamera") as Camera3D
	var vfx_sys: Variant = main.vfx_system

	# =========================================================================
	# PART A: PLASMA FIELD 4-STAGE VISUAL CAPTURE
	# =========================================================================
	cam.global_position = Vector3(0.0, 14.5, 22.0)
	cam.look_at(Vector3(0.0, 1.0, 0.0), Vector3.UP)

	var pf: Node3D = vfx_sys.create_vfx("plasma_field", 1)
	arena.add_child(pf)
	pf.global_position = caster.global_position
	pf.reset_effect()

	# Stage 1: Charge (0.24s)
	cam.global_position = Vector3(0.0, 7.5, 11.5)
	cam.look_at(Vector3(0.0, 1.0, 0.0), Vector3.UP)
	pf.seek_preview(0.24, 12.0)
	await _save_shot("plasma_01_charge")

	# Stage 2: Expand (0.60s)
	cam.global_position = Vector3(0.0, 13.0, 20.5)
	cam.look_at(Vector3(0.0, 0.6, 0.0), Vector3.UP)
	pf.seek_preview(0.60, 12.0)
	await create_timer(0.12).timeout
	pf.seek_preview(0.62, 12.0)
	await _save_shot("plasma_02_expand")

	# Stage 3: Apex Peak (0.88s) + enemy hit electro_shock
	pf.seek_preview(0.88, 12.0)
	vfx_sys.play_electro_shock(enemy_a, 0.6)
	vfx_sys.play_electro_shock(enemy_b, 0.6)
	await create_timer(0.08).timeout
	pf.seek_preview(0.90, 12.0)
	await _save_shot("plasma_03_apex")

	# Stage 4: Contract & Dissolve (1.26s)
	pf.seek_preview(1.26, 12.0)
	await create_timer(0.10).timeout
	pf.seek_preview(1.30, 12.0)
	await _save_shot("plasma_04_contract_fade")

	pf.stop_and_fade()
	vfx_sys.recycle_vfx(pf)
	await create_timer(0.25).timeout

	# =========================================================================
	# PART B: STORM CLOUD (EYE OF THE STORM) 4-STAGE VISUAL CAPTURE
	# =========================================================================
	# Frame side-3/4 view matching S:/kiss-image-1795360950273.png (caster left-center, cloud above, enemies right)
	enemy_a.global_position = Vector3(4.5, 0.0, 1.0)
	enemy_b.global_position = Vector3(7.5, 0.0, 0.5)
	enemy_c.global_position = Vector3(2.5, 0.0, -2.5)
	cam.global_position = Vector3(2.8, 7.2, 16.5)
	cam.look_at(Vector3(2.2, 3.6, 0.0), Vector3.UP)

	var cloud: Node3D = vfx_sys.create_vfx("storm_cloud", 1)
	arena.add_child(cloud)
	cloud.global_position = Vector3(0.0, 8.2, 0.0)
	cloud.reset_effect()

	# Stage 1: Summon (0.30s) + Caster-to-Cloud Energy Tether
	cloud.seek_preview(0.30, 10.0)
	var tether: Node3D = vfx_sys.create_vfx("chain_lightning", 1)
	arena.add_child(tether)
	tether.set(&"core_color", Color(2.1, 2.7, 3.6, 1.0))
	tether.set(&"glow_color", Color(0.24, 0.62, 2.35, 1.0))
	tether.set(&"branch_color", Color(0.85, 1.35, 3.4, 1.0))
	tether.set(&"emission_energy", 1.55)
	tether.set(&"arc_lift", 0.0)
	tether.set(&"bolt_width", 0.16)
	tether.set(&"branch_count", 4)
	tether.set(&"branch_width_ratio", 0.62)
	tether.set(&"continuous_mode", true)
	tether.call(&"set_line", Vector3(0.0, 1.8, 0.0), Vector3(0.0, 7.2, 0.0))
	tether.call(&"play")
	await create_timer(0.15).timeout
	cloud.seek_preview(0.32, 10.0)
	await _save_shot("storm_01_summon")
	vfx_sys.recycle_vfx(tether)

	# Stage 2: Mature Cloud + First Precision Branching Strike on nearest enemy
	cloud.global_position = Vector3(2.2, 8.0, 0.0)
	cloud.seek_preview(1.2, 10.0)
	cloud.pulse_flash(Vector3(1.5, -0.65, 0.5), 1.15)
	var bolt1: Node3D = vfx_sys.create_vfx("chain_lightning", 1)
	arena.add_child(bolt1)
	bolt1.set(&"core_color", Color(2.1, 2.7, 3.6, 1.0))
	bolt1.set(&"glow_color", Color(0.24, 0.62, 2.35, 1.0))
	bolt1.set(&"branch_color", Color(0.85, 1.35, 3.4, 1.0))
	bolt1.set(&"emission_energy", 1.65)
	bolt1.set(&"arc_lift", 0.0)
	bolt1.set(&"bolt_width", 0.23)
	bolt1.set(&"jitter_amplitude", 0.62)
	bolt1.set(&"branch_count", 8)
	bolt1.set(&"branch_probability", 0.92)
	bolt1.set(&"branch_length_ratio", 0.54)
	bolt1.set(&"branch_width_ratio", 0.65)
	bolt1.set(&"max_branch_depth", 2)
	bolt1.set(&"sub_arc_count", 1)
	bolt1.set(&"continuous_mode", true)
	bolt1.call(&"set_line", Vector3(3.6, 7.1, 0.5), enemy_a.global_position + Vector3(0.0, 1.1, 0.0))
	bolt1.call(&"play")
	var imp1: Node3D = vfx_sys.create_vfx("storm_impact", 1)
	arena.add_child(imp1)
	imp1.global_position = enemy_a.global_position
	imp1.play(1.0)
	vfx_sys.play_electro_shock(enemy_a, 0.6)
	await create_timer(0.10).timeout
	await _save_shot("storm_02_first_strike")

	# Stage 3: Sustained Intense Strike (multi-branching + second target shock + ground reflection)
	cloud.pulse_flash(Vector3(1.8, -0.65, 0.2), 1.25)
	var bolt2: Node3D = vfx_sys.create_vfx("chain_lightning", 1)
	arena.add_child(bolt2)
	bolt2.set(&"core_color", Color(2.1, 2.7, 3.6, 1.0))
	bolt2.set(&"glow_color", Color(0.24, 0.62, 2.35, 1.0))
	bolt2.set(&"branch_color", Color(0.85, 1.35, 3.4, 1.0))
	bolt2.set(&"emission_energy", 1.65)
	bolt2.set(&"arc_lift", 0.0)
	bolt2.set(&"bolt_width", 0.19)
	bolt2.set(&"jitter_amplitude", 0.64)
	bolt2.set(&"branch_count", 7)
	bolt2.set(&"branch_probability", 0.92)
	bolt2.set(&"branch_length_ratio", 0.54)
	bolt2.set(&"branch_width_ratio", 0.65)
	bolt2.set(&"max_branch_depth", 2)
	bolt2.set(&"continuous_mode", true)
	bolt2.call(&"set_line", Vector3(4.2, 7.0, 0.2), enemy_b.global_position + Vector3(0.0, 1.1, 0.0))
	bolt2.call(&"play")
	var imp2: Node3D = vfx_sys.create_vfx("storm_impact", 1)
	arena.add_child(imp2)
	imp2.global_position = enemy_b.global_position
	imp2.play(0.95)
	vfx_sys.play_electro_shock(enemy_b, 0.6)
	await create_timer(0.10).timeout
	await _save_shot("storm_03_sustained")

	vfx_sys.recycle_vfx(bolt1)
	vfx_sys.recycle_vfx(bolt2)
	vfx_sys.recycle_vfx(imp1)
	vfx_sys.recycle_vfx(imp2)

	# Stage 4: Dissipate (shrinking, thinning cloud + weaker closing strike)
	cloud.seek_preview(9.45, 10.0)
	var bolt3: Node3D = vfx_sys.create_vfx("chain_lightning", 1)
	arena.add_child(bolt3)
	bolt3.set(&"core_color", Color(1.6, 2.1, 3.0, 1.0))
	bolt3.set(&"glow_color", Color(0.22, 0.55, 2.0, 1.0))
	bolt3.set(&"emission_energy", 1.25)
	bolt3.set(&"arc_lift", 0.0)
	bolt3.set(&"bolt_width", 0.12)
	bolt3.set(&"branch_count", 4)
	bolt3.set(&"continuous_mode", true)
	bolt3.call(&"set_line", Vector3(3.2, 6.9, 0.4), enemy_a.global_position + Vector3(0.0, 1.0, 0.0))
	bolt3.call(&"play")
	await create_timer(0.12).timeout
	await _save_shot("storm_04_dissipate")
	vfx_sys.recycle_vfx(bolt3)

	main.queue_free()
	await process_frame
	print("LIGHTNING_VFX_REVIEW_DONE")
	quit(0)
