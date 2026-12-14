extends SceneTree

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

# Forward+ only. Verify actual render output on both sides, not just queue counts.
func _initialize() -> void:
	call_deferred("_run")


func _lit_pixels(frame: Image, left: int, right: int) -> int:
	var count := 0
	for y in range(0, frame.get_height(), 2):
		for x in range(left, right, 2):
			var pixel := frame.get_pixel(x, y)
			if maxf(pixel.r, maxf(pixel.g, pixel.b)) > 0.12:
				count += 1
	return count


func _run() -> void:
	if CombatRuntime.has(&"native-stream"):
		if not ClassDB.class_exists(&"TDStrikeStream"):
			GDExtensionManager.load_extension(ProjectSettings.globalize_path("res://.godot/native-flight/flight_step.gdextension"))
		assert(ClassDB.class_exists(&"TDStrikeStream"))
	var system = load("res://System/vfx_system/VFXSystem.gd").new()
	root.add_child(system)
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.environment = Environment.new()
	camera.environment.background_mode = Environment.BG_COLOR
	camera.environment.background_color = Color.BLACK
	camera.projection = Camera3D.PROJECTION_ORTHOGONAL
	camera.size = 10.0
	camera.position = Vector3(0, 1, 20)
	camera.make_current()
	for i in 90:
		await process_frame
	system.reset_session()
	await process_frame
	system.session_active = true
	var snapshot := root.get_texture().get_image()
	var half := snapshot.get_width() >> 1
	var dark := _lit_pixels(snapshot, 0, half * 2)
	assert(dark == 0)
	var bolt = load("res://VFX/lightning_arc/vfx_sky_lightning_running.tscn").instantiate()
	root.add_child(bolt)
	var hit = load("res://VFX/impact/vfx_hit_sparks.tscn").instantiate()
	root.add_child(hit)
	var contacts: bool = system.stream_contacts
	for iteration in 2:
		for i in 50:
			bolt.global_position = Vector3(-4 if (i % 2 == 0) else 4, 0, 0)
			var parts := [bolt.impact_sparks, bolt.impact_smoke]
			if contacts:
				hit.global_position = bolt.global_position
				parts.append(hit.get_node("Sparks"))
			for part in parts:
				var accepted: bool = system.stream_strike_burst(part)
				assert(accepted)
		for i in 15:
			await process_frame
		snapshot = root.get_texture().get_image()
		var left := _lit_pixels(snapshot, 0, half)
		var right := _lit_pixels(snapshot, half, 2 * half)
		print("M4_STREAM_FRAME ", iteration, " ", [left, right, system.stream_pages, system.streamed_particles])
		assert(left > 30 and right > 30 and system.stream_pages == (6 if contacts else 4))
		if CombatRuntime.has(&"native-stream"):
			assert(system.native_particles == system.streamed_particles)
		assert(system.streamed_particles == (iteration + 1) * 50 * (66 if contacts else 56) and system._bursts.is_empty())
		for i in 95:
			await process_frame
		assert(_lit_pixels(root.get_texture().get_image(), 0, half * 2) == 0)
	if system.mesh_strikes:
		var second = bolt.duplicate()
		root.add_child(second)
		for item in [bolt, second]:
			item.position = Vector3(-4 if item == bolt else 4, 0, 0)
			item.configure(8.0, 0.48, 0.48, true)
			item.play()
			item.set_process(false)
			item._step_effect(0.15)
			assert(item._channel != null and item._scorch != null)
		for i in 5:
			await process_frame
		snapshot = root.get_texture().get_image()
		for x in [0, half]:
			assert(_lit_pixels(snapshot.get_region(Rect2i(x, 0, half, 95)), 0, half) > 10)
		assert(second._scorch.index == 1)
		bolt.reset_for_pool()
		assert(second._scorch.index == 0)
		second._step_effect(1.25)
		for pages in system._strike_meshes.values():
			for page in pages:
				assert(page.multimesh.visible_instance_count == 0)
		second.queue_free()
		print("M4_STRIKE_MESH_OK")
	hit.queue_free()
	system.reset_session()
	assert(system._particle_pages.is_empty() and system._bursts.is_empty())
	bolt.queue_free()
	camera.queue_free()
	system.queue_free()
	await process_frame
	print("M4_STRIKE_STREAM_OK")
	quit()
