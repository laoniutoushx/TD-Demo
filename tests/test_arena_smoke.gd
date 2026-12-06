extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var failures: Array[String] = []
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame

	var arena = main.level_controller.next_level("test_arena")
	if arena == null:
		failures.append("failed_to_load_test_arena")
		_finish(main, failures)
		return
	await process_frame
	await process_frame

	if arena._ally_towers.is_empty():
		failures.append("default_ally_tower_not_spawned")

	var expected := {"jingwei_blade": "cleave_attack", "jingwei_arcane": "orb_mana_break", "jingwei_heal": "unholy_aura", "jingwei_lightning": "forked_lightning"}
	for entry in expected:
		arena._ally_opt.select(arena._find_entry_index(arena._turret_entries, entry))
		arena._on_spawn_ally_tower()
		var tower = arena._ally_towers.back()
		if tower.clz_name != entry or not tower.skill_map.has(expected[entry]):
			failures.append("missing_roster_skill: " + entry)

	arena._on_spawn_enemy_tower()
	if arena._enemy_towers.is_empty():
		failures.append("enemy_tower_not_spawned")

	arena._on_spawn_loop_enemies()
	if arena._loop_enemies.is_empty():
		failures.append("loop_enemies_not_spawned")
	else:
		var e: Node3D = arena._loop_enemies[0]
		# Simulate reaching end of square loop -> should wrap back to 0.0 and stay alive
		e.progress = 9999.0
		e._on_path_reached_end(1.0)
		if not e.is_alive() or e.progress > 1.0:
			failures.append("loop_enemy_did_not_wrap: alive=%s progress=%.2f" % [str(e.is_alive()), float(e.progress)])

	arena._on_toggle_enemy_pause()
	arena._on_toggle_enemy_pause()
	arena._on_refill_and_reset_cd()
	arena._on_clear_loop_enemies()
	arena._on_clear_enemy_towers()
	arena._on_clear_ally_towers()

	_finish(main, failures)


func _finish(main: Node, failures: Array[String]) -> void:
	if is_instance_valid(main):
		main.queue_free()
	await process_frame
	if failures.is_empty():
		print("TEST_ARENA_SMOKE_PASS")
		quit(0)
	else:
		print("TEST_ARENA_SMOKE_FAIL: ", failures)
		quit(1)
