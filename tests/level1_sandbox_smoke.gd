extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame

	# Run in standard Level1 (proving BattleContext + Modify Layer work outside prototype mode too)
	var level = main.level_controller.next_level("level1")
	if level == null or level.combat_context == null:
		_fail("Level1 must initialize BattleContext")
		return
	await process_frame

	var ctx = level.combat_context
	var player = main.player_controller
	player.set_money(self, 500)

	# 1. Spawn an additional test builder/manager unit in Level1 alongside Jingwei
	var extra_builder = load("res://Unit/player/jingwei/jingwei_builder.tscn").instantiate()
	level.add_child(extra_builder)
	extra_builder.global_position = level.builder.global_position + Vector3(3.0, 0.0, 0.0)
	ctx.register_unit(extra_builder)
	await process_frame

	# 2. Register Synergy definition (&"sandbox_artillery": 2 units -> +50% attack_value)
	var syn_bundle := ModifierBundle.new()
	syn_bundle.bundle_id = &"syn_artillery_t1"
	var syn_mod := AttributeModifierDef.new()
	syn_mod.attribute = &"attack_value"
	syn_mod.op = CombatTypes.ModOp.PERCENT_ADD
	syn_mod.value = 0.5
	syn_bundle.stat_modifiers.assign([syn_mod])
	var syn_def := SynergyDefinition.new()
	syn_def.synergy_id = &"sandbox_artillery"
	syn_def.required_tag = &"artillery"
	syn_def.count_unique_types = false
	syn_def.tiers = [{"required_count": 2, "bundle": syn_bundle}]
	ctx.synergies.register_definition(syn_def)

	# 3. Build a mixed N-choose-1 card pool (GRANT_TOWER, SYNERGY_BOOST, EQUIPMENT x2, GLOBAL_RULE)
	var cannon_res = load("res://Unit/turret/resources/prototype_shell_cannon.tres")
	var card_grant_tower := TacticalCardDefinition.new()
	card_grant_tower.card_id = &"card_unlock_shell_cannon"
	card_grant_tower.title = "解锁震壳炮"
	card_grant_tower.card_scope = TacticalCardDefinition.CardScope.GRANT_TOWER
	card_grant_tower.grant_tower_resource = cannon_res

	var card_synergy := TacticalCardDefinition.new()
	card_synergy.card_id = &"card_artillery_emblem"
	card_synergy.title = "炮兵羁绊徽章"
	card_synergy.card_scope = TacticalCardDefinition.CardScope.SYNERGY_BOOST
	card_synergy.synergy_id = &"sandbox_artillery"
	card_synergy.synergy_count_delta = 1

	var eq1_bundle := ModifierBundle.new()
	eq1_bundle.bundle_id = &"eq_rapid_1"
	var eq1_mod := AttributeModifierDef.new()
	eq1_mod.attribute = &"attack_rate"
	eq1_mod.op = CombatTypes.ModOp.PERCENT_ADD
	eq1_mod.value = 0.25
	eq1_bundle.stat_modifiers.assign([eq1_mod])
	var card_eq1 := TacticalCardDefinition.new()
	card_eq1.card_id = &"card_eq_rapid_1"
	card_eq1.card_scope = TacticalCardDefinition.CardScope.EQUIPMENT
	card_eq1.bundle = eq1_bundle

	var eq2_bundle := ModifierBundle.new()
	eq2_bundle.bundle_id = &"eq_rapid_2"
	var eq2_mod := AttributeModifierDef.new()
	eq2_mod.attribute = &"attack_rate"
	eq2_mod.op = CombatTypes.ModOp.PERCENT_ADD
	eq2_mod.value = 0.25
	eq2_bundle.stat_modifiers.assign([eq2_mod])
	var card_eq2 := TacticalCardDefinition.new()
	card_eq2.card_id = &"card_eq_rapid_2"
	card_eq2.card_scope = TacticalCardDefinition.CardScope.EQUIPMENT
	card_eq2.bundle = eq2_bundle

	var bounty_eff := ModifyResourceEffect.new()
	bounty_eff.feathers_delta = 10
	var bounty_rule := TriggerRuleDefinition.new()
	bounty_rule.rule_id = &"rule_shell_bounty"
	bounty_rule.event_name = &"on_shell_broken"
	bounty_rule.scope = TriggerRuleDefinition.RuleScope.GLOBAL
	bounty_rule.max_triggers_per_wave = 1
	bounty_rule.effects.assign([bounty_eff])
	var bounty_bundle := ModifierBundle.new()
	bounty_bundle.bundle_id = &"bundle_shell_bounty"
	bounty_bundle.trigger_rules.assign([bounty_rule])
	var card_bounty := TacticalCardDefinition.new()
	card_bounty.card_id = &"card_shell_bounty"
	card_bounty.card_scope = TacticalCardDefinition.CardScope.GLOBAL_RULE
	card_bounty.bundle = bounty_bundle

	ctx.draft.register_cards([card_grant_tower, card_synergy, card_eq1, card_eq2, card_bounty])
	var offer: Array = ctx.draft.roll_offer(3)
	if offer.size() != 3:
		_fail("draft offer must return 3 cards")
		return
	var rerolled: Array = ctx.draft.reroll(2)
	if rerolled.size() != 2 or ctx.draft.rerolls_remaining != 0:
		_fail("reroll must return remaining non-overlapping cards and consume reroll")
		return

	# 4. Apply GRANT_TOWER card onto extra_builder & actually construct the unlocked tower on Level1 grid
	if not ctx.draft.apply_card(card_grant_tower, ctx, null, extra_builder):
		_fail("GRANT_TOWER card failed")
		return
	if not extra_builder.skill_map.has("prototype_shell_cannon"):
		_fail("extra_builder did not receive unlocked build skill")
		return

	var manager = level.turret_manager
	var build_skill = extra_builder.skill_map["prototype_shell_cannon"]
	manager._on_building_floor_indicator_show(build_skill.skill_context)
	await process_frame
	var placed := false
	for x in range(-16, 16):
		for z in range(-16, 16):
			var cell := Vector3i(x, 0, z)
			if manager.placement_reason(cell) == "":
				placed = manager.confirm_build(cell)
				break
		if placed:
			break
	if not placed:
		_fail("unable to place dynamically granted tower on Level1")
		return
	var tower = build_skill.skill_context.building
	await create_timer(0.2).timeout
	tower.synergy_tags.assign([&"artillery"])
	ctx.register_unit(tower)
	var base_atk: float = tower.base_attack_value
	var base_rate: float = tower.base_attack_rate

	# 5. Apply SYNERGY_BOOST (1 tower + 1 bonus = 2 -> activates +50% attack_value!)
	ctx.draft.current_offer.assign([card_synergy])
	if not ctx.draft.apply_card(card_synergy, ctx):
		_fail("SYNERGY_BOOST card failed")
		return
	if ctx.synergies.get_active_tier(&"sandbox_artillery") != 0 or not is_equal_approx(tower.attack_value, base_atk * 1.5):
		_fail("synergy did not activate +50% attack_value")
		return

	# 6. Apply 2 EQUIPMENT cards to same tower (verifying unrestricted equipment stacking via attack_rate)
	ctx.draft.current_offer.assign([card_eq1])
	var eq1_ok: bool = ctx.draft.apply_card(card_eq1, ctx, tower)
	ctx.draft.current_offer.assign([card_eq2])
	var eq2_ok: bool = ctx.draft.apply_card(card_eq2, ctx, tower)
	if not eq1_ok or not eq2_ok:
		_fail("applying multiple equipment cards failed")
		return
	if not is_equal_approx(tower.attack_rate, base_rate * 1.5):
		_fail("two +25% attack_rate equipments must yield 1.5x attack_rate")
		return

	# 7. Apply GLOBAL_RULE (on_shell_broken -> +10 feathers via ModifyResourceEffect)
	ctx.draft.current_offer.assign([card_bounty])
	if not ctx.draft.apply_card(card_bounty, ctx):
		_fail("GLOBAL_RULE card failed")
		return
	var enemy_def = load("res://Unit/enemy/resources/prototype_shell_guard.tres")
	var enemy = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(enemy)
	enemy.set_physics_process(false)
	var money_before: int = player.money
	var resolver = load("res://System/damage_system/damage_resolver.gd")
	var dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
	var hit = dmg_ctx_cls.new(tower, enemy, 50.0)
	hit.attack_uid = "sandbox:1"
	hit.shell_multiplier = 2.0
	resolver.resolve(hit)
	await physics_frame
	await physics_frame
	if player.money != money_before + 10:
		_fail("on_shell_broken global rule did not award +10 feathers (got %d vs %d)" % [player.money, money_before + 10])
		return
	enemy.queue_free()

	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	print("LEVEL1_SANDBOX_OK")
	quit(0)


func _fail(reason: String) -> void:
	push_error(reason)
	quit(1)
