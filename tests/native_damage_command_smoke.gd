extends SceneTree

const CASES := 56

var _ctx_class: Variant
var _unit_class: Variant
var _enemy_class: Variant
var _resolver: Variant
var _source: Variant
var _battle: Variant
var _compiler: Variant
var _world: Variant
var _rows: Array[PackedFloat64Array] = []
var _events := []
var _outcomes := [0, 0, 0, 0]
var _cases := 0
var _differences := 0
var _kills := 0


func _initialize() -> void:
	call_deferred("_load_world")


func _load_world() -> void:
	var policy: Variant = load("res://System/combat/view_observation.gd")
	if not ClassDB.class_exists(&"TDCombatWorld"):
		assert(policy.bind().is_empty())
		print("M4_OBSERVER_UNLOADED")
	if "--compile-only" not in OS.get_cmdline_user_args():
		var folder := "native-flight-stage" if "--stage" in OS.get_cmdline_user_args() else "native-flight"
		var desc := ProjectSettings.globalize_path("res://.godot/%s/flight_step.gdextension" % folder)
		if not GDExtensionManager.is_extension_loaded(desc):
			GDExtensionManager.load_extension(desc)
		if not ClassDB.class_exists(&"TDCombatWorld"):
			push_error("Missing TDCombatWorld")
			quit(2)
			return
		assert(policy.bind().has("OBS_TEMP_SHIELD"))
		_world = ClassDB.instantiate(&"TDCombatWorld")
	call_deferred("_run")


func _check_trigger_front() -> void:
	var queue = load("res://System/combat/battle_trigger_queue.gd").new()
	for i in queue.MAX_PER_TICK:
		assert(not queue.guaranteed_rejection(str(i), &"crit", 1))
		queue.enqueue(str(i), &"crit", 1, Callable())
	assert(queue.guaranteed_rejection("next", &"crit", 1))
	queue.enqueue("next", &"crit", 1, Callable())
	for i in range(queue.MAX_PER_TICK + 1, queue.STEPS_PER_TICK - 1):
		queue.enqueue(str(i), &"other", 1, Callable())
	assert(not queue.guaranteed_rejection("future", &"crit", 1, 1))
	queue.enqueue("last", &"crit", 1, Callable())
	assert(not queue.guaranteed_rejection("future", &"crit", 1))
	queue.enqueue("future", &"crit", 1, Callable())
	queue.advance()
	assert(queue.deferred_steps == 1 and queue.rejected_rule_limit == queue.STEPS_PER_TICK - 10)
	assert(queue.guaranteed_rejection("future", &"crit", 1))
	assert(not queue.guaranteed_rejection("last", &"crit", 1))
	queue.clear()
	assert(not queue.guaranteed_rejection("future", &"crit", 1))


func _run() -> void:
	_check_trigger_front()
	assert(load("res://System/combat/observed_skill_batch.gd").can_instantiate())
	_ctx_class = load("res://System/damage_system/damage_ctx.gd")
	_unit_class = load("res://Scripts/base/BaseUnit.gd")
	_enemy_class = load("res://Unit/enemy/EnemyResource.gd")
	_resolver = load("res://System/damage_system/damage_resolver.gd")
	_compiler = load("res://System/combat/native_damage_command.gd").new()
	_battle = load("res://System/combat/battle_context.gd").new(909, 311)
	_resolver.set_active_battle(_battle)
	_source = _unit_class.new()
	_source.player_group = 0
	_source.damage_dealt_mult = 1.15
	_source.crit_chance = 0.63
	_source.spell_crit_chance = 0.89
	_source.crit_multiplier = 2.48
	_source.spell_crit_multiplier = 1.8
	_source.hit_chance = 0.68
	_source.armor_pen = 0.24
	_source.magic_pen = 0.40
	_source.boss_dmg = 0.75
	_source.runtime.effective_spirit = 8
	for i in range(1, 6):
		_battle.draft.affinity[i] = i * 3.25
		_source.runtime.element_affinities[i] = 1.5
	_battle.draft.card_stacks[&"qing_teng"] = 2
	if ClassDB.class_exists(&"TDDamageCommand"):
		_preflight()
	else:
		_reject(_make_context(0, null), &"unsupported_runtime")
	if _world != null:
		_setup_world()
		# Every batch interleaves defense elements 0..6. Cases vary source,
		# category override, immunity, evasion, resistance and damage cap.
		for i in CASES:
			_compare(i)
		assert(_cases == CASES and _kills > 0)
		for count in _outcomes:
			assert(count > 0)
		_check_curse_prefix()
		_world.end_session()
	_resolver.clear_active_battle(_battle)
	_battle.clear()
	_source.free()
	if _differences:
		push_error("Damage command diverged on %d events" % _differences)
		quit(1)
		return
	if _world == null:
		print("M4_DAMAGE_COMPILE_OK")
	else:
		print("batches=", _cases, " outcomes=", _outcomes, " lethal=", _kills)
		print("M4_NATIVE_DAMAGE_OK")
	quit()


