extends SceneTree

var _tested := 0
var _aura_count := 0
var _fallbacks := {}
var _stats: Variant
var _factory: Variant
var _wm: Variant
var _ctx: Variant
var _lc: Variant
var _auras: Array
var _uid_rng: RandomNumberGenerator


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	# Use the production factory, _ready and WaveManager registration path
	# with no save slot, renderer, path simulation or campaign startup.
	var sos := root.get_node("SOS")
	var previous_main: Variant = sos.main
	var main = load("res://main.gd").new()
	_lc = load("res://Scripts/controller/LevelController.gd").new()
	_lc.add_child(_lc.game_ui) # Normally owned from LevelController._ready().
	main.level_controller = _lc
	sos.main = main
	var level = load("res://Levels/level_1/level.gd").new()
	_ctx = load("res://System/combat/battle_context.gd").new(912, 0x20261214)
	level.combat_context = _ctx
	_wm = load("res://Waves/WaveManager.gd").new()
	level.add_child(_wm)
	_factory = load("res://System/unit_system/UnitSystem.gd").new()
	_stats = load("res://System/combat/native_spawn_stats.gd").new()
	_uid_rng = load("res://Scripts/base/BaseUnit.gd")._uid_rng
	_uid_rng.seed = 42
	_wm.enemy_aura_chance = 0.19
	_wm.enemy_aura_min_wave = 2
	_auras = load("res://System/combat/content_registry.gd").get_enemy_auras()
	assert(not _auras.is_empty())
	var factory = load("res://System/combat/campaign_20wave_factory.gd")
	var ordinary: Variant
	for campaign_id in [&"stage_01_campaign_20", &"stage_02_embers_20"]:
		var waves: Array = factory.build_20_wave_campaign(null, null, campaign_id)
		assert(not waves.is_empty())
		var categories := {}
		for i in waves.size():
			for spawner in waves[i].enemy_spawner_resource:
				var enemy = spawner.enemy_resource
				var kind := "boss" if enemy.is_boss else "elite" if enemy.population_weight >= 2 else "ordinary"
				if not enemy.item_metas.is_empty():
					kind += "+gear"
				if not enemy.initial_buffs.is_empty():
					kind += "+initial"
				if not enemy.drop_item_metas.is_empty():
					kind += "+drops"
				categories[kind] = int(categories.get(kind, 0)) + 1
				var reason: StringName = _stats.reason(enemy, i+1, _wm.get_wave_threat(i+1))
				if reason != &"":
					_fallbacks[reason] = int(_fallbacks.get(reason, 0)) + 1
					_reject(enemy, i+1, _auras, reason)
					continue
				ordinary = enemy
				_compare(enemy, i+1, true, 0.125)
		print("M4_SPAWN_INVENTORY ", campaign_id, " ", categories)
	assert(_tested >= 40 and _aura_count > 0, str([_tested, _aura_count, _fallbacks]))
	# Exercise the normally discarded growth draws and elite-only threats.
	var variant = ordinary.duplicate(false)
	variant.population_weight = 2
	variant.can_level_up = true
	variant.affixes.assign([&"haste", &"armored", &"swift", &"regen", &"splitter"])
	variant.growth_rate_ranges = {"str": Vector2(1, 4), "spi": Vector2.ONE, "con": 7}
	variant.shield = 10
	variant.armor_shell = 100
	for i in 6:
		_compare(variant, i+1, true, 1.25)
	_compare(variant, 7, false, -1)
	_wm.enemy_aura_chance = 0
	_compare(ordinary, 8, true, 0)
	_wm.enemy_aura_chance = 0.2
	_reject(ordinary, 8, [null], &"aura_bundle")
	_reject(ordinary, -1, _auras, &"trial_or_resource_wave")
	var custom = ordinary.duplicate(false)
	custom.drop_item_metas = {&"custom": null}
	_reject(custom, 8, _auras, &"custom_drops")
	custom.clz_name = &"splitter_child"
	_reject(custom, 8, _auras, &"summon")
	variant.affixes.append(&"unknown_affix")
	_reject(variant, 8, _auras, &"affix")
	_ctx.clear()
	level.free()
	_factory.free()
	sos.main = previous_main
	main.free()
	_lc.free()
	await process_frame
	print("M4_NATIVE_SPAWN_OK")
	print("checks=", _tested, " carriers=", _aura_count, " fallbacks=", _fallbacks)
	quit()


