class_name LevelController
extends Node

signal scene_changed(code: String, scene: Node)

const LEVEL_RESOURCE_GROUP = preload("res://Asserts/resources/demo_ui/LevelResourceGroup.tres")
const SETTINGS_PATH = "res://Levels/setting/setting.tscn"
const PLAYER_PATH = "res://Player/player_controller.tscn"
const SaveProfileServiceScript = preload("res://System/save/save_profile_service.gd")
const ContentRegistryScript = preload("res://System/combat/content_registry.gd")
const ContentValidatorScript = preload("res://System/combat/content_validator.gd")
const Campaign20WaveFactoryScript = preload("res://System/combat/campaign_20wave_factory.gd")
var level_tres_arr: Array[LevelResource] = []
var level_tres_map: Dictionary = {}
var level_map: Dictionary = {}
var _pre_scene: Node
var _cur_scene: Node:
	set(value):
		if value != _cur_scene:
			load("res://System/damage_system/damage_resolver.gd").set_active_battle(null)
		_cur_scene = value
var _settings: Control
var game_ui = preload("res://Scripts/controller/GameUiCoordinator.gd").new()
var _transitioning := false
var _battle_finished := false
var result: Dictionary = {}
var session_id := 0
var battle_active := false
var prototype_active := false
var campaign_active := false
var current_stage_id: int = 1
var current_campaign_id: StringName = &"stage_01_campaign_20"
var save_service = SaveProfileServiceScript.new()
var pending_stash_indices: Array[int] = []

func _ready() -> void:
	add_child(game_ui)
	SignalBus.next_level.connect(next_level)
	level_res_load()
	initialize_level.call_deferred()

func initialize_level() -> void:
	next_level("index")

func level_res_load() -> void:
	LEVEL_RESOURCE_GROUP.load_all_into(level_tres_arr)
	for resource in level_tres_arr:
		level_tres_map[resource.code] = resource

func start_prototype() -> Node:
	return next_level("level1", true, false)


func start_campaign(campaign_id: StringName) -> Node:
	var camp: Resource = ContentRegistryScript.get_campaign(campaign_id)
	if camp == null:
		return null
	var sid := int(camp.get(&"stage_id"))
	return start_campaign_20(sid, campaign_id)


func start_campaign_20(stage_id: int = 1, campaign_id: StringName = &"") -> Node:
	var camp: Resource = null
	var resolved_stage_id := stage_id
	if campaign_id != &"":
		camp = ContentRegistryScript.get_campaign(campaign_id)
		if camp == null:
			return null
		var camp_stage_id := int(camp.get(&"stage_id"))
		if stage_id > 0 and stage_id != camp_stage_id:
			return null
		resolved_stage_id = camp_stage_id
	else:
		if resolved_stage_id < 1:
			return null
		camp = ContentRegistryScript.get_campaign_by_stage(resolved_stage_id)
		# Keep existing Stage 2 fallback mapping when no dedicated Stage 2 CampaignDefinition exists yet.
		if camp == null and resolved_stage_id == 2:
			camp = ContentRegistryScript.get_campaign(&"stage_01_campaign_20")
	if camp == null or resolved_stage_id < 1:
		return null
	var camp_diag := CombatCompiler.Diagnostics.new()
	ContentValidatorScript.validate_campaign(camp, camp.resource_path if not camp.resource_path.is_empty() else String(camp.get(&"campaign_id")), camp_diag)
	if not camp_diag.is_ok():
		return null
	if save_service != null and not save_service.is_stage_unlocked(resolved_stage_id):
		return null
	var prev_stage := current_stage_id
	var prev_campaign := current_campaign_id
	current_stage_id = resolved_stage_id
	current_campaign_id = StringName(str(camp.get(&"campaign_id")))
	var target_level_code := str(camp.get(&"level_code"))
	if target_level_code.is_empty() or not level_tres_map.has(target_level_code):
		target_level_code = "level1"
	var scene := next_level(target_level_code, false, true)
	if scene == null:
		current_stage_id = prev_stage
		current_campaign_id = prev_campaign
	return scene


