extends "res://System/combat/balance_simulation.gd"

## Opt-in harness for the actual Main scene, including exported builds.
## Use the campaign draft driver. Only this session owns the wave copies.
const Metrics = preload("res://System/combat/combat_pressure_metrics.gd")
const Trace = preload("res://tests/m4_frame_trace.gd")
const SEED := 20260401
const ROSTER := ["zhu_xian_crossbow", "zhen_yue_cannon", "flame_sovereign",
	"frost_empress", "jiu_xiao_thunder", "ba_gua_aura", "tide_emperor",
	"gravity_pylon", "storm_spirit", "starfall_oracle"]
var _towers: Array[BaseUnit] = []
var _trace: Trace
var _proof := "--m4-state-proof" in OS.get_cmdline_user_args()
var _proof_hashes := PackedByteArray()
var _capture_steps := "--m4-tick-trace" in OS.get_cmdline_user_args()
var _target := 1000
var _ticks := 600
var _sampled := 0
var _start_usec := 0
var _start_kills := 0
var _peak_leases := 0
var _initial_waves := 0
var _camera_origin: Vector3
var _fov: float
var _soak := false
var _finishing := false
var _warmup := 0
var _selection_updates := 0
var _trace_path := "user://m4-campaign.bin"
var _spawn_tick := -1
var _admitted := 0
var _reinforcements := 0


func launch(main_node: Node, soak: bool) -> void:
	_main = main_node
	_soak = soak
	_ticks = 36000 if soak else 600
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--m4-trace="):
			_trace_path = arg.trim_prefix("--m4-trace=")
		if not soak and arg.begins_with("--m4-probe-ticks="):
			_ticks = clampi(int(arg.get_slice("=", 1)), 60, 600)
		if not soak and arg.begins_with("--enemy-count="):
			_target = clampi(int(arg.get_slice("=", 1)), 100, 1000)
	Engine.physics_ticks_per_second = 60
	get_window().size = Vector2i(1920, 1080)
	_main.config.graphics_quality = "high"
	_main.vfx_system.set_graphics_quality("high")
	Balance.scenario_override = Balance.defaults()
	_config = {"profile": Balance.scenario_override, "max_seconds": 1800}
	preload("res://System/combat/battle_context.gd").next_session_seed = SEED
	BaseUnit._uid_rng.seed = SEED ^ 0x9E3779B9
	seed(SEED)
	_main.item_system.set_drop_seed(SEED + 119)
	_main.level_controller.pending_stash_indices.clear()
	_level = _main.level_controller.start_campaign_20(1)
	if not is_instance_valid(_level):
		_finish("campaign unavailable")
		return
	var manager := _level.wave_manager
	manager.auto_start_waves = false
	manager.max_population = _target * 3
	manager.population_service.configure(manager.max_population, manager.grace_seconds)
	var copies: Array[WaveResource] = []
	for original in manager.wave_resources:
		var wave := original.duplicate(false) as WaveResource
		var entries: Array[EnemySpawnerResource] = []
		var multiplier := 3 if copies.size() < 10 else 20
		for template in original.enemy_spawner_resource:
			var entry := template.duplicate(false) as EnemySpawnerResource
			entry.spawn_start_delay = 0.0
			entry.spawn_interval = 0.0
			if not entry.enemy_resource.is_boss:
				entry.enemy_amount *= multiplier
			entries.append(entry)
		wave.enemy_spawner_resource = entries
		copies.append(wave)
	manager.wave_resources = copies
	var director := _level.get_node("CrowdVisualDirector") as CrowdVisualDirector
	director.prepare_campaign(copies, _main.player_controller, _target + 128)
	manager.spawn_admission = _admit
	_level.get_node("RTSController").edge_scroll_enabled = false
	_camera_origin = _level.get_node("RTSController").global_position
	_fov = get_viewport().get_camera_3d().fov
	_main.apply_graphics(_level)
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	_trace = Trace.new(get_viewport().get_viewport_rid(), 262144 if soak else 16384)
	_strategy = []
	process_physics_priority = 90000
	print("M4_CAMPAIGN_READY ", _target)


