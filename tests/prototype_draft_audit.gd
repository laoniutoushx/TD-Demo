extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	var ctx = level.combat_context
	var draft = ctx.draft
	var tower_def = level.builder.skill_map["prototype_repeater"].skill_meta_res.building_res
	var tower = main.unit_system.create_unit(tower_def, 0)
	level.turret_manager.add_child(tower)
	ctx.register_unit(tower)
	var cards := {}
	for card in draft.pool:
		cards[card.card_id] = card
	var passed: bool = cards.size() == 7 and level.draft_overlay.open_draft(level, 3)
	passed = draft.current_offer.size() == 3 and passed
	level.draft_overlay._on_reroll_pressed()
	passed = draft.current_offer.size() == 3 and draft.rerolls_remaining == 0 and passed
	level.draft_overlay.close_draft()
	var eligibility_probe = cards[&"sandbox_unlock_fox"].duplicate()
	eligibility_probe.required_tower_type = &"audit_required_tower"
	passed = not draft.is_card_eligible(eligibility_probe, {}) and passed
	passed = draft.is_card_eligible(eligibility_probe, {&"audit_required_tower": true}) and passed
	draft.roll_offer(7)
	draft.rerolls_remaining = 1
	passed = draft.reroll(3).is_empty() and draft.current_offer.size() == 7 and draft.rerolls_remaining == 1 and passed
	var base_attack: float = tower.attack_value
	passed = draft.apply_card(cards[&"repeater_calibration"], ctx, null, null, true) and passed
	var later_tower = main.unit_system.create_unit(tower_def, 0)
	level.turret_manager.add_child(later_tower)
	ctx.register_unit(later_tower)
	passed = is_equal_approx(tower.attack_value, base_attack * 1.15) and is_equal_approx(later_tower.attack_value, base_attack * 1.15) and passed
	later_tower.do_logical_death("sold")
	passed = is_equal_approx(later_tower.attack_value, base_attack) and passed
	passed = draft.apply_card(cards[&"fox_command"], ctx, null, level.builder, true) and passed
	var rate: float = tower.attack_rate
	var multiplier: float = tower.damage_dealt_mult
	passed = draft.apply_card(cards[&"sandbox_unlock_fox"], ctx, null, level.builder, true) and passed
	var has_granted_tower := false
	for skill in level.builder.skill_map.values():
		if skill.skill_meta_res.building_res == cards[&"sandbox_unlock_fox"].grant_tower_resource:
			has_granted_tower = true
	passed = has_granted_tower and not draft.apply_card(cards[&"sandbox_unlock_fox"], ctx, null, level.builder, true) and passed
	var gear = cards[&"sandbox_gear_overclock"]
	draft.current_offer.assign([gear])
	level.draft_overlay.open_draft(level)
	level.draft_overlay._on_pick_card(gear)
	passed = not draft.taken_card_ids.has(gear.card_id) and passed
	var cancel := InputEventKey.new()
	cancel.keycode = KEY_ESCAPE
	cancel.pressed = true
	level.draft_overlay._input(cancel)
	passed = draft.current_offer.has(gear) and passed
	level.draft_overlay._on_pick_card(gear)
	tower.set_meta(&"paid_feathers", 60)
	level.draft_overlay._on_target_selected({tower.get_instance_id(): tower}, Vector3.ZERO, 0)
	passed = not level.draft_overlay.visible and draft.taken_card_ids.has(gear.card_id) and passed
	passed = is_equal_approx(tower.attack_rate, rate * 1.25) and tower.item_map.has(String(gear.card_id)) and passed
	passed = draft.apply_card(cards[&"sandbox_unit_amplify"], ctx, tower, null, true) and passed
	passed = is_equal_approx(tower.damage_dealt_mult, multiplier * 1.3) and passed
	passed = draft.apply_card(cards[&"sandbox_rapid_emblem"], ctx, null, null, true) and passed
	passed = is_equal_approx(tower.attack_rate, rate * 1.45) and passed
	main.item_system.remove_item_from_inventory(tower.item_map[String(gear.card_id)])
	passed = is_equal_approx(tower.attack_rate, rate * 1.2) and not tower.item_map.has(String(gear.card_id)) and passed
	# Empty offer must reject unoffered card submission by default (#19)
	passed = not draft.apply_card(cards[&"sandbox_shell_bounty"], ctx) and passed
	passed = draft.apply_card(cards[&"sandbox_shell_bounty"], ctx, null, null, true) and passed
	var balance: int = main.player_controller.money
	var context_script = load("res://System/damage_system/damage_ctx.gd")
	var fixture = load("res://Unit/enemy/resources/prototype_shell_guard.tres")
	var target = main.unit_system.create_unit(fixture, 1)
	level.add_child(target)
	ctx.on_wave_start(1)
	for root_id in ["a", "b"]:
		target.armor_shell_remaining = 10.0
		var shot = context_script.new(tower, target, 10.0)
		shot.attack_uid = root_id
		target.take_damage(shot)
	ctx.triggers.advance()
	passed = main.player_controller.money == balance + 10 and passed
	ctx.on_wave_start(2)
	target.armor_shell_remaining = 10.0
	var next_shot = context_script.new(tower, target, 10.0)
	next_shot.attack_uid = "c"
	target.take_damage(next_shot)
	ctx.triggers.advance()
	passed = main.player_controller.money == balance + 20 and passed
	for effect in ["spawn_zone", "splash_area", "extra_attack"]:
		var definition = load("res://System/combat/effects/%s_effect.gd" % effect)
		passed = definition != null and definition.can_instantiate() and passed
	print("DRAFT_AUDIT pass=", passed, " attack_rate=", tower.attack_rate, " damage_multiplier=", tower.damage_dealt_mult, " bounty=", main.player_controller.money - balance)
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	quit(0 if passed else 1)