func next_level(code: String, prototype := false, campaign := false) -> Node:
	if code == "setting":
		return open_settings()
	if _transitioning or not level_tres_map.has(code):
		return null
	if is_instance_valid(_cur_scene) and level_map.get(code) == _cur_scene and (code != "level1" or (prototype_active == prototype and campaign_active == campaign)):
		return _cur_scene
	_transitioning = true
	game_ui.shutdown()
	_cancel_pointer_gesture("scene_change")
	if is_instance_valid(_settings):
		_settings.queue_free()
		_settings = null
	battle_active = false
	if code in ["level1", "test_arena"]:
		prototype_active = prototype if code == "level1" else false
		campaign_active = campaign if code == "level1" else false
		preload("res://System/combat/balance_profile.gd").capture()
		session_id += 1
		battle_active = true
		_battle_finished = false
		result.clear()
		if is_instance_valid(SystemUtil.item_system) and SystemUtil.item_system.has_method(&"reset_session"):
			SystemUtil.item_system.reset_session()
		if is_instance_valid(get_parent().player_controller):
			get_parent().player_controller.queue_free()
		var player = load(PLAYER_PATH).instantiate()
		get_parent().set_player_controller(player)
		get_parent().add_child(player)
		if code == "test_arena":
			player.set_money(self, 99999)
			player.set_wood(self, 99999)
		elif prototype_active:
			player.set_money(self, 140)
		var config: LevelResource = level_tres_map[code]
		if code == "level1" and campaign_active:
			get_tree().set_meta(Constants.WAVE_RESOURCE, Campaign20WaveFactoryScript.build_20_wave_campaign(null, null, current_campaign_id))
		else:
			if code == "level1" and prototype_active:
				config = load("res://Levels/level_1/Prototype.tres") as LevelResource
			get_tree().set_meta(Constants.WAVE_RESOURCE, config.waves)
	_pre_scene = _cur_scene
	var scene = level_tres_map[code].scene.instantiate()
	_cur_scene = scene
	game_ui.enter_scene(code)
	level_map[code] = scene
	if code in ["level1", "test_arena"]:
		if code == "level1" and prototype_active:
			scene.get_node("Base").life = 30
		get_parent().add_child(scene)
	else:
		add_child(scene)
	if is_instance_valid(_pre_scene) and code != "game_over":
		for key in level_map.keys():
			if level_map[key] == _pre_scene:
				level_map.erase(key)
		_pre_scene.queue_free()
	_transitioning = false
	if is_instance_valid(get_parent().cursor_policy): get_parent().cursor_policy.sync_mode()
	scene_changed.emit(code, scene)
	return scene

func open_settings() -> Control:
	if _transitioning:
		return null
	if not is_instance_valid(_settings):
		_cancel_pointer_gesture("settings")
		_settings = load(SETTINGS_PATH).instantiate()
		_settings.process_mode = Node.PROCESS_MODE_ALWAYS
		game_ui.suspend()
		if is_instance_valid(get_parent().cursor_policy): get_parent().cursor_policy.sync_mode()
		get_parent().add_child(_settings)
		_settings.tree_exiting.connect(_on_settings_closed.bind(_settings), CONNECT_ONE_SHOT)
		if _cur_scene == level_map.get("index"):
			_cur_scene.index_ui._hide()
		elif _cur_scene == level_map.get("game_over"):
			_cur_scene.hide()
	return _settings

func finish_battle(is_win: bool) -> void:
	if _battle_finished or not is_instance_valid(level_map.get("level1")):
		return
	_battle_finished = true
	game_ui.shutdown()
	_cancel_pointer_gesture("battle_finished")
	battle_active = false
	if is_instance_valid(get_parent().cursor_policy): get_parent().cursor_policy.sync_mode()
	_stop_battle_events()
	get_parent().barrage_system.reset_session()
	CommonUtil.reset_sfx_voices()
	get_parent().skill_system.combat_ticker.cancel_all.call_deferred(&"battle_finished")
	var battle = level_map["level1"]
	if is_instance_valid(battle.warehouse_tower): battle.warehouse_tower.flush_recovery()
	var player = get_parent().player_controller
	result = {
		"is_win": is_win,
		"wave": battle.wave_manager.cur_wave_index,
		"waves": battle.wave_manager.wave_resources.size(),
		"defeated": player.death_unit_num,
		"money": player.total_money,
		"wood": player.total_wood,
		"score": player.player_score,
	}
	if campaign_active and is_win and save_service != null and ItemSystem.Balance.scenario_override.is_empty():
		var kills := int(battle.combat_context.total_kills) if battle.combat_context != null else int(player.death_unit_num)
		var camp_def: Resource = ContentRegistryScript.get_campaign(current_campaign_id)
		result["stage_rewards"] = save_service.record_stage_clear(current_stage_id, kills, camp_def)
		result["extractable_items"] = _collect_extractable_items(battle)
	SignalBus.game_over.emit()
	for layer in battle.find_children("*", "CanvasLayer", true, false):
		(layer as CanvasLayer).hide()
	battle.action_bar.hidden()
	battle.process_mode = Node.PROCESS_MODE_DISABLED
	player.process_mode = Node.PROCESS_MODE_DISABLED
	var screen = next_level("game_over")
	screen.setup(is_win)

