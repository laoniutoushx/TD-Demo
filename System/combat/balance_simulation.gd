extends Node

const Balance = preload("res://System/combat/balance_profile.gd")
const STRATEGIES := {
	"balanced": ["zhu_xian_crossbow", "flame_sovereign", "ba_gua_aura", "tai_ji_stele", "xuan_ming_array"],
	"sniper": ["zhu_xian_crossbow", "void_ranger", "jiu_xiao_thunder", "tai_ji_stele", "ba_gua_aura"],
	"splash": ["zhen_yue_cannon", "tide_emperor", "gravity_pylon", "ba_gua_aura", "tai_ji_stele"],
	"elemental": ["flame_sovereign", "jiu_xiao_thunder", "frost_empress", "nan_ming_furnace", "silence_monolith"],
	"control": ["tide_emperor", "chrono_warden", "xuan_ming_array", "impale_spike", "gravity_pylon"],
	"economy": ["wealth_marshal", "ju_bao_shrine", "jumang_sapling", "zhu_xian_crossbow", "ba_gua_aura"],
	"thunder_bounce": ["jiu_xiao_thunder", "ba_gua_aura", "tai_ji_stele", "xuan_ming_array", "storm_spirit", "mana_burn_obelisk", "silence_monolith"],
	"crossbow_crit": ["zhu_xian_crossbow", "tai_ji_stele", "ba_gua_aura", "war_drum_totem", "void_ranger", "xuan_ming_array", "hex_totem"],
	"general_cleave": ["zhen_yue_cannon", "gravity_pylon", "ba_gua_aura", "tai_ji_stele", "war_drum_totem", "impale_spike"],
	"ice_fire": ["flame_sovereign", "frost_empress", "nan_ming_furnace", "xuan_ming_array", "silence_monolith", "hex_totem", "jumang_sapling"],
	"lich_devour": ["shadow_warlock", "hex_totem", "venom_cauldron", "silence_monolith", "gravity_pylon", "fodder_effigy"],
	"wuxing_form": ["starfall_oracle", "jumang_sapling", "ba_gua_aura", "tai_ji_stele", "xuan_ming_array", "silence_monolith"],
	"tide_control": ["tide_emperor", "chrono_warden", "xuan_ming_array", "impale_spike", "tai_ji_stele", "ba_gua_aura", "gravity_pylon"],
	"wealth_gear": ["wealth_marshal", "ju_bao_shrine", "jumang_sapling", "zhu_xian_crossbow", "jiu_xiao_thunder", "ba_gua_aura", "tai_ji_stele"],
	"trinity_fusion": ["zhen_yue_cannon", "tai_ji_stele", "tide_emperor", "xuan_ming_array", "zhu_xian_crossbow", "nan_ming_furnace", "ba_gua_aura"],
	"jumang_skills": ["starfall_oracle", "jiu_xiao_thunder", "flame_sovereign", "jumang_sapling", "silence_monolith", "ba_gua_aura", "xuan_ming_array"],
}
var _main: Node
var _level: Level
var _report: Array = []
var _events: Array = []
var _wave: Dictionary = {}
var _elapsed := 0.0
var _stop := false
var _build_timer := 0.0
var _built := 0
var _drafted := 0
var _path: String
var _strategy: Array
var _config: Dictionary
var _strategy_options: Dictionary = {}


func start(main_node: Node, request_path: String) -> void:
	_main = main_node
	_path = request_path
	call_deferred(&"_run")