func _admit() -> bool:
	var tick := Engine.get_physics_frames()
	if tick != _spawn_tick:
		_spawn_tick = tick
		_admitted = 0
	# Count actual live units, including unpaced summons and split children.
	if _level.wave_manager.live_enemies.size() >= _target or _admitted >= (3 if _start_usec == 0 else 64):
		return false
	_admitted += 1
	if _start_usec != 0:
		_reinforcements += 1
	return true


func _deploy() -> bool:
	var manager := _level.turret_manager
	var path := _level.get_node("Path3D") as Path3D
	var cells := manager.grid.get_used_cells()
	var order: Array[Vector3i] = []
	var offsets := {}
	var lateral := {}
	var scores := {}
	for grid_cell in cells:
		var point := manager.grid.to_global(manager.grid.map_to_local(grid_cell))
		var cell := manager.world_to_subcell(point) - Vector3i(1, 0, 1)
		var local := path.to_local(point)
		var distance := path.curve.get_closest_offset(local)
		offsets[cell] = distance
		lateral[cell] = local.distance_to(path.curve.sample_baked(distance))
		order.append(cell)
	# One of each type in each third. Do not pile the entire roster on the spawn marker.
	for i in 30:
		var along := (i + 0.5) * path.curve.get_baked_length() / 30.0
		for cell in order:
			scores[cell] = lateral[cell] + 0.6 * absf(offsets[cell] - along)
		order.sort_custom(func(a, b): return scores[a] < scores[b] if scores[a] != scores[b] else a < b)
		var definition := load("res://Content/towers/%s.tres" % ROSTER[i % ROSTER.size()]) as TurretResource
		if definition == null:
			return false
		for cell in order:
			if not manager.placement_reason(cell, definition).is_empty():
				continue
			var tower: BaseUnit = _main.unit_system.create_unit(definition, 0)
			tower.defer_combat_activation = true
			manager.add_child(tower)
			var occupied := manager.footprint_cells(cell, definition)
			for each in occupied:
				manager.occupied[each] = tower.get_instance_id()
			tower.set_meta("build_cell", cell)
			tower.set_meta("build_cells", occupied)
			var pos := manager.placement_position(cell, definition)
			tower.global_position = pos
			manager._finish_building(tower, pos)
			if tower.is_queued_for_deletion():
				return false
			_towers.append(tower)
			break
	return _towers.size() == 30


# Fixed-clock comparisons only. This deliberately reads every live row
# after the physics step and is excluded from frame-budget acceptance.
func _record_state_proof() -> void:
	var driver := get_tree().get_first_node_in_group("enemy_simulation_manager") as EnemySimulationManager
	var battle := _level.combat_context
	var hash_state := HashingContext.new()
	hash_state.start(HashingContext.HASH_SHA256)
	hash_state.update(var_to_bytes([_sampled, battle._event_serial, battle.combat_rng.state, battle.rng.state,
		battle.total_kills, _reinforcements, _main.buff_system.buff_service.active_lease_count()]))
	var data := PackedFloat64Array()
	data.resize(driver._enemies.size() * 10)
	var i := 0
	for actor in driver._enemies:
		var point := actor.get_world_position()
		data[i] = actor.health
		data[i + 1] = actor.max_health
		data[i + 2] = actor.mana
		data[i + 3] = actor.armor_shell_remaining
		data[i + 4] = actor.shield_remaining
		data[i + 5] = actor.current_state
		data[i + 6] = actor._control_block_mask
		data[i + 7] = point.x
		data[i + 8] = point.y
		data[i + 9] = point.z
		i += 10
	hash_state.update(data.to_byte_array())
	_proof_hashes.append_array(hash_state.finish())