func _make_context(i: int, target: Variant) -> Variant:
	var amount := 0.0 if i == 27 else (1.0e7 if i == CASES-1 else 192.375)
	var ctx = _ctx_class.new(_source, target, amount, 0, i % 2 if i < 28 else 1 - i % 2)
	ctx.attack_element_type = i % 7
	ctx.damage_category = i % 4
	ctx.can_crit = i % 3 != 1
	ctx.can_spell_crit = i % 5 != 2
	ctx.can_miss = i % 3 == 1
	ctx.ignore_defense = i % 11 == 8
	ctx.pierces_magic_immune = i % 3 == 2
	ctx.damage_dealt_mult = 1.03
	ctx.shell_multiplier = 1.372
	ctx.armor_min_damage_ratio = 0.62
	ctx.source_stats = {&"element_power": 0.25, &"boss_dmg": 0.5, &"magic_pen": 0.28}
	_resolver.apply_combat_context_defaults(ctx, _source)
	return ctx


func _preflight() -> void:
	var target = _unit_class.new()
	target.player_group = 1
	var start: int = _battle.combat_rng.state
	for i in CASES:
		var ctx = _make_context(i, null)
		var modify := i % 5 != 1
		var initial_damage: float = ctx.damage
		assert(_compiler.compile(ctx, _battle, modify), str(_compiler.rejected))
		assert(ctx.damage == initial_damage and _compiler.rng == _battle.combat_rng)
		assert(_compiler.command.valid())
		assert(_compiler.command.base == initial_damage)
		assert(_compiler.command.outgoing == (_source.damage_dealt_mult if modify else ctx.damage_dealt_mult))
		assert(_compiler.command.elite_multiplier == 1.5)
		for defense in range(-1, 7):
			target.defense_element_type = defense
			var expected: float = _resolver._element_multiplier(ctx, target, _source, _battle, null, modify, true)
			assert((_compiler.command.fallback_element if defense < 0 else _compiler.command.elements[defense]) == expected)
	var sample = _make_context(0, null)
	_source.action_damage_callback_list.append(_record)
	_reject(sample, &"source_callbacks")
	_source.action_damage_callback_list.clear()
	_source.runtime.legacy_critical_rolls[1] = null
	_reject(sample, &"legacy_critical_roll")
	_source.runtime.legacy_critical_rolls.clear()
	_battle.global_stats[&"origination_dual_curse_mult"] = 0.25
	_reject(sample, &"curse_group_count")
	_battle.global_stats.erase(&"origination_dual_curse_mult")
	_battle.draft.card_stacks[&"gonggong_tide"] = 1
	_reject(_make_context(3, null), &"per_target_speed")
	assert(_compiler.compile(_make_context(3, null), _battle, true, true, true))
	assert(_compiler.command.tide > 1.0)
	_battle.draft.card_stacks.erase(&"gonggong_tide")
	_battle.draft.card_stacks[&"zhurong_melt"] = 1
	_reject(_make_context(4, null), &"per_target_burn_group")
	assert(_compiler.compile(_make_context(4, null), _battle, true, true, true))
	assert(_compiler.command.melt > 1.0)
	_battle.draft.card_stacks.erase(&"zhurong_melt")
	sample.damage = NAN
	_reject(sample, &"nonfinite_damage")
	assert(_battle.combat_rng.state == start)
	target.free()


func _reject(ctx: Variant, reason: StringName) -> void:
	assert(not _compiler.compile(ctx, _battle))
	assert(_compiler.rejected == reason and _compiler.command == null and _compiler.rng == null)


