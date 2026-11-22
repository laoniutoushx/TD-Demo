extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var attr_svc := AttributeService.new()
	var ctrl_svc := ControlService.new()
	var battle_ctx = load("res://System/combat/battle_context.gd").new(1, 42, attr_svc, ctrl_svc)
	var base_unit_cls = load("res://Scripts/base/BaseUnit.gd")
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")

	# 1. Verify attack_rate <-> attack_speed unification & clamp bounds
	var tower = base_unit_cls.new()
	tower.player_group = 0
	tower.attack_speed = 0.45
	tower.base_attack_value = 20.0
	tower.attack_value = 20.0
	tower.synergy_tags.assign([&"rapid"])
	var orig_interval: float = tower.attack_speed
	var gear = load("res://System/combat/prototype_repeater_gear.tres") as AttributeModifierDef
	var gear_lease := attr_svc.acquire_modifier(tower, gear.attribute, gear.op, gear.value)
	var passed: bool = is_equal_approx(tower.attack_speed, orig_interval * 0.8)
	# Clamp check: extreme +1000% attack_rate clamps at 8.0
	var extreme_lease := attr_svc.acquire_modifier(tower, &"attack_rate", CombatTypes.ModOp.PERCENT_ADD, 10.0)
	passed = passed and is_equal_approx(tower.attack_rate, 8.0)
	attr_svc.release(extreme_lease)
	attr_svc.release(gear_lease)
	passed = passed and is_equal_approx(tower.attack_speed, orig_interval)

	# 2. Verify 4-multiplier DamageResolver (dealt_mult x taken_mult x shell_mult + crit + evasion)
	var enemy = base_unit_cls.new()
	enemy.player_group = 1
	enemy.max_health = 200.0
	enemy.health = 200.0
	enemy.use_layered_defense = true
	enemy.armor_shell_remaining = 40.0
	enemy.shield_remaining = 10.0
	var dealt_l := attr_svc.acquire_modifier(tower, &"damage_dealt_mult", CombatTypes.ModOp.PERCENT_ADD, 0.25) # 1.25x
	var taken_l := attr_svc.acquire_modifier(enemy, &"damage_taken_mult", CombatTypes.ModOp.PERCENT_ADD, 0.20) # 1.20x
	# Clamp check: damage_taken_mult max is 2.2
	var over_taken_l := attr_svc.acquire_modifier(enemy, &"damage_taken_mult", CombatTypes.ModOp.PERCENT_ADD, 5.0)
	passed = passed and is_equal_approx(enemy.damage_taken_mult, 2.2)
	attr_svc.release(over_taken_l)
	passed = passed and is_equal_approx(enemy.damage_taken_mult, 1.2)

	# 20 * 1.25 * 1.2 = 30 effective; with shell_mult 2.0 -> 40 shell dmg consumes 20 effective -> 10 left -> 10 shield dmg -> 0 hp dmg
	var hit = dmg_ctx_cls.new(tower, enemy, 20.0)
	hit.shell_multiplier = 2.0
	var res = resolver.resolve(hit)
	passed = passed and res.shell_broken and is_equal_approx(res.shell_damage, 40.0) \
		and is_equal_approx(res.shield_damage, 10.0) and is_equal_approx(res.health_damage, 0.0)
	attr_svc.release(dealt_l)
	attr_svc.release(taken_l)

	# 3. Verify ModifierBundle + RuleService (UNIT scope, every_n_events, cooldown, max_triggers_per_wave persisted across re-mount)
	var rule_def := TriggerRuleDefinition.new()
	rule_def.rule_id = &"test_splitter"
	rule_def.event_name = &"on_attack_fired"
	rule_def.scope = TriggerRuleDefinition.RuleScope.UNIT
	rule_def.every_n_events = 3
	rule_def.max_triggers_per_wave = 1

	var triggered_count := [0]
	var r_lease: CombatTypes.Lease = battle_ctx.rules.register_rule(rule_def, tower, "equip_inst_1", func(_p) -> void: triggered_count[0] += 1)
	for i in range(1, 7):
		battle_ctx.emit_combat_event(&"on_attack_fired", CombatEventPayload.create(&"on_attack_fired", "atk:%d" % i, tower, enemy))
		battle_ctx.advance_rules_only(0.016)
	# Should fire on 3rd hit only; 6th hit blocked by max_triggers_per_wave = 1
	passed = passed and triggered_count[0] == 1
	# Re-mount same equipment instance_key to another tower in same wave: wave count MUST persist!
	battle_ctx.rules.release(r_lease)
	var tower2 = base_unit_cls.new()
	tower2.player_group = 0
	tower2.base_attack_value = 10.0
	tower2.attack_value = 10.0
	tower2.synergy_tags.assign([&"rapid"])
	var r_lease2: CombatTypes.Lease = battle_ctx.rules.register_rule(rule_def, tower2, "equip_inst_1", func(_p) -> void: triggered_count[0] += 1)
	for i in range(7, 10):
		battle_ctx.emit_combat_event(&"on_attack_fired", CombatEventPayload.create(&"on_attack_fired", "atk:%d" % i, tower2, enemy))
		battle_ctx.advance_rules_only(0.016)
	passed = passed and triggered_count[0] == 1
	# New wave resets wave counters
	battle_ctx.on_wave_start(2)
	for i in range(10, 13):
		battle_ctx.emit_combat_event(&"on_attack_fired", CombatEventPayload.create(&"on_attack_fired", "atk:%d" % i, tower2, enemy))
		battle_ctx.advance_rules_only(0.016)
	passed = passed and triggered_count[0] == 2
	battle_ctx.rules.release(r_lease2)

	# 4. Verify SynergyService: tier activation at 2 units, auto-revoke on logical_death
	var syn_bundle := ModifierBundle.new()
	syn_bundle.bundle_id = &"syn_rapid_t1"
	var syn_mod := AttributeModifierDef.new()
	syn_mod.attribute = &"attack_value"
	syn_mod.op = CombatTypes.ModOp.PERCENT_ADD
	syn_mod.value = 0.5
	syn_bundle.stat_modifiers.assign([syn_mod])

	var syn_def := SynergyDefinition.new()
	syn_def.synergy_id = &"rapid_synergy"
	syn_def.required_tag = &"rapid"
	syn_def.count_unique_types = false
	syn_def.tiers = [{"required_count": 2, "bundle": syn_bundle}]
	battle_ctx.synergies.register_definition(syn_def)

	battle_ctx.register_unit(tower)
	passed = passed and battle_ctx.synergies.get_active_tier(&"rapid_synergy") == -1 and is_equal_approx(tower.attack_value, 20.0)
	battle_ctx.register_unit(tower2)
	passed = passed and battle_ctx.synergies.get_active_tier(&"rapid_synergy") == 0 \
		and is_equal_approx(tower.attack_value, 30.0) and is_equal_approx(tower2.attack_value, 15.0)
	# Sell/kill tower2 -> synergy revokes cleanly, tower returns to base 20.0
	tower2.do_logical_death("sold")
	passed = passed and battle_ctx.synergies.get_active_tier(&"rapid_synergy") == -1 and is_equal_approx(tower.attack_value, 20.0)

	# 5. Verify new atomic EffectDefinitions (DamageEffect anchor_hp_ratio + SplashAreaEffect)
	var splash_dmg := DamageEffect.new()
	splash_dmg.damage_multiplier = 0.0
	splash_dmg.anchor_hp_ratio = 0.5 # 0.5 * 30.0 = 15.0
	splash_dmg.apply_source_modifiers = false
	var dmg_exec := ExecutionContext.create_for_cast(1, 1, tower, enemy)
	var dmg_rt := splash_dmg.create_runtime(dmg_exec)
	var hp_before: float = enemy.health
	dmg_rt.start(dmg_exec)
	dmg_rt.dispose()
	passed = passed and is_equal_approx(enemy.health, hp_before - 15.0)

	# 6. Verify SpawnZoneEffect & PathPullEffect & ExtraAttackEffect & ModifyResourceEffect instantiate cleanly
	var zone_eff := SpawnZoneEffect.new()
	var pull_eff := PathPullEffect.new()
	var extra_eff := ExtraAttackEffect.new()
	var res_eff := ModifyResourceEffect.new()
	passed = passed and zone_eff.create_runtime(dmg_exec) != null \
		and pull_eff.create_runtime(dmg_exec) != null \
		and extra_eff.create_runtime(dmg_exec) != null \
		and res_eff.create_runtime(dmg_exec) != null

	# 7. Verify ModifierBundle.cues (presentation lease) & aura_buff (aura lease)
	var cue_def := PresentationDefinition.new()
	cue_def.cue_id = &"test_bundle_cue"
	cue_def.anim_semantic = &"cast"
	var aura_mod := AttributeModifierDef.new()
	aura_mod.attribute = &"attack_rate"
	aura_mod.op = CombatTypes.ModOp.PERCENT_ADD
	aura_mod.value = 0.2
	var aura_buff_def := BuffDefinition.new()
	aura_buff_def.buff_id = &"test_aura_buff"
	aura_buff_def.group_id = &"test_aura_buff"
	aura_buff_def.lifetime_mode = CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
	aura_buff_def.modifiers = [aura_mod]

	var bundle_with_cues := ModifierBundle.new()
	bundle_with_cues.bundle_id = &"test_cue_and_aura"
	bundle_with_cues.cues.assign([cue_def])
	bundle_with_cues.aura_buff = aura_buff_def
	bundle_with_cues.aura_radius = 5.0
	var b_scope: CombatTypes.LeaseScope = battle_ctx.apply_bundle(bundle_with_cues, tower, "cue_aura_1")
	passed = passed and b_scope.size() >= 2
	battle_ctx.advance_rules_only(0.016)
	b_scope.release_all()
	passed = passed and b_scope.size() == 0

	battle_ctx.clear()
	AreaEffectEmitter.clear_pool()
	tower.free()
	tower2.free()
	enemy.free()
	if passed:
		print("MODIFY_LAYER_OK")
	else:
		push_error("Modify layer verification failed")
	quit(0 if passed else 1)
