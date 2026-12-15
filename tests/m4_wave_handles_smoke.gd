extends SceneTree

class BaseProbe extends Node3D:
	var current_life := 10
	var timeline: Array

	func take_damage(amount: int) -> void:
		current_life -= amount
		timeline.append(["base", amount])

var _events := []
var _wm: Variant
var _world: Variant
var _signal_handle := 0
var _buffs: Variant
var _failed := false


func _initialize() -> void:
	call_deferred("_run")


func _check(result: bool, reason: String) -> void:
	if not result:
		_failed = true
		push_error("M4_WAVE_HANDLES_FAILED " + reason + " timeline=" + str(_events))


func _external_death(id: int, unit: Object) -> void:
	_check(unit.get_instance_id() == id and unit.world_handle == _signal_handle, "terminal source")
	_check(not unit.is_alive() and unit.health == 0 and unit.exit_reason == "killed", "terminal state")
	_check(not _wm.finish_handle(_signal_handle, &"killed"), "reentrant reward")
	_check(_buffs._views.get(_signal_handle) == id and not _buffs._hard_control_windows.has(-_signal_handle),
		"global observer saw stale control or missing view")
	_events.append(["external", unit.unit_uid])


func _kill(handle: int) -> void:
	var ids := PackedInt64Array([handle])
	var hit: RefCounted = ClassDB.instantiate(&"TDDamageCommand")
	hit.category = 3
	hit.base = 100000
	_check(_world.submit_damage_batch(ids, hit, null, Callable()) == 1, "native fatal hit")
	_check(not _world.alive(handle) and _world.valid(handle), "row recycled before callbacks")
	_check(_wm.finish_handle(handle, &"killed"), "kill")
	_check(not _wm.finish_handle(handle, &"killed"), "duplicate kill")
	_check(_world.retire_batch(ids) == 1, "retirement")


func _population_subscribers(level, context, source, stats, pop, bus, pc) -> void:
	# The population signal is dispatched after unregistering the UID,
	# before either reward callback or the global logical-death signal.
	for kind in ["external", "money", "wood"]:
		var batch: PackedInt64Array = _world.spawn_batch(PackedInt32Array([1]), 1,
			PackedFloat64Array([5]), PackedFloat64Array([0]))
		_signal_handle = batch[0]
		_check(stats.roll(source, 6, "魔抗", true, 0, 0, 2, [], context.rng), "late roll")
		var uid: String = stats.unit_uid
		_check(_wm.register_handle(_signal_handle, 6, stats), "late registration")
		level.proxy_pool.set_level(_signal_handle, 6)
		level.proxy_pool.set_spawn_stats(_signal_handle, stats)
		_buffs._hard_control_windows[-_signal_handle] = 1.0
		var read_reward := func(actor, amount):
			_check(actor.has_meta(&"_world_proxy") and actor.world_handle == _signal_handle and not actor.is_alive()
				and actor.get_meta(&"origin_wave") == 6 and actor.money_reward == 7 and actor.wood_reward == 1
				and actor.exit_reason == "killed" and amount == (pc.money if kind == "money" else pc.wood),
				"late reward identity")
			_events.append([kind, actor.get(&"unit_uid")])
		pop.population_changed.connect(func(_count, _limit):
			_check(level.proxy_pool.existing_proxy(_signal_handle) == null, "unnecessary preallocation")
			match kind:
				"external": bus.unit_logic_death.connect(_external_death, CONNECT_ONE_SHOT)
				"money": bus.money_changed.connect(read_reward, CONNECT_ONE_SHOT)
				"wood": bus.wood_changed.connect(read_reward, CONNECT_ONE_SHOT)
		, CONNECT_ONE_SHOT)
		var cursor := _events.size()
		_kill(_signal_handle)
		_check(_events.slice(cursor) == [["pop", 0], [kind, uid]], "new population subscriber " + kind)
		_check(_buffs._hard_control_windows.is_empty() and _buffs._attached.is_empty(), "late observer cleanup")