func _physics_process(delta: float) -> void:
	if _finishing or _trace == null:
		return
	if not is_instance_valid(_level) or not _main.level_controller.battle_active:
		_finish("battle ended")
		return
	super._physics_process(delta)
	var wm := _level.wave_manager
	if _start_usec == 0:
		_warmup += 1
		if _warmup % 120 == 0:
			print("M4_WARMUP ", _warmup, " wave ", wm.cur_wave_index, " live ", wm.live_enemies.size())
		if _warmup > 3600:
			_finish("warmup timeout")
			return
		if _level.draft_overlay.visible or _level.combat_context.draft.card_stacks.is_empty():
			return
		if wm.live_enemies.size() >= _target * 0.95 and _towers.is_empty() and not _deploy():
			_finish("tower deployment failed")
			return
	if wm.live_enemies.size() < _target and wm.cur_wave_index < wm.wave_resources.size() and (wm.cur_wave_index == 0 or wm.generated_waves.has(wm.cur_wave_index)):
		wm.ready_for_wave = true
		wm.start_next_wave()
	if _start_usec == 0:
		if wm.live_enemies.size() < _target * 0.99 or _towers.is_empty():
			return
		_start_usec = Time.get_ticks_usec()
		_start_kills = _level.combat_context.total_kills
		_initial_waves = wm.cur_wave_index
		_trace.begin(_start_usec, Engine.get_physics_frames())
		Metrics.counts.clear()
		Metrics.process_usec.clear()
		Metrics.process_calls.clear()
		Metrics.profile_frame_work = true
		Metrics.peaks.clear()
		Metrics.death_totals.clear()
		Metrics.strike_usec.clear()
		Metrics.step_usec.clear()
		_level.combat_context.performance_sampling = true
		Metrics.sample_damage_sources = "--m4-diagnostics" in OS.get_cmdline_user_args()
		Metrics.enabled = true
		Metrics.profile_scale_work = true
		print("M4_TIMERS ", _main.buff_system.buff_service._use_native_timeline, " native ", _main.buff_system.buff_service._timeline != null, " count ", _main.buff_system.buff_service.pending_timer_count())
		print("M4_MEASURE ", wm.live_enemies.size(), " wave ", wm.cur_wave_index)
		return
	_sampled += 1
	if _capture_steps:
		_trace.record_step(Engine.get_physics_frames(), wm.live_enemies.size(), Metrics.step_usec,
			Metrics.counts, _reinforcements, _level.combat_context.total_kills - _start_kills)
	if _proof:
		_record_state_proof()
	_trace.physics(Metrics.step_usec)
	Metrics.step_usec.clear()
	_peak_leases = maxi(_peak_leases, _main.buff_system.buff_service.active_lease_count())
	var seconds := _sampled / 60.0
	var anchor := _level.get_node("RTSController") as Node3D
	anchor.global_position = _camera_origin + Vector3(8 * sin(seconds * 0.7), 0, 5 * sin(seconds * 0.4))
	get_viewport().get_camera_3d().fov = _fov + 4 * sin(seconds * 0.5)
	if _sampled % 60 == 0:
		_selection_updates += 1
		var tower := _towers[(_sampled / 60) % _towers.size()]
		_main.player_controller.refresh_selection_units({tower.get_instance_id(): tower}, tower.global_position, PlayerController.PLAYER_STATUS.DEFAULT)
		_main.player_controller.update_hover_state(get_viewport().get_visible_rect().size * 0.5)


func _process(_delta: float) -> void:
	if _finishing or _start_usec == 0 or not is_instance_valid(_level):
		return
	var now := Time.get_ticks_usec()
	var vfx = _main.vfx_system
	Metrics.counts["reinforcements"] = _reinforcements
	Metrics.counts["kills"] = _level.combat_context.total_kills - _start_kills
	_trace.physics(Metrics.process_usec)
	Metrics.process_usec.clear()
	_trace.frame(now, Engine.get_physics_frames(), _level.wave_manager.live_enemies.size(),
		vfx._cue_write_index - vfx._cue_read_index, Metrics.counts)
	if _sampled >= _ticks and (not _soak or now - _start_usec >= 600000000):
		_finish("finished")


