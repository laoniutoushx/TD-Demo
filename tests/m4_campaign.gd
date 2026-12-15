extends "res://System/combat/balance_simulation.gd"

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

## Opt-in harness for the actual Main scene, including exported builds.
## Use the campaign draft driver. Only this session owns the wave copies.
const Metrics = preload("res://System/combat/combat_pressure_metrics.gd")
const Trace = preload("res://tests/m4_frame_trace.gd")
const CombatCoverage = preload("res://System/combat/combat_coverage.gd")
const WorldSnapshot = preload("res://tests/m4_world_snapshot.gd")
const SEED := 20260401
const REGULAR := ["zhu_xian_crossbow", "zhen_yue_cannon", "jiu_xiao_thunder",
	"ba_gua_aura", "tai_ji_stele", "xuan_ming_array"]
const EXTREME := ["zhu_xian_crossbow", "zhen_yue_cannon", "flame_sovereign",
	"frost_empress", "jiu_xiao_thunder", "ba_gua_aura", "tide_emperor",
	"gravity_pylon", "storm_spirit", "starfall_oracle"]
var _roster: Array = EXTREME
var _scenario := "campaign_extreme_1000"
var _refill_limit := 64
var _tick_limit := 0
var _towers: Array[BaseUnit] = []
var _trace: Trace
var _proof := "--m4-state-proof" in OS.get_cmdline_user_args()
var _proof_hashes := PackedByteArray()
var _proof_rows: FileAccess
var _capture_steps := "--m4-tick-trace" in OS.get_cmdline_user_args()
var _target := 1000
var _ticks := 600
var _sampled := 0
var _start_usec := 0
var _start_kills := 0
var _world_start := {}
var _initial_live := 0
var _peak_leases := 0
var _initial_waves := 0
var _camera_origin: Vector3
var _fov: float
var _soak := false
var _finishing := false
var _draft_sequence := PackedStringArray()
var _warmup := 0
var _selection_updates := 0
var _trace_path := "user://m4-campaign.bin"
var _spawn_tick := -1
var _admitted := 0
var _resources: RefCounted
var _reinforcements := 0


# Release requires debug/settings/gdscript/always_track_call_stacks at startup.
# Never log recursively from a Logger callback. Drain after unregistering.
class ArrayProbe extends Logger:
	var lock := Mutex.new()
	var samples: Array[String] = []

	func _log_error(_fn: String, _file: String, _line: int, code: String, rationale: String,
			_editor: bool, _kind: int, traces: Array[ScriptBacktrace]) -> void:
		if not ("TypedArray" in code or "TypedArray" in rationale):
			return
		lock.lock()
		if samples.size() < 8:
			var frames := ""
			for trace in traces:
				frames += trace.format()
			if frames.is_empty():
				frames = str(get_stack())
			samples.append(frames)
		lock.unlock()

var _array_probe: ArrayProbe

func _exit_tree() -> void:
	if _array_probe != null:
		OS.remove_logger(_array_probe)
		for sample in _array_probe.samples:
			print("M4_ARRAY_TRACE ", sample)
		_array_probe = null


func launch(main_node: Node, soak: bool) -> void:
	_main = main_node
	if "--m4-array-trace" in OS.get_cmdline_user_args():
		_array_probe = ArrayProbe.new()
		OS.add_logger(_array_probe)
	if "--m4-resource-lifetimes" in OS.get_cmdline_user_args():
		_resources = load("res://tests/m4_render_inventory.gd").new()
		_resources.watch(get_tree())
	_soak = soak
	_ticks = 36000 if soak else 600
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--m4-scenario="):
			_scenario = arg.trim_prefix("--m4-scenario=")
		if arg.begins_with("--m4-trace="):
			_trace_path = arg.trim_prefix("--m4-trace=")
		if not soak and arg.begins_with("--m4-probe-ticks="):
			_ticks = clampi(int(arg.get_slice("=", 1)), 60, 600)
		if not soak and arg.begins_with("--enemy-count="):
			_target = clampi(int(arg.get_slice("=", 1)), 100, 1000)
	if _scenario == "campaign_regular_1000":
		_roster = REGULAR
		_refill_limit = 8
	elif _scenario != "campaign_extreme_1000":
		push_error("Unknown campaign fixture: " + _scenario)
		get_tree().quit(2)
		return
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
	if "--m4-fixed-draft" in OS.get_cmdline_user_args():
		_level.combat_context.draft.card_applied.connect(func(card, _target):
			_draft_sequence.append(str(card.card_id)))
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
				# A ten-minute run can exhaust the campaign. Extend only the
				# last ordinary formation. Never replay bosses or wave rewards.
				if _soak and copies.size() + 1 == manager.wave_resources.size():
					entry.enemy_amount += _refill_limit * _ticks
			entries.append(entry)
		wave.enemy_spawner_resource = entries
		copies.append(wave)
	manager.wave_resources = copies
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
		_tick_limit = 3 if _start_usec == 0 else _refill_limit
		if _start_usec != 0 and _level.wave_manager.live_enemies.size() < _target - 50:
			_tick_limit = 64
	# Count actual live units, including unpaced summons and split children.
	if _level.wave_manager.live_enemies.size() >= _target or _admitted >= _tick_limit:
		return false
	_admitted += 1
	if _start_usec != 0:
		_reinforcements += 1
	return true