func _reject(enemy: Resource, wave: int, pool: Array, reason: StringName) -> void:
	var before := [_uid_rng.state, _ctx.combat_rng.state, _ctx.rng.state]
	assert(not _stats.roll(enemy, wave, _wm.get_wave_threat(wave), true, 0, _wm.enemy_aura_chance,
		_wm.enemy_aura_min_wave, pool, _ctx.rng))
	assert(_stats.rejected == reason and _stats.aura == null)
	assert(before == [_uid_rng.state, _ctx.combat_rng.state, _ctx.rng.state])


func _compare(enemy: Resource, wave: int, campaign: bool, suppress: float) -> void:
	_ctx.global_stats[&"enemy_shell_suppress_pct"] = suppress
	_lc.campaign_active = campaign
	var uid_start := _uid_rng.state
	var combat_start: int = _ctx.combat_rng.state
	var aura_start: int = _ctx.rng.state
	var actor = _factory.create_unit(enemy, 1)
	actor.wave_index = wave
	root.add_child(actor)
	_wm.register_enemy(actor, wave)
	var expected_states := [_uid_rng.state, _ctx.combat_rng.state, _ctx.rng.state]
	var expected := PackedFloat64Array([
		actor.max_health, actor.max_mana, actor.move_speed, actor.armor_amount, actor.magic_resistance,
		actor.armor_shell_remaining, actor.shield_remaining, actor.health_recove_rate_factor, actor.health_regen_pct,
		actor.mana_recove_rate_factor, actor.crit_chance_resist, actor.crit_damage_reduction,
		actor.percent_hp_damage_resist, actor.max_hit_hp_ratio, actor.defense_element_type,
		enemy.population_weight, int(actor.use_layered_defense), int(enemy.is_boss), enemy.tree_damage, actor.turn_speed,
	])
	_uid_rng.state = uid_start
	_ctx.combat_rng.state = combat_start
	_ctx.rng.state = aura_start
	assert(_stats.roll(enemy, wave, _wm.get_wave_threat(wave), campaign, suppress, _wm.enemy_aura_chance,
		_wm.enemy_aura_min_wave, _auras, _ctx.rng), str(_stats.rejected))
	assert(expected_states == [_uid_rng.state, _ctx.combat_rng.state, _ctx.rng.state])
	assert(_stats.unit_uid == actor.unit_uid and _stats.fields == expected, str([_stats.fields, expected]))
	assert(_stats.base_speed == actor.base_move_speed and _stats.base_armor == actor.base_armor_amount)
	assert(_stats.base_magic_resistance == actor.base_magic_resistance)
	assert(_stats.base_health_regen_pct == actor.base_health_regen_pct and _stats.evasion_chance == actor.evasion_chance)
	assert(_stats.strength == actor.runtime.strength and _stats.agility == actor.runtime.agility)
	assert(_stats.spirit == actor.runtime.spirit and _stats.constitution == actor.runtime.constitution)
	assert(_stats.money_reward == actor.money_reward and _stats.wood_reward == actor.wood_reward)
	assert(_stats.score_reward == actor.score_reward and _stats.wave_jammer == actor.has_meta(&"wave_jammer"))
	assert(_stats.splitter == (&"splitter" in enemy.affixes) and _stats.regen_affix == (&"regen" in enemy.affixes))
	if _stats.aura != null:
		_aura_count += 1
		assert(actor.get_meta(&"enemy_aura_id") == _stats.aura.bundle_id)
	else:
		assert(not actor.has_meta(&"enemy_aura_id"))
	_tested += 1
	actor.free()
