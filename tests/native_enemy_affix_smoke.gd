extends SceneTree

## The crowd's render slot is the only substitute. All spawns, movement,
## death cleanup, controls, item rolls and split children use game paths.
class Crowd extends Node:
	var last := 0

	func can_render_handle(_enemy: Resource) -> bool:
		return true

	func register_handle(_world: Variant, handle: int, _enemy: Resource, _scale: float) -> bool:
		last = handle
		return true

	func retire_handle(_handle: int, _killed: bool, _proxy: Node = null) -> bool:
		return true


var _battle: Variant
var _world: Variant
var _pool: Variant
var _wm: Variant
var _driver: Variant
var _director: Variant
var _path := Path3D.new()
var _baked: Variant
var _units: Variant
var _items: Variant
var _buffs: Variant
var _uid_rng: RandomNumberGenerator
var _crowd := Crowd.new()
var _waves: Array
var _events: Array = []
var _failed := false
var _steps := 0


func _initialize() -> void:
	var dir := "native-flight-stage" if "--stage" in OS.get_cmdline_user_args() else "native-flight"
	var ext := ProjectSettings.globalize_path("res://.godot/%s/flight_step.gdextension" % dir)
	if not GDExtensionManager.is_extension_loaded(ext):
		GDExtensionManager.load_extension(ext)
	call_deferred("_run")


func _check(ok: bool, message: String) -> void:
	if not ok:
		push_error("M4_NATIVE_AFFIX_FAILED " + message)
		_failed = true


func _run() -> void:
	var sos := root.get_node("SOS")
	var main = load("res://main.gd").new()
	var lc = load("res://Scripts/controller/LevelController.gd").new()
	lc.add_child(lc.game_ui)
	main.level_controller = lc
	sos.main = main
	_units = load("res://System/unit_system/UnitSystem.gd").new()
	_items = load("res://System/item_system/ItemSystem.gd").new()
	_buffs = load("res://System/buff_system/BuffSystem.gd").new()
	var skills = load("res://System/skill_system/SkillSystem.gd").new()
	root.add_child(_units)
	root.add_child(_items)
	root.add_child(skills)
	root.add_child(_buffs)
	_buffs.set_physics_process(false)
	skills.set_physics_process(false)
	_uid_rng = load("res://Scripts/base/BaseUnit.gd")._uid_rng
	_battle = load("res://System/combat/battle_context.gd").new(147, 543, _buffs.attribute_service, _buffs.control_service)
	_battle.set_buff_service(_buffs.buff_service)
	_battle.global_stats[&"drop_rate_mult"] = -1.0 # keep real loot draws, no scene drops
	_waves = load("res://System/combat/campaign_20wave_factory.gd").build_20_wave_campaign(null, null, &"stage_01_campaign_20")
	var catalog = load("res://System/combat/combat_spec_registry.gd").new()
	_world = ClassDB.instantiate(&"TDCombatWorld")
	_battle.world = _world
	_battle.combat_specs = catalog
	_check(_world.start_session(147, 64), "session")
	var level: Variant = Node3D.new()
	root.add_child(level)
	level.set_script(load("res://Levels/level_1/level.gd"))
	level.set_physics_process(false)
	level.set_process(false)
	level.combat_context = _battle
	lc._cur_scene = level
	lc.campaign_active = true
	_path.name = "Path3D"
	_path.curve = Curve3D.new()
	_path.curve.add_point(Vector3.ZERO)
	_path.curve.add_point(Vector3.BACK * 60)
	level.add_child(_path)
	_path.owner = level
	_path.unique_name_in_owner = true
	_baked = load("res://System/movement/baked_path_data.gd").for_path3d(_path)
	_wm = Node.new()
	level.add_child(_wm)
	_wm.owner = level
	_wm.set_script(load("res://Waves/WaveManager.gd"))
	_wm.set_process(false)
	_wm.set_physics_process(false)
	level.wave_manager = _wm
	_wm.wave_resources = _waves
	_wm.prepare_minion_templates()
	_check(catalog.compile_waves(_waves, _wm.native_spec_roots()), str(catalog.errors))
	_check(_wm.minion_templates.size() > 0, "summon templates")
	var first_spec: int = catalog.enemy_rows.size() / catalog.ENEMY_STRIDE - _wm.minion_templates.size() + 1
	for i in _wm.minion_templates.size():
		_check(catalog.enemy_id(_wm.minion_templates[i]) == first_spec + i, "non-deterministic template order")
	_check(_world.register_specs(1, catalog.enemy_rows, catalog.buff_rows, catalog.modifier_rows), "specs")
	_wm.population_service.configure(40, 1)
	_battle.set_population_port(_wm.population_service)
	_wm.enemy_aura_chance = 0.0
	_driver = load("res://System/unit_system/enemy_simulation_manager.gd").new()
	_driver.name = "EnemySimulationManager"
	_driver.battle = _battle
	level.add_child(_driver)
	_pool = load("res://System/unit_system/combat_proxy_pool.gd").attach_level(level, _battle)
	level.proxy_pool = _pool
	level.add_child(_crowd)
	_director = load("res://System/combat/native_enemy_director.gd").new()
	_check(_director.configure(level, _crowd), "director")
	for kind in ["walking", "stun", "release", "leak", "edge", "slow_first", "stun_first",
			"enemy_aura_health", "enemy_aura_speed", "enemy_aura_armor"]:
		var reference := _run_case(kind, false)
		var candidate := _run_case(kind, true)
		_check(reference == candidate, "%s expected %s, got %s" % [kind, reference, candidate])
	var boss_reference := _boss_summons(false)
	var boss_candidate := _boss_summons(true)
	_check(boss_reference == boss_candidate, "boss summons expected %s, got %s" % [boss_reference, boss_candidate])
	_check(_pool._minion_definitions.is_empty(), "minion definitions outlived their generation")
	if not _failed:
		print("M4_NATIVE_MINIONS_OK")
	_regen()
	_once_per_life()
	_check(_driver.ordered_members.is_empty() and _wm.live_enemies.is_empty(), "no zombies")
	_director.close()
	skills.reset_session()
	_buffs.reset_session()
	level.free()
	main.free()
	lc.free()
	await process_frame
	if not _failed:
		print("M4_NATIVE_AFFIX_OK steps=", _steps)
	quit(1 if _failed else 0)


