extends "res://System/combat/balance_simulation.gd"

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

## Shipped campaign. No test wave edits, resource grants or damage overrides.
const Trace = preload("res://tests/m4_frame_trace.gd")
const CombatCoverage = preload("res://System/combat/combat_coverage.gd")
const WorldSnapshot = preload("res://tests/m4_world_snapshot.gd")
const SEED := 42
const OPENING := ["zhen_yue_cannon", "jiu_xiao_thunder", "ba_gua_aura", "zhu_xian_crossbow",
	"xuan_ming_array", "tai_ji_stele", "nan_ming_furnace", "ju_bao_shrine"]
const ONE := ["starfall_oracle", "shadow_warlock", "war_drum_totem", "hex_totem",
	"silence_monolith", "jumang_sapling", "wealth_marshal", "gravity_pylon",
	"frost_empress", "tide_emperor", "flame_sovereign", "storm_spirit"]
const TWO := ["shen_jiang_general", "you_ming_lich", "hun_yuan_magic", "xuan_ming_array",
	"nan_ming_furnace"]
var _stage: int
var _trace: Trace
var _trace_path := ""
var _order: Array[Vector3i] = []
var _wave_ids: Array[int] = []
var _origin: Vector3
var _ending := false
var _enemy_count := 0
var _done_tick := -1
var _next_diagnostic := 0.0


func launch(main: Node, stage: int) -> void:
	CombatCoverage.begin(true)
	_stage = stage
	_main = main
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--m4-trace="):
			_trace_path = arg.trim_prefix("--m4-trace=")
	var folder := "res://.godot" if _trace_path.is_empty() else _trace_path.get_base_dir()
	var saves := SaveProfileService.new(folder.path_join("m4-story-%d" % OS.get_process_id()))
	saves.profile = saves._default_profile(1)
	if stage == 2:
		# Model a fresh second-stage profile without creating a synthetic win.
		var prerequisite := load("res://Content/campaigns/stage_01_campaign_20.tres")
		for id in prerequisite.unlock_stage_ids:
			saves.unlock_stage(id)
		for tower_id in prerequisite.first_clear_unlock_towers:
			saves.unlock_tower(String(tower_id))
	_main.level_controller.save_service = saves
	_main.level_controller.pending_stash_indices.clear()
	Engine.physics_ticks_per_second = 60
	get_window().size = Vector2i(1920, 1080)
	_main.config.graphics_quality = "high"
	_main.vfx_system.set_graphics_quality("high")
	Balance.scenario_override = Balance.defaults()
	_config = {"profile": Balance.scenario_override.duplicate(true), "max_seconds": 1800}
	_strategy = OPENING.duplicate()
	_strategy.append_array(ONE if stage == 1 else TWO)
	for i in 22:
		if stage == 1:
			_strategy.append_array(["zhen_yue_cannon", "frost_empress", "zhu_xian_crossbow", "shadow_warlock" if i % 3 == 0 else "starfall_oracle"])
		else:
			_strategy.append_array(["zhen_yue_cannon", "zhu_xian_crossbow", "jiu_xiao_thunder", "shen_jiang_general"])
	_config.profile.simulation.max_towers = _strategy.size()
	_strategy_options = {"card_preference": ["ordinary_attack_num", "ordinary_bounce_times",
		"ordinary_pierce_count", "ordinary_attack_rate", "ordinary_attack_value", "ordinary_crit_chance"]}
	preload("res://System/combat/battle_context.gd").next_session_seed = SEED
	BaseUnit._uid_rng.seed = SEED ^ 0x9E3779B9
	seed(SEED)
	_main.item_system.set_drop_seed(SEED + 119)
	_level = _main.level_controller.start_campaign_20(stage)
	Balance.scenario_override = {}
	if not is_instance_valid(_level) or Balance.snapshot() != Balance.defaults():
		push_error("Campaign start or defaults failed")
		get_tree().quit(2)
		return
	_main.apply_graphics(_level)
	_level.get_node("RTSController").edge_scroll_enabled = false
	_origin = _level.get_node("RTSController").global_position
	SignalBus.wave_start.connect(_wave_start)
	_level.combat_context.draft.card_applied.connect(func(card, target):
		_events.append({"card": String(card.card_id), "target": target.title if is_instance_valid(target) else ""}))
	_main.item_system.loot_recorded.connect(func(action, item):
		_events.append({"loot": String(action), "item": item.code}))
	_prepare_cells()
	process_physics_priority = 90000
	RenderingServer.viewport_set_measure_render_time(get_viewport().get_viewport_rid(), true)
	_trace = Trace.new(get_viewport().get_viewport_rid(), 262144)
	print("M4_STORY_READY ", stage, " ", _level.wave_manager.wave_resources.size(), " ", _order.size())