func _run() -> void:
	_config = Balance._read(_path)
	if not Balance.validate(_config.get("profile", {})).is_empty():
		get_tree().quit(2)
		return
	if _config.get("isolated_campaign", false):
		if not OS.has_feature("editor") or _config.profile != Balance.defaults():
			get_tree().quit(5)
			return
		var saves := SaveProfileService.new("res://.godot/regression-%d" % OS.get_process_id())
		saves.profile = saves._default_profile(1)
		if int(_config.get("stage", 1)) == 2:
			saves.unlock_stage(2)
		_main.level_controller.save_service = saves
	Balance.scenario_override = _config.profile
	Balance.scenario_options = _config
	var run_count := clampi(int(_config.get("runs", 30)), 1, 500)
	var selected := String(_config.get("strategy", "balanced"))
	var groups: Array = STRATEGIES.keys() if selected == "all" else [selected]
	var strategy_settings: Dictionary = _config.profile.get("simulation", {})
	for index in range(run_count * groups.size()):
		var group: String = groups[floori(float(index) / run_count)]
		_strategy_options = strategy_settings.get("strategy_overrides", {}).get(group, {})
		_strategy = _config.get("roster", _strategy_options.get("roster", STRATEGIES.get(group, STRATEGIES.balanced)))
		var run_seed := int(_config.get("seed", 42)) + index % run_count
		preload("res://System/combat/battle_context.gd").next_session_seed = run_seed
		preload("res://Scripts/base/BaseUnit.gd")._uid_rng.seed = run_seed ^ 0x9E3779B9
		seed(run_seed)
		_main.item_system.set_drop_seed(run_seed + 119)
		_level = _main.level_controller.start_campaign_20(int(_config.get("stage", 1)))
		if _level == null:
			get_tree().quit(3)
			return
		seed(run_seed)
		_level.combat_context.damage_monitor = _record_damage
		_elapsed = 0.0
		_build_timer = 0.0
		_built = 0
		_drafted = 0
		_stop = false
		_events = []
		_wave = {}
		var rows: Array = []
		_level.combat_context.draft.card_applied.connect(func(card, target):
			_events.append({"at": _elapsed, "card": String(card.card_id), "target": str(target.title) if is_instance_valid(target) else ""})
		)
		var gold_changed := func(source, balance):
			_events.append({"at": _elapsed, "gold": balance, "source": source.get_class() if is_instance_valid(source) else ""})
		var wood_changed := func(source, balance):
			_events.append({"at": _elapsed, "wood": balance, "source": source.get_class() if is_instance_valid(source) else ""})
		var equipped := func(unit, item):
			_events.append({"at": _elapsed, "equipment": item.code, "target": unit.title})
		var loot := func(action, item):
			_events.append({"at": _elapsed, "loot": String(action), "tier": item.rarity_tier, "item": item.code})
		_main.item_system.loot_recorded.connect(loot)
		var bus := _main.get_node("/root/SignalBus")
		bus.money_changed.connect(gold_changed)
		bus.wood_changed.connect(wood_changed)
		bus.unit_item_added.connect(equipped)
		_level.combat_context.leak_monitor = func(unit, tree_damage: int):
			if not _wave.is_empty():
				_wave.leaked = int(_wave.get("leaked", 0)) + 1
			_events.append({"at": _elapsed, "leaked": 1, "tree_damage": tree_damage, "unit": str(unit.title) if is_instance_valid(unit) else ""})
		var wave_started := func(wave_index: int, _resource, _all):
			_finish_wave(rows)
			_wave = {"wave": wave_index + 1, "start": _elapsed, "hp": 0.0, "shell": 0.0, "boss": 0.0, "peak": 0, "leaked": 0}
		_main.get_node("/root/SignalBus").wave_start.connect(wave_started)
		while _main.level_controller.battle_active and not _stop:
			await get_tree().physics_frame
		_finish_wave(rows, not bool(_main.level_controller.result.get("is_win", false)))
		bus.wave_start.disconnect(wave_started)
		bus.money_changed.disconnect(gold_changed)
		bus.wood_changed.disconnect(wood_changed)
		bus.unit_item_added.disconnect(equipped)
		_main.item_system.loot_recorded.disconnect(loot)
		_report.append({"strategy": group, "seed": run_seed, "win": _main.level_controller.result.get("is_win", false), "waves": rows, "events": _events})
		if _config.get("isolated_campaign", false):
			_report.back()["complete"] = not _stop and _main.level_controller.result.has("is_win")
			_report.back()["campaign"] = _main.level_controller.current_campaign_id
		_level = null
		if DisplayServer.get_name() == "headless" and _config.get("write_progress", false):
			var progress := FileAccess.open(_path + ".progress.json", FileAccess.WRITE)
			if progress != null:
				progress.store_string(JSON.stringify({"done": _report.size(), "total": run_count * groups.size()}))
				progress.close()
		await _main.level_controller.return_to_menu()
	var output := FileAccess.open(String(_config.get("output", _path + ".result.json")), FileAccess.WRITE)
	if output == null:
		get_tree().quit(4)
		return
	output.store_string(JSON.stringify({"strategy": selected, "profile_hash": JSON.stringify(Balance.scenario_override, "", true).sha256_text(), "samples": _report, "summary": _summary(), "win_rates": _win_rates()}, "  "))
	output.close()
	get_tree().quit()


