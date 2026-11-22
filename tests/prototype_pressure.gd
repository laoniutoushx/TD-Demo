extends SceneTree

const TOWER_COUNT := 30
const ENEMY_COUNT := 200
const PROJECTILE_COUNT := 500
const STATUS_COUNT := 100


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	root.size = Vector2i(1080, 768)
	var level = main.level_controller.start_prototype()
	var tower_definition = load("res://Unit/turret/resources/prototype_repeater.tres")
	var enemy_definition = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var projectile_scene = load("res://System/barrage_system/projectile.tscn")
	var burn = load("res://System/combat/prototype_burn.tres").duplicate()
	burn.duration = 120.0
	var baked = load("res://System/movement/baked_path_data.gd").for_path3d(level.get_node("Path3D"))
	var enemies: Array[Node3D] = []
	var towers: Array[Node3D] = []
	var live := "--live-towers" in OS.get_cmdline_user_args()
	var path: Path3D = level.get_node("Path3D")
	for index in (60 if live else ENEMY_COUNT):
		var enemy = main.unit_system.create_unit(enemy_definition, 1)
		enemy.set_baked_path(baked, float(index % 7) * 0.2 - 0.6)
		level.add_child(enemy)
		enemy._mover.set_progress_distance(float(index) * 0.15)
		enemy.move_speed = 0.1
		enemy.max_health = 100000.0
		enemy.health = enemy.max_health
		enemies.append(enemy)
		if index < STATUS_COUNT:
			main.buff_system.buff_service.acquire(burn, index, enemy)
	for index in TOWER_COUNT:
		var tower = main.unit_system.create_unit(tower_definition, 0)
		level.turret_manager.add_child(tower)
		tower.position = Vector3(-15.0 + float(index % 10) * 3.0, 0.0, -4.0 + floorf(float(index) / 10.0) * 3.0)
		if live:
			var center := path.to_global(path.curve.sample_baked(5.0 + float(index % 10)))
			tower.global_position = center + Vector3(0.0, 1.0, 3.0 + float(index % 3))
			tower.change_state(tower.TurretState.IDLE)
		towers.append(tower)
	for index in (0 if live else PROJECTILE_COUNT):
		var target := enemies[index % ENEMY_COUNT]
		var projectile = projectile_scene.instantiate()
		projectile.independent = true
		projectile.target = target
		projectile.speed = 0.01
		projectile.max_lifetime = 120.0
		projectile.fire_pos = target.global_position + Vector3(8.0, 1.0 + float(index % 10) * 0.05, 8.0)
		main.barrage_system.add_child(projectile)

	await create_timer(3.0).timeout
	var render_samples: Array[float] = []
	var physics_samples: Array[float] = []
	var previous := Time.get_ticks_usec()
	var deadline := previous + 60000000
	var peak_projectiles := 0
	while Time.get_ticks_usec() < deadline:
		await process_frame
		var now := Time.get_ticks_usec()
		render_samples.append(float(now - previous) / 1000.0)
		peak_projectiles = maxi(peak_projectiles, main.barrage_system.get_child_count())
		physics_samples.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
		previous = now
	var firing := 0
	for tower in towers:
		if tower.runtime.attack_counter > 0:
			firing += 1
	var physics_p95 := _percentile(physics_samples, 0.95)
	print("COMBAT_PRESSURE ", JSON.stringify({
		"seconds": 60, "frames": render_samples.size(), "resolution": str(root.size),
		"render_p50_ms": _percentile(render_samples, 0.5), "render_p95_ms": _percentile(render_samples, 0.95),
		"physics_p50_ms": _percentile(physics_samples, 0.5), "physics_p95_ms": _percentile(physics_samples, 0.95),
		"configured_towers": TOWER_COUNT, "configured_enemies": enemies.size(), "firing_towers": firing,
		"active_projectiles": main.barrage_system.get_child_count(), "peak_projectiles": peak_projectiles,
		"configured_statuses": mini(STATUS_COUNT, enemies.size()),
	}))
	await main.level_controller.return_to_menu()
	await process_frame
	var remaining: int = main.barrage_system.get_child_count()
	print("COMBAT_PRESSURE_CLEANUP projectiles=", remaining)
	main.queue_free()
	await process_frame
	quit(0 if remaining == 0 and (not live or (firing == TOWER_COUNT and physics_p95 < 16.67)) else 1)


func _percentile(samples: Array[float], fraction: float) -> float:
	samples.sort()
	return samples[clampi(ceili(fraction * samples.size()) - 1, 0, samples.size() - 1)]

