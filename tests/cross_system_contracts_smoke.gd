extends SceneTree


class FlagEffect extends EffectDefinition:
	var flag: Array = [false]

	func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
		return _FlagRuntime.new(flag)

	class _FlagRuntime extends EffectRuntime:
		var _flag: Array

		func _init(p_flag: Array) -> void:
			_flag = p_flag

		func start(_ctx: ExecutionContext) -> void:
			_flag[0] = true


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var failures: Array[String] = []
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	var ctx = level.combat_context
	var player = main.player_controller

	# =========================================================================
	# Chain A: Equipment triggers SpawnZone -> Zone damage inherits lineage ->
	#          Zone kill triggers global on_unit_killed bounty rule + ownership
	# =========================================================================
	var tower_def = level.builder.skill_map["prototype_repeater"].skill_meta_res.building_res
	var tower = main.unit_system.create_unit(tower_def, 0)
	level.turret_manager.add_child(tower)
	tower.global_position = Vector3.ZERO
	ctx.register_unit(tower)

	# 1. Global kill bounty rule (+25 feathers on_unit_killed)
	var kill_rule := TriggerRuleDefinition.new()
	kill_rule.rule_id = &"chain_a_kill_bounty"
	kill_rule.event_name = &"on_unit_killed"
	kill_rule.scope = TriggerRuleDefinition.RuleScope.GLOBAL
	kill_rule.ignore_secondary_events = false
	var bounty_eff := ModifyResourceEffect.new()
	bounty_eff.feathers_delta = 25
	kill_rule.effects = [bounty_eff]
	var recorded_kill_payloads: Array = []
	var kill_lease: Variant = ctx.rules.register_rule(kill_rule, null, "", func(p: CombatEventPayload) -> void:
		recorded_kill_payloads.append(p)
	)

	# 2. Equipment item that spawns a WORLD ice/damage zone on_damage_dealt
	var zone_dmg := DamageEffect.new()
	zone_dmg.flat_bonus = 500.0
	zone_dmg.is_secondary = true
	var world_zone_eff := SpawnZoneEffect.new()
	world_zone_eff.duration = 2.0
	world_zone_eff.radius = 5.0
	world_zone_eff.period = 0.2
	world_zone_eff.ownership = CombatTypes.OwnershipMode.WORLD
	world_zone_eff.periodic_effects = [zone_dmg]

	var source_bound_zone_eff := SpawnZoneEffect.new()
	source_bound_zone_eff.duration = 2.0
	source_bound_zone_eff.radius = 5.0
	source_bound_zone_eff.period = 0.5
	source_bound_zone_eff.ownership = CombatTypes.OwnershipMode.SOURCE_BOUND

	var eq_rule := TriggerRuleDefinition.new()
	eq_rule.rule_id = &"chain_a_equip_zone"
	eq_rule.event_name = &"on_shell_broken"
	eq_rule.scope = TriggerRuleDefinition.RuleScope.UNIT
	eq_rule.effects = [world_zone_eff, source_bound_zone_eff]

	var eq_bundle := ModifierBundle.new()
	eq_bundle.bundle_id = &"chain_a_frost_orb"
	eq_bundle.trigger_rules = [eq_rule]
	var eq_item_res: Variant = load("res://System/item_system/domain/item_resource.gd").new()
	eq_item_res.code = "chain_a_frost_orb"
	eq_item_res.title = "霜域宝珠"
	eq_item_res.modifier_bundle = eq_bundle
	var granted_item = main.item_system.grant_item(tower, eq_item_res)
	if granted_item == null:
		failures.append("chain_a_grant_item_failed")

	var enemy_def = load("res://Unit/enemy/resources/prototype_shell_guard.tres")
	var enemy = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(enemy)
	enemy.set_physics_process(false)
	enemy.global_position = Vector3(2.0, 0.0, 0.0)
	enemy.armor_shell_remaining = 5.0

	var money_before: int = player.money
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
	var first_hit = dmg_ctx_cls.new(tower, enemy, 10.0)
	first_hit.attack_uid = "chain_a_root_1"
	resolver.resolve(first_hit)
	# Advance rules -> spawns zones; advance ticker -> zone periodic damage kills enemy -> triggers kill rule
	ctx.triggers.advance()
	main.skill_system.combat_ticker.advance(0.25)
	ctx.triggers.advance()
	if enemy.is_alive():
		failures.append("chain_a_zone_did_not_kill_enemy")
	if player.money < money_before + 25:
		failures.append("chain_a_kill_bounty_not_awarded: before=%d after=%d" % [money_before, player.money])
	if recorded_kill_payloads.is_empty():
		failures.append("chain_a_no_kill_payload_recorded")
	else:
		var kp: CombatEventPayload = recorded_kill_payloads[0]
		if kp.root_id != "chain_a_root_1" or kp.depth < 2:
			failures.append("chain_a_lineage_broken: root=%s depth=%d" % [kp.root_id, kp.depth])

	# Verify WORLD vs SOURCE_BOUND ownership when source tower dies/is sold
	var zones_before: int = main.skill_system.combat_ticker._zones.size()
	tower.do_logical_death("sold")
	main.skill_system.combat_ticker.advance(0.05)
	var zones_after: int = main.skill_system.combat_ticker._zones.size()
	if zones_before < 2 or zones_after != 1:
		failures.append("chain_a_ownership_failed: before=%d after=%d" % [zones_before, zones_after])
	ctx.rules.release(kill_lease)
	if is_instance_valid(enemy):
		enemy.queue_free()

	# =========================================================================
	# Chain B: Targeted card buff + granted skill + item -> Tower Upgrade
	# =========================================================================
	var up_tower = main.unit_system.create_unit(tower_def, 0)
	level.turret_manager.add_child(up_tower)
	up_tower.global_position = Vector3(6.0, 0.0, 0.0)
	ctx.register_unit(up_tower)
	var base_mult: float = up_tower.damage_dealt_mult

	var amp_card: TacticalCardDefinition = null
	for c in ctx.draft.pool:
		if c.card_id == &"sandbox_unit_amplify":
			amp_card = c
			break
	if amp_card == null:
		failures.append("chain_b_missing_amp_card")
	else:
		ctx.draft.current_offer.assign([amp_card])
		if not ctx.draft.apply_card(amp_card, ctx, up_tower):
			failures.append("chain_b_apply_target_card_failed")
		if not is_equal_approx(up_tower.damage_dealt_mult, base_mult * 1.3):
			failures.append("chain_b_amp_not_applied_before_upgrade")

	var shared_skill_count_before: int = tower_def.skill_metas.size()
	var extra_skill_meta: Variant = load("res://System/skill_system/resources/damage/ice_strom.tres")
	if extra_skill_meta != null:
		main.skill_system.grant_skill(up_tower, extra_skill_meta)

	# Grant a real upgrade skill and run UpgradeTowerEffect end-to-end via AbilityRunner
	var up_eff: EffectDefinition = load("res://System/combat/effects/upgrade_tower_effect.gd").new()
	var up_phase := PhaseDefinition.new()
	up_phase.phase_id = &"upgrading"
	up_phase.sustained = [up_eff]
	up_phase.max_duration = 0.2
	up_phase.timeout_target = &"end"
	var up_ab := AbilityDefinition.new()
	up_ab.ability_id = &"test_real_upgrade"
	up_ab.entry_phase = &"upgrading"
	up_ab.phases = [up_phase]
	var skill_meta_cls: Variant = load("res://System/skill_system/domain/SkillMetaResource.gd")
	var up_skill_meta: Variant = skill_meta_cls.new()
	up_skill_meta.code = "test_upgrade_tower"
	up_skill_meta.building_res = tower_def
	up_skill_meta.building_level_up_time = 0.1
	up_skill_meta.effect_type = skill_meta_cls.SKILL_EFFECT_TYPE.BUILDING
	up_skill_meta.ability_definition = up_ab
	var up_skill: Variant = main.skill_system.grant_skill(up_tower, up_skill_meta)
	if tower_def.skill_metas.size() != shared_skill_count_before:
		failures.append("chain_b_grant_skill_polluted_shared_tower_def: before=%d after=%d" % [shared_skill_count_before, tower_def.skill_metas.size()])
	var up_compiled := CombatCompiler.compile(up_ab)
	var before_ids: Dictionary = {}
	for child in level.turret_manager.get_children():
		before_ids[child.get_instance_id()] = true
	main.skill_system.combat_ticker.spawn_runner(
		up_compiled["plan"], level.combat_context.session_id, up_tower, up_tower, up_tower.global_position,
		main.skill_system.presentation_port, main.buff_system.buff_service, main.buff_system.control_service,
		Callable(), {"skill": up_skill}
	)
	main.skill_system.combat_ticker.advance(0.15)
	var upgraded: Object = null
	for child in level.turret_manager.get_children():
		if not before_ids.has(child.get_instance_id()) and is_instance_valid(child):
			upgraded = child
			break
	if not is_instance_valid(upgraded):
		failures.append("chain_b_real_upgrade_did_not_spawn_new_tower")
	else:
		if not is_equal_approx(upgraded.damage_dealt_mult, base_mult * 1.3):
			failures.append("chain_b_target_card_not_inherited: got=%s expected=%s" % [str(upgraded.damage_dealt_mult), str(base_mult * 1.3)])
		if not upgraded.skill_map.has("ice_strom"):
			failures.append("chain_b_extra_granted_skill_not_inherited")
	if not is_equal_approx(up_tower.damage_dealt_mult, base_mult):
		failures.append("chain_b_old_tower_lease_not_released: got=%s" % str(up_tower.damage_dealt_mult))

	# =========================================================================
	# Contract 2: on_exit vs on_cancel separation (both explicit cancel() AND timeout_target=&"cancel")
	# =========================================================================
	var exit_eff := FlagEffect.new()
	var cancel_eff := FlagEffect.new()
	var p1 := PhaseDefinition.new()
	p1.phase_id = &"prep"
	p1.max_duration = 1.0
	p1.timeout_target = &"end"
	p1.on_exit = [exit_eff]
	p1.on_cancel = [cancel_eff]
	var ab_cancel := AbilityDefinition.new()
	ab_cancel.ability_id = &"test_on_cancel_sep"
	ab_cancel.entry_phase = &"prep"
	ab_cancel.phases = [p1]
	var c_res := CombatCompiler.compile(ab_cancel)
	var r_cancel: Variant = main.skill_system.combat_ticker.spawn_runner(
		c_res["plan"], level.combat_context.session_id, upgraded if is_instance_valid(upgraded) else up_tower, upgraded if is_instance_valid(upgraded) else up_tower
	)
	r_cancel.cancel(&"interrupted")
	if bool(exit_eff.flag[0]) or not bool(cancel_eff.flag[0]):
		failures.append("contract2_on_cancel_separation_failed: exit=%s cancel=%s" % [str(exit_eff.flag[0]), str(cancel_eff.flag[0])])

	# Resource-driven timeout_target = &"cancel" must ALSO execute on_cancel and NOT on_exit
	var res_exit_eff := FlagEffect.new()
	var res_cancel_eff := FlagEffect.new()
	var p_timeout_cancel := PhaseDefinition.new()
	p_timeout_cancel.phase_id = &"aiming"
	p_timeout_cancel.max_duration = 0.1
	p_timeout_cancel.timeout_target = &"cancel"
	p_timeout_cancel.on_exit = [res_exit_eff]
	p_timeout_cancel.on_cancel = [res_cancel_eff]
	var ab_res_cancel := AbilityDefinition.new()
	ab_res_cancel.ability_id = &"test_resource_cancel_target"
	ab_res_cancel.entry_phase = &"aiming"
	ab_res_cancel.phases = [p_timeout_cancel]
	var rc_res := CombatCompiler.compile(ab_res_cancel)
	main.skill_system.combat_ticker.spawn_runner(
		rc_res["plan"], level.combat_context.session_id, upgraded if is_instance_valid(upgraded) else up_tower, upgraded if is_instance_valid(upgraded) else up_tower
	)
	main.skill_system.combat_ticker.advance(0.15)
	if bool(res_exit_eff.flag[0]) or not bool(res_cancel_eff.flag[0]):
		failures.append("contract2_resource_cancel_target_ran_on_exit: exit=%s cancel=%s" % [str(res_exit_eff.flag[0]), str(res_cancel_eff.flag[0])])

	# Deferred-cost bypass path must fail CombatCompiler.validate()
	var p_free_entry := PhaseDefinition.new()
	p_free_entry.phase_id = &"entry"
	p_free_entry.max_duration = 0.2
	p_free_entry.timeout_target = &"end"
	var p_paid := PhaseDefinition.new()
	p_paid.phase_id = &"paid"
	p_paid.max_duration = 0.2
	p_paid.timeout_target = &"end"
	p_paid.commits_cost = true
	var bypass_ab := AbilityDefinition.new()
	bypass_ab.ability_id = &"test_bypass_cost"
	bypass_ab.charge_on_accept = false
	bypass_ab.entry_phase = &"entry"
	bypass_ab.phases = [p_free_entry, p_paid]
	if CombatCompiler.validate(bypass_ab).is_ok():
		failures.append("contract4_deferred_cost_bypass_not_caught")

	# =========================================================================
	# Contract 4: ContentValidator scan across full content roots (System, Unit, Levels)
	# =========================================================================
	var validator_cls: Variant = load("res://System/combat/content_validator.gd")
	var scan_diag: Variant = validator_cls.scan_project(["res://System", "res://Unit", "res://Levels"])
	if not scan_diag.is_ok():
		failures.append("content_validator_errors: " + str(scan_diag.errors))

	await process_frame
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	await process_frame

	if failures.is_empty():
		print("CROSS_SYSTEM_CONTRACTS_OK")
		quit(0)
	else:
		for f in failures:
			push_error("FAIL: " + f)
		quit(1)