func _physics_process(delta: float) -> void:
	if not is_instance_valid(_level) or not _main.level_controller.battle_active:
		return
	_elapsed += delta
	if _elapsed >= float(_config.get("max_seconds", _config.profile.get("simulation", {}).get("max_seconds", 1800.0))):
		_stop = true
		return
	if not _wave.is_empty():
		_wave.peak = maxi(_wave.peak, _level.wave_manager.population_service.current_population)
		var tree = _level.get_node_or_null("Base")
		if is_instance_valid(tree):
			_wave.tree_life = tree.current_life
	var draft = _level.draft_overlay
	if draft.visible:
		if _config.get("no_blessings", false) and draft._opening_pick:
			draft.close_draft()
		elif draft._pending_card != null:
			var candidates: Array = draft._targets()
			if candidates.is_empty():
				draft._random_target()
			else:
				draft._commit_target(candidates[0], false)
		elif _level.combat_context.draft.current_offer.is_empty() and draft._opening_pick:
			var buttons: Array = draft._cards_box.get_children()
			if not buttons.is_empty() and buttons[0] is Button:
				buttons[0].pressed.emit()
		else:
			var offer: Array = _level.combat_context.draft.current_offer
			if not offer.is_empty():
				var picked = offer[0]
				for preferred_id in _strategy_options.get("card_preference", []):
					var matched: Array = offer.filter(func(card): return String(card.card_id) == preferred_id)
					if not matched.is_empty():
						picked = matched[0]
						break
				draft._on_pick_card(picked)
		return
	_build_timer += delta
	if _build_timer >= 0.8:
		_build_timer = 0.0
		_manage_army()


func _manage_army() -> void:
	var player = _main.player_controller
	var tower := _level.warehouse_tower
	var purchase_wave := int(_config.get("recovery_wave", _strategy_options.get("recovery_wave", _config.profile.get("simulation", {}).get("recovery_wave", 9))))
	if not _config.get("no_equipment", false) and not _config.get("no_recovery", false) and _level.wave_manager.cur_wave_index >= purchase_wave and tower.recovery_level < 3:
		tower.upgrade_recovery()
	var allies := _level.combat_context.get_active_allies()
	var manual_loot: Array = [] if _config.get("no_equipment", false) or not _strategy_options.get("manual_pickup", true) else get_tree().get_nodes_in_group("treasure_chests")
	for chest in manual_loot:
		if not chest.has_meta(&"monster_loot") or chest.has_meta(&"warehouse_reserved"):
			continue
		for unit in allies:
			if unit.has_meta(&"paid_feathers") and SystemUtil.item_system.pick_up(unit, chest) != null:
				break
	if not _strategy.is_empty() and _built < int(_config.profile.get("simulation", {}).get("max_towers", 32)):
		var skill = _level.builder.skill_map.get(String(_strategy[_built % _strategy.size()]))
		if skill != null and not player.validate_skill_cost(skill.skill_context).is_empty() and not _wave.is_empty():
			_wave.purchase_delays = int(_wave.get("purchase_delays", 0)) + 1
		if skill != null and player.validate_skill_cost(skill.skill_context).is_empty():
			var manager := _level.turret_manager
			var cell := _find_cell(manager, skill.skill_meta_res.building_res)
			if cell != Vector3i.MAX:
				skill.change_state(Skill.SKILL_STATE.Building_Indicate)
				manager._on_building_floor_indicator_show(skill.skill_context)
				if manager.confirm_build(cell):
					_built += 1
					_events.append({"at": _elapsed, "built": skill.code, "cell": [cell.x, cell.y, cell.z]})
				else:
					skill.cancel_ui_aim()
	for unit in allies:
		if not PlayerController.is_live_selection_unit(unit):
			continue
		if unit.has_method(&"request_star_up") and unit.get(&"can_level_up") != false:
			unit.request_star_up()
		if _strategy_options.get("cast_skills", true):
			_cast_available_skills(unit)
		if _config.get("no_equipment", false) or not unit.has_meta(&"paid_feathers"):
			continue
		for item in SystemUtil.item_system.backpack_items.duplicate():
			if SystemUtil.item_system.can_grant_item(unit, item) and SystemUtil.item_system.grant_item(unit, item) != null:
				SystemUtil.item_system.backpack_items.erase(item)
				break


