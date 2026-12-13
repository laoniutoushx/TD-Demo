extends SceneTree

class FakeUnit extends Node3D:
	var player_group: int = 0
	var player_owner_idx: int = 0
	var base_move_speed: float = 10.0
	var move_speed: float = 10.0
	var alive: bool = true
	var tags: Array[StringName] = []

	func is_alive() -> bool:
		return alive


class SustainedProbeEffect extends EffectDefinition:
	var duration: float = 0.5
	var ticks: Array = [0]
	var disposed_flag: Array = [false]

	func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
		return _ProbeRuntime.new(ticks, disposed_flag)

	class _ProbeRuntime extends EffectRuntime:
		var _ticks: Array
		var _disposed_flag: Array

		func _init(p_ticks: Array, p_disposed_flag: Array) -> void:
			_ticks = p_ticks
			_disposed_flag = p_disposed_flag

		func is_sustained() -> bool:
			return true

		func advance(_delta: float) -> void:
			_ticks[0] = int(_ticks[0]) + 1

		func dispose() -> void:
			super.dispose()
			_disposed_flag[0] = true


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var failures: Array[String] = []

	# 1. PresentationPort audio & default ON_STOP rule cue stays active until advance (#1, #3, #17, #18)
	var port := PresentationPort.new()
	var default_cue := PresentationDefinition.new()
	default_cue.cue_id = &"test_default_on_stop_cue"
	default_cue.audio = AudioStreamWAV.new()
	var u1 := FakeUnit.new()
	root.add_child(u1)

	var rules: Object = load("res://System/combat/rule_service.gd").new()
	rules.presentation_port = port
	var queue := preload("res://System/combat/battle_trigger_queue.gd").new()
	var rule_def := TriggerRuleDefinition.new()
	rule_def.rule_id = &"shared_rule_name"
	rule_def.event_name = &"on_hit"
	rule_def.scope = TriggerRuleDefinition.RuleScope.GLOBAL
	rule_def.cues = [default_cue]
	var probe_eff := SustainedProbeEffect.new()
	rule_def.effects = [probe_eff]
	var fire_count := [0]
	var cb := func(_p: CombatEventPayload) -> void:
		fire_count[0] = int(fire_count[0]) + 1
	var second_cue := default_cue.duplicate() as PresentationDefinition
	# Use distinct streams so the cue-lifetime test does not trigger voice throttling.
	second_cue.audio = AudioStreamWAV.new()
	var second_rule := rule_def.duplicate() as TriggerRuleDefinition
	second_rule.cues = [second_cue]
	var _l1: CombatTypes.Lease = rules.register_rule(rule_def, u1, "", cb)
	var _l2: CombatTypes.Lease = rules.register_rule(second_rule, u1, "", cb)
	var payload := CombatEventPayload.create(&"on_hit", "root_1", u1, u1)
	var enqueued: int = rules.dispatch(payload, queue)
	queue.advance()
	if enqueued != 2 or int(fire_count[0]) != 2:
		failures.append("rule_budget_isolation_failed: enqueued=%d fires=%d" % [enqueued, int(fire_count[0])])
	if port._handles.size() != 2:
		failures.append("rule_default_cue_stopped_immediately: handles=%d" % port._handles.size())
	if bool(probe_eff.disposed_flag[0]):
		failures.append("rule_sustained_effect_disposed_immediately")
	rules.advance(0.25)
	if int(probe_eff.ticks[0]) < 2:
		failures.append("rule_sustained_effect_did_not_advance: ticks=%d" % int(probe_eff.ticks[0]))
	rules.advance(1.5)
	if not port._handles.is_empty():
		failures.append("rule_default_cue_not_cleaned_after_timeout: handles=%d" % port._handles.size())
	if not bool(probe_eff.disposed_flag[0]):
		failures.append("rule_sustained_effect_not_disposed_after_duration")

	# 2. Deferred payment at release phase & pre-start interrupt completed hook (#5)
	var attr_svc := AttributeService.new()
	var ctrl_svc := ControlService.new()
	var buff_svc := BuffService.new(attr_svc, ctrl_svc)
	var ticker := CombatTicker.new()

	var p_windup := PhaseDefinition.new()
	p_windup.phase_id = &"windup"
	p_windup.max_duration = 0.2
	p_windup.timeout_target = &"release"
	var p_release := PhaseDefinition.new()
	p_release.phase_id = &"release"
	p_release.max_duration = 0.1
	p_release.timeout_target = &"end"
	p_release.on_enter = [SustainedProbeEffect.new()]
	var deferred_ab := AbilityDefinition.new()
	deferred_ab.ability_id = &"test_deferred_pay"
	deferred_ab.charge_on_accept = false
	deferred_ab.refund_on_interrupt = true
	deferred_ab.entry_phase = &"windup"
	deferred_ab.phases = [p_windup, p_release]
	var compiled := CombatCompiler.compile(deferred_ab)
	var pay_calls := [0]
	var runner := ticker.spawn_runner(
		compiled["plan"], 1, u1, u1, Vector3.ZERO, port, buff_svc, ctrl_svc,
		Callable(), {}, Callable(), func() -> bool:
			pay_calls[0] = int(pay_calls[0]) + 1
			return true
	)
	if int(pay_calls[0]) != 0:
		failures.append("deferred_cost_charged_during_windup")
	ticker.advance(0.25)
	if int(pay_calls[0]) != 1:
		failures.append("deferred_cost_not_charged_at_release: calls=%d" % int(pay_calls[0]))

	# Explicit PhaseDefinition.commits_cost overrides heuristics even if custom prep phase has effects (#5)
	var p_gather := PhaseDefinition.new()
	p_gather.phase_id = &"gather_energy"
	p_gather.max_duration = 0.2
	p_gather.timeout_target = &"unleash"
	p_gather.on_enter = [SustainedProbeEffect.new()]
	p_gather.commits_cost = false
	var p_unleash := PhaseDefinition.new()
	p_unleash.phase_id = &"unleash"
	p_unleash.max_duration = 0.1
	p_unleash.timeout_target = &"end"
	p_unleash.commits_cost = true
	var explicit_ab := AbilityDefinition.new()
	explicit_ab.ability_id = &"test_explicit_commit"
	explicit_ab.charge_on_accept = false
	explicit_ab.entry_phase = &"gather_energy"
	explicit_ab.phases = [p_gather, p_unleash]
	var explicit_compiled := CombatCompiler.compile(explicit_ab)
	var explicit_pay := [0]
	ticker.spawn_runner(
		explicit_compiled["plan"], 1, u1, u1, Vector3.ZERO, port, buff_svc, ctrl_svc,
		Callable(), {}, Callable(), func() -> bool:
			explicit_pay[0] = int(explicit_pay[0]) + 1
			return true
	)
	if int(explicit_pay[0]) != 0:
		failures.append("explicit_commit_charged_early_in_custom_phase")
	ticker.advance(0.25)
	if int(explicit_pay[0]) != 1:
		failures.append("explicit_commit_not_charged_at_marked_phase: calls=%d" % int(explicit_pay[0]))

	# Synchronous interrupt inside runner.start() must still invoke on_completed callback
	var lock_lease := ctrl_svc.acquire(u1, &"CanCast")
	var sync_reasons: Array[StringName] = []
	ticker.spawn_runner(
		compiled["plan"], 1, u1, u1, Vector3.ZERO, port, buff_svc, ctrl_svc,
		Callable(), {}, func(reason: StringName) -> void: sync_reasons.append(reason)
	)
	ctrl_svc.release(lock_lease)
	if sync_reasons.size() != 1 or sync_reasons[0] != &"interrupted":
		failures.append("sync_interrupt_missed_on_completed: %s" % str(sync_reasons))

	# 3. Production .tres resources wired to explicit BuffDefinition (#10)
	var ice_ab := load("res://System/skill_system/resources/damage/ice_strom_ability.tres") as AbilityDefinition
	var hammer_ab := load("res://System/skill_system/resources/damage/storm_hammer_ability.tres") as AbilityDefinition
	var ff_ab := load("res://System/skill_system/resources/effect/force_field_ability.tres") as AbilityDefinition
	if ice_ab == null or ice_ab.phases.is_empty() or ice_ab.phases[0].sustained.is_empty():
		failures.append("ice_strom_ability_load_failed")
	else:
		var ice_eff := ice_ab.phases[0].sustained[0]
		if ice_eff.get(&"impact_buff") == null or bool(ice_eff.get(&"apply_slow_from_skill")):
			failures.append("ice_strom_still_using_legacy_buff_map")
	if hammer_ab == null or hammer_ab.phases.size() < 2 or hammer_ab.phases[1].on_enter[0].get(&"stun_buff") == null:
		failures.append("storm_hammer_missing_explicit_stun_buff")
	if ff_ab == null or ff_ab.phases.is_empty() or ff_ab.phases[0].on_enter[0].get(&"shield_buff") == null:
		failures.append("force_field_missing_explicit_shield_buff")

	# 4. BuffService cross-source REFRESH, validation & sustained periodic effect (#11, #12, #18)
	var invalid_buff := BuffDefinition.new()
	invalid_buff.buff_id = &""
	if buff_svc.acquire(invalid_buff, u1, u1).is_valid():
		failures.append("buff_validate_empty_id_failed")

	var b1 := BuffDefinition.new()
	b1.buff_id = &"refresh_test"
	b1.group_id = &"refresh_grp"
	b1.lifetime_mode = CombatTypes.LifetimeMode.TIMED
	b1.duration = 2.0
	b1.stacking = CombatTypes.StackingPolicy.REFRESH
	var m1 := AttributeModifierDef.new()
	m1.attribute = &"move_speed"
	m1.op = CombatTypes.ModOp.FLAT_ADD
	m1.value = -2.0
	b1.modifiers = [m1]

	var b2 := BuffDefinition.new()
	b2.buff_id = &"refresh_test"
	b2.group_id = &"refresh_grp"
	b2.lifetime_mode = CombatTypes.LifetimeMode.TIMED
	b2.duration = 5.0
	b2.stacking = CombatTypes.StackingPolicy.REFRESH
	var m2 := AttributeModifierDef.new()
	m2.attribute = &"move_speed"
	m2.op = CombatTypes.ModOp.FLAT_ADD
	m2.value = -4.0
	b2.modifiers = [m2]

	var src_a := FakeUnit.new()
	var src_b := FakeUnit.new()
	root.add_child(src_a)
	root.add_child(src_b)
	buff_svc.acquire(b1, src_a, u1, {"caster": "A"})
	buff_svc.acquire(b2, src_b, u1, {"caster": "B"})
	var snap := buff_svc.get_group_snapshot(u1, &"refresh_grp")
	if not is_equal_approx(u1.move_speed, 6.0) or snap.get("definition") != b2:
		failures.append("buff_cross_source_refresh_failed: speed=%s" % str(u1.move_speed))

	var conflict_buff := BuffDefinition.new()
	conflict_buff.buff_id = &"conflict_test"
	conflict_buff.group_id = &"refresh_grp"
	conflict_buff.stacking = CombatTypes.StackingPolicy.STACK
	if buff_svc.acquire(conflict_buff, src_a, u1).is_valid():
		failures.append("buff_conflicting_stacking_not_rejected")

	var periodic_probe := SustainedProbeEffect.new()
	var pb := BuffDefinition.new()
	pb.buff_id = &"periodic_sustained_test"
	pb.lifetime_mode = CombatTypes.LifetimeMode.TIMED
	pb.duration = 2.0
	pb.period = 0.3
	pb.periodic_effects = [periodic_probe]
	buff_svc.acquire(pb, src_a, u1)
	buff_svc.advance(0.35)
	if bool(periodic_probe.disposed_flag[0]):
		failures.append("buff_periodic_sustained_disposed_immediately")
	buff_svc.advance(0.2)
	if int(periodic_probe.ticks[0]) < 1:
		failures.append("buff_periodic_sustained_did_not_advance")

	# 5. TargetSelector max_targets & team filter (#13)
	var sel := TargetSelector.new()
	sel.team = CombatTypes.TeamFilter.ENEMY
	sel.max_targets = 2
	var e1 := FakeUnit.new()
	e1.player_owner_idx = 1
	var e2 := FakeUnit.new()
	e2.player_owner_idx = 1
	var e3 := FakeUnit.new()
	e3.player_owner_idx = 1
	var ally := FakeUnit.new()
	ally.player_owner_idx = 0
	var picked := sel.select(u1, [ally, e1, e2, e3])
	if picked.size() != 2 or ally in picked:
		failures.append("target_selector_failed: size=%d" % picked.size())

	# 6. SpawnZoneEffect enter/exit with period == 0.0 AND sustained periodic sub-effect (#14, #18)
	var zone_def := SpawnZoneEffect.new()
	zone_def.duration = 2.0
	zone_def.radius = 3.0
	zone_def.period = 0.0
	var zone_enemy := FakeUnit.new()
	zone_enemy.player_group = 1
	zone_enemy.add_to_group("enemy")
	root.add_child(zone_enemy)
	zone_enemy.global_position = Vector3.ZERO
	var active_zone := SpawnZoneEffect._ActiveZone.new(zone_def, u1, Vector3.ZERO, {})
	active_zone.advance(0.05)
	if not active_zone._occupants.has(zone_enemy.get_instance_id()):
		failures.append("spawn_zone_zero_period_missed_enter")
	zone_enemy.global_position = Vector3(20.0, 0.0, 0.0)
	active_zone.advance(0.05)
	if active_zone._occupants.has(zone_enemy.get_instance_id()):
		failures.append("spawn_zone_zero_period_missed_exit")

	var zone_sustained_probe := SustainedProbeEffect.new()
	var z2_def := SpawnZoneEffect.new()
	z2_def.duration = 2.0
	z2_def.radius = 3.0
	z2_def.period = 0.2
	z2_def.periodic_effects = [zone_sustained_probe]
	zone_enemy.global_position = Vector3.ZERO
	var z2 := SpawnZoneEffect._ActiveZone.new(z2_def, u1, Vector3.ZERO, {})
	z2.advance(0.25)
	if bool(zone_sustained_probe.disposed_flag[0]):
		failures.append("zone_periodic_sustained_disposed_immediately")
	z2.advance(0.2)
	if int(zone_sustained_probe.ticks[0]) < 1:
		failures.append("zone_periodic_sustained_did_not_advance")
	z2.cancel(&"test_end")
	if not bool(zone_sustained_probe.disposed_flag[0]):
		failures.append("zone_periodic_sustained_not_disposed_on_cancel")

	for n in [u1, src_a, src_b, e1, e2, e3, ally, zone_enemy]:
		n.free()

	if failures.is_empty():
		print("COMBAT_GAPS_REACCEPTANCE_OK")
		quit(0)
	else:
		for f in failures:
			push_error("FAIL: " + f)
		quit(1)