static func _curse_reference(buffs: BuffService, targets: Array, first: int, bonus: float) -> PackedFloat64Array:
	var result := PackedFloat64Array()
	for i in range(first, mini(first + 16, targets.size())):
		if not targets[i] is int:
			break
		var h: int = targets[i]
		result.append(1.0 + bonus if buffs._count_curses(buffs._views.get(h, -h)) >= 2 else 1.0)
	return result


func _deploy() -> bool:
	if "--m4-dual-curse" in OS.get_cmdline_user_args():
		var blessing: Resource = load("res://Content/blessings/fate_origination_dual_curse.tres")
		_level.combat_context.global_stats.merge(blessing.global_stat_deltas, true)
		if "--m4-curse-reference" in OS.get_cmdline_user_args():
			preload("res://System/combat/observed_skill_batch.gd").curse_reference = _curse_reference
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
	# Repeat the whole roster at equal intervals along the path.
	for i in 30:
		var along := (i + 0.5) * path.curve.get_baked_length() / 30.0
		for cell in order:
			scores[cell] = lateral[cell] + 0.6 * absf(offsets[cell] - along)
		order.sort_custom(func(a, b): return scores[a] < scores[b] if scores[a] != scores[b] else a < b)
		var definition := load("res://Content/towers/%s.tres" % _roster[i % _roster.size()]) as TurretResource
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


func _active_leases() -> int:
	var count: int = _main.buff_system.buff_service.active_lease_count()
	var world: Variant = _level.combat_context.world
	if world != null and world.has_method(&"active_lease_count"):
		# The service exposes the same mixed lease under its ordered ID.
		count += world.active_lease_count() - world.mixed_lease_count() - world.ordered_lease_count()
	return count


# Fixed-clock comparisons only. This deliberately reads every live row
# after the physics step and is excluded from frame-budget acceptance.
func _record_state_proof() -> void:
	var driver := get_tree().get_first_node_in_group("enemy_simulation_manager") as EnemySimulationManager
	var battle := _level.combat_context
	var hash_state := HashingContext.new()
	hash_state.start(HashingContext.HASH_SHA256)
	var stamp := var_to_bytes([_sampled, battle._event_serial, battle.combat_rng.state, battle.rng.state,
		battle.total_kills, _reinforcements, _active_leases()])
	hash_state.update(stamp)
	var data: PackedFloat64Array = Metrics.proof.ordered_state_rows(driver)
	var values := data.to_byte_array()
	if not values.is_empty():
		hash_state.update(values)
	if _proof_rows != null:
		_proof_rows.store_32(stamp.size())
		_proof_rows.store_buffer(stamp)
		_proof_rows.store_32(driver.ordered_members.size())
		_proof_rows.store_buffer(values)
	_proof_hashes.append_array(hash_state.finish())
	Metrics.proof.end_step()


# Optional diagnostics extend the proof through initial deployment. Keep
# these samples and identity ordinals separate from the scored window.
func _audit_warmup() -> void:
	if Metrics.proof == null:
		var proof := preload("res://tests/m4_event_proof.gd").new()
		proof.seed_roster(get_tree().get_first_node_in_group("enemy_simulation_manager"))
		Metrics.proof = proof
		_proof_rows = FileAccess.open(_trace_path + ".pre.rows", FileAccess.WRITE)
		_level.combat_context.rules.rule_triggered.connect(proof.rule)
		_main.item_system.loot_recorded.connect(proof.loot)
	_record_state_proof()