func _setup_world() -> void:
	var enemies := PackedFloat64Array()
	for i in 7:
		var row := PackedFloat64Array([100000, 40, 4, -11 if i == 2 else 5 + 5*i,
			-0.25 if i == 5 else i * 0.08, i*10, i*5, 0, 0, 0, 0.1 * i, 0.05 * i, 0,
			0.0012 if i == 4 else 0.0, i, 2 if i == 6 else 1, int(i != 3), 0, 1, 8])
		_rows.append(row)
		enemies.append_array(row)
	var buffs := PackedFloat64Array()
	for mask in [1, 2, 4, 32]:
		buffs.append_array(PackedFloat64Array([mask, 0, 2, 0, 4, 1, mask, 0, 0, 0]))
	for key in [101, 102]:
		buffs.append_array(PackedFloat64Array([key, 0, 2, 0, 0, 1, 128, 512, 0, 0]))
	assert(_world.start_session(909, 512))
	assert(_world.register_specs(1, enemies, buffs, PackedFloat64Array()))
	assert(_world.set_path(PackedVector3Array([Vector3.ZERO, Vector3.BACK * 10]),
		PackedVector3Array([Vector3.RIGHT, Vector3.RIGHT]), PackedFloat32Array([0,10])))


func _check_curse_prefix() -> void:
	var command: RefCounted = ClassDB.instantiate(&"TDDamageCommand")
	command.category = 3
	command.base = 100
	var order := [0]
	for i in 3:
		order.append(_world.spawn_resolved(1, 1, _rows[0], 4, 0, 0, 0, 0))
	var request: RefCounted = ClassDB.instantiate(&"TDDamageSpanRequest")
	var result: RefCounted = ClassDB.instantiate(&"TDDamageSpanResult")
	var rng: RandomNumberGenerator = _battle.combat_rng
	var before := rng.state
	var weights := PackedFloat64Array([1, 1.25])
	request.prepare(command, rng, order, {})
	request.area(Vector3.ZERO, -1, 0)
	request.curses(weights, 1)
	request.resume(1, true, 0, 0)
	assert(_world.resolve_span(request, result) == 2)
	assert(result.quiet_count == 2 and _world.health(order[1]) == 99900 and _world.health(order[2]) == 99875)
	assert(_world.health(order[3]) == 100000)
	request.prepare(command, rng, order, {})
	request.area(Vector3.ZERO, -1, 0)
	request.curses(weights, 1)
	request.resume(3, true, 0, 0)
	assert(_world.resolve_span(request, result) == -1)
	assert(rng.state == before and _world.health(order[3]) == 100000)
	# Two inherited crits on one active bucket, audio only once.
	var visual: RefCounted = result.visuals
	var h: int = order[3]
	request.prepare(command, rng, [h,h], {-h: 1})
	request.area(Vector3.ZERO, -1, 0)
	request.resume(0, true, 0, 1 | 2 | 8 | 16)
	assert(_world.resolve_span(request, result) == 2)
	assert(visual.size() == 2 and _world.health(h) == 99800)
	for i in 2:
		assert(visual.ordinal(i) == i and visual.handle(i) == h and visual.damage(i) == 100)
	assert(visual.flags(0) == 3 and visual.flags(1) == 2)
	# A malformed retry must leave even the previous output intact.
	command.crit_chance = 1
	command.elements = PackedFloat64Array([1, NAN, 1, 1, 1, 1, 1])
	assert(_world.resolve_span(request, result) == -1)
	assert(result.quiet_count == 2 and visual.size() == 2 and _world.health(h) == 99800)
	command.elements = PackedFloat64Array()
	request.resume(0, true, 0, 128)
	assert(_world.resolve_span(request, result) == -1)
	assert(result.quiet_count == 2 and visual.size() == 2 and _world.health(h) == 99800)
	assert(rng.state == before)
	# Pre-crit applies spirit before a guaranteed crit. Post-crit commands
	# continue to add the percentage after the roll.
	command.crit_chance = 1
	command.crit_multiplier = 2
	command.percent = 0.01
	command.percent_before_crit = true
	command.spirit = 1.5
	request.prepare(command, rng, [h], {})
	request.area(Vector3.ZERO, -1, 0)
	request.resume(0, true, 0, 2 | 16)
	assert(_world.resolve_span(request, result) == 1)
	assert(visual.size() == 1 and visual.ordinal(0) == 0 and visual.handle(0) == h and visual.damage(0) == 3300 and visual.flags(0) == 2 and _world.health(h) == 96500)
	command.percent_before_crit = false
	request.prepare(command, rng, [h], {})
	request.area(Vector3.ZERO, -1, 0)
	request.resume(0, true, 0, 0)
	assert(_world.resolve_span(request, result) == 1)
	assert(result.hp == 1200 and result.critical)
	command.crit_chance = 0
	command.percent = 0
	for spec in [5, 6]:
		var claim: int = _world.submit_buff_batch(PackedInt64Array([h]), 0, spec, 2)[0]
		assert(claim > 0)
		var health: float = _world.health(h)
		request.prepare(command, rng, [h], {})
		request.area(Vector3.ZERO, -1, 0)
		request.dual_curses(1.25, 1.0)
		request.resume(0, true, 0, 32)
		assert(_world.resolve_span(request, result) == 1)
		assert(health - _world.health(h) == (100 if spec == 5 else 125))
	_world.set_view(h, true)
	request.prepare(command, rng, [h], {})
	request.area(Vector3.ZERO, -1, 0)
	request.dual_curses(1.25, 1.0)
	request.resume(0, true, 0, 32)
	assert(_world.resolve_span(request, result) == 0 and result.blocked == h)
	var flags: Dictionary = load("res://System/combat/view_observation.gd").bind()
	var mode: int = flags.SPAN_VIEWS | flags.SPAN_PRESENT | flags.SPAN_CURSE
	var view_node := Node.new()
	view_node.add_user_signal(&"health_changed")
	view_node.add_user_signal(&"hud_state_changed")
	root.add_child(view_node)
	var view_id := view_node.get_instance_id()
	_world.bind_observers(h, view_id, 0, false, false)
	assert(not _world.observe_view(request, h, 909, view_id, 0, false, false))
	assert(_world.bind_view_inputs(h, 909, view_id, [], {}, {}))
	for mask in [flags.OBS_SIGNAL, 0, -1]:
		request.prepare(command, rng, [h], {})
		request.area(Vector3.ZERO, -1, 0)
		request.dual_curses(1.25, 1.0)
		request.resume(0, true, h, mode)
		if mask >= 0:
			assert(_world.observe_view(request, h, 909, view_id, mask, true, false) == (mask == 0))
		assert(_world.resolve_span(request, result) == int(mask == 0))
		assert(_world.resolve_span(request, result) == 0)
	for bit in [flags.OBS_TEMP_SHIELD, flags.OBS_DAMAGE_CB, flags.OBS_LEGACY_EVASION, flags.OBS_SIGNAL,
			flags.OBS_HIT_TRAITS, flags.OBS_RULE_OWNER, flags.OBS_META_IMMUNE]:
		_world.set_observer(h, bit, true)
		request.prepare(command, rng, [h], {})
		request.area(Vector3.ZERO, -1, 0)
		request.dual_curses(1.25, 1.0)
		request.resume(0, true, 0, mode)
		assert(_world.resolve_span(request, result) == 0)
		_world.set_observer(h, bit, false)
	_world.set_observed_status(h, false, true, false)
	for repeat in 2:
		var view_hp: float = _world.health(h)
		request.prepare(command, rng, [h], {})
		request.area(Vector3.ZERO, -1, 0)
		request.dual_curses(1.25, 1.0)
		request.resume(0, true, h, mode)
		assert(_world.observe_view(request, h, 909, view_id, 0, true, false))
		assert(_world.resolve_span(request, result) == 1 and view_hp - _world.health(h) == 125)
	_world.set_view(h, false)
	_world.set_view(h, true)
	request.prepare(command, rng, [h], {})
	request.area(Vector3.ZERO, -1, 0)
	request.dual_curses(1.25, 1.0)
	request.resume(0, true, 0, mode)
	assert(_world.resolve_span(request, result) == 0)
	var previous: float = _world.health(h)
	request.prepare(command, rng, [h], {})
	request.area(Vector3.ZERO, -1, h)
	request.dual_curses(1.25, 1.0)
	request.resume(0, true, 0, 32)
	assert(_world.resolve_span(request, result) == 1 and _world.health(h) == previous)
	request.prepare(command, rng, [h], {})
	request.area(Vector3.ZERO, -1, 0)
	request.dual_curses(1.25, 1.0)
	request.resume(0, true, h, mode)
	var next_node := Node.new()
	next_node.add_user_signal(&"health_changed")
	next_node.add_user_signal(&"hud_state_changed")
	root.add_child(next_node)
	var next_id := next_node.get_instance_id()
	_world.bind_observers(h, next_id, 0, false, false)
	assert(_world.bind_view_inputs(h, 909, next_id, [], {}, {}))
	assert(not _world.observe_view(request, h, 908, next_id, 0, false, false))
	assert(not _world.observe_view(request, h, 909, view_id, 0, false, false))
	assert(_world.observe_view(request, h, 909, next_id, 0, false, false))
	_world.set_view(h, false)
	_world.set_view(h, true)
	_world.bind_observers(h, next_id, 0, false, false)
	assert(_world.bind_view_inputs(h, 909, next_id, [], {}, {}))
	assert(_world.resolve_span(request, result) == 0 and _world.health(h) == previous)
	assert(_world.observe_view(request, h, 909, next_id, 0, false, false))
	assert(_world.resolve_span(request, result) == 1 and _world.health(h) == previous - 100)
	_world.set_view(h, false)
	view_node.free()
	next_node.free()
	# Magic breaks the shell, pure ignores it. A borrowed second row
	# must remain untouched until the caller has drained the first packet.
	var armored: int = _world.spawn_resolved(2, 1, _rows[1], 4, 0, 0, 0, 0)
	command.category = 2
	_world.set_view(h, true)
	var held: float = _world.health(h)
	request.prepare(command, rng, [armored,h], {})
	request.area(Vector3.ZERO, 50, 0)
	request.resume(0, true, 0, 16 | 4 | 1)
	assert(_world.resolve_span(request, result) == 1)
	assert(result.blocked == h and _world.health(h) == held and visual.size() == 1 and visual.flags(0) == 5)
	_world.set_view(h, false)
	command.category = 3
	request.prepare(command, rng, [h], {})
	request.area(Vector3.ZERO, 50, 0)
	request.resume(0, true, 0, 16)
	assert(_world.resolve_span(request, result) == 1)
	assert(visual.size() == 0 and _world.health(h) == held - 100)