func _spawn(wave: int, native: bool, lane: float, distance: float) -> Variant:
	var enemy = _waves[wave - 1].enemy_spawner_resource[0].enemy_resource
	var actor: Variant
	if native:
		_check(_director.try_spawn(enemy, wave, _baked, lane, 0.0), str(_director.fallback_counts))
		actor = _pool.acquire(_crowd.last, &"test")
	else:
		actor = _units.create_unit(enemy, 1)
		actor.wave_index = wave
		actor.set_baked_path(_baked, lane)
		_path.add_child(actor)
		_wm.register_enemy(actor, wave)
	actor.progress = distance
	return actor


func _run_case(kind: String, native: bool) -> Array:
	_wm.get_parent().native_enemies = _director if native else null
	_events = []
	_uid_rng.seed = 42
	_battle.combat_rng.seed = 912
	_battle.rng.seed = 543
	_items._drop_rng.seed = 944
	_items.pity_misses = 0
	var carrier := kind.begins_with("enemy_aura_")
	if carrier:
		# Exercise the real spawn-time aura election and the teardown before
		# control release. Rewind only the test's independent search stream.
		var rng := RandomNumberGenerator.new()
		var options = load("res://System/combat/content_registry.gd").get_enemy_auras()
		for s in 1000:
			rng.seed = s
			if rng.randf() < 0.22 and options[rng.randi_range(0, options.size()-1)].bundle_id == kind:
				_battle.rng.seed = s
				break
		_wm.enemy_aura_min_wave = 14
		_wm.enemy_aura_chance = 0.22
	var actor = _spawn(14, native, 0.2 if kind != "edge" else -1.7, 32.0 if kind != "edge" else 0.6)
	if carrier:
		_check(actor.get_meta(&"enemy_aura_id", &"") == kind, "carrier " + kind)
		_wm.enemy_aura_chance = 0.0
	actor.splitter_spawn_requested.connect(_on_split)
	var slow = load("res://Content/blessings/gonggong_chill.tres").bundle.trigger_rules[0].effects[0].on_hit_buff
	if kind == "slow_first":
		_check(_buffs.buff_service.acquire(slow, _wm, actor).is_valid(), "slow before stun")
	if kind != "walking":
		var lease = _buffs.buff_service.acquire(load("res://Content/buffs/time_lock_stun.tres"), _wm, actor)
		_check(lease.is_valid() and actor.current_state == 2, "stun")
		if kind == "release":
			_buffs.buff_service.release(lease)
	if kind == "stun_first":
		_check(_buffs.buff_service.acquire(slow, _wm, actor).is_valid(), "stun before slow")
	var killed := kind != "leak"
	if not killed and not native:
		actor.is_finish = true
	actor.do_logical_death("killed" if killed else "leaked")
	var split := carrier or kind in ["stun", "edge", "slow_first", "stun_first"]
	_check(_wm.live_enemies.size() == (2 if split else 0), "split " + kind)
	_check(_events.size() == int(split), "one synchronous emission per split")
	var record := [_events, actor.unit_uid, actor.money_reward, actor.wood_reward, actor.score_reward,
		_uid_rng.state, _battle.combat_rng.state, _battle.rng.state, _items._drop_rng.state]
	_children(record, native, true)
	if not native:
		actor.free()
	return record


