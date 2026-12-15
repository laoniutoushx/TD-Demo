extends SceneTree

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const CombatRng = preload("res://System/combat/combat_rng.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	await create_timer(0.5).timeout
	if CombatRuntime.has(&"watch-vfx-lights"):
		_check_light_leases()
	_check_damage_rules(level.combat_context)
	var results: Array[Dictionary] = []
	for batch in [false, true]:
		results.append(await _cast(main, level, batch))
	for key in results[0]:
		assert(results[0][key] == results[1][key], "Lightning parity failed for %s" % key)
	assert(results[0].hits.size() == 26 and results[0].bolts == [12, 12, 2])
	if CombatRuntime.has(&"cast-scratch"):
		await _check_scratch(main, level)
	if CombatRuntime.has(&"pulse-scratch"):
		_check_pulse(main, level)
	if CombatRuntime.has(&"splash-scratch"):
		_check_splash(main, level)
	if CombatRuntime.has(&"skip-resolved-bursts"):
		_check_burst_reentry(main, level)
	print("SKY_LIGHTNING_BATCH_PARITY_OK")
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	quit()


func _check_light_leases() -> void:
	var system = load("res://System/vfx_system/VFXSystem.gd").new()
	system.set_graphics_quality("medium")
	var lights: Array[OmniLight3D] = []
	for i in 5:
		var light := OmniLight3D.new()
		root.add_child(light)
		lights.append(light)
		assert(system.request_light_slot(light, 1.0) == (i < 3))
	assert(not system.request_light_slot(lights[4], 2.0))
	lights[0].hide()
	assert(system.request_light_slot(lights[4], 2.0))
	assert(not system.request_light_slot(lights[3], 1.0))
	root.remove_child(lights[1])
	assert(system.request_light_slot(lights[3], 1.0))
	assert(system.active_vfx_light_count() == 3)
	system.set_graphics_quality("low")
	assert(system.active_vfx_light_count() == 0 and not system.request_light_slot(lights[4], 2.0))
	for light in lights:
		light.free()
	system.free()
	print("M4_LIGHT_LEASES_OK")


func _check_splash(main, level) -> void:
	var metrics = load("res://System/combat/combat_pressure_metrics.gd")
	var damage = load("res://System/damage_system/damage_ctx.gd")
	var original: bool = metrics.enabled
	var rng_state: int = CombatRng.current.state
	var source = main.unit_system.create_unit(load("res://Unit/turret/resources/prototype_repeater.tres"), 0)
	level.turret_manager.add_child(source)
	source.splash_radius = 4.0
	source.hit_chance = 1.0
	var units := []
	for i in 8:
		var unit = main.unit_system.create_unit(load("res://Unit/enemy/resources/prototype_ash_cluster.tres"), 1)
		level.add_child(unit)
		unit.global_position = Vector3(1100 + 0.2 * i, 0, 0)
		main.skill_system.spatial_index.update_unit(&"enemy", unit)
		unit.max_health = 10000.0
		unit.use_layered_defense = true
		unit.armor_amount = -7.0 if i == 1 else 19.0
		unit.evasion_chance = 1.0 if i == 5 else 0.0
		units.append(unit)
	var retained := []
	units[3].take_damage_callback_list.append(func(ctx):
		retained.append(ctx)
		source.armor_pen = 0.6
		return ctx
	)
	units[6].set_meta(&"physical_immune", true)
	var bus := root.get_node("SignalBus")
	for kind in [damage.DamageType.NORMAL, damage.DamageType.CRITICAL]:
		var expected := []
		for batch in [false, true]:
			main.damage_system._splash_scratch = batch
			for i in units.size():
				units[i].health = 10000.0
				units[i].shield_remaining = 5.0 if i == 4 else 0.0
				units[i].armor_shell_remaining = 2.0 if i == 2 else 0.0
			var rows := []
			var collect := func(_id, victim, amount): rows.append([units.find(victim), amount])
			bus.unit_take_damage.connect(collect)
			CombatRng.current.seed = 20260401
			source.armor_pen = 0.15
			var ctx = damage.new(source, units[0], 100.0, kind, damage.DamageSourceType.UNIT)
			ctx.attack_uid = "splash_probe"
			ctx.attack_element_type = 3
			ctx.shell_multiplier = 1.5
			ctx.armor_min_damage_ratio = 0.25
			var serial: int = level.combat_context._event_serial
			var before: int = metrics.counts.get("splash_shortcuts", 0)
			metrics.enabled = true
			main.damage_system._resolve_projectile_hit(ctx, null)
			metrics.enabled = original
			bus.unit_take_damage.disconnect(collect)
			rows.append([CombatRng.current.state, level.combat_context._event_serial - serial])
			for unit in units:
				rows.append([unit.health, unit.armor_shell_remaining, unit.shield_remaining])
			assert(units[1].health < 10000.0 and units[5].health == 10000.0 and units[6].health == 10000.0)
			if batch:
				assert(metrics.counts.get("splash_shortcuts", 0) > before and rows == expected)
			else:
				expected = rows
	assert(retained.size() == 4 and retained[1].target == units[3] and retained[1].hit_role == &"splash")
	units[3].take_damage_callback_list.clear()
	for unit in units:
		unit.queue_free()
	source.queue_free()
	CombatRng.current.state = rng_state
	print("M4_SPLASH_PARITY_OK")


func _check_burst_reentry(main, level) -> void:
	var metrics = load("res://System/combat/combat_pressure_metrics.gd")
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var execution = load("res://System/combat/execution_context.gd")
	var burst = load("res://Content/buffs/plague_blight.tres").on_owner_death_effects[0]
	var tower = main.unit_system.create_unit(load("res://Unit/turret/resources/prototype_repeater.tres"), 0)
	level.turret_manager.add_child(tower)
	var previous_trace: Callable = resolver.damage_trace
	var previous_sampling: bool = metrics.sample_damage_sources
	var previous_counts: Dictionary = metrics.counts
	metrics.counts = {}
	metrics.sample_damage_sources = true
	for traced in [false, true]:
		var center := Vector3(1500 if traced else 1300, 0, 0)
		var units := []
		for i in 3:
			var unit = main.unit_system.create_unit(load("res://Unit/enemy/resources/prototype_ash_cluster.tres"), 1)
			level.add_child(unit)
			unit.global_position = center
			unit.max_health = 10000.0
			unit.health = 10000.0
			main.skill_system.spatial_index.update_unit(&"enemy", unit)
			units.append(unit)
		units[0].take_damage_callback_list.append(func(ctx):
			units[1].do_logical_death("test")
			return ctx
		)
		var rows := []
		resolver.damage_trace = func(row): rows.append(row)
		if not traced:
			resolver.damage_trace = Callable()
		var ctx = execution.create_for_cast(1, 1, tower, units[0], center)
		var common = load("res://Scripts/utils/CommonUtil.gd")
		common._sfx_throttle[units[0].DAMAGE_CONTACT_AUDIO] = Time.get_ticks_msec()
		var before: int = metrics.counts.get("pure_skill_hits", 0)
		burst.create_runtime(ctx).start(ctx)
		if "--pure-pulse" in OS.get_cmdline_user_args():
			assert(metrics.counts.get("pure_skill_hits", 0) == before + 1)
			assert(units[0].health == units[2].health)
			print("M4_PURE_REENTRY_OK")
		assert(units[0].health < 10000 and units[2].health < 10000)
		assert(not units[1].is_alive() and units[1].health == 10000)
		assert(metrics.counts.get("burst_already_resolved", 0) == 1)
		if traced:
			assert(rows.size() == 3 and rows[1].target == units[1].get_instance_id() and rows[1].health_damage == 0.0)
		units[0].take_damage_callback_list.clear()
		for unit in units:
			unit.queue_free()
	metrics.counts = previous_counts
	metrics.sample_damage_sources = previous_sampling
	resolver.damage_trace = previous_trace
	tower.queue_free()
	print("M4_BURST_REENTRY_OK")


func _check_magic_columns(unit) -> void:
	var store = unit._magic_store
	assert(store != null)
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var saved := [unit.magic_resistance, unit.damage_taken_mult, unit.max_hit_hp_ratio, unit.use_layered_defense, unit.max_health]
	for resistance in [-0.95, -0.2, 0.0, 0.000001, 0.53, 1.8]:
		unit.magic_resistance = resistance
		assert(unit._magic_dirty and unit._sync_magic_row())
		for cap in [0.0, 0.012]:
			unit.max_hit_hp_ratio = cap
			unit.max_health = 9800.0 if cap > 0 else 9900.0
			unit.damage_taken_mult = 1.3
			unit.use_layered_defense = cap > 0.0
			assert(unit._magic_dirty and unit._sync_magic_row())
			for pen in [-0.2, 0.4, 1.0]:
				var amount := 122.5 * 1.3 * 0.9 * 1.25 * 1.0625
				if unit.use_layered_defense or not is_zero_approx(resistance):
					amount = resolver.magic_after_resistance(amount, resistance, pen)
				if cap > 0:
					amount = minf(amount, cap * unit.max_health)
				assert(amount == store.magic(unit._magic_handle, 122.5, 0.9, 1.25, 1.0625, pen))
	unit.magic_resistance = saved[0]
	unit.damage_taken_mult = saved[1]
	unit.max_hit_hp_ratio = saved[2]
	unit.use_layered_defense = saved[3]
	unit.max_health = saved[4]
	var old: int = store.attach(0.0)
	assert(store.set_magic(old, 0.25, 0.6, -1.0) and store.retire(old))
	var fresh: int = store.attach(0.0)
	assert(not store.set_magic(old, 1.0, 0.0, -1.0))
	assert(store.magic(fresh, 1.0, 1.0, 1.0, 1.0, 0.0) < 0.0)
	if "--native-spell" in OS.get_cmdline_user_args():
		var rng := RandomNumberGenerator.new()
		rng.seed = 91721
		var context = load("res://System/damage_system/damage_ctx.gd")
		var initial := rng.state
		assert(store.spell(old, 20.0, 1.5, 0.9, 1.25, 1.0, 0.3, 1.0, 2.4, 0.15, 0.2, rng, {}) < 0.0)
		assert(rng.state == initial)
		assert(store.set_magic(fresh, 1.2, 0.55, 50.0))
		for chance in [0.0, 0.1, 0.7, 1.5]:
			for i in 16:
				var ctx = context.new(null, unit, 20.0)
				initial = rng.state
				var crit: bool = chance > 0.15 and rng.randf() < chance - 0.15
				var expected := rng.state
				rng.state = initial
				var roll := {}
				var actual: float = store.spell(fresh, 20.0, 1.5, 0.9, 1.25, 1.0, 0.3, chance, 2.4, 0.15, 0.2, rng, roll)
				var raw := 20.0 * (1.0 + 1.4 * 0.8 if crit else 1.0)
				assert(rng.state == expected and roll.get("critical_damage", ctx.damage) == raw and roll.has("critical_damage") == crit)
				assert(actual == minf(50.0, resolver.magic_after_resistance(raw * 1.5 * 1.2 * 0.9 * 1.25, 0.55, 0.3)))
		print("M4_NATIVE_SPELL_OK")
	assert(store.retire(fresh))
	print("M4_MAGIC_COLUMNS_OK")


func _check_native_prefix(main, level, tower, skill, units: Array, chance := 0.0, shield_span := false) -> void:
	var metrics = load("res://System/combat/combat_pressure_metrics.gd")
	var original: bool = metrics.enabled
	var texts = root.get_node("SystemUtil").floating_text_system
	var common = load("res://Scripts/utils/CommonUtil.gd")
	var saved := [texts._spawn_budget_used, texts._spawn_budget_phys_frame, texts._spawn_budget_proc_frame]
	var metric := "native_spell_span_hits" if CombatRuntime.has(&"spell-prefix") else "native_health_hits"
	var before: int = metrics.counts.get(metric, 0)
	var expected := []
	var old_crit: float = tower.spell_crit_chance
	tower.spell_crit_chance = chance
	var rng_state: int = CombatRng.current.state
	assert(units[0].runtime.vitals != null)
	for batch in [false, true]:
		CombatRng.current.seed = 20260401
		metrics.enabled = true
		tower.damage_dealt_mult = 1.0
		for unit in units:
			unit.health = 10000.0
			unit.armor_shell_remaining = 0.0
			unit.shield_remaining = 0.0
		if shield_span:
			units[0].armor_shell_remaining = 1000.0
			units[1].shield_remaining = 1.0
			units[4].shield_remaining = 1000.0
			units[5].armor_shell_remaining = 1.0
		texts._spawn_budget_used = 100
		texts._spawn_budget_phys_frame = Engine.get_physics_frames()
		texts._spawn_budget_proc_frame = Engine.get_process_frames()
		common._sfx_throttle[units[0].DAMAGE_CONTACT_AUDIO] = Time.get_ticks_msec()
		var order := [units[0], units[1], units[0], units[2], units[3], units[4], units[5], units[6]]
		var serial: int = level.combat_context._event_serial
		var row := []
		var barrier := func(unit, amount):
			row.append([units[0].health, units[1].health, unit.health, amount, units[4].health,
					level.combat_context._event_serial - serial])
			tower.damage_dealt_mult = 1.5
		units[2].health_changed.connect(barrier, CONNECT_ONE_SHOT)
		if batch:
			main.damage_system.skill_damage_batch(skill, tower, order)
		else:
			for unit in order:
				main.damage_system.skill_damage(skill, tower, unit)
		for unit in units:
			row.append(unit.health)
			row.append(unit.shield_remaining)
			row.append(unit.armor_shell_remaining)
			row.append(unit.runtime.defense_mask)
		row.append(level.combat_context._event_serial - serial)
		row.append(CombatRng.current.state)
		if batch:
			assert(expected == row)
		else:
			expected = row
	metrics.enabled = original
	tower.spell_crit_chance = old_crit
	tower.damage_dealt_mult = 1.0
	texts._spawn_budget_used = saved[0]
	texts._spawn_budget_phys_frame = saved[1]
	texts._spawn_budget_proc_frame = saved[2]
	CombatRng.current.state = rng_state
	if shield_span:
		assert(metrics.counts.get(metric, 0) >= before + 4)
		assert(units[0].armor_shell_remaining < 1000.0 and units[1].shield_remaining == 0.0)
		assert(units[4].shield_remaining < 1000.0 and units[5].armor_shell_remaining == 0.0)
		print("M4_SHIELD_SPAN_OK")
	elif chance == 0.0:
		assert(metrics.counts.get(metric, 0) >= before + 7)
	print("M4_NATIVE_PREFIX_OK ", chance, " hits ", metrics.counts.get(metric, 0) - before)


func _check_pure_span(main, level, tower, units, center) -> void:
	var metrics = load("res://System/combat/combat_pressure_metrics.gd")
	var original: bool = metrics.enabled
	var before: int = metrics.counts.get(&"native_pure_span_hits", 0)
	var effect = load("res://Content/buffs/plague_blight.tres").on_owner_death_effects[0]
	var cast = load("res://System/combat/execution_context.gd").create_for_cast(1, 2, tower, units[0], center)
	cast.target_pos = center
	var texts = root.get_node("SystemUtil").floating_text_system
	var saved := [texts._spawn_budget_used, texts._spawn_budget_phys_frame, texts._spawn_budget_proc_frame]
	var expected := []
	var original_mult: float = tower.damage_dealt_mult
	var original_resist: float = units[1].percent_hp_damage_resist
	units[1].percent_hp_damage_resist = 0.4
	var observations := []
	units[3].take_damage_callback_list.append(func(ctx):
		observations.append(units[0].health)
		tower.damage_dealt_mult = 1.5
		return ctx
	)
	for enabled in [false, true]:
		for unit in units:
			unit.global_position = center
			main.skill_system.spatial_index.update_unit(&"enemy", unit)
			unit.health = 10000.0
		tower.damage_dealt_mult = 1.0
		var runtime = effect.create_runtime(cast)
		runtime._pure_span = enabled
		metrics.enabled = true
		texts.reset_session()
		texts._spawn_budget_used = 100
		texts._spawn_budget_phys_frame = Engine.get_physics_frames()
		texts._spawn_budget_proc_frame = Engine.get_process_frames()
		load("res://Scripts/utils/CommonUtil.gd")._sfx_throttle[units[0].DAMAGE_CONTACT_AUDIO] = Time.get_ticks_msec()
		var serial: int = level.combat_context._event_serial
		CombatRng.current.seed = 20260401
		runtime.start(cast)
		var row := [CombatRng.current.state, level.combat_context._event_serial - serial]
		for unit in units:
			row.append(unit.health)
		if enabled:
			assert(row == expected, "Pure burst damage, RNG or event order diverged")
		else:
			expected = row
	assert(observations.size() == 2 and observations[0] == observations[1])
	assert(metrics.counts.get(&"native_pure_span_hits", 0) > before)
	metrics.enabled = original
	tower.damage_dealt_mult = original_mult
	units[1].percent_hp_damage_resist = original_resist
	units[3].take_damage_callback_list.clear()
	texts._spawn_budget_used = saved[0]
	texts._spawn_budget_phys_frame = saved[1]
	texts._spawn_budget_proc_frame = saved[2]
	print("M4_PURE_SPAN_OK")


func _check_pulse(main, level) -> void:
	var metrics = load("res://System/combat/combat_pressure_metrics.gd")
	var original: bool = metrics.enabled
	var rng_state: int = CombatRng.current.state
	var tower = main.unit_system.create_unit(load("res://Unit/turret/resources/prototype_repeater.tres"), 0)
	level.turret_manager.add_child(tower)
	tower.spell_crit_chance = 0.35
	var skill = load("res://System/skill_system/domain/Skill.gd").new()
	skill.value = 20.0
	skill.attack_element_type = 2
	var units := []
	for i in 7:
		var unit = main.unit_system.create_unit(load("res://Unit/enemy/resources/prototype_ash_cluster.tres"), 1)
		level.add_child(unit)
		unit.max_health = 10000.0
		unit.magic_resistance = 0.15
		units.append(unit)
	if "--native-magic" in OS.get_cmdline_user_args():
		_check_magic_columns(units[0])
	if CombatRuntime.has(&"native-vitals"):
		_check_native_prefix(main, level, tower, skill, units)
		_check_native_prefix(main, level, tower, skill, units, 0.25)
		if CombatRuntime.has(&"shield-span"):
			var previous := []
			for actor in units:
				previous.append(actor.use_layered_defense)
				actor.use_layered_defense = true
			_check_native_prefix(main, level, tower, skill, units, 0.0, true)
			for i in units.size():
				units[i].use_layered_defense = previous[i]
	if CombatRuntime.has(&"pulse-affixes"):
		tower.boss_dmg = 0.75
		for i in [0, 1, 4, 5, 6]:
			var elite = units[i].clazz.duplicate()
			elite.population_weight = 2
			elite.affixes = elite.affixes.duplicate()
			elite.affixes.append(&"regen")
			units[i].clazz = elite
			units[i]._cache_enemy_flags()
	units[2].set_meta(&"magic_immune", true)
	var retained := []
	units[3].take_damage_callback_list.append(func(ctx):
		retained.append(ctx)
		tower.damage_dealt_mult = 1.75
		return ctx
	)
	var expected := []
	var bus := root.get_node("SignalBus")
	for batch in [false, true]:
		tower.damage_dealt_mult = 1.0
		for i in units.size():
			units[i].health = 10000.0
			units[i].armor_shell_remaining = 5.0 if i == 1 else 0.0
			units[i].shield_remaining = 30.0 if i == 4 else 0.0
		CombatRng.current.seed = 20260401
		var serial: int = level.combat_context._event_serial
		var rows := []
		var collect := func(_id, unit, amount):
			rows.append([units.find(unit), amount, CombatRng.current.state])
		bus.unit_take_damage.connect(collect)
		metrics.enabled = true
		var before := int(metrics.counts.get("pulse_scratch_hits", 0))
		if batch:
			main.damage_system.skill_damage_batch(skill, tower, units)
			assert(int(metrics.counts.get("pulse_scratch_hits", 0)) > before)
			if "--native-magic" in OS.get_cmdline_user_args():
				assert(metrics.counts.get("native_magic_hits", 0) > 0)
		else:
			for unit in units:
				main.damage_system.skill_damage(skill, tower, unit)
		metrics.enabled = original
		bus.unit_take_damage.disconnect(collect)
		for unit in units:
			rows.append([unit.health, unit.armor_shell_remaining, unit.shield_remaining])
		rows.append([level.combat_context._event_serial - serial, CombatRng.current.state])
		if batch:
			assert(rows == expected, "Pulse damage, defenses, RNG or event order diverged")
		else:
			expected = rows
	assert(retained.size() == 2 and retained[0] != retained[1] and retained[1].target == units[3])
	units[3].take_damage_callback_list.clear()
	if CombatRuntime.has(&"range-pulse"):
		skill.target_type = 32
		var center := Vector3(900, 0, 0)
		var snapshot := []
		var captured := []
		var before_area: int = metrics.counts.get(&"native_area_span_hits", 0)
		var texts = root.get_node("SystemUtil").floating_text_system
		var budget := [texts._spawn_budget_used, texts._spawn_budget_phys_frame, texts._spawn_budget_proc_frame]
		units[3].take_damage_callback_list.append(func(ctx):
			captured.append(ctx)
			skill.value = 1500.0
			units[6].global_position = center + Vector3.RIGHT * 40.0
			return ctx
		)
		for enabled in [false, true]:
			main.damage_system._range_pulse = enabled
			for unit in units:
				unit.global_position = center
				main.skill_system.spatial_index.update_unit(&"enemy", unit)
				unit.health = 10000.0
				unit.shield_remaining = 0.0
				unit.armor_shell_remaining = 0.0
			skill.value = 200.0
			CombatRng.current.seed = 20260401
			var serial: int = level.combat_context._event_serial
			metrics.enabled = true
			texts._spawn_budget_used = 100
			texts._spawn_budget_phys_frame = Engine.get_physics_frames()
			texts._spawn_budget_proc_frame = Engine.get_process_frames()
			load("res://Scripts/utils/CommonUtil.gd")._sfx_throttle[units[0].DAMAGE_CONTACT_AUDIO] = Time.get_ticks_msec()
			var survivors: Array = main.damage_system.skill_range_damage(skill, tower, center, 3.0, 22.0, 4)
			assert(survivors == [units[0], units[1], units[3], units[4], units[5]])
			var row = [survivors, CombatRng.current.state, level.combat_context._event_serial - serial]
			for unit in units:
				row.append(unit.health)
			if enabled:
				assert(row == snapshot, "Range survivors, damage snapshot or RNG diverged")
			else:
				snapshot = row
		assert(captured.size() == 2 and captured[1].target == units[3] and captured[1].attack_element_type == 4)
		units[3].take_damage_callback_list.clear()
		metrics.enabled = original
		texts._spawn_budget_used = budget[0]
		texts._spawn_budget_phys_frame = budget[1]
		texts._spawn_budget_proc_frame = budget[2]
		if CombatRuntime.has(&"area-span") and CombatRuntime.has(&"spell-prefix") and CombatRuntime.has(&"native-vitals"):
			assert(metrics.counts.get(&"native_area_span_hits", 0) > before_area)
			print("M4_AREA_SPAN_OK")
			if CombatRuntime.has(&"pure-span"):
				_check_pure_span(main, level, tower, units, center)
		print("M4_RANGE_PULSE_OK")
	var battle = level.combat_context
	var saved_queue = battle.triggers
	battle.triggers = load("res://System/combat/battle_trigger_queue.gd").new()
	var rule = load("res://System/combat/trigger_rule_definition.gd").new()
	rule.scope = rule.RuleScope.GLOBAL
	rule.event_name = &"on_damage_dealt"
	var lease = battle.rules.register_rule(rule)
	skill.value = 20.0
	main.damage_system.skill_damage_batch(skill, tower, [units[0], units[1]])
	var queued := []
	for trigger in battle.triggers._pending:
		queued.append(trigger.action.get_bound_arguments()[-1])
	battle.rules.release(lease)
	battle.triggers.clear()
	battle.triggers = saved_queue
	main.damage_system.skill_damage_batch(skill, tower, [units[5], units[6]])
	assert(queued.size() == 2)
	for i in queued.size():
		assert(queued[i].source == tower and queued[i].target == units[i])
		assert(queued[i].damage_ctx.target == units[i] and queued[i].damage_result.health_damage > 0.0)
	assert(queued[0].event_id < queued[1].event_id)
	assert(queued[0].damage_ctx != queued[1].damage_ctx and queued[0].damage_result != queued[1].damage_result)
	queued[0].meta.tags.append(&"test")
	queued[0].meta.buff_stacks[&"test"] = 1
	assert(not queued[1].meta.tags.has(&"test") and not queued[1].meta.buff_stacks.has(&"test"))
	print("M4_QUEUED_PULSE_OK")
	if "--shield-pulse" in OS.get_cmdline_user_args():
		for before_defense in [false, true]:
			_check_shield_pulse(main, skill, tower, units[5], before_defense)
	CombatRng.current.state = rng_state
	for unit in units:
		unit.queue_free()
	tower.queue_free()
	skill.free()
	print("M4_PULSE_SCRATCH_OK")


func _check_shield_pulse(main, skill, tower, unit, before_defense: bool) -> void:
	var metrics = load("res://System/combat/combat_pressure_metrics.gd")
	var service = main.buff_system.buff_service
	var def = load("res://System/combat/buff_definition.gd").new()
	def.buff_id = &"pulse_shield"
	def.duration = 5.0
	def.mana_shield_absorb_ratio = 0.5
	def.mana_shield_before_defense = before_defense
	var lease = service.acquire(def, tower, unit)
	assert(lease.is_valid())
	var bus := root.get_node("SignalBus")
	var expected := []
	var saved: bool = metrics.enabled
	var sampled: bool = metrics.sample_damage_sources
	for batch in [false, true]:
		unit.max_mana = 100.0
		unit.mana = 0.0
		unit.health = 10000.0
		CombatRng.current.seed = 891
		var rows := []
		var gain := func(_id, victim, amount):
			rows.append([victim.health, victim.mana, amount, CombatRng.current.state])
			if rows.size() == 1:
				victim.mana = 100.0
		bus.unit_take_damage.connect(gain)
		metrics.enabled = true
		metrics.sample_damage_sources = true
		var before: int = metrics.counts.get("empty_mana_pulse_hits", 0)
		var active: int = metrics.counts.get("active_mana_pulse_hits", 0)
		if batch:
			main.damage_system.skill_damage_batch(skill, tower, [unit, unit, unit])
		else:
			for i in 3:
				main.damage_system.skill_damage(skill, tower, unit)
		metrics.sample_damage_sources = sampled
		metrics.enabled = saved
		bus.unit_take_damage.disconnect(gain)
		assert(rows.size() == 3 and unit.mana > 0.0 and unit.mana < 100.0)
		if batch:
			assert(rows == expected and metrics.counts.get("empty_mana_pulse_hits", 0) == before + 1)
			assert(metrics.counts.get("active_mana_pulse_hits", 0) == active + 2)
		else:
			expected = rows
	service.release(lease)
	print("M4_SHIELD_PULSE_OK")


func _check_damage_rules(battle) -> void:
	var rule = load("res://System/combat/trigger_rule_definition.gd").new()
	var condition = load("res://System/combat/rule_condition.gd").new()
	rule.scope = rule.RuleScope.GLOBAL
	rule.event_name = &"on_damage_dealt"
	condition.kind = condition.Kind.IS_CRITICAL
	rule.conditions.append(condition)
	var lease = battle.rules.register_rule(rule)
	var before: int = battle._event_serial
	assert(not battle.prepare_rule_only_event(&"on_damage_dealt", null, null, true))
	assert(battle._event_serial == before + 1)
	assert(battle.prepare_rule_only_event(&"on_damage_dealt", null, null))
	condition.bool_value = false
	assert(battle.prepare_rule_only_event(&"on_damage_dealt", null, null, true))
	condition.bool_value = true
	var key: String = battle.rules._entries[lease.id].counter_key
	rule.cooldown = 1.0
	battle.rules._cooldowns[key] = 0.25
	var serial: int = battle._event_serial
	assert(battle.rules.all_damage_rules_cooling(null, null))
	assert(battle.prepare_rule_only_event(&"on_damage_dealt", null, null))
	assert(battle.emit_combat_event(&"on_damage_dealt", CombatEventPayload.create(&"on_damage_dealt")) == 0)
	assert(battle._event_serial == serial + 1)
	rule.cooldown_per_target = true
	assert(not battle.rules.all_damage_rules_cooling(null, null))
	rule.cooldown_per_target = false
	condition.kind = condition.Kind.TARGET_IS_SLOWED
	assert(not battle.rules.all_damage_rules_cooling(null, null))
	condition.kind = condition.Kind.IS_SPELL_CRITICAL
	var second = battle.rules.register_rule(rule)
	assert(not battle.rules.all_damage_rules_cooling(null, null))
	battle.rules.release(second)
	assert(battle.rules.all_damage_rules_cooling(null, null))
	battle.rules._cooldowns.erase(key)
	assert(not battle.rules.all_damage_rules_cooling(null, null))
	print("M4_RULE_COOLDOWN_OK")
	battle.rules.release(lease)
	assert(not battle.rules.observes_normal_damage(null, null))
	var defender := RefCounted.new()
	var other := RefCounted.new()
	rule.scope = rule.RuleScope.UNIT
	rule.match_owner_role = 2
	rule.conditions.clear()
	var defensive = battle.rules.register_rule(rule, defender)
	assert(not battle.rules.observes_normal_damage(defender, other))
	assert(battle.rules.observes_normal_damage(defender, defender))
	assert(battle.rules.observes_normal_damage(other, defender))
	rule.match_owner_role = 1
	assert(battle.rules.observes_normal_damage(defender, other))
	battle.rules.release(defensive)
	print("M4_RULE_PREFLIGHT_OK")


func _check_pulse_defense(battle, source, target) -> void:
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var context = load("res://System/damage_system/damage_ctx.gd")
	source.spell_crit_chance = 0.45
	target.magic_resistance = 0.25
	target.max_hit_hp_ratio = 0.0
	var expected := []
	var rng_state: int = CombatRng.current.state
	for optimized in [false, true]:
		resolver._pulse_defense = optimized
		CombatRng.current.seed = 20260401
		var rows := []
		var serial: int = battle._event_serial
		for armor in [90.0, 5.0, 0.0]:
			target.armor_shell_remaining = armor
			target.shield_remaining = 3.0
			target.health = 10000.0
			var add_shield := func(_unit): target.runtime.temporary_shields[42] = 1.5
			target.hud_state_changed.connect(add_shield, CONNECT_ONE_SHOT)
			for i in 6:
				var ctx = context.new(source, target, 20.0, context.DamageType.NORMAL, context.DamageSourceType.SKILL)
				ctx.attack_element_type = 2
				ctx.shell_multiplier = 1.5
				var hit = resolver.resolve(ctx)
				rows.append([hit.shell_damage, hit.shell_broken, hit.shield_damage, hit.health_damage,
					hit.spell_critical, target.health, target.armor_shell_remaining, target.shield_remaining,
					battle._event_serial - serial, CombatRng.current.state])
			target.runtime.temporary_shields.clear()
		if optimized:
			assert(rows == expected, "Pulse shield, RNG or event ordering divergence")
		else:
			expected = rows
	CombatRng.current.state = rng_state
	print("M4_PULSE_DEFENSE_OK")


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
	if CombatRuntime.has(&"combat-batch"):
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
		var unit = units[0]
		tower.magic_pen = 0.25
		tower.damage_dealt_mult = 1.0
		unit.use_layered_defense = true
		unit.max_hit_hp_ratio = 0.0006
		for resistance in [0.6, -0.5, 0.0]:
			unit.magic_resistance = resistance
			var initial: float = unit.health
			var fresh = load("res://System/combat/prepared_skill_hits.gd").new(cast, tower, 10.0, main.buff_system.buff_service)
			assert(fresh.hit(unit) and fresh._commits == 1)
			var delta: float = initial - unit.health
			unit.health = initial
			assert(unit.take_skill_damage(fresh._new_context(unit)))
			assert(is_equal_approx(initial - unit.health, delta))
		print("M4_RESISTANCE_PARITY_OK")
		if "--pulse-defense" in OS.get_cmdline_user_args():
			_check_pulse_defense(level.combat_context, tower, unit)
		if CombatRuntime.has(&"direct-movement-control"):
			_check_movement_control(tower, units)
		if CombatRuntime.has(&"batch-impacts"):
			_check_impact_batch(tower, units)
	for unit in units:
		unit.queue_free()
	tower.queue_free()
	await process_frame
	print("CAST_SCRATCH_OK")


func _check_impact_batch(source, units: Array) -> void:
	var ability = load("res://System/skill_system/resources/damage/ice_strom_ability.tres")
	var slow = ability.phases[0].sustained[0].impact_buff
	var expected := []
	var metrics = load("res://System/combat/combat_pressure_metrics.gd")
	var sampled: bool = metrics.sample_damage_sources
	metrics.sample_damage_sources = true
	var before: int = metrics.counts.get("impact_refreshes", 0)
	for batch in [false, true]:
		var service = load("res://System/combat/buff_service.gd").new()
		var rows := []
		var original_tags = units[2].immune_tags
		units[2].immune_tags = original_tags.duplicate()
		var observe := func(target, id, group):
			rows.append([units.find(target), id, group, target.move_speed])
			if target == units[1]:
				units[2].immune_tags.append(&"slow")
		service.buff_updated.connect(observe)
		for round_index in 2:
			if batch:
				service.acquire_impact_batch(slow, source, units)
			else:
				for target in units:
					service.acquire(slow, source, target)
			service.advance(0.5)
		units[2].immune_tags = original_tags
		for unit in units:
			rows.append([unit.move_speed, service.get_active_buff_snapshots(unit)[0].remaining])
		assert(rows.size() == 5 and rows[0][0] == 0 and rows[1][0] == 1)
		assert(rows[4][1] < rows[3][1])
		service.advance(4.0)
		assert(service.active_lease_count() == 0 and service.pending_timer_count() == 0)
		for unit in units:
			rows.append(unit.move_speed)
		if batch:
			assert(rows == expected)
		else:
			expected = rows
		service.buff_updated.disconnect(observe)
		service.clear_all()
	metrics.sample_damage_sources = sampled
	assert(metrics.counts.get("impact_refreshes", 0) > before)
	print("M4_IMPACT_REFRESH_OK")


func _check_movement_control(source, units: Array) -> void:
	var service = load("res://System/combat/buff_service.gd").new()
	var definition = load("res://System/combat/buff_definition.gd").new()
	definition.buff_id = &"test_movement"
	definition.controls.assign([&"CanMove"])
	definition.duration = 1.0
	var controls = service.control_service
	var prepared = service.prepare_source(source)
	for unit in units:
		controls.register_unit_target(unit, unit.update_control_block_mask, unit._on_control_state_changed, unit._apply_movement_control)
		assert(unit.is_in_group(&"enemy"))
	service.acquire(definition, source, units[0], {}, prepared)
	assert(prepared.validated_definition == definition)
	var enemy = units[1]
	enemy.clazz = enemy.clazz.duplicate()
	enemy.clazz.hard_control_resist = 0.4
	enemy.set_meta(&"magic_immune", true)
	service.apply_prepared_stun(definition, prepared, enemy, true)
	assert(controls.is_allowed(enemy, &"CanMove") and not service._hard_control_windows.has(enemy.get_instance_id()))
	enemy.remove_meta(&"magic_immune")
	service.apply_prepared_stun(definition, prepared, enemy, true)
	assert(enemy.current_state == enemy.EnemyState.STUN and not controls.is_allowed(enemy, &"CanMove"))
	assert(is_equal_approx(service.get_active_buff_snapshots(enemy)[0].remaining, 0.6))
	var notifications := []
	var observe := func(unit, capability, allowed):
		notifications.append([unit, capability, allowed, unit._control_block_mask])
	controls.control_changed.connect(observe)
	service.advance(0.61)
	assert(notifications == [[enemy, &"CanMove", true, 0]])
	assert(enemy.current_state == enemy.EnemyState.WALKING and controls.is_allowed(enemy, &"CanMove"))
	controls.control_changed.disconnect(observe)
	service.advance(1.0)
	assert(service.active_lease_count() == 0 and units[0].current_state == enemy.EnemyState.WALKING)
	service.clear_all()
	print("M4_DIRECT_MOVEMENT_OK")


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
	var check_traits_revision := CombatRuntime.has(&"reuse-hit-traits")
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
