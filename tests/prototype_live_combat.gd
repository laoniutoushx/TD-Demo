extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	var path: Path3D = level.get_node("Path3D")
	Engine.time_scale = 4.0
	for code in ["prototype_repeater", "prototype_shell_cannon"]:
		if not _build(level, path, code):
			_fail("unable to build first-wave tower " + code)
			return
	await create_timer(1.8).timeout
	for wave in range(1, 6):
		level.wave_manager.start_next_wave()
		var deadline := Time.get_ticks_msec() + 35000
		while not level.wave_manager.cleared_waves.has(wave) and main.level_controller.battle_active and Time.get_ticks_msec() < deadline:
			await process_frame
		if not level.wave_manager.cleared_waves.has(wave):
			_fail("combat did not clear wave %d" % wave)
			return
		if wave < 5:
			if level.draft_overlay.visible:
				level.draft_overlay.close_draft()
			var code := "prototype_ember_tower" if wave == 1 else "prototype_repeater"
			if not _build(level, path, code):
				_fail("unable to reinvest wave %d rewards" % wave)
				return
			await create_timer(1.8).timeout
	if not main.level_controller.result.get("is_win", false) or main.player_controller.death_unit_num <= 0:
		_fail("five-wave combat did not register a win and actual kills")
		return
	print("PROTOTYPE_LIVE_COMBAT_OK kills=", main.player_controller.death_unit_num, " tree=", level.get_node("Base").current_life)
	Engine.time_scale = 1.0
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	quit()


func _build(level, path: Path3D, code: String) -> bool:
	var skill = level.builder.skill_map[code]
	var manager = level.turret_manager
	manager._on_building_floor_indicator_show(skill.skill_context)
	var best_cell := Vector3i.ZERO
	var best_score := -1
	var curve := path.curve
	var distance := curve.get_baked_length()
	for x in range(-26, 27):
		for z in range(-20, 21):
			var cell := Vector3i(x, 0, z)
			if manager.placement_reason(cell) != "":
				continue
			var position: Vector3 = manager.placement_position(cell)
			var score := 0
			for sample in range(1, 14):
				var point := path.to_global(curve.sample_baked(float(sample) * distance / 15.0))
				if Vector2(position.x - point.x, position.z - point.z).length_squared() < 225.0:
					score += 1
			if score > best_score:
				best_score = score
				best_cell = cell
	return best_score > 0 and manager.confirm_build(best_cell)


func _fail(reason: String) -> void:
	Engine.time_scale = 1.0
	push_error(reason)
	quit(1)