func _boss_summons(native: bool) -> Array:
	_wm.get_parent().native_enemies = _director if native else null
	_uid_rng.seed = 75
	_battle.combat_rng.seed = 314
	_battle.rng.seed = 271
	_items._drop_rng.seed = 960
	var definition = _waves[4].enemy_spawner_resource[1].enemy_resource
	_check(definition.is_boss, "boss wave fixture")
	var boss = _units.create_unit(definition, 1)
	boss.set_baked_path(_baked, -1.7)
	_path.add_child(boss)
	boss.progress = 20.0
	_wm.register_enemy(boss, 5)
	var record := []
	_wm.enemy_aura_chance = 0.22
	_wm.enemy_aura_min_wave = 1
	for i in 2:
		boss.max_health = 5000.0 + i * 400.0
		boss.move_speed = 6.0 + i
		boss.boss_summon_requested.emit(boss, 4)
		_check(_wm.live_enemies.size() == 5, "one boss and four adds")
		record.append([_uid_rng.state, _battle.combat_rng.state, _battle.rng.state, _items._drop_rng.state])
		_children(record, native, false, boss.get_instance_id())
	_wm.enemy_aura_chance = 0.0
	boss.free()
	return record


func _children(record: Array, native: bool, split: bool, skip := 0) -> void:
	var siblings: Resource
	for id in _wm.live_enemies.keys():
		if id == skip:
			continue
		_check((id < 0) == native, "wrong child residency " + str(_director.fallback_counts))
		if id < 0:
			_check(_pool.existing_proxy(-id) == null, "permanent child facade")
		var child: Variant = _pool.acquire(-id, &"child") if id < 0 else instance_from_id(id)
		_check(child.has_meta(&"is_split_child") == split and (siblings == null or siblings == child.clazz), "shared generation")
		if id < 0:
			_check(child.clazz != _battle.combat_specs.enemy_resource(_world.spec_id(-id)), "mutable template")
			_pool.release(-id, &"child")
			var old: int = child.get_instance_id()
			var definition: Resource = child.clazz
			child = _pool.acquire(-id, &"child")
			_check(child.get_instance_id() != old and child.clazz == definition, "child reacquisition")
		siblings = child.clazz
		if split:
			_check(child.move_speed == _events[0][3] * 1.1, "speed observed during removal")
		record.append([child.unit_uid, child.progress, child.h_offset, child.get_world_position(),
			child.health, child.max_health, child.move_speed, child.armor_amount, child.money_reward,
			child.wood_reward, child.score_reward, child.wave_index, _wm.live_enemies[id],
			child.get_meta(&"origin_wave"), child.get_unit_level(), child._transformed_aabb, child._height,
			child.clazz.clz_name, child.clazz.max_health, child.clazz.move_speed, child.clazz.armor_amount,
			child.clazz.model_path, child._mover.v_offset, child.magic_resistance, child.health_regen_pct])
		for i in 3:
			if id < 0:
				_director.advance([-id], 1.0 / 60, Callable())
			else:
				child.step_managed_physics(1.0 / 60)
			record.append([child.progress, child.get_world_position(), child.health])
		if id < 0:
			_check(_director.finish(-id, &"retired"), "child retirement")
		else:
			child.free()


func _on_split(parent: Object, count: int) -> void:
	_events.append([count, _wm.live_enemies.size(), parent.progress, parent.move_speed, parent.armor_amount, parent.max_health])


func _regen() -> void:
	var ordinary = _spawn(13, false, 0, 0)
	var proxy = _spawn(13, true, 0, 0)
	for actor in [ordinary, proxy]:
		actor.health = 1
		actor.health_recove_rate_factor = 3.5
		actor.health_regen_pct = 0.0125
	var service = _buffs.buff_service
	var ember = load("res://Content/blessings/zhurong_ember.tres").bundle.trigger_rules[0].effects[0].buff_definition
	var dawn = load("res://Content/recipes/tower_fusions/guangming_dawn.tres").ability_bundle.trigger_rules[0].effects[2].buff_definition
	var burns := []
	var dispels := []
	_step(ordinary, proxy, 0.0, false)
	for actor in [ordinary, proxy]:
		burns.append(service.acquire(ember, _wm, actor))
		burns.append(service.acquire(ember, _path, actor))
	for lease in burns:
		_check(lease.is_valid(), "burn")
	_step(ordinary, proxy, 0.33, false)
	_step(ordinary, proxy, 1.50, false)
	_step(ordinary, proxy, 0.0, true)
	for actor in [ordinary, proxy]:
		dispels.append(service.acquire(dawn, _wm, actor))
		_check(actor.get_meta(&"regen_dispelled", false), "dispel active")
	for i in [0, 2]:
		service.release(burns[i])
	_step(ordinary, proxy, 0.5, false)
	for lease in dispels:
		service.release(lease)
	_check(not proxy.get_meta(&"regen_dispelled", false), "dispel cleared")
	_step(ordinary, proxy, 0.5, false)
	for i in [1, 3]:
		service.release(burns[i])
	_check(not service.has_active_burn(proxy), "burn cleared")
	_step(ordinary, proxy, 0.5, true)
	_crisis(ordinary, proxy)
	ordinary.free()
	proxy.do_logical_death("killed")


