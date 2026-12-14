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

class PhysicsProbe extends Node:
	var start: PhysicsProbe
	var tick := -1
	var started := 0
	var collect_frame_times := false
	var on_step: Callable
	var callback_usec_by_frame: Dictionary[int, int] = {}

	func _physics_process(_delta: float) -> void:
		if not Pressure.enabled:
			return
		if start == null:
			tick = Engine.get_physics_frames()
			started = Time.get_ticks_usec()
			if on_step.is_valid():
				on_step.call(tick)
		elif start.tick == Engine.get_physics_frames():
			var elapsed := Time.get_ticks_usec() - start.started
			Pressure.step_usec["physics_callbacks"] = elapsed
			if collect_frame_times:
				callback_usec_by_frame[Engine.get_process_frames()] = elapsed


func _initialize() -> void:
	call_deferred("_run")


class ProxyCrowd extends MultiMeshInstance3D:
	var units: Array[Node3D]
	var rows := PackedFloat32Array()

	func _init(group: Array[Node3D]) -> void:
		units = group
		multimesh = MultiMesh.new()
		multimesh.transform_format = MultiMesh.TRANSFORM_3D
		multimesh.mesh = BoxMesh.new()
		multimesh.instance_count = group.size()
		rows.resize(group.size() * 12)
		for i in group.size():
			rows[i * 12] = 1.0
			rows[i * 12 + 5] = 1.0
			rows[i * 12 + 10] = 1.0

	func _process(_delta: float) -> void:
		for i in units.size():
			if not is_instance_valid(units[i]) or not units[i].is_inside_tree():
				continue
			var pos: Vector3 = units[i].get_world_position() if units[i].has_method(&"get_world_position") else units[i].global_position
			rows[i * 12 + 3] = pos.x
			rows[i * 12 + 7] = pos.y + 0.5
			rows[i * 12 + 11] = pos.z
		RenderingServer.multimesh_set_buffer(multimesh.get_rid(), rows)