func _record(handle: int, seq: int, hp: float, shell: float, shield: float, critical: bool,
		broken: bool, killed: bool, outcome: int) -> void:
	_events.append([handle, hp, shell, shield, critical, broken, killed, outcome, _battle.combat_rng.state, seq])


func _compare(i: int) -> void:
	var handles := PackedInt64Array()
	var expected := []
	var start: int = _battle.combat_rng.state
	var modify := i % 5 != 1
	var dealt := 0
	for d in _rows.size():
		var row := _rows[d]
		var evade := 0.15 if d % 2 else 0.0
		var h: int = _world.spawn_resolved(d + 1, 1, row, row[2], evade, 0, 0, 0)
		assert(h > 0)
		handles.append(h)
		var mask_id := (d+i) % 8
		var mask := 0
		if mask_id < 4:
			mask = [1,2,4,32][mask_id]
			assert(_world.submit_buff_batch(PackedInt64Array([h]), 0, mask_id+1, 2)[0] > 0)
		var target = _unit_class.new()
		target.clazz = _enemy_class.new()
		target.clazz.population_weight = int(row[15])
		target.player_group = 1
		target.max_health = row[0]
		target.health = row[0]
		target.armor_amount = row[3]
		target.magic_resistance = row[4]
		target.armor_shell_remaining = row[5]
		target.shield_remaining = row[6]
		target.crit_chance_resist = row[10]
		target.crit_damage_reduction = row[11]
		target.max_hit_hp_ratio = row[13]
		target.defense_element_type = d
		target.use_layered_defense = bool(row[16])
		target.evasion_chance = evade
		target._control_block_mask = mask
		assert(not target.has_method("can_move"))
		var report = _resolver.resolve(_make_context(i, target), modify, true)
		var outcome := 0
		if report.missed:
			outcome = 1
		elif report.immune:
			outcome = 2
		elif report.health_damage + report.shell_damage + report.shield_damage <= 0.0:
			outcome = 3
		else:
			dealt += 1
		expected.append([h, report.health_damage, report.shell_damage, report.shield_damage,
			report.critical, report.shell_broken, report.killed, outcome, _battle.combat_rng.state])
		target.free()
	_battle.combat_rng.state = start
	_events.clear()
	var result: int = _compiler.submit(_world, handles, _make_context(i, null), _battle, _record, modify)
	assert(result == dealt and _events.size() == expected.size(), str([i, result, _compiler.rejected, dealt, _events.size()]))
	for k in expected.size():
		var actual: Array = _events[k].slice(0, 9)
		if actual != expected[k]:
			_differences += 1
			print("M4_NATIVE_DAMAGE_DIFF ", [i, k, actual, expected[k]])
		assert(_events[k][9] == i * _rows.size() + k + 1)
		_outcomes[actual[7]] += 1
		_kills += int(actual[6])
	_cases += 1