func _crisis(actor: Variant, proxy: Variant) -> void:
	var population = _wm.population_service
	var service = _buffs.buff_service
	var slow = load("res://Content/blessings/gonggong_chill.tres").bundle.trigger_rules[0].effects[0].on_hit_buff
	_battle.global_stats[&"crisis_slow_boost"] = 0.25
	_battle.global_stats[&"slow_armor_erode"] = 2.5
	_battle.global_stats[&"slow_armor_erode_bonus"] = 0.5
	var leases := []
	for target in [actor, proxy]:
		target.armor_amount = 20.0
		var lease = service.acquire(slow, _wm, target)
		_check(lease.is_valid(), "crisis external slow")
		leases.append(lease)
	var weight: int = population.current_population
	var dummy: int = _wm.get_instance_id()
	# Below, exactly at and above the 60% threshold. Re-enter after
	# recovery, then remove only the external slow while still in crisis.
	for count in [23, 24, 26, 23, 24, 25, 22]:
		population.register_unit(dummy, count - weight)
		if count == 25:
			for lease in leases:
				service.release(lease)
		for i in 3:
			actor.process_pantheon_debuffs(1.0 / 60)
			_director.advance([proxy.world_handle], 1.0 / 60, Callable())
			var active: bool = actor._crisis_slow_lease != null and actor._crisis_slow_lease.is_valid()
			_check(active == (count == 24 or count == 26), "crisis reference lease %s" % count)
			_check(active == (proxy._crisis_slow_lease != null and proxy._crisis_slow_lease.is_valid())
				and actor.armor_amount == proxy.armor_amount and actor.move_speed == proxy.move_speed
				and actor._applied_crisis_slow_pct == proxy._applied_crisis_slow_pct,
				"crisis transition %d / %d: %s vs %s" % [count, i,
					[actor.armor_amount, actor.move_speed, actor._applied_crisis_slow_pct],
					[proxy.armor_amount, proxy.move_speed, proxy._applied_crisis_slow_pct]])
	population.unregister_unit(dummy)
	for key in [&"crisis_slow_boost", &"slow_armor_erode", &"slow_armor_erode_bonus"]:
		_battle.global_stats.erase(key)
	if not _failed:
		print("M4_CRISIS_TRANSITIONS_OK")


func _step(actor: Variant, proxy: Variant, reduction: float, block: bool) -> void:
	_battle.global_stats[&"burn_healing_reduction"] = reduction
	_battle.global_stats[&"burn_blocks_regen"] = float(block)
	for i in 12:
		actor._tick_enemy_effects(1.0 / 60)
		_director.advance([proxy.world_handle], 1.0 / 60, Callable())
		_check(proxy.health == actor.health, "step %d HP %s / %s" % [_steps, actor.health, proxy.health])
		_steps += 1
	_pool.acquire(_crowd.last, &"test") # Refresh must not latch script burn as native.


func _once_per_life() -> void:
	var area = load("res://System/combat/effects/area_effect_emitter.gd").new()
	area.on_enter_buff = load("res://Content/recipes/tower_fusions/guangming_dawn.tres").ability_bundle.trigger_rules[0].effects[2].buff_definition
	var ctx = load("res://System/combat/execution_context.gd").new()
	ctx.source_snapshot = {"base_damage": 12.0}
	var runtime = area.create_runtime(ctx)
	runtime._ctx = ctx
	for generation in 2:
		var target = _spawn(13, true, 0, 0)
		var h: int = target.world_handle
		var before: int = target.get_instance_id()
		runtime.notify_body_entered(target)
		_check(target.get_meta(&"regen_dispelled", false), "timed first entry")
		_check(runtime._hit_ids.size() == generation+1, "damage once per lifetime")
		runtime.notify_body_exited(target)
		_buffs.buff_service.advance(4.5)
		_check(not target.get_meta(&"regen_dispelled", false), "expired after exit")
		_pool.release(h, &"test")
		var again = _pool.acquire(h, &"test")
		_check(again.get_instance_id() != before, "recreated facade")
		var row: PackedFloat64Array = _world.row_state(h)
		runtime.notify_body_entered(again)
		_check(not again.get_meta(&"regen_dispelled", false), "no repeat timed entry")
		_check(runtime._hit_ids.size() == generation+1 and row == _world.row_state(h), "no repeat damage")
		again.do_logical_death("killed")
	runtime.dispose()