func _finish(reason: String) -> void:
	if _finishing:
		return
	_finishing = true
	Metrics.enabled = false
	Metrics.profile_frame_work = false
	Metrics.profile_scale_work = false
	if Metrics.sample_damage_sources:
		var rules: RuleService = _level.combat_context.rules
		var listeners := {}
		for entry: Dictionary in rules._entries.values():
			var definition: TriggerRuleDefinition = entry.definition
			if definition.event_name != &"on_damage_dealt":
				continue
			var key := String(definition.rule_id)
			if not listeners.has(key):
				var conditions := []
				for condition in definition.conditions:
					conditions.append([condition.kind, condition.bool_value, condition.tag_value])
				listeners[key] = {"scope": definition.scope, "role": definition.match_owner_role,
					"conditions": conditions, "count": 0}
			listeners[key].count += 1
		print("M4_LISTENERS ", JSON.stringify(listeners))
		print("M4_DEATH_US ", JSON.stringify(Metrics.death_totals))
		print("M4_DAMAGE ", JSON.stringify(Metrics.damage_sources))
		if Metrics.profile_pulse:
			print("M4_PULSE_US ", JSON.stringify(Metrics.strike_usec))
		print("M4_STACKS ", JSON.stringify(Metrics.sampled_stacks))
		print("M4_FALLBACKS ", JSON.stringify(Metrics.pulse_fallbacks))
		Metrics.sample_damage_sources = false
	var types := {}
	for unit in _towers:
		if is_instance_valid(unit) and unit.is_alive():
			types[unit.clazz.clz_name] = true
	var report := {"tower_types": types.size(), "selection_updates": _selection_updates,
		"display": DisplayServer.get_name().to_lower(), "vsync": DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED,
		"reason": reason, "target": _target, "reinforcements": _reinforcements, "ticks": _sampled, "warmup": _warmup,
		"towers": _towers.size(), "start_wave": _initial_waves, "peak_leases": _peak_leases,
		"workload": Metrics.counts, "peaks": Metrics.peaks,
		"adapter": RenderingServer.get_video_adapter_name(), "arch": Engine.get_architecture_name(),
		"physics_hz": Engine.physics_ticks_per_second, "release": not OS.is_debug_build(),
		"renderer": RenderingServer.get_current_rendering_method(), "quality": _main.config.graphics_quality,
		"size": str(get_window().size), "seed": SEED}
	var classes := []
	for registered in [&"TDCorridor", &"TDEnemyPoses", &"TDCrowdBuffer", &"TDSpatialQuery", &"TDHudGeometry", &"TDBuffTimeline", &"TDCombatVitals"]:
		if ClassDB.class_exists(registered):
			classes.append(registered)
	report["native_classes"] = classes
	if "--native-vitals" in OS.get_cmdline_user_args():
		var driver := get_tree().get_first_node_in_group("enemy_simulation_manager") as EnemySimulationManager
		var bound := 0
		var expected := 0
		if driver != null:
			for actor in driver._enemies:
				if is_instance_valid(actor) and actor.get_script() == Enemy and actor.is_alive():
					expected += 1
					if driver._vitals != null and actor.runtime.vitals == driver._vitals and driver._vitals.valid(actor.runtime.vitals_handle):
						bound += 1
		report["native_vitals"] = bound
		report["vitals_expected"] = expected
	report["native_timeline"] = _main.buff_system.buff_service._timeline != null
	if is_instance_valid(_level):
		var director := _level.get_node("CrowdVisualDirector") as CrowdVisualDirector
		report["vat_fallbacks"] = director.vat_fallbacks
		report["vat_registered"] = director._assigned.size()
		report["wave"] = _level.wave_manager.cur_wave_index
		report["live"] = _level.wave_manager.live_enemies.size()
		report["kills"] = _level.combat_context.total_kills - _start_kills
	if _start_usec != 0:
		report["trace_error"] = _trace.save(_trace_path)
		if _capture_steps:
			report["step_trace_error"] = _trace.save_steps(_trace_path + ".ticks")
	if _proof:
		var proof_file := FileAccess.open(_trace_path + ".proof", FileAccess.WRITE)
		if proof_file == null or _proof_hashes.size() != 32 * _sampled:
			push_error("M4 physics state proof incomplete")
			report["trace_error"] = FAILED
		else:
			proof_file.store_buffer(_proof_hashes)
			proof_file.close()
			report["state_proof_ticks"] = _sampled
	print("M4_CAMPAIGN ", JSON.stringify(report))
	call_deferred("_leave", 0 if reason == "finished" and report.get("trace_error", FAILED) == OK else 2)


func _leave(code: int) -> void:
	await _main.level_controller.return_to_menu()
	await get_tree().process_frame
	get_tree().quit(code)