func _proxy_command(operation: StringName, handle: int, payload: Variant) -> bool:
	if operation != &"do_logical_death":
		return false
	_check(_world.mark_exit(handle), "script mark_exit")
	_check(_wm.finish_handle(handle, payload), "script synchronous death")
	return _world.retire_batch(PackedInt64Array([handle])) == 1


func _script_kill(level, context, unit) -> void:
	var handle: int = unit.world_handle
	_check(unit.runtime.vitals_borrowed and unit.runtime.vitals == _world and unit.player_owner_idx == 1, "borrowed source")
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	resolver.set_active_battle(context)
	level.proxy_pool.set_command_handler(_proxy_command)
	var killer: Variant = Node3D.new()
	killer.set_script(load("res://tests/m4_proxy_unit.gd"))
	level.add_child(killer)
	killer.unit_uid = "source"
	killer.runtime.can_level_up = true
	var damage = load("res://System/damage_system/damage_ctx.gd")
	var before: int = _world.metrics().hits
	var id: int = unit.get_instance_id()
	_world.set_shell(handle, 2.0)
	_world.set_shield(handle, 3.0)
	_check(unit.armor_shell_remaining == 2.0 and unit.shield_remaining == 3.0, "stale defense layers")
	var hp: float = unit.health
	var first = damage.new(killer, unit, 8)
	first.damage_category = damage.DamageCategory.PHYSICAL
	_check(unit.receive_damage(first, false, true), "nonlethal script hit")
	_check(_world.health(handle) == hp - 3.0 and _world.layers(handle) == 0, "double or divergent damage")
	var fatal = damage.new(killer, unit, 10000)
	fatal.damage_category = damage.DamageCategory.PURE
	fatal.damage_source_type = damage.DamageSourceType.SKILL
	var metrics = load("res://System/combat/combat_pressure_metrics.gd")
	metrics.enabled = true
	_check(not unit.take_damage(fatal), "fatal script hit")
	metrics.enabled = false
	_check(metrics.counts.get("handle_script_skill_hits", 0) == 1, "skill missed World")
	_check(not _world.valid(handle) and _world.metrics().hits == before and _world.metrics().script_hits == 2, "double dispatch")
	_check(context.total_kills == 1 and killer.runtime.unit_exp > 0, "missing kill or XP")
	_check(is_instance_id_valid(id) and not unit.is_queued_for_deletion() and not unit.runtime.vitals_borrowed and unit.health == 0, "missing terminal snapshot")
	_check(not unit.take_damage(fatal) and context.total_kills == 1, "repeat fatal hit")
	resolver.clear_active_battle(context)


