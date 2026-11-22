extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	var fixture = load("res://Unit/enemy/resources/prototype_shell_guard.tres")
	var passed := true
	for code in ["prototype_repeater", "prototype_shell_cannon", "prototype_ember_tower"]:
		var definition = level.builder.skill_map[code].skill_meta_res.building_res
		var tower = main.unit_system.create_unit(definition, 0)
		level.turret_manager.add_child(tower)
		tower.global_position = Vector3(0, 1, 0)
		var target = main.unit_system.create_unit(fixture, 1)
		level.add_child(target)
		target.set_physics_process(false)
		target.global_position = Vector3(0, 1, 6)
		target.max_health = 1000
		target.health = 1000
		target.armor_shell_remaining = 100.0 if code == "prototype_shell_cannon" else 0.0
		target.shield_remaining = 0.0
		main.damage_system.action(tower, target)
		var deadline := Time.get_ticks_msec() + 4000
		while target.health == 1000 and target.armor_shell_remaining != 10.0 and Time.get_ticks_msec() < deadline:
			await physics_frame
		var impact_hp: float = target.health
		var impact_shell: float = target.armor_shell_remaining
		await create_timer(3.2).timeout
		var expected_impact := 1000.0 if code == "prototype_shell_cannon" else 1000.0 - float(definition.attack_value)
		var expected_final := expected_impact - (10.0 if code == "prototype_ember_tower" else 0.0)
		var expected_shell := 10.0 if code == "prototype_shell_cannon" else 0.0
		print("TOWER_EFFECT ", code, " impact_hp=", impact_hp, " shell=", impact_shell, " final_hp=", target.health)
		passed = is_equal_approx(impact_hp, expected_impact) and is_equal_approx(impact_shell, expected_shell) and is_equal_approx(target.health, expected_final) and passed
		tower.queue_free()
		target.queue_free()
		await process_frame
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	quit(0 if passed else 1)