func restart_current_level() -> void:
	if _transitioning:
		return
	var was_campaign := campaign_active
	var was_prototype := prototype_active
	var saved_stage := current_stage_id
	var saved_campaign := current_campaign_id
	_transitioning = true
	game_ui.shutdown()
	_cancel_pointer_gesture("scene_change")
	battle_active = false
	prototype_active = false
	campaign_active = false
	session_id += 1
	_stop_battle_events()
	SignalBus.game_over.emit()
	if is_instance_valid(_settings):
		_settings.queue_free()
	_settings = null
	for scene in level_map.values():
		if is_instance_valid(scene):
			scene.process_mode = Node.PROCESS_MODE_DISABLED
			scene.queue_free()
	level_map.clear()
	_cur_scene = null
	_pre_scene = null
	var player = get_parent().player_controller
	get_parent().player_controller = null
	get_parent().turret_manager = null
	if is_instance_valid(player):
		player.queue_free()
	get_parent().reset_session_modules()
	await get_tree().process_frame
	BaseSlot.action_bar = null
	get_tree().paused = false
	_transitioning = false
	if was_campaign:
		start_campaign_20(saved_stage, saved_campaign)
	elif was_prototype:
		start_prototype()
	else:
		next_level("level1")


func return_to_menu(next_code: String = "index") -> void:
	if _transitioning:
		return
	_transitioning = true
	game_ui.shutdown()
	_cancel_pointer_gesture("scene_change")
	battle_active = false
	prototype_active = false
	campaign_active = false
	session_id += 1
	_stop_battle_events()
	SignalBus.game_over.emit()
	if is_instance_valid(_settings):
		_settings.queue_free()
	_settings = null
	for scene in level_map.values():
		if is_instance_valid(scene):
			scene.process_mode = Node.PROCESS_MODE_DISABLED
			scene.queue_free()
	level_map.clear()
	_cur_scene = null
	_pre_scene = null
	var player = get_parent().player_controller
	get_parent().player_controller = null
	get_parent().turret_manager = null
	if is_instance_valid(player):
		player.queue_free()
	get_parent().reset_session_modules()
	await get_tree().process_frame
	BaseSlot.action_bar = null
	get_tree().paused = false
	_transitioning = false
	next_level(next_code)

func _stop_battle_events() -> void:
	var battle := level_map.get("level1") as Level
	if is_instance_valid(battle) and battle.combat_context != null:
		battle.combat_context.stop_accepting_events()
		battle.combat_context.draft.offer_queue.clear()
		battle.combat_context.draft.current_offer.clear()
		battle.combat_context.draft.active_offer_meta.clear()


func _on_settings_closed(closing: Control) -> void:
	if _settings != closing:
		return
	_settings = null
	game_ui.resume()
	if not is_instance_valid(_cur_scene) or _transitioning:
		return
	if _cur_scene == level_map.get("index"):
		_cur_scene.index_ui._show()
	elif _cur_scene == level_map.get("game_over"):
		_cur_scene.show()

func _cancel_pointer_gesture(reason: String) -> void:
	var player = get_parent().player_controller
	if is_instance_valid(player) and is_instance_valid(player.selection_box):
		player.selection_box.cancel_selection(reason)


func _collect_extractable_items(battle: Node) -> Array:
	var items: Array = []
	var seen_refs: Dictionary = {}
	if is_instance_valid(SystemUtil.item_system):
		for it in SystemUtil.item_system.backpack_items:
			if it is ItemResource and not seen_refs.has(it.get_instance_id()):
				seen_refs[it.get_instance_id()] = true
				items.append(it)
	if is_instance_valid(battle) and battle.get(&"combat_context") != null:
		for ally in battle.combat_context.get_active_allies():
			if not is_instance_valid(ally):
				continue
			for eq in ally.item_map.values():
				if is_instance_valid(eq) and eq.get(&"item_res") is ItemResource:
					var res: ItemResource = eq.get(&"item_res") as ItemResource
					if not seen_refs.has(res.get_instance_id()):
						seen_refs[res.get_instance_id()] = true
						items.append(res)
	items.sort_custom(func(a, b) -> bool:
		return int(a.get(&"rarity_tier")) > int(b.get(&"rarity_tier"))
	)
	return items