func _run() -> void:
	if not ClassDB.class_exists(&"TDCombatWorld"):
		var dir := "native-flight-stage" if "--stage" in OS.get_cmdline_user_args() else "native-flight"
		GDExtensionManager.load_extension(ProjectSettings.globalize_path("res://.godot/%s/flight_step.gdextension" % dir))
	var sos := root.get_node("SOS")
	var bus := root.get_node("SignalBus")
	var old_main: Variant = sos.main
	var main = load("res://main.gd").new()
	var lc = load("res://Scripts/controller/LevelController.gd").new()
	lc.add_child(lc.game_ui)
	var pc = load("res://Player/player_controller.tscn").instantiate()
	root.add_child(pc)
	main.level_controller = lc
	main.player_controller = pc
	sos.main = main
	var level: Variant = Node3D.new()
	root.add_child(level)
	# Install domain scripts on an already entered fixture to avoid starting
	# the authored wave spawners, camera and application shell.
	level.set_script(load("res://Levels/level_1/level.gd"))
	level.set_physics_process(false)
	level.set_process(false)
	var context = load("res://System/combat/battle_context.gd").new(211, 29)
	_buffs = load("res://System/combat/buff_service.gd").new()
	context.set_buff_service(_buffs)
	level.combat_context = context
	_world = ClassDB.instantiate(&"TDCombatWorld")
	context.world = _world
	var catalog = load("res://System/combat/combat_spec_registry.gd").new()
	var source = load("res://Unit/enemy/resources/prototype_ash_cluster.tres").duplicate(false)
	source.population_weight = 2
	source.tree_damage = 3
	source.money_reward = 7
	source.score_reward = 9
	_check(catalog.compile_resources([source]), "catalog")
	context.combat_specs = catalog
	_check(_world.start_session(211, 16), "session")
	_check(_world.register_specs(1, catalog.enemy_rows, catalog.buff_rows, catalog.modifier_rows), "registry")
	_check(_world.set_path(PackedVector3Array([Vector3.ZERO, Vector3.BACK * 30.0]),
		PackedVector3Array([Vector3.RIGHT, Vector3.RIGHT]), PackedFloat32Array([0, 30])), "path")
	var driver = load("res://System/unit_system/enemy_simulation_manager.gd").new()
	driver.name = "EnemySimulationManager"
	driver.battle = context
	level.add_child(driver)
	level.proxy_pool = load("res://System/unit_system/combat_proxy_pool.gd").attach_level(level, context)
	level.proxy_pool.child_entered_tree.connect(func(unit):
		var tid: int = unit.get_instance_id()
		_check(_buffs._attached.get(tid) == unit.world_handle, "proxy entered before attach")
		unit.tree_exiting.connect(func():
			_check(not _buffs._attached.has(tid), "proxy exited before detach")
		)
	)
	_wm = Node.new()
	level.add_child(_wm)
	_wm.set_script(load("res://Waves/WaveManager.gd"))
	_wm.set_process(false)
	_wm.set_physics_process(false)
	level.wave_manager = _wm
	var base := BaseProbe.new()
	base.timeline = _events
	base.add_to_group(&"base")
	level.add_child(base)
	var pop: Variant = _wm.population_service
	pop.configure(8, 5)
	var h: PackedInt64Array = _world.spawn_batch(PackedInt32Array([1,1,1,1]), 1,
		PackedFloat64Array([2,4,6,8]), PackedFloat64Array([0,0,0,0]))
	var stats = load("res://System/combat/native_spawn_stats.gd").new()
	var uids := []
	_check(_wm.can_register_handle(source, 6), "eligible")
	for i in h.size():
		_check(stats.roll(source, 6, "魔抗", true, 0, 0, 2, [], context.rng), "stats")
		uids.append(stats.unit_uid)
		_check(_wm.register_handle(h[i], 6, stats), "registration")
		level.proxy_pool.set_level(h[i], 6)
		level.proxy_pool.set_spawn_stats(h[i], stats)
		_check(not _wm.register_handle(h[i], 6, stats), "duplicate registration")
	stats.money_reward = 77
	stats.fields[18] = 61
	_check(_wm.live_enemies.size() == 4 and _wm.wave_live_counts[6] == 4 and pop.current_population == 8, "admission")
	_check(not pop.tick(2.0) and pop.grace_elapsed == 2.0, "population grace")
	# A numeric collision with a real Node ID must not corrupt a native row.
	pop.register_unit(h[0], 3)
	pop.unregister_unit(h[0])
	_check(pop.current_population == 8, "mixed namespace collision")
	var gold_before: int = pc.money
	var wood_before: int = pc.wood
	var deaths_before: int = pc.death_unit_num
	var score_before: int = pc.player_score
	for handle in h:
		_buffs._hard_control_windows[-handle] = 1.0
	_kill(h[0])
	_check(level.proxy_pool.get_child_count() == 0, "unobserved kill allocated a node")
	_check(not _buffs._hard_control_windows.has(-h[0]), "no-facade death skipped retirement")
	_check(pop.current_population == 6 and pop.grace_elapsed == 0.0, "population release")
	_check(pc.money == gold_before + 7 and pc.wood == wood_before + 1, "ordinary rewards")
	var borrowed: Variant = level.proxy_pool.acquire(h[1], &"focus")
	_check(borrowed.money_reward == 7 and borrowed.get_meta(&"origin_wave") == 6 and borrowed.strength > 0.0, "borrowed traits")
	borrowed.logical_death.connect(func(unit): _events.append(["local", unit.unit_uid]))
	borrowed.logical_death.connect(func(unit):
		_check(_buffs._hard_control_windows.has(-unit.world_handle), "buffs retired before preceding observer"))
	var marker = load("res://System/combat/buff_definition.gd").new()
	marker.buff_id = &"retirement_probe"
	marker.duration = 1.0
	_check(_buffs.acquire(marker, level, borrowed).is_valid(), "attach buff hooks")
	borrowed.logical_death.connect(func(unit):
		_check(not _buffs._hard_control_windows.has(-unit.world_handle), "buffs retired after following observer"))
	bus.unit_logic_death.connect(_external_death)
	_check(not _wm.can_register_handle(source, 6), "external preflight")
	pop.population_changed.connect(func(current, _limit): _events.append(["pop", current]))
	_signal_handle = h[1]
	_script_kill(level, context, borrowed)
	_check(_buffs._views.is_empty() and _buffs._attached.is_empty(), "dead proxy remains attached through physical grace")
	_check(_events == [["pop", 4], ["local", uids[1]], ["external", uids[1]]], "borrowed callback order")
	_signal_handle = h[2]
	_kill(h[2])
	_check(_events.slice(3) == [["pop", 2], ["external", uids[2]]], "late external subscriber")
	bus.unit_logic_death.disconnect(_external_death)
	_check(_wm.can_register_handle(source, 6), "listener removal")
	context.global_stats[&"tree_damage_block_per_wave"] = 1.0
	context.leak_monitor = func(actor, amount): _events.append(["leak", actor.unit_uid, amount])
	_wm.generated_waves[6] = true
	_wm.wave_cleared.connect(func(index): _events.append(["cleared", index]))
	_check(_world.mark_exit(h[3]), "mark leak before terminal callbacks")
	_check(_wm.finish_handle(h[3], &"leaked"), "leak")
	_world.retire_batch(h.slice(3))
	_check(_events.slice(5) == [["base", 2], ["pop", 0], ["leak", uids[3], 2]], "leak order")
	_check(pc.death_unit_num == deaths_before + 3 and pc.player_score == score_before + 27, "kill-only score")
	_check(pc.money == gold_before + 21 and pc.wood == wood_before + 3, "kill-only currency")
	_population_subscribers(level, context, source, stats, pop, bus, pc)
	_check(pc.money == gold_before + 42 and pc.wood == wood_before + 6
		and pc.death_unit_num == deaths_before + 6, "late observers duplicated or skipped rewards")
	_check(driver.ordered_members.is_empty() and _wm.live_enemies.is_empty() and _wm.wave_live_counts[6] == 0, "mixed roster drained")
	_check(not _wm._has_live_wave_enemy() and _wm.cleared_waves.is_empty(), "synchronous counts, deferred check")
	await process_frame
	_check(_wm.cleared_waves.has(6) and _events.back() == ["cleared", 6] and _events.count(["cleared", 6]) == 1, "one wave completion")
	_check(is_instance_valid(borrowed) and not borrowed.is_queued_for_deletion() and borrowed.health == 0.0, "lost post-hit target")
	await create_timer(0.30, true, true).timeout
	await process_frame
	_check(level.proxy_pool.get_child_count() == 0, "leaked terminal proxies")
	_check(_buffs._hard_control_windows.is_empty() and _buffs._attached.is_empty()
		and _buffs._views.is_empty() and _buffs.active_lease_count() == 0, "terminal state leak")
	var snapshot: Dictionary = load("res://tests/m4_world_snapshot.gd").capture(level)
	_check(snapshot.slot_count == 4 and snapshot.free_rows == 4 and snapshot.roster.handle_retirements == 7
		and snapshot.proxies.active == 0 and snapshot.proxies.peak_nodes >= 2, "lifecycle evidence")
	_world.end_session()
	context.clear()
	level.combat_context = null
	sos.main = old_main
	level.queue_free()
	pc.queue_free()
	main.free()
	lc.free()
	await process_frame
	if not _failed:
		print("M4_WAVE_HANDLES_OK")
	quit(1 if _failed else 0)
