extends SceneTree

const CombatRng = preload("res://System/combat/combat_rng.gd")
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
const VFXMetrics = preload("res://tests/pressure_vfx_metrics.gd")
const SEED := 20260401
const WARMUP_TICKS := 180
const SAMPLE_TICKS := 600

const TOWER_COUNT := 30
const ENEMY_COUNT := 200
const PROJECTILE_COUNT := 500
const STATUS_COUNT := 100


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	seed(SEED)

	var args := OS.get_cmdline_user_args()
	var lightning_buffer := "--lightning-buffer" in args
	var fixed := "--fixed-ticks" in args
	if fixed:
		Engine.physics_ticks_per_second = 60
	var native_profile := "--native-physics-profile" in args and EngineDebugger.is_active() and EngineDebugger.has_profiler(&"servers")
	var timeout_seconds := 300
	var hidden_category := ""
	var vfx_scene_dir := ""
	var empty_level := "--empty-level" in args
	var large := "--extreme-combat" in args
	var wave_34 := "--wave-34" in args
	var towers_20_autocast := "--20-towers-autocast" in args
	var live_200 := "--200-live-combat" in args
	var live_300 := "--300-live-combat" in args
	var live_crowd := live_200 or live_300
	var extreme := large or wave_34
	var live := extreme or towers_20_autocast or live_crowd or "--live-towers" in args
	var duration := 10 if "--quick" in args else 60
	var use_vsync := "--vsync" in args
	var req_quality := ""
	var req_size := Vector2i(1920, 1080) if (extreme or towers_20_autocast) else Vector2i(1080, 768)
	for arg in args:
		if arg.begins_with("--timeout-seconds="):
			timeout_seconds = maxi(1, int(arg.trim_prefix("--timeout-seconds=")))
		elif arg.begins_with("--hide-vfx="):
			hidden_category = arg.trim_prefix("--hide-vfx=")
		elif arg.begins_with("--vfx-scenes-from="):
			vfx_scene_dir = arg.trim_prefix("--vfx-scenes-from=")
		elif arg.begins_with("--quality="):
			req_quality = arg.trim_prefix("--quality=")
		elif arg.begins_with("--res="):
			var parts := arg.trim_prefix("--res=").split("x")
			if parts.size() == 2:
				req_size = Vector2i(maxi(320, int(parts[0])), maxi(240, int(parts[1])))

	if DisplayServer.get_name() != "headless":
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_ENABLED if use_vsync else DisplayServer.VSYNC_DISABLED)

	var main = load("res://Main.tscn").instantiate()
	var vfx_metrics := VFXMetrics.new(hidden_category)
	if towers_20_autocast:
		node_added.connect(vfx_metrics.node_added)
	root.add_child(main)
	load("res://VFX/lightning_arc/LightningArcVFX.gd").use_dynamic_ribbon_buffer = lightning_buffer
	if "--uncapped-auto" in args:
		main.skill_system.auto_release_step_limit = 2147483647
	var vfx_scene_overrides: Array[String] = []
	if not vfx_scene_dir.is_empty():
		for filename in DirAccess.get_files_at(vfx_scene_dir):
			if filename.get_extension() != "tscn":
				continue
			var key := filename.get_basename()
			var scene := load(vfx_scene_dir.path_join(filename)) as PackedScene
			if scene == null or not main.vfx_system.vfx_res_map.get(key) is PackedScene:
				push_error("Unknown pressure VFX scene override " + filename)
				quit(1)
				return
			main.vfx_system.vfx_res_map[key] = scene
			vfx_scene_overrides.append(key)
		if vfx_scene_overrides.is_empty():
			push_error("No pressure VFX scene overrides found in " + vfx_scene_dir)
			quit(1)
			return
	await process_frame
	root.size = req_size
	if req_quality in ["low", "medium", "high"]:
		main.config.graphics_quality = req_quality
	load("res://System/combat/battle_context.gd").next_session_seed = SEED
	var level = main.level_controller.start_prototype()
	if fixed:
		level.get_node("RTSController").edge_scroll_enabled = false
	if CombatRng.current != null:
		CombatRng.current.seed = SEED
	if towers_20_autocast:
		main.vfx_system.pressure_vfx_acquired.connect(vfx_metrics.acquired)
		main.vfx_system.pressure_vfx_recycled.connect(vfx_metrics.recycled)
	if req_quality in ["low", "medium", "high"]:
		main.apply_graphics(level)

	var cam := root.get_camera_3d()
	if cam != null:
		cam.cull_mask &= ~VFXMetrics.HIDDEN_LAYER
		cam.global_position = Vector3(0.0, 26.0, 24.0)
		cam.look_at(Vector3(0.0, 0.0, 0.0), Vector3.UP)

	var tower_definition = load("res://Unit/turret/resources/prototype_repeater.tres")
	var enemy_definition = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var projectile_scene = load("res://System/barrage_system/projectile.tscn")
	var burn = load("res://System/combat/prototype_burn.tres").duplicate()
	burn.duration = 120.0
	var baked = load("res://System/movement/baked_path_data.gd").for_path3d(level.get_node("Path3D"))
	var enemies: Array[Node3D] = []
	var towers: Array[Node3D] = []

	var wave_34_definitions: Array = []
	if wave_34:
		var wave = load("res://Content/waves/campaign_20/wave_34.tres")
		for spawner in wave.enemy_spawner_resource:
			for _unit in spawner.enemy_amount:
				wave_34_definitions.append(spawner.enemy_resource)

	var tower_count := 0 if empty_level else (220 if large else (10 if wave_34 else (20 if towers_20_autocast else TOWER_COUNT)))
	var enemy_count := 0 if empty_level else (220 if large else (wave_34_definitions.size() if wave_34 else (80 if towers_20_autocast else (300 if live_300 else (200 if live_200 else (60 if live else ENEMY_COUNT))))))
	var status_count := 0 if empty_level else ((tower_count + enemy_count) * 10 if extreme else mini(STATUS_COUNT, enemy_count))
	var scenario_name := "empty_level" if empty_level else ("wave_34" if wave_34 else ("20_towers_autocast" if towers_20_autocast else ("220_vs_220" if large else ("300_live_combat" if live_300 else ("200_live_combat" if live_200 else ("live_towers" if live else "prototype"))))))

	var distinct_tower_defs: Array = []
	if towers_20_autocast:
		var roster := load("res://Unit/player/jingwei/jingwei_roster.gd")
		for p in roster.TOWERS:
			distinct_tower_defs.append(load(p))
		for cpath in [
			"res://Content/towers/flame_sovereign.tres",
			"res://Content/towers/frost_empress.tres",
			"res://Content/towers/jiu_xiao_thunder.tres",
			"res://Content/towers/starfall_oracle.tres",
		]:
			distinct_tower_defs.append(load(cpath))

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
		enemy._mover.set_progress_distance(float(index) * (0.35 if towers_20_autocast else 0.15))
		enemy.move_speed = 0.25 if towers_20_autocast else 0.1
		enemy.max_health = 1000000000.0 if fixed and extreme else 100000.0
		enemy.health = enemy.max_health
		enemies.append(enemy)
		if extreme:
			for definition in status_defs:
				main.buff_system.buff_service.acquire(definition, index, enemy)
		elif index < STATUS_COUNT and not towers_20_autocast:
			main.buff_system.buff_service.acquire(burn, index, enemy)
	for index in tower_count:
		var tdef = distinct_tower_defs[index % distinct_tower_defs.size()] if (towers_20_autocast and not distinct_tower_defs.is_empty()) else tower_definition
		var tower = main.unit_system.create_unit(tdef, 0)
		level.turret_manager.add_child(tower)
		if fixed:
			# Cast release gates driven by AnimationPlayer must share the combat clock.
			for animation in tower.find_children("*", "AnimationPlayer", true, false):
				if animation.callback_mode_process == AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_IDLE:
					animation.callback_mode_process = AnimationMixer.ANIMATION_CALLBACK_MODE_PROCESS_PHYSICS
		tower.position = Vector3(-15.0 + float(index % 10) * 3.0, 0.0, -4.0 + floorf(float(index) / 10.0) * 3.0)
		if live:
			var path_dist := 4.0 + float(index) * 1.1 if towers_20_autocast else 5.0 + float(index % 10)
			path_dist = minf(path_dist, maxf(6.0, path.curve.get_baked_length() - 2.0))
			var center := path.to_global(path.curve.sample_baked(path_dist))
			var side := -1.0 if (towers_20_autocast and index % 2 == 1) else 1.0
			tower.global_position = center + Vector3(0.0, 1.0, side * (2.6 + float(index % 2) * 0.8))
			tower.change_state(tower.TurretState.IDLE)
		if towers_20_autocast:
			tower.max_mana = 10000.0
			tower.mana = 10000.0
			tower.base_mana_recove_rate_factor = 500.0
			tower.mana_recove_rate_factor = 500.0
			for sk in tower.skill_map.values():
				if is_instance_valid(sk) and (int(sk.get(&"release_type")) & 32) == 0 and not bool(sk.get(&"auto_release")):
					sk.set(&"auto_release", true)
					main.skill_system.sync_skill_auto_release(sk)
		towers.append(tower)
		if extreme:
			tower.attack_speed = 0.05
			tower.set_physics_process(false)
			for definition in ability_resources:
				var skill = main.skill_system.grant_skill(tower, definition)
				if skill != null:
					skill.auto_release = "--no-auto" not in args
					main.skill_system.sync_skill_auto_release(skill)
			for definition in status_defs:
				var friendly = definition.duplicate()
				var empty_effects: Array[Resource] = []
				friendly.periodic_effects = empty_effects
				main.buff_system.buff_service.acquire(friendly, index, tower)
	for index in (0 if (live or empty_level) else PROJECTILE_COUNT):
		var target := enemies[index % enemy_count]
		var projectile = projectile_scene.instantiate()
		projectile.independent = true
		projectile.target = target
		projectile.speed = 0.01
		projectile.max_lifetime = 120.0
		projectile.fire_pos = target.global_position + Vector3(8.0, 1.0 + float(index % 10) * 0.05, 8.0)
		main.barrage_system.add_child(projectile)

	var vp_rid := root.get_viewport_rid()
	RenderingServer.viewport_set_measure_render_time(vp_rid, true)

	var damage_stats := {"total": 0.0, "events": 0}
	var on_dmg := func(_tid: int, _target: Node, dmg: float) -> void:
		if dmg > 0.0:
			damage_stats["total"] = float(damage_stats["total"]) + dmg
			damage_stats["events"] = int(damage_stats["events"]) + 1
	var signal_bus := root.get_node_or_null("/root/SignalBus")
	if signal_bus != null:
		signal_bus.unit_take_damage.connect(on_dmg)

	var render_samples: Array[float] = []
	var process_samples: Array[float] = []
	var physics_samples: Array[float] = []
	var phys_step_samples: Array[float] = []
	var vp_cpu_samples: Array[float] = []
	var vp_gpu_samples: Array[float] = []
	var draw_call_samples: Array[float] = []
	var primitive_samples: Array[float] = []
	var collision_samples: Array[float] = []
	var active_physics_samples: Array[float] = []
	var segment_samples: Dictionary = {}
	for name in ["enemy_simulation", "tower_targeting", "projectile_advance", "damage_resolution", "skills", "buffs", "rules"]:
		segment_samples[name] = [] as Array[float]

	var watchdog := Time.get_ticks_usec() + timeout_seconds * 1000000
	if not fixed:
		await create_timer(3.0).timeout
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
	var submit_volley := func() -> void:
		for idx in towers.size():
			var target: Variant = shot_targets[idx]
			if is_instance_valid(target):
				main.damage_system.action(towers[idx], target)

	var warmup_elapsed := 0
	if fixed:
		await physics_frame
		while warmup_elapsed < WARMUP_TICKS and Time.get_ticks_usec() < watchdog:
			if extreme and warmup_elapsed % 3 == 0:
				submit_volley.call()
			await physics_frame
			warmup_elapsed += 1
	var attack_baseline: Array[int] = []
	for tower in towers:
		attack_baseline.append(tower.runtime.attack_counter if fixed else 0)
	damage_stats["total"] = 0.0
	damage_stats["events"] = 0
	main.barrage_system.peak_flights = main.barrage_system._flights.size()
	var merged_baseline: int = main.barrage_system.merged_flight_visuals
	var deferred_baseline: int = level.combat_context.triggers.deferred_steps
	var start := Time.get_ticks_usec()
	var starting_tick := Engine.get_physics_frames()
	var previous := {"time": start, "tick": starting_tick}
	var deadline := mini(watchdog, start + duration * 1000000) if not fixed else watchdog
	Pressure.counts.clear()
	Pressure.step_usec.clear()
	Pressure.tower_activity.clear()
	Pressure.audit_towers = live_crowd
	Pressure.enabled = true
	Pressure.native_animation_ms.clear()
	Pressure.profile_native_animation = "--native-physics-profile" in args
	if native_profile:
		EngineDebugger.send_message("pressure:sample_start", [])
		EngineDebugger.profiler_enable(&"servers", true, [128, true])
	level.combat_context.performance_sampling = true
	vfx_metrics.collecting = towers_20_autocast
	var next_volley := start
	var firing_rounds := 0
	var peak_projectiles := 0
	var max_trigger_backlog := 0
	var peak_vfx_lights := 0
	var sample_render := func() -> void:
		var now := Time.get_ticks_usec()
		var cur_phys_frame := Engine.get_physics_frames()
		render_samples.append(float(now - previous["time"]) / 1000.0)
		process_samples.append(Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0)
		physics_samples.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
		phys_step_samples.append(float(cur_phys_frame - previous["tick"]))
		vp_cpu_samples.append(RenderingServer.viewport_get_measured_render_time_cpu(vp_rid))
		vp_gpu_samples.append(RenderingServer.viewport_get_measured_render_time_gpu(vp_rid))
		draw_call_samples.append(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME))
		primitive_samples.append(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))
		previous["time"] = now
		previous["tick"] = cur_phys_frame
		if towers_20_autocast:
			vfx_metrics.sample(main.vfx_system._leased_lights)
	var peak_step_work := {"skill_releases": 0, "buff_expirations": 0}
	var prior_step_work := peak_step_work.duplicate()
	var sample_step := func() -> void:
		for key in peak_step_work:
			var total: int = Pressure.counts.get(key, 0)
			peak_step_work[key] = maxi(peak_step_work[key], total - prior_step_work[key])
			prior_step_work[key] = total
		for name in segment_samples:
			segment_samples[name].append(float(Pressure.step_usec.get(name, 0)) / 1000.0)
		Pressure.step_usec.clear()
		collision_samples.append(Performance.get_monitor(Performance.PHYSICS_3D_COLLISION_PAIRS))
		active_physics_samples.append(Performance.get_monitor(Performance.PHYSICS_3D_ACTIVE_OBJECTS))
	var sampled_ticks := 0
	if fixed:
		process_frame.connect(sample_render)
		while sampled_ticks < SAMPLE_TICKS and Time.get_ticks_usec() < deadline:
			if extreme and (warmup_elapsed + sampled_ticks) % 3 == 0:
				submit_volley.call()
				firing_rounds += 1
			await physics_frame
			sampled_ticks += 1
			sample_step.call()
		process_frame.disconnect(sample_render)
	else:
		physics_frame.connect(sample_step)
		while Time.get_ticks_usec() < deadline:
			await process_frame
			sample_render.call()
			while extreme and Time.get_ticks_usec() >= next_volley and next_volley < deadline:
				submit_volley.call()
				next_volley += 50000
				firing_rounds += 1
		physics_frame.disconnect(sample_step)
		sampled_ticks = Engine.get_physics_frames() - starting_tick
	var elapsed_seconds := float(Time.get_ticks_usec() - start) / 1000000.0
	var timed_out := Time.get_ticks_usec() >= watchdog
	var sample_valid: bool = not timed_out and (not fixed or (warmup_elapsed == WARMUP_TICKS and sampled_ticks == SAMPLE_TICKS and level.combat_context.performance_ticks == SAMPLE_TICKS)) and not render_samples.is_empty()
	Pressure.enabled = false
	Pressure.profile_native_animation = false
	if native_profile:
		EngineDebugger.profiler_enable(&"servers", false)
		EngineDebugger.send_message("pressure:sample_end", [])
	Pressure.audit_towers = false
	level.combat_context.performance_sampling = false
	vfx_metrics.collecting = false
	peak_projectiles = main.barrage_system.peak_flights
	max_trigger_backlog = level.combat_context.triggers.deferred_steps - deferred_baseline
	peak_vfx_lights = vfx_metrics.registered_peak

	if signal_bus != null and signal_bus.unit_take_damage.is_connected(on_dmg):
		signal_bus.unit_take_damage.disconnect(on_dmg)

	var firing := 0
	var delivered_rounds := 0
	var idle_towers: Array[Dictionary] = []
	var tower_rounds: Array[int] = []
	for index in towers.size():
		var tower: Node3D = towers[index]
		var rounds: int = tower.runtime.attack_counter - attack_baseline[index]
		tower_rounds.append(rounds)
		delivered_rounds += rounds
		if rounds > 0:
			firing += 1
		elif live_crowd:
			var eligible := 0
			var nearest_range := INF
			for enemy in enemies:
				if is_instance_valid(enemy):
					eligible += int(tower.can_fire_at(enemy))
					nearest_range = minf(nearest_range, sqrt(tower._horizontal_distance_squared(enemy)))
			idle_towers.append({"index": index, "state": tower.current_state, "range": tower.attack_range,
				"nearest_horizontal": nearest_range if nearest_range < INF else -1.0, "eligible_now": eligible,
				"indexed_candidates_now": tower._target_candidates().size(),
				"activity": Pressure.tower_activity.get(tower.get_instance_id(), {})})
	var frame_p50 := _percentile(render_samples, 0.5)
	var frame_p95 := _percentile(render_samples, 0.95)
	var frame_p99 := _percentile(render_samples, 0.99)
	var physics_p50 := _percentile(physics_samples, 0.5)
	var physics_p95 := _percentile(physics_samples, 0.95)
	var avg_phys_steps := _mean(phys_step_samples)
	var total_damage_dealt := float(damage_stats["total"])
	var damage_events := int(damage_stats["events"])

	print("COMBAT_PRESSURE ", JSON.stringify({
		"scenario": scenario_name,
		"seconds": float(SAMPLE_TICKS) / Engine.physics_ticks_per_second if fixed else duration,
		"wall_seconds": elapsed_seconds, "mode": "fixed_ticks" if fixed else "wall_clock",
		"seed": SEED, "valid": sample_valid, "timed_out": timed_out, "warmup_ticks": warmup_elapsed,
		"requested_ticks": SAMPLE_TICKS if fixed else 0, "sampled_ticks": sampled_ticks,
		"physics_hz": Engine.physics_ticks_per_second, "renderer": RenderingServer.get_current_rendering_method(),
		"one_tick_per_frame": "--one-tick-per-frame" in args,
		"hidden_vfx_category": hidden_category,
		"lightning_buffer": lightning_buffer,
		"auto_release_step_limit": main.skill_system.auto_release_step_limit,
		"vfx_scene_overrides": vfx_scene_overrides,
		"quality": str(main.config.graphics_quality),
		"vsync": use_vsync,
		"auto_cast_enabled": (extreme and "--no-auto" not in args) or towers_20_autocast,
		"auto_cast_skill_count": main.skill_system.auto_release_skill_command_container.size(),
		"active_buff_leases": main.buff_system.buff_service._leases.size(),
		"peak_vfx_lights": peak_vfx_lights,
		"vfx": vfx_metrics.rows, "visible_unregistered_vfx_lights_peak": vfx_metrics.unregistered_peak,
		"unregistered_light_keys": vfx_metrics.unregistered_keys.keys(),
		"frames": render_samples.size(),
		"resolution": str(root.size),
		"render_p50_ms": frame_p50, "render_p95_ms": frame_p95, "render_p99_ms": frame_p99,
		"process_p50_ms": _percentile(process_samples, 0.5), "process_p95_ms": _percentile(process_samples, 0.95),
		"physics_p50_ms": physics_p50, "physics_p95_ms": physics_p95,
		"avg_physics_steps": avg_phys_steps, "physics_steps_p95": _percentile(phys_step_samples, 0.95),
		"vp_cpu_p50_ms": _percentile(vp_cpu_samples, 0.5), "vp_cpu_p95_ms": _percentile(vp_cpu_samples, 0.95),
		"vp_gpu_p50_ms": _percentile(vp_gpu_samples, 0.5), "vp_gpu_p95_ms": _percentile(vp_gpu_samples, 0.95),
		"draw_calls_p50": _percentile(draw_call_samples, 0.5), "draw_calls_p95": _percentile(draw_call_samples, 0.95),
		"primitives_p50": _percentile(primitive_samples, 0.5),
		"video_mem_mb": Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED) / 1048576.0,
		"objects": int(Performance.get_monitor(Performance.OBJECT_COUNT)),
		"nodes": int(Performance.get_monitor(Performance.OBJECT_NODE_COUNT)),
		"configured_towers": tower_count, "configured_enemies": enemies.size(), "firing_towers": firing,
		"total_damage_dealt": total_damage_dealt, "damage_events": damage_events,
		"peak_trigger_queue": level.combat_context.triggers.peak_pending,
		"deferred_trigger_steps": max_trigger_backlog,
		"merged_flight_visuals": main.barrage_system.merged_flight_visuals - merged_baseline,
		"input_rounds_per_tower": firing_rounds,
		"delivered_attack_rounds": delivered_rounds,
		"active_projectiles": main.barrage_system.get_child_count(), "peak_projectiles": peak_projectiles,
		"active_flights": main.barrage_system._flights.size(),
		"configured_statuses": status_count,
		"tower_rounds": tower_rounds, "idle_towers": idle_towers, "workload": Pressure.counts,
		"engine_physics_3d": {"active_objects_p50": _percentile(active_physics_samples, 0.5),
			"collision_pairs_p50": _percentile(collision_samples, 0.5), "collision_pairs_peak": _percentile(collision_samples, 1.0)},
		"native_engine_profiler": native_profile,
		"native_manual_animation_advance": {"calls": Pressure.native_animation_ms.size(),
			"mean_ms": _mean(Pressure.native_animation_ms),
			"p95_ms": _percentile(Pressure.native_animation_ms, 0.95),
			"peak_ms": _percentile(Pressure.native_animation_ms, 1.0)},
	}))
	var stats = level.combat_context
	var mean := Vector3(stats.performance_total_usec) / maxi(1, stats.performance_ticks) / 1000.0
	var segments: Dictionary = {}
	for name in segment_samples:
		var samples: Array[float] = segment_samples[name]
		segments[name] = {"mean": _mean(samples), "p95": _percentile(samples, 0.95), "peak": _percentile(samples, 1.0)}
		if name in ["skills", "buffs"] and not samples.is_empty():
			segments[name]["peak_tick"] = 1 + samples.find(samples.max())
	print("COMBAT_STEP_MS ", JSON.stringify({
		"sampled_physics_steps": stats.performance_ticks,
		"peak_step_work": peak_step_work,
		"segments": segments,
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

	var passed := false
	match scenario_name:
		"empty_level":
			passed = remaining == 0
		"prototype":
			passed = remaining == 0 and physics_p95 <= 12.0 and frame_p95 <= 20.0
		"live_towers":
			passed = remaining == 0 and firing == tower_count and total_damage_dealt > 0.0 and max_trigger_backlog == 0 and physics_p95 < 16.67
		"200_live_combat":
			passed = remaining == 0 and firing == tower_count and total_damage_dealt > 0.0 and max_trigger_backlog == 0 and physics_p95 <= 10.0 and frame_p50 <= 16.67 and frame_p95 <= 20.0 and avg_phys_steps <= 1.15
		"300_live_combat":
			passed = remaining == 0 and firing == tower_count and total_damage_dealt > 0.0 and max_trigger_backlog == 0
		"wave_34":
			passed = remaining == 0 and firing == tower_count and total_damage_dealt > 0.0 and max_trigger_backlog == 0 and physics_p95 < 16.67
		"20_towers_autocast":
			passed = remaining == 0 and firing >= int(tower_count * 0.8) and total_damage_dealt > 0.0 and max_trigger_backlog == 0 and frame_p50 <= 16.67 and frame_p95 <= 22.0 and physics_p95 <= 12.0
		"220_vs_220":
			passed = remaining == 0 and firing == tower_count and max_trigger_backlog == 0 and frame_p95 <= 16.7 and frame_p99 <= 22.0
		_:
			passed = remaining == 0
	passed = passed and sample_valid
	print("COMBAT_PRESSURE_PASS ", JSON.stringify({"passed": passed, "scenario": scenario_name}))
	quit(0 if passed else 1)


func _percentile(samples: Array[float], fraction: float) -> float:
	if samples.is_empty():
		return 0.0
	var sorted := samples.duplicate()
	sorted.sort()
	return sorted[clampi(ceili(fraction * sorted.size()) - 1, 0, sorted.size() - 1)]


func _mean(samples: Array[float]) -> float:
	if samples.is_empty():
		return 0.0
	var total := 0.0
	for v in samples:
		total += v
	return total / float(samples.size())