func _cast_available_skills(unit: BaseUnit) -> void:
	var skill_system := SystemUtil.skill_system
	for skill in unit.skill_map.values():
		if skill.skill_meta_res.ability_definition == null or skill.current_state != Skill.SKILL_STATE.Idle:
			continue
		if CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, skill.release_type) or CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):
			continue
		if skill.skill_meta_res.has_meta(&"five_deity_rank_property") and skill.release_type == 16:
			var eff_dist: float = skill.get_effective_release_distance() if skill.has_method(&"get_effective_release_distance") else skill.release_distance
			for enemy in skill_system.query_combat_units(&"enemy", unit.global_position, eff_dist):
				if enemy.is_alive():
					skill.skill_context.target_position = BaseUnit.world_position_of(enemy)
					skill.change_state(Skill.SKILL_STATE.Release)
					break
		else:
			skill_system.skill_release_right_now(skill.skill_context)


func _find_cell(manager: TurretManager, definition: BaseUnitResource) -> Vector3i:
	for point in _strategy_options.get("subcells", []):
		if point is Array and point.size() == 3:
			var cell := Vector3i(int(point[0]), int(point[1]), int(point[2]))
			if manager.placement_reason(cell, definition).is_empty():
				return cell
	for grid_cell in manager.grid.get_used_cells():
		var cell := manager.world_to_subcell(manager.grid.to_global(manager.grid.map_to_local(grid_cell))) - Vector3i(1, 0, 1)
		if manager.placement_reason(cell, definition).is_empty():
			return cell
	return Vector3i.MAX


func _record_damage(hp: float, shell: float, boss: bool, origin_wave: int) -> void:
	if _wave.is_empty():
		return
	var cohorts: Dictionary = _wave.get_or_add("damage_by_origin_wave", {})
	cohorts[origin_wave] = float(cohorts.get(origin_wave, 0)) + hp + shell
	_wave.hp += hp
	_wave.shell += shell
	if boss:
		_wave.boss += hp + shell


func _finish_wave(rows: Array, partial := false) -> void:
	if _wave.is_empty():
		return
	var duration := maxf(0.001, _elapsed - float(_wave.start))
	_wave.seconds = duration
	_wave.dps = (float(_wave.hp) + float(_wave.shell)) / duration
	_wave.health_dps = float(_wave.hp) / duration
	_wave.shell_dps = float(_wave.shell) / duration
	_wave.boss_dps = float(_wave.boss) / duration
	_wave.partial = partial
	_wave.gold = _main.player_controller.money
	_wave.wood = _main.player_controller.wood
	rows.append(_wave)


func _summary() -> Array:
	var by_group: Dictionary = {}
	for run in _report:
		by_group.get_or_add(run.strategy, []).append(run)
	var result: Array = []
	for group in by_group:
		var runs: Array = by_group[group]
		var by_wave: Dictionary = {}
		for run in runs:
			for row in run.waves:
				by_wave.get_or_add(row.wave, []).append({"seed": run.seed, "dps": row.dps, "partial": row.partial})
		var indexes: Array = by_wave.keys()
		indexes.sort()
		for index in indexes:
			var all: Array = by_wave[index]
			var complete: Array = all.filter(func(row): return not row.partial)
			complete.sort_custom(func(a, b): return a.dps < b.dps)
			var entry := {"strategy": group, "wave": index, "reached": all.size(), "reach_rate": float(all.size()) / runs.size(), "complete": complete.size()}
			if not complete.is_empty():
				var hi := complete.size() - 1
				entry.merge({"min": complete[0], "max": complete[hi], "p10": complete[roundi(hi * 0.1)].dps, "p50": complete[roundi(hi * 0.5)].dps, "p90": complete[roundi(hi * 0.9)].dps})
			result.append(entry)
	return result



func _win_rates() -> Dictionary:
	var totals: Dictionary = {}
	var wins: Dictionary = {}
	for run in _report:
		totals[run.strategy] = int(totals.get(run.strategy, 0)) + 1
		if run.win:
			wins[run.strategy] = int(wins.get(run.strategy, 0)) + 1
	for group in totals:
		totals[group] = float(wins.get(group, 0)) / float(totals[group])
	return totals