func _finish_warmup_audit() -> void:
	if Metrics.proof == null:
		return
	var proof: Variant = Metrics.proof
	_level.combat_context.rules.rule_triggered.disconnect(proof.rule)
	_main.item_system.loot_recorded.disconnect(proof.loot)
	proof.save(_trace_path + ".pre")
	if _proof_rows != null:
		_proof_rows.close()
		_proof_rows = null
	_proof_hashes.clear()
	Metrics.proof = null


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
		if _proof and "--m4-diagnostics" in OS.get_cmdline_user_args():
			_audit_warmup()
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
		if _proof:
			_finish_warmup_audit()
			var proof := preload("res://tests/m4_event_proof.gd").new()
			proof.seed_roster(get_tree().get_first_node_in_group("enemy_simulation_manager"))
			Metrics.proof = proof
			if "--m4-diagnostics" in OS.get_cmdline_user_args():
				_proof_rows = FileAccess.open(_trace_path + ".rows", FileAccess.WRITE)
			_level.combat_context.rules.rule_triggered.connect(proof.rule)
			_main.item_system.loot_recorded.connect(proof.loot)
		_world_start = WorldSnapshot.capture(_level, true)
		CombatCoverage.begin()
		_initial_live = wm.live_enemies.size()
		_start_usec = Time.get_ticks_usec()
		_start_kills = _level.combat_context.total_kills
		_initial_waves = wm.cur_wave_index
		_trace.begin(_start_usec, Engine.get_physics_frames())
		Metrics.counts.clear()
		if Metrics.profile_cpu_detail:
			var args := OS.get_cmdline_user_args()
			var mode := "all"
			for slice in ["core", "aura", "damage"]:
				if "--m4-detail-" + slice in args:
					mode = slice
			Metrics.CpuDetail.reset(mode)
		Metrics.tower_activity.clear()
		Metrics.audit_towers = true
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
	_peak_leases = maxi(_peak_leases, _active_leases())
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
	if Metrics.CpuDetail.active:
		var detail_file := FileAccess.open(_trace_path + ".cpu.json", FileAccess.WRITE)
		var detail := Metrics.CpuDetail.finish()
		if detail_file != null:
			detail_file.store_string(JSON.stringify(detail))
			detail_file.close()
	Metrics.audit_towers = false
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
	var activity: Array = []
	for unit in _towers:
		if is_instance_valid(unit) and unit.is_alive():
			var code := String(unit.clazz.clz_name)
			types[code] = int(types.get(code, 0)) + 1
			activity.append({"tower": code, "actions": Metrics.tower_activity.get(unit.get_instance_id(), {})})
	var report := {"scenario": _scenario, "roster": types, "tower_activity": activity,
		"world_start": _world_start, "combat_coverage": CombatCoverage.finish(), "world": WorldSnapshot.capture(_level), "initial_live": _initial_live,
		"refill_limit": _refill_limit, "tower_types": types.size(), "selection_updates": _selection_updates,
		"display": DisplayServer.get_name().to_lower(), "vsync": DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED,
		"reason": reason, "target": _target, "reinforcements": _reinforcements, "ticks": _sampled, "warmup": _warmup,
		"towers": _towers.size(), "start_wave": _initial_waves, "peak_leases": _peak_leases,
		"workload": Metrics.counts, "peaks": Metrics.peaks,
		"adapter": RenderingServer.get_video_adapter_name(), "arch": Engine.get_architecture_name(),
		"runtime": CombatRuntime.snapshot(), "physics_hz": Engine.physics_ticks_per_second, "release": not OS.is_debug_build(),
		"renderer": RenderingServer.get_current_rendering_method(), "quality": _main.config.graphics_quality,
		"size": str(get_window().size), "seed": SEED, "draft_sequence": _draft_sequence}
	var classes := []
	for registered in [&"TDCombatWorld", &"TDCorridor", &"TDEnemyPoses", &"TDCrowdBuffer", &"TDSpatialQuery", &"TDHudGeometry", &"TDBuffTimeline"]:
		if ClassDB.class_exists(registered):
			classes.append(registered)
	report["native_classes"] = classes
	if CombatRuntime.has(&"native-vitals"):
		var driver := get_tree().get_first_node_in_group("enemy_simulation_manager") as EnemySimulationManager
		var bound := 0
		var expected := 0
		if driver != null:
			if CombatRuntime.has(&"unit-pool") and driver._kernel != null and driver._vitals != null:
				var controls: ControlService = _main.buff_system.buff_service.control_service
				if not driver._kernel.route_totals.is_empty():
					var route_file := FileAccess.open(_trace_path + ".routes.json", FileAccess.WRITE)
					if route_file != null:
						route_file.store_string(JSON.stringify(driver._kernel.route_report()))
						route_file.close()
				report["control_pool_growths"] = controls.control_pool_growths
				report["control_pool_unit_peak"] = controls.peak_unit_locks
				report["control_pool_lock_peak"] = controls.peak_flat_locks
				report["control_pool_row_peak"] = controls.peak_control_rows
				report["cleanup_pool_growths"] = _main.buff_system.buff_service.cleanup_growths
				report["movement_pool_growths"] = driver._kernel.capacity_growths
				report["vital_pool_growths"] = driver._vitals.capacity_growths()
				report["roster_growths"] = driver.roster_growths
				var spatial: Object = _main.skill_system.spatial_index._native_query
				if spatial != null and spatial.has_method(&"binding_growths"):
					report["spatial_pool_growths"] = spatial.binding_growths()
				report["movement_row_delta"] = driver._kernel._rows - driver.live_count
			for row in driver.live_count:
				var actor: Enemy = driver._enemies[row]
				if is_instance_valid(actor) and actor.get_script() == Enemy and actor.is_alive():
					expected += 1
					if driver._vitals != null and actor.runtime.vitals == driver._vitals and driver._vitals.valid(actor.runtime.vitals_handle):
						bound += 1
		report["native_vitals"] = bound
		report["vitals_expected"] = expected
	var timeline: Object = _main.buff_system.buff_service._timeline
	report["native_timeline"] = timeline != null
	if timeline != null and timeline.has_method(&"event_growths"):
		report["event_pool_growths"] = timeline.event_growths()
	if is_instance_valid(_level):
		var director := _level.get_node("CrowdVisualDirector") as CrowdVisualDirector
		report["visual_roster_growths"] = director.roster_growths
		report["vat_fallbacks"] = director.vat_fallbacks
		report["vat_registered"] = director._assigned.size()
		report["wave"] = _level.wave_manager.cur_wave_index
		report["live"] = _level.wave_manager.live_enemies.size()
		report["kills"] = _level.combat_context.total_kills - _start_kills
	if _start_usec != 0:
		report["trace_error"] = _trace.save(_trace_path)
		if DisplayServer.get_name() != "headless":
			var ledger := FileAccess.open(_trace_path + ".render.json", FileAccess.WRITE)
			if ledger != null:
				ledger.store_string(JSON.stringify(load("res://tests/m4_render_inventory.gd").new().capture(get_tree().root)))
				ledger.close()
			else:
				push_error("M4 render inventory could not be written")
		if _capture_steps:
			report["step_trace_error"] = _trace.save_steps(_trace_path + ".ticks")
	if _proof:
		if _proof_rows != null:
			_proof_rows.close()
		if Metrics.proof != null:
			report["event_proof_error"] = Metrics.proof.save(_trace_path)
			report["event_proof_count"] = Metrics.proof.count
			Metrics.proof = null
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


func _trace_departure(node: Node) -> void:
	if node is GeometryInstance3D or node is GPUParticles3D:
		print("M4_RENDER_EXIT ", node.name, " ", node.get_class())


func _leave(code: int) -> void:
	var trace_exit := "--m4-trace-exit" in OS.get_cmdline_user_args()
	if trace_exit:
		print("M4_RETURN")
		get_tree().node_removed.connect(_trace_departure)
	if _resources != null:
		_resources.checkpoint("combat")
	await _main.level_controller.return_to_menu()
	if trace_exit:
		print("M4_RETURNED")
	await get_tree().process_frame
	if _resources != null:
		_resources.checkpoint("menu")
		_resources.save_lifetimes(_trace_path + ".lifetimes.json")
	if trace_exit:
		print("M4_QUIT")
	get_tree().quit(code)
