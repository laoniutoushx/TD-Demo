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
	var args := OS.get_cmdline_user_args()
	var large := "--extreme-combat" in args
	var wave_34 := "--wave-34" in args
	var extreme := large or wave_34
	var live := extreme or "--live-towers" in args
	var tower_count := 220 if large else (10 if wave_34 else TOWER_COUNT)
	var enemy_count := 220 if large else (99 if wave_34 else (60 if live else ENEMY_COUNT))
	var wave_34_definitions: Array = []
	if wave_34:
		var wave = load("res://Content/waves/campaign_20/wave_34.tres")
		for spawner in wave.enemy_spawner_resource:
			for _unit in spawner.enemy_amount:
				wave_34_definitions.append(spawner.enemy_resource)
	var duration := 10 if "--quick" in args else 60
	if extreme:
		root.size = Vector2i(1920, 1080)
	var ability_resources: Array = []
	if extreme:
		for code in ["storm_hammer", "frost_nova", "thunder_chain", "thunderclap"]:
			var definition = load("res://System/skill_system/resources/damage/%s.tres" % code).duplicate()
			definition.mana_cost = 0.0
			definition.cooldown = 2.0
			ability_resources.append(definition)
	var status_defs: Array = []
	if extreme:
		for idx in 10:
			var definition = burn.duplicate()
			definition.buff_id = StringName("pressure_%d" % idx)
			definition.group_id = definition.buff_id
			if idx >= 2:
				var empty_effects: Array[Resource] = []
				definition.periodic_effects = empty_effects
			status_defs.append(definition)
	var path: Path3D = level.get_node("Path3D")
	for index in enemy_count:
		var enemy = main.unit_system.create_unit(wave_34_definitions[index] if wave_34 else enemy_definition, 1)
		enemy.set_baked_path(baked, float(index % 7) * 0.2 - 0.6)
		level.add_child(enemy)
		enemy._mover.set_progress_distance(float(index) * 0.15)
		enemy.move_speed = 0.1
		enemy.max_health = 100000.0
		enemy.health = enemy.max_health
		enemies.append(enemy)
		if extreme:
			for definition in status_defs:
				main.buff_system.buff_service.acquire(definition, index, enemy)
		elif index < STATUS_COUNT:
			main.buff_system.buff_service.acquire(burn, index, enemy)
	for index in tower_count:
		var tower = main.unit_system.create_unit(tower_definition, 0)
		level.turret_manager.add_child(tower)
		tower.position = Vector3(-15.0 + float(index % 10) * 3.0, 0.0, -4.0 + floorf(float(index) / 10.0) * 3.0)
		if live:
			var center := path.to_global(path.curve.sample_baked(5.0 + float(index % 10)))
			tower.global_position = center + Vector3(0.0, 1.0, 3.0 + float(index % 3))
			tower.change_state(tower.TurretState.IDLE)
		towers.append(tower)
		if extreme:
			tower.attack_speed = 0.05
			tower.set_physics_process(false)
			for definition in ability_resources:
				var skill = main.skill_system.grant_skill(tower, definition)
				if skill != null:
					skill.auto_release = "--no-auto" not in args
			for definition in status_defs:
				var friendly = definition.duplicate()
				var empty_effects: Array[Resource] = []
				friendly.periodic_effects = empty_effects
				main.buff_system.buff_service.acquire(friendly, index, tower)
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
	var deadline := previous + duration * 1000000
	var shot_targets: Array = []
	if extreme:
		for tower in towers:
			var target: Node3D
			var distance := INF
			for enemy in enemies:
				if not tower.can_fire_at(enemy):
					continue
				var score: float = tower.global_position.distance_squared_to(enemy.global_position)
				if score < distance:
					distance = score
					target = enemy
			shot_targets.append(target)
	level.combat_context.performance_sampling = true
	var next_volley := previous
	var firing_rounds := 0
	var peak_projectiles := 0
	var max_trigger_backlog := 0
	while Time.get_ticks_usec() < deadline:
		await process_frame
		var now := Time.get_ticks_usec()
		render_samples.append(float(now - previous) / 1000.0)
		peak_projectiles = maxi(peak_projectiles, main.barrage_system.peak_flights)
		max_trigger_backlog = maxi(max_trigger_backlog, level.combat_context.triggers.deferred_steps)
		while extreme and now >= next_volley and next_volley < deadline:
			for idx in towers.size():
				var target: Node3D = shot_targets[idx]
				if is_instance_valid(target):
					main.damage_system.action(towers[idx], target)
			next_volley += 50000
			firing_rounds += 1
		physics_samples.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
		previous = now
	var firing := 0
	var delivered_rounds := 0
	for tower in towers:
		delivered_rounds += tower.runtime.attack_counter
		if tower.runtime.attack_counter > 0:
			firing += 1
	var physics_p95 := _percentile(physics_samples, 0.95)
	var frame_p95 := _percentile(render_samples, 0.95)
	var frame_p99 := _percentile(render_samples, 0.99)
	print("COMBAT_PRESSURE ", JSON.stringify({
		"scenario": "wave_34" if wave_34 else ("220_vs_220" if large else "prototype"),
		"seconds": duration,
		"auto_cast_enabled": extreme and "--no-auto" not in args, "frames": render_samples.size(), "resolution": str(root.size),
		"render_p50_ms": _percentile(render_samples, 0.5), "render_p95_ms": frame_p95,
		"physics_p50_ms": _percentile(physics_samples, 0.5), "physics_p95_ms": _percentile(physics_samples, 0.95),
		"configured_towers": tower_count, "configured_enemies": enemies.size(), "firing_towers": firing,
		"render_p99_ms": frame_p99,
		"peak_trigger_queue": level.combat_context.triggers.peak_pending,
		"deferred_trigger_steps": max_trigger_backlog,
		"merged_flight_visuals": main.barrage_system.merged_flight_visuals,
		"input_rounds_per_tower": firing_rounds,
		"delivered_attack_rounds": delivered_rounds,
		"active_projectiles": main.barrage_system.get_child_count(), "peak_projectiles": peak_projectiles,
		"configured_statuses": (tower_count + enemy_count) * 10 if extreme else mini(STATUS_COUNT, enemies.size()),
	}))
	var stats = level.combat_context
	var mean := Vector3(stats.performance_total_usec) / maxi(1, stats.performance_ticks) / 1000.0
	print("COMBAT_STEP_MS ", JSON.stringify({
		"sampled_physics_steps": stats.performance_ticks,
		"mean_skills": mean.x, "mean_buffs": mean.y, "mean_rules": mean.z,
		"peak_skills": stats.performance_peak_usec.x / 1000.0,
		"peak_buffs": stats.performance_peak_usec.y / 1000.0,
		"peak_rules": stats.performance_peak_usec.z / 1000.0,
	}))
	await main.level_controller.return_to_menu()
	await process_frame
	var remaining: int = main.barrage_system.get_child_count()
	print("COMBAT_PRESSURE_CLEANUP projectiles=", remaining)
	main.queue_free()
	await process_frame
	var meets_target := frame_p95 <= 16.7 and frame_p99 <= 22.0 and max_trigger_backlog == 0 if extreme else physics_p95 < 16.67
	quit(0 if remaining == 0 and (not live or (firing == tower_count and meets_target)) else 1)


func _percentile(samples: Array[float], fraction: float) -> float:
	samples.sort()
	return samples[clampi(ceili(fraction * samples.size()) - 1, 0, samples.size() - 1)]