func _run() -> void:
	seed(SEED)

	var args := OS.get_cmdline_user_args()
	var scale_mode := ""
	for mode in ["scale-move", "scale-combat", "scale-fullscreen-skill", "scale-runtime-churn"]:
		if "--" + mode in args:
			scale_mode = mode
	var scale_enemies := 1000
	var repeat_interval := 0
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
	var replay_inputs := towers_20_autocast and "--replay-combat-inputs" in args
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
		elif arg.begins_with("--enemy-count="):
			scale_enemies = maxi(0, int(arg.trim_prefix("--enemy-count=")))
		elif arg.begins_with("--repeat-interval="):
			repeat_interval = maxi(0, int(arg.trim_prefix("--repeat-interval=")))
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
	main.damage_system.dispatch_range_grace_enabled = "--strict-attack-dispatch" not in args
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
	if not scale_mode.is_empty():
		scenario_name = scale_mode
		enemy_count = scale_enemies
		tower_count = 30 if scale_mode == "scale-combat" else int(scale_mode == "scale-fullscreen-skill")
		status_count = 0
		live = true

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
	var visible_distances: Array[float] = []
	if not scale_mode.is_empty() and cam != null:
		var move_window := 0.25 * float(WARMUP_TICKS + SAMPLE_TICKS) / 60.0
		for i in range(maxi(0, floori(baked.total_length - move_window - 1.0))):
			var within_view := true
			for ahead in [0.0, move_window * 0.5, move_window]:
				for lane in [-0.6, 0.6]:
					var pose: Dictionary = baked.sample_at_distance(float(i) + ahead, 0, lane)
					if not cam.is_position_in_frustum(pose.position):
						within_view = false
			if within_view:
				visible_distances.append(float(i))
	for index in enemy_count:
		var enemy = main.unit_system.create_unit(wave_34_definitions[index] if wave_34 else enemy_definition, 1)
		enemy.set_baked_path(baked, float(index % 7) * 0.2 - 0.6)
		level.add_child(enemy)
		enemy._mover.set_progress_distance(float(index) * (0.35 if towers_20_autocast else 0.15))
		enemy.move_speed = 0.25 if towers_20_autocast else 0.1
		if not scale_mode.is_empty():
			enemy.move_speed = 0.25
			# Keep the configured crowd in the fixture for the full sampling window.
			enemy._mover.finish_ratio = 2.0
			enemy.base_move_speed = 0.25
			if not visible_distances.is_empty():
				enemy._mover.set_progress_distance(visible_distances[index % visible_distances.size()])
		enemy.max_health = 1000000000.0 if fixed and extreme else 100000.0
		enemy.health = enemy.max_health
		enemies.append(enemy)
		if scale_mode == "scale-move":
			if "--ablate-hide-enemies" in args:
				enemy.hide()
			if "--ablate-no-anim" in args:
				for animation in enemy.find_children("*", "AnimationPlayer", true, false):
					(animation as AnimationPlayer).active = false
		if extreme:
			for definition in status_defs:
				main.buff_system.buff_service.acquire(definition, index, enemy)
		elif scale_mode.is_empty() and index < STATUS_COUNT and not towers_20_autocast:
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
				if is_instance_valid(sk) and (int(sk.get(&"release_type")) & 32) == 0 and bool(sk.get(&"auto_release")) != (not replay_inputs):
					sk.set(&"auto_release", not replay_inputs)
					main.skill_system.sync_skill_auto_release(sk)
			if replay_inputs:
				tower.set_physics_process(false)
		towers.append(tower)
		if scale_mode == "scale-fullscreen-skill":
			tower.set_physics_process(false)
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
	var vat: Variant = null
	if "--ghost-vat-probe" in args:
		vat = load("res://System/unit_system/crowd_vat.gd").new()
		vat.top_level = true
		level.add_child(vat)
		if not vat.setup(enemies, cam, main.player_controller if "--dynamic-vat" in args else null):
			quit(2)
			return
	if scale_mode == "scale-move":
		var proxy := "--ablate-proxy-multimesh" in args
		var strip := proxy or "--ablate-strip-visual" in args
		var freeze := "--ablate-freeze-animation" in args
		for unit in enemies:
			if "--ablate-strip-physics-children" in args:
				unit.get_node("AttackedScope").queue_free()
			if strip or freeze:
				var actor: Variant = unit
				var visual := unit.get_node("Ghost2")
				visual.process_mode = Node.PROCESS_MODE_DISABLED
				visual.get_node("AnimationPlayer").active = false
				actor._ap = null
				actor.get_animation_controller().bind_unit(unit, null)
				if strip:
					visual.queue_free()
				elif "--ablate-hide-visual" in args:
					visual.hide()
		if proxy:
			var crowd := ProxyCrowd.new(enemies)
			crowd.top_level = true
			level.add_child(crowd)
		if "--ablate-no-map-shadows" in args:
			for light in level.find_children("*", "DirectionalLight3D", true, false):
				(light as DirectionalLight3D).shadow_enabled = false
		if "--ablate-no-healthbars" in args:
			for panel in level.find_children("*", "Control", true, false):
				var script: Script = panel.get_script()
				if script != null and script.resource_path.ends_with("/screen_health_bars.gd"):
					panel.hide()
					panel.process_mode = Node.PROCESS_MODE_DISABLED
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
	var engaged_this_tick: Dictionary = {}
	var on_dmg := func(tid: int, target: Node, dmg: float) -> void:
		if dmg > 0.0:
			damage_stats["total"] = float(damage_stats["total"]) + dmg
			damage_stats["events"] = int(damage_stats["events"]) + 1
			if Pressure.profile_scale_work and is_instance_valid(target) and target.is_in_group(&"enemy"):
				engaged_this_tick[tid] = true
	var on_batch := func(units: Array, values: PackedFloat64Array) -> void:
		for index in units.size():
			var unit: Node = units[index]
			if is_instance_valid(unit):
				on_dmg.call(unit.get_instance_id(), unit, values[index])
	var signal_bus := root.get_node_or_null("/root/SignalBus")
	if signal_bus != null:
		signal_bus.unit_take_damage.connect(on_dmg)
		signal_bus.damage_batch.connect(on_batch)
		signal_bus.set_meta(&"pressure_damage_listener", on_dmg)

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
	for name in ["physics_callbacks", "turret_physics_total", "enemy_effects_tick", "enemy_mover_step", "level_physics_total", "enemy_simulation", "tower_targeting", "attack_schedule", "attack_dispatch", "projectile_advance", "missile_visual_submit", "skill_projectile_advance", "damage_resolution", "skills", "automatic_skills", "buffs", "buff_periodic", "buff_expiry", "rules"]:
		segment_samples[name] = [] as Array[float]
	if scale_mode == "scale-fullscreen-skill":
		segment_samples["fullscreen_cast"] = [] as Array[float]
		segment_samples["control_callbacks"] = [] as Array[float]
		segment_samples["fullscreen_buff_acquire"] = [] as Array[float]
	if "--profile-phase2" in args:
		for name in ["ability_advance", "ability_sustained_advance", "ability_phase_cues", "ability_effect_start", "area_overlap_reconcile", "auto_scan_and_release", "skill_release_attempt"]:
			segment_samples[name] = [] as Array[float]
	var probe_start := PhysicsProbe.new()
	probe_start.process_physics_priority = -100000
	main.add_child(probe_start)
	var probe_end := PhysicsProbe.new()
	probe_end.start = probe_start
	probe_end.collect_frame_times = native_profile and "--one-tick-per-frame" in args
	probe_end.process_physics_priority = 100000
	main.add_child(probe_end)

	var watchdog := Time.get_ticks_usec() + timeout_seconds * 1000000
	if not fixed:
		await create_timer(3.0).timeout
	var shot_targets: Array = []
	if extreme or replay_inputs:
		for tower in towers:
			var target: Node3D
			var distance := INF
			for enemy in enemies:
				if not tower.can_fire_at(enemy):
					continue
				var score: float = tower.global_position.distance_squared_to(enemy.get_world_position())
				if score < distance:
					distance = score
					target = enemy
			shot_targets.append(target)
	var submit_volley := func() -> void:
		for idx in towers.size():
			var target: Variant = shot_targets[idx]
			if is_instance_valid(target):
				main.damage_system.action(towers[idx], target)

	var replay_tick := func(tick: int) -> void:
		if tick % 30 == 0:
			submit_volley.call()
		if tick % 120 >= 6:
			return
		var tower_index := tick % 6
		for index in range(tower_index, towers.size(), 6):
			for skill in towers[index].skill_map.values():
				if is_instance_valid(skill) and (int(skill.get(&"release_type")) & 32) == 0:
					Pressure.count("replay_cast_requests")
					main.skill_system.skill_release_right_now(skill.skill_context)

	var warmup_elapsed := 0
	if fixed:
		await physics_frame
		while warmup_elapsed < WARMUP_TICKS and Time.get_ticks_usec() < watchdog:
			if extreme and warmup_elapsed % 3 == 0:
				submit_volley.call()
			elif replay_inputs:
				replay_tick.call(warmup_elapsed)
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
	var spatial_start: int = main.skill_system.spatial_index.native_spatial_buckets
	var trace_path := ""
	for arg in args:
		if arg.begins_with("--m4-trace="):
			trace_path = arg.trim_prefix("--m4-trace=")
	var trace := preload("res://tests/m4_frame_trace.gd").new(vp_rid, 16384) if not trace_path.is_empty() else null
	var start := Time.get_ticks_usec()
	var starting_tick := Engine.get_physics_frames()
	if trace != null:
		trace.begin(start, starting_tick)
	var event_samples: Array[Dictionary] = []
	var visible_samples: Array[float] = []
	var last_bolt_frame := [-1]
	var first_cast_last_bolt_frame := [-1]
	var first_cast_frame := [-1]
	var actual_bolts := [0]
	var recycled_bolts := [0]
	var per_frame := [0, 0]
	var first_cast_bolt_count := [0]
	var hasher := HashingContext.new()
	hasher.start(HashingContext.HASH_SHA256)
	if scale_mode == "scale-fullscreen-skill":
		var lightning_script := load("res://System/combat/effects/sky_lightning_strike_effect.gd")
		var lightning = lightning_script.new()
		lightning.strike_mode = lightning_script.StrikeMode.ALL_ENEMIES
		lightning.audio_impact = ""
		var status = load("res://System/combat/buff_definition.gd").new()
		status.buff_id = &"pressure_lightning_impact"
		status.duration = 1.5
		status.lifetime_mode = load("res://System/combat/combat_types.gd").LifetimeMode.TIMED
		status.controls.append(&"CanMove")
		lightning.impact_buff = status
		main.vfx_system.pressure_vfx_recycled.connect(func(_node: Node3D, key: String) -> void:
			if key == "vfx_%s_running" % lightning.bolt_vfx_name:
				recycled_bolts[0] += 1
		)
		main.vfx_system.pressure_vfx_acquired.connect(func(_node: Node3D, key: String, _pool_hit: bool) -> void:
			if key == "vfx_%s_running" % lightning.bolt_vfx_name:
				actual_bolts[0] += 1
				per_frame[0] = per_frame[0] + 1 if last_bolt_frame[0] == Engine.get_process_frames() else 1
				per_frame[1] = maxi(per_frame[1], per_frame[0])
				last_bolt_frame[0] = Engine.get_process_frames()
				if actual_bolts[0] == first_cast_bolt_count[0]:
					first_cast_last_bolt_frame[0] = last_bolt_frame[0]
		)
		var context_script := load("res://System/combat/execution_context.gd")
		probe_start.on_step = func(tick: int) -> void:
			var offset := tick - starting_tick
			if offset != 60 and (offset < 60 or repeat_interval <= 0 or (offset - 60) % repeat_interval != 0 or offset > 420):
				return
			var ctx = context_script.create_for_cast(level.combat_context.session_id, offset, towers[0])
			var started := Pressure.begin()
			var effect = lightning.create_runtime(ctx)
			effect.start(ctx)
			Pressure.end("fullscreen_cast", started)
			if offset == 60:
				first_cast_frame[0] = Engine.get_process_frames()
				first_cast_bolt_count[0] = Pressure.counts.get("staggered_cues_requested", 0)
	if scale_mode == "scale-runtime-churn":
		if vat == null or vat.native_rows == null or enemy_count <= 96:
			push_error("Churn requires dynamic native VAT and more than 96 enemies")
			quit(2)
			return
		probe_start.on_step = func(tick: int) -> void:
			var offset := tick - starting_tick
			if offset < 1 or offset > SAMPLE_TICKS or offset % 5 != 1:
				return
			var index := (floori(offset / 5.0) * 37) % enemy_count
			var retired: Variant = enemies[index]
			var distance: float = retired.progress
			retired.do_logical_death("churn")
			var fresh: Variant = main.unit_system.create_unit(enemy_definition, 1)
			fresh.set_baked_path(baked, float(index % 7) * 0.2 - 0.6)
			level.add_child(fresh)
			fresh._mover.set_progress_distance(distance)
			fresh._mover.finish_ratio = 2.0
			fresh.move_speed = 0.25
			fresh.base_move_speed = 0.25
			fresh.max_health = 100000.0
			fresh.health = fresh.max_health
			if not vat.replace_actor(retired, fresh):
				push_error("VAT slot replacement failed")
				quit(2)
				return
			enemies[index] = fresh
			retired.queue_free()
			Pressure.count("churn_replacements")
	var previous := {"time": start, "tick": starting_tick}
	var deadline := mini(watchdog, start + duration * 1000000) if not fixed else watchdog
	Pressure.counts.clear()
	Pressure.peaks.clear()
	Pressure.step_usec.clear()
	Pressure.tower_activity.clear()
	Pressure.attack_traces.clear()
	Pressure.traced_towers.clear()
	if live_200 and "--trace-tower-attacks" in args:
		for index in [1, 10, 14, 28]:
			Pressure.traced_towers[towers[index].get_instance_id()] = index
	Pressure.audit_towers = live_crowd
	Pressure.enabled = true
	Pressure.profile_buff_expiry = "--profile-buff-expiry" in args or scale_mode == "scale-fullscreen-skill"
	Pressure.profile_scale_work = not scale_mode.is_empty()
	var active_physics_nodes := _count_physics_nodes(root) if live_crowd else {}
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
	var process_details: Dictionary = {}
	Pressure.profile_phase2 = "--profile-phase2" in args
	Pressure.process_usec.clear()
	Pressure.process_calls.clear()
	# A control effect can temporarily restore every actor on the final frame.
	# Track actual packed rows across the measured window, excluding warmup.
	var native_vat_peak := [0]
	var check_shadow := "--pose-shadow" in args
	var shadow_checks := [0, 0]
	var sample_render := func() -> void:
		if vat != null and vat.native_rows != null:
			native_vat_peak[0] = maxi(native_vat_peak[0], vat.native_rows.count())
			if check_shadow and vat.poses != null:
				for actor in vat._handles:
					var handle: Vector2i = vat._handles[actor]
					var pose: Transform3D = vat.poses.native.pose(handle.x)
					shadow_checks[0] += 1
					if not pose.is_equal_approx(actor.global_transform):
						shadow_checks[1] += 1
		if Pressure.profile_phase2:
			for segment in [&"crowd_director", &"healthbars", &"enemy_process", &"vfx", &"crowd_vat", &"bolt", &"shock", &"strike_lights", &"strike_emit"]:
				var row: Dictionary = process_details.get_or_add(segment, {"ms": [], "calls": 0})
				row.ms.append(float(Pressure.process_usec.get(segment, 0)) / 1000.0)
				row.calls += int(Pressure.process_calls.get(segment, 0))
			Pressure.process_usec.clear()
			Pressure.process_calls.clear()
		var now := Time.get_ticks_usec()
		var cur_phys_frame := Engine.get_physics_frames()
		if trace != null:
			trace.frame(now, cur_phys_frame, level.get_node("EnemySimulationManager").live_count,
				main.vfx_system._cue_write_index - main.vfx_system._cue_read_index)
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
	var peak_expiry := {"tick": 0, "usec": 0, "sub_usec_inclusive": {}, "sub_calls": {}}
	var sample_step := func() -> void:
		if trace != null:
			trace.physics(Pressure.step_usec)
		if Pressure.profile_scale_work:
			Pressure.peak("engaged_enemies_per_tick", engaged_this_tick.size())
			engaged_this_tick.clear()
		var sample_tick := Engine.get_physics_frames() - starting_tick
		if not scale_mode.is_empty() and cam != null and sample_tick % 30 == 0:
			var visible := 0
			for enemy in enemies:
				if is_instance_valid(enemy) and enemy.is_inside_tree() and cam.is_position_in_frustum(enemy.get_world_position()):
					visible += 1
			visible_samples.append(float(visible))
		if scale_mode == "scale-fullscreen-skill" and (Pressure.step_usec.has("fullscreen_cast") or Pressure.step_usec.has("buff_expiry")):
			event_samples.append({"tick": sample_tick - 1, "usec": Pressure.step_usec.duplicate()})
			var state := PackedFloat64Array()
			for unit in enemies:
				if is_instance_valid(unit):
					state.append_array(PackedFloat64Array([unit.health, unit.shield_remaining, unit.armor_shell_remaining,
						float(unit._control_block_mask), float(unit.is_alive())]))
			hasher.update(state.to_byte_array())
			hasher.update(str(level.combat_context._event_serial).to_utf8_buffer())
		for key in peak_step_work:
			var total: int = Pressure.counts.get(key, 0)
			peak_step_work[key] = maxi(peak_step_work[key], total - prior_step_work[key])
			prior_step_work[key] = total
		for name in segment_samples:
			var elapsed: int = Pressure.expiry_sub_usec.get(&"control_callbacks", 0) if name == "control_callbacks" else Pressure.step_usec.get(name, 0)
			segment_samples[name].append(float(elapsed) / 1000.0)
		var expiry_usec: int = Pressure.step_usec.get("buff_expiry", 0)
		if Pressure.profile_buff_expiry and expiry_usec > peak_expiry.usec:
			peak_expiry.tick = Engine.get_physics_frames() - starting_tick
			peak_expiry.usec = expiry_usec
			peak_expiry.sub_usec_inclusive = Pressure.expiry_sub_usec.duplicate()
			peak_expiry.sub_calls = Pressure.expiry_sub_calls.duplicate()
			peak_expiry["work"] = Pressure.expiry_work.duplicate(true)
		Pressure.expiry_sub_usec.clear()
		Pressure.expiry_sub_calls.clear()
		Pressure.expiry_work.clear()
		Pressure.expiry_keys.clear()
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
			elif replay_inputs:
				replay_tick.call(warmup_elapsed + sampled_ticks)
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
	Pressure.profile_phase2 = false
	for row: Dictionary in process_details.values():
		var samples: Array[float] = []
		samples.assign(row.ms)
		row.p95_ms = _percentile(samples, 0.95)
		row.peak_ms = _percentile(samples, 1.0)
		row.erase("ms")
	Pressure.enabled = false
	Pressure.profile_buff_expiry = false
	Pressure.profile_scale_work = false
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
		signal_bus.damage_batch.disconnect(on_batch)
		signal_bus.remove_meta(&"pressure_damage_listener")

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
		"runtime": preload("res://System/combat/combat_runtime.gd").snapshot(),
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
		"active_buff_leases": main.buff_system.buff_service.active_lease_count(),
		"peak_vfx_lights": peak_vfx_lights,
		"vfx": vfx_metrics.rows, "visible_unregistered_vfx_lights_peak": vfx_metrics.unregistered_peak,
		"unregistered_light_keys": vfx_metrics.unregistered_keys.keys(),
		"frames": render_samples.size(),
		"resolution": str(root.size),
		"render_p50_ms": frame_p50, "render_p95_ms": frame_p95, "render_p99_ms": frame_p99,
		"phase2_process": process_details,
		"phase2_variants": {
			"native_scores": vat.native_scores if vat != null else 0,
			"optimized_indices": vat.optimized_indices if vat != null else 0,
			"stream_bursts": main.vfx_system.streamed_bursts,
			"stream_particles": main.vfx_system.streamed_particles,
			"native_particles": main.vfx_system.native_particles,
			"stream_pages": main.vfx_system.stream_pages,
			"strike_usec": Pressure.strike_usec,
			"vat_tiers": vat.tier_measurements if vat != null else [],
			"vat_flash_restores": vat.flash_restores if vat != null else 0,
			"vat_flash_frames": vat.instance_flashes if vat != null else 0,
			"native_spatial_buckets": main.skill_system.spatial_index.native_spatial_buckets - spatial_start,
			"native_shadow_count": level.get_node("CrowdVisualDirector")._shadow_rows.count() if level.get_node("CrowdVisualDirector")._shadow_rows != null else 0,
			"native_vat_peak": native_vat_peak[0],
			"shadow_checks": shadow_checks[0],
			"shadow_mismatches": shadow_checks[1],
			"native_vat_count": vat.native_rows.count() if vat != null and vat.native_rows != null else 0,
			"prepared_strikes": "--prepare-strike-hits" in args,
			"flat_control": "--flat-unit-control" in args,
			"crowd_control": "--stagger-crowd-control-poses" in args,
			"mover_sample": "--reuse-mover-sample" in args and "--legacy-mover-sample" not in args,
			"aoe_buff_source": "--prepare-aoe-buff-source" in args,
			"guaranteed_skill": "--skip-guaranteed-skill-evasion" in args,
			"unit_hud": "--legacy-unit-hud" not in args,
			"crowd_walk_lod_five": "--legacy-crowd-walk-lod" not in args,
			"packed_control_leases": "--packed-control-leases" in args,
		},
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
		"replay_combat_inputs": replay_inputs, "pressure_peaks": Pressure.peaks,
		"missile_multimesh": main.barrage_system.missile_multimesh_enabled,
		"managed_skill_projectiles": main.barrage_system.managed_skill_projectiles_enabled,
		"native_flight_step": main.barrage_system.native_flight_step_enabled(),
		"packed_flight_step": main.barrage_system._use_packed_flights,
		"rule_event_shortcut": level.combat_context.use_rule_event_shortcut,
		"expiry_strongest_index": main.buff_system.attribute_service.use_expiry_strongest_index,
		"expiry_shared_display": main.buff_system.buff_service.use_shared_expiry_display,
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
	var end_queue_depth: int = main.vfx_system._cue_write_index - main.vfx_system._cue_read_index
	var enqueued_cues: int = Pressure.counts.get("staggered_cues_requested", 0)
	if scale_mode == "scale-fullscreen-skill" and enqueued_cues > 0:
		probe_start.on_step = Callable()
		Pressure.enabled = true
		var drain_seconds := 90 if repeat_interval > 0 else 30
		var drain_deadline := Time.get_ticks_usec() + drain_seconds * 1000000
		while (recycled_bolts[0] < enqueued_cues or not main.vfx_system._bursts.is_empty()) and Time.get_ticks_usec() < drain_deadline:
			await process_frame
		Pressure.enabled = false
	if trace != null and trace.save(trace_path) != OK:
		push_error("Failed to save M4 frame trace")
		quit(2)
		return
	var segments: Dictionary = {}
	for name in segment_samples:
		var samples: Array[float] = segment_samples[name]
		segments[name] = {"mean": _mean(samples), "p50": _percentile(samples, 0.5), "p95": _percentile(samples, 0.95), "peak": _percentile(samples, 1.0)}
		if name in ["skills", "buffs"] and not samples.is_empty():
			segments[name]["peak_tick"] = 1 + samples.find(samples.max())
	print("COMBAT_STEP_MS ", JSON.stringify({
		"peak_buff_expiry_detail": peak_expiry,
		"scale": {"combat_units": enemy_count + tower_count, "visible_enemies_p50": _percentile(visible_samples, 0.5),
			"visible_enemies_p95": _percentile(visible_samples, 0.95), "event_ticks": event_samples,
			"event_state_sha256": hasher.finish().hex_encode(),
			"staggered_vfx": {"enqueued_total": enqueued_cues,
				"recycled_total": recycled_bolts[0], "max_per_frame": per_frame[1],
				"stream_bursts": main.vfx_system.streamed_bursts,
				"stream_particles": main.vfx_system.streamed_particles,
				"native_particles": main.vfx_system.native_particles,
				"started_total": actual_bolts[0], "last_bolt_frame": last_bolt_frame[0],
				"all_cues_played": actual_bolts[0] == enqueued_cues,
				"first_cast_last_cue_wait_frames": first_cast_last_bolt_frame[0] - first_cast_frame[0] if first_cast_last_bolt_frame[0] >= 0 else -1,
				"peak_queue_depth": Pressure.peaks.get("staggered_cue_backlog", 0),
				"end_queue_depth": end_queue_depth,
				"post_drain_queue_depth": main.vfx_system._cue_write_index - main.vfx_system._cue_read_index}},
		"sampled_physics_steps": stats.performance_ticks,
		"peak_step_work": peak_step_work,
		"active_physics_nodes": active_physics_nodes,
		"segments": segments,
		"mean_skills": mean.x, "mean_buffs": mean.y, "mean_rules": mean.z,
		"peak_skills": stats.performance_peak_usec.x / 1000.0,
		"peak_buffs": stats.performance_peak_usec.y / 1000.0,
		"peak_rules": stats.performance_peak_usec.z / 1000.0,
	}))
	if not Pressure.traced_towers.is_empty():
		print("COMBAT_ATTACK_TRACE ", JSON.stringify(Pressure.attack_traces))
		Pressure.traced_towers.clear()
	if probe_end.collect_frame_times:
		print("COMBAT_CALLBACK_TIMES ", JSON.stringify(probe_end.callback_usec_by_frame))
	await main.level_controller.return_to_menu()
	await process_frame
	var remaining: int = main.barrage_system.get_child_count()
	print("COMBAT_PRESSURE_CLEANUP projectiles=", remaining)
	main.queue_free()
	await process_frame

	var passed := false
	match scenario_name:
		"scale-move", "scale-combat", "scale-fullscreen-skill", "scale-runtime-churn":
			passed = remaining == 0 and frame_p95 <= 16.67 and frame_p99 <= 22.0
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


func _count_physics_nodes(node: Node, counts: Dictionary = {}) -> Dictionary:
	if node.is_physics_processing() and node.can_process():
		var script: Script = node.get_script()
		var key := script.resource_path if script != null and not script.resource_path.is_empty() else node.get_class()
		counts[key] = int(counts.get(key, 0)) + 1
	for child in node.get_children():
		_count_physics_nodes(child, counts)
	return counts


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

