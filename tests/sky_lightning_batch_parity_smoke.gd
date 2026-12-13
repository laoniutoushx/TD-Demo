extends SceneTree

const CombatRng = preload("res://System/combat/combat_rng.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	await create_timer(0.5).timeout
	var results: Array[Dictionary] = []
	for batch in [false, true]:
		results.append(await _cast(main, level, batch))
	for key in results[0]:
		assert(results[0][key] == results[1][key], "Lightning parity failed for %s" % key)
	assert(results[0].hits.size() == 26 and results[0].bolts == [12, 12, 2])
	if "--cast-scratch" in OS.get_cmdline_user_args():
		await _check_scratch(main, level)
	print("SKY_LIGHTNING_BATCH_PARITY_OK")
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	quit()


func _check_scratch(main, level) -> void:
	var tower = main.unit_system.create_unit(load("res://Unit/turret/resources/prototype_repeater.tres"), 0)
	level.turret_manager.add_child(tower)
	tower.spell_crit_chance = 0.0
	var cast = load("res://System/combat/execution_context.gd").create_for_cast(level.combat_context.session_id, 2, tower)
	var hits = load("res://System/combat/prepared_skill_hits.gd").new(cast, tower, 10.0, main.buff_system.buff_service)
	var units := []
	for i in 3:
		var unit = main.unit_system.create_unit(load("res://Unit/enemy/resources/prototype_ash_cluster.tres"), 1)
		level.add_child(unit)
		unit.max_health = 10000.0
		unit.health = 10000.0
		unit.magic_resistance = 0.0
		units.append(unit)
	var retained := []
	units[1].take_damage_callback_list.append(func(ctx):
		retained.append(ctx)
		tower.damage_dealt_mult = 2.0
		return ctx
	)
	tower.damage_dealt_mult = 1.0
	assert(hits.hit(units[0]))
	var scratch = hits._ctx
	assert(scratch != null and hits.hit(units[1]))
	assert(hits.hit(units[2]))
	assert(hits._commits == 2 and hits._ctx == scratch and scratch.target == units[2])
	assert(retained.size() == 1 and retained[0].target == units[1])
	assert(is_equal_approx(10000.0 - units[2].health, 2.0 * (10000.0 - units[0].health)))
	units[0].set_meta(&"magic_immune", true)
	assert(not hits.hit(units[0]) and hits._commits == 2)
	if "--combat-batch" in OS.get_cmdline_user_args():
		var kernel = load("res://System/combat/combat_batch_kernel.gd").new(cast, tower, 10.0, main.buff_system.buff_service)
		var bus := root.get_node("SignalBus")
		var batches := []
		var collect := func(group: Array, values: PackedFloat64Array):
			batches.append([group.duplicate(), values.duplicate()])
		bus.damage_batch.connect(collect)
		var monitor: Callable = level.combat_context.damage_monitor
		level.combat_context.damage_monitor = Callable()
		units[0].remove_meta(&"magic_immune")
		var ordered = [units[0], units[1], units[2]]
		var typed = Array(ordered, TYPE_OBJECT, &"Node", load("res://Scripts/base/BaseUnit.gd"))
		var noop := func(_unit): pass
		tower.damage_dealt_mult = 1.0
		kernel.submit(typed, null, noop, noop)
		assert(batches.size() == 2 and batches[0][0][0] == units[0] and batches[1][0][0] == units[2])
		assert(is_equal_approx(batches[1][1][0], batches[0][1][0] * 2.0))
		var seen := []
		var listener := func(_id, unit, _damage): seen.append(unit)
		bus.unit_take_damage.connect(listener)
		kernel.submit(typed, null, noop, noop)
		assert(seen == ordered and batches.size() == 2)
		bus.unit_take_damage.disconnect(listener)
		bus.damage_batch.disconnect(collect)
		level.combat_context.damage_monitor = monitor
		print("DIRECT_BATCH_OK")
	for unit in units:
		unit.queue_free()
	tower.queue_free()
	await process_frame
	print("CAST_SCRATCH_OK")


func _cast(main, level, batch: bool) -> Dictionary:
	var tower = main.unit_system.create_unit(load("res://Unit/turret/resources/prototype_repeater.tres"), 0)
	level.turret_manager.add_child(tower)
	tower.set_physics_process(false)
	tower.spell_crit_chance = 0.5
	tower.runtime.unit_exp = maxf(0.0, tower.runtime.get_required_exp_for_next_level() - 1.0)
	var enemy_def := load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var targets: Array = []
	var target_order: Dictionary = {}
	for i in 26:
		var enemy = main.unit_system.create_unit(enemy_def, 1)
		level.add_child(enemy)
		enemy.set_physics_process(false)
		enemy._sim_active = false
		enemy.position = Vector3(2.0 + i * 0.2, 0, 0)
		enemy.use_layered_defense = i == 0 or i == 1
		enemy.armor_shell_remaining = 20.0 if i == 0 else 0.0
		enemy.shield_remaining = 15.0 if i == 1 else 0.0
		enemy.max_health = 10000.0
		enemy.health = 5.0 if i == 2 else 10000.0
		main.skill_system.spatial_index.update_unit(&"enemy", enemy)
		target_order[enemy.get_instance_id()] = i
		targets.append(enemy)
	var retained: Array = []
	targets[0].take_damage_callback_list.append(func(damage):
		retained.append(damage)
		tower.damage_dealt_mult = 1.2
		return damage
	)
	var detonation_installed := [false]
	var check_traits_revision := "--reuse-hit-traits" in OS.get_cmdline_user_args()
	if check_traits_revision:
		var detonation = load("res://System/combat/buff_definition.gd").new()
		detonation.buff_id = &"lightning_parity_reentrant_detonation"
		detonation.duration = 5.0
		detonation.damage_threshold_to_detonate = 1.0
		detonation.detonate_effects.append(load("res://System/combat/effect_definition.gd").new())
		targets[3].hud_state_changed.connect(func(unit) -> void:
			if not detonation_installed[0] and unit.health < 10000.0:
				detonation_installed[0] = main.buff_system.buff_service.acquire(detonation, tower, unit).is_valid()
		)
	var hits: Array[Dictionary] = []
	var resolver := load("res://System/damage_system/damage_resolver.gd")
	resolver.damage_trace = func(hit: Dictionary) -> void:
		var row := hit.duplicate()
		row["source"] = 0
		row["target"] = target_order.get(hit["target"], -1)
		hits.append(row)

	var effect_script := load("res://System/combat/effects/sky_lightning_strike_effect.gd")
	var effect = effect_script.new()
	effect.batch_override = batch
	effect.strike_mode = effect_script.StrikeMode.ALL_ENEMIES
	effect.audio_impact = ""
	effect.trauma = 0.0
	var status = load("res://System/combat/buff_definition.gd").new()
	status.buff_id = &"lightning_parity_impact"
	status.duration = 1.5
	status.controls.append(&"CanMove")
	effect.impact_buff = status
	var context_script := load("res://System/combat/execution_context.gd")
	var cast = context_script.create_for_cast(level.combat_context.session_id, 1, tower)
	cast.root_event_id = "parity-strike"
	cast.parent_event_id = 83
	cast.proc_depth = 2
	var runtime = effect.create_runtime(cast)
	var serial_before: int = level.combat_context._event_serial
	var triggered: Array = []
	var leases: Array = []
	var rule_script := load("res://System/combat/trigger_rule_definition.gd")
	for event in [&"on_damage_dealt", &"on_shell_broken", &"on_unit_killed"]:
		var definition = rule_script.new()
		definition.event_name = event
		definition.scope = rule_script.RuleScope.GLOBAL
		leases.append(level.combat_context.rules.register_rule(definition, null, "", func(payload) -> void:
			var index: int = target_order.get(payload.target.get_instance_id(), -1) if is_instance_valid(payload.target) else -1
			triggered.append([payload.event_name, payload.event_id - serial_before, index])
		))
	var bolts_by_frame: Dictionary = {}
	var on_bolt := func(_node: Node3D, key: String, _pool_hit: bool) -> void:
		if key == "vfx_sky_lightning_running":
			var frame := Engine.get_process_frames()
			bolts_by_frame[frame] = int(bolts_by_frame.get(frame, 0)) + 1
	main.vfx_system.pressure_vfx_acquired.connect(on_bolt)
	CombatRng.current.seed = 20260401
	runtime.start(cast)
	assert(retained.size() == 1 and retained[0].target == targets[0])
	assert(retained[0].source == tower and retained[0].attack_uid == "parity-strike")
	assert(retained[0].parent_event_id == 83 and retained[0].proc_depth == 2)
	if check_traits_revision:
		assert(detonation_installed[0], "Health callback must install the detonation buff")
		assert(not main.buff_system.buff_service.has_active_group(targets[3], &"lightning_parity_reentrant_detonation"),
			"The same hit must detonate a buff installed by its health callback")
	runtime = null
	resolver.damage_trace = Callable()
	var state: Array = []
	for enemy in targets:
		state.append([enemy.health, enemy.armor_shell_remaining, enemy.shield_remaining, enemy.is_alive(),
			enemy._control_block_mask])
	var source_state := [tower.runtime.unit_level, tower.runtime.unit_exp, tower.damage_dealt_mult]
	var events: int = level.combat_context._event_serial - serial_before
	level.combat_context.triggers.advance()
	for frame in 4:
		await process_frame
	main.vfx_system.pressure_vfx_acquired.disconnect(on_bolt)
	for lease in leases:
		level.combat_context.rules.release(lease)
	for enemy in targets:
		if is_instance_valid(enemy):
			enemy.queue_free()
	tower.queue_free()
	await process_frame
	return {"hits": hits, "state": state, "source": source_state, "events": events,
		"triggered": triggered, "bolts": bolts_by_frame.values()}