func _wave_start(index: int, _wave_res, _all) -> void:
	_wave_ids.append(index + 1)
	print("M4_STORY_WAVE ", index + 1, " built ", _built, " living ", _enemy_count, " seconds ", _elapsed,
		" population ", _level.wave_manager.population_service.current_population,
		" life ", _level.get_node("Base").current_life, " money ", _main.player_controller.money)
	if index == 0:
		_trace.begin(Time.get_ticks_usec(), Engine.get_physics_frames())


func _prepare_cells() -> void:
	var manager := _level.turret_manager
	var path := _level.get_node("Path3D") as Path3D
	var scores := {}
	for cell in manager.grid.get_used_cells():
		var point := manager.grid.to_global(manager.grid.map_to_local(cell))
		var base := manager.world_to_subcell(point) - Vector3i(1, 0, 1)
		var score := 0.0
		for i in 120:
			var sample := path.to_global(path.curve.sample_baked(path.curve.get_baked_length() * i / 120.0))
			var distance := point.distance_to(sample)
			if distance < 16.0:
				score += (1.0 - distance / 25.0) * (1.0 + 15.0 * exp(-i / 10.0))
		if score > 0 and not scores.has(base):
			scores[base] = score
			_order.append(base)
	_order.sort_custom(func(a, b): return scores[a] > scores[b] if scores[a] != scores[b] else a < b)


func _find_cell(manager: TurretManager, definition: BaseUnitResource) -> Vector3i:
	if not manager.can_build_turret_resource(definition, _level.combat_context):
		return Vector3i.MAX
	for cell in _order:
		if manager.placement_reason(cell, definition).is_empty():
			return cell
	return Vector3i.MAX


func _physics_process(delta: float) -> void:
	if _ending or _trace == null or not _main.level_controller.battle_active:
		return
	super._physics_process(delta)
	_enemy_count = _level.wave_manager.live_enemies.size()
	if _trace_path.is_empty() and _elapsed >= _next_diagnostic:
		_next_diagnostic += 10.0
		var bosses := []
		var life := 0.0
		for id in _level.wave_manager.live_enemies:
			if id < 0:
				life += _level.combat_context.world.health(-id)
				continue
			var enemy := instance_from_id(id) as Enemy
			if enemy is Enemy and is_instance_valid(enemy):
				life += enemy.health
				if enemy._enemy_flags & Enemy.FLAG_IS_BOSS:
					bosses.append([enemy.title, roundi(enemy.health), roundi(enemy.shield_remaining), roundi(enemy.remaining_path_distance())])
		print("M4_STORY_COMBAT ", roundi(_elapsed), " enemy ", _enemy_count, " hp ", roundi(life), " bosses ", bosses)
	_level.get_node("RTSController").global_position = _origin + Vector3(8 * sin(_elapsed * 0.7), 0, 5 * sin(_elapsed * 0.4))


func _process(_delta: float) -> void:
	if _ending or _trace == null:
		return
	if not _wave_ids.is_empty():
		var vfx = _main.vfx_system
		_trace.frame(Time.get_ticks_usec(), Engine.get_physics_frames(), _enemy_count, vfx._cue_write_index - vfx._cue_read_index)
	if _main.level_controller.battle_active and not _stop:
		return
	if _done_tick < 0:
		_done_tick = Engine.get_process_frames()
		return
	if Engine.get_process_frames() - _done_tick < 2:
		return
	_ending = true
	var outcome: Dictionary = _main.level_controller.result.duplicate()
	var won: bool = outcome.get("is_win", false)
	var code := OK if _trace_path.is_empty() else _trace.save(_trace_path)
	print("M4_STORY ", JSON.stringify({"stage": _stage, "waves": _wave_ids, "seed": SEED,
		"combat_coverage": CombatCoverage.finish(), "world": WorldSnapshot.capture(_level),
		"battle_kills": _level.combat_context.total_kills,
		"won": outcome.get("is_win", false), "built": _built, "trace_error": code,
		"score": outcome.get("score"), "kills": outcome.get("defeated"), "seconds": _elapsed,
		"rewards_saved": outcome.get("stage_rewards", {}).get("saved", false), "actions": _events,
		"display": DisplayServer.get_name().to_lower(), "vsync": DisplayServer.window_get_vsync_mode() != DisplayServer.VSYNC_DISABLED,
		"adapter": RenderingServer.get_video_adapter_name(), "arch": Engine.get_architecture_name(),
		"runtime": CombatRuntime.snapshot(), "physics_hz": Engine.physics_ticks_per_second, "release": not OS.is_debug_build(),
		"renderer": RenderingServer.get_current_rendering_method(), "quality": _main.config.graphics_quality,
		"size": str(get_window().size)}))
	await _main.level_controller.return_to_menu()
	await get_tree().process_frame
	get_tree().quit(0 if won and code == OK else 1)
