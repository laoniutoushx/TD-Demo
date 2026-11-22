extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	var player = main.player_controller
	var context = load("res://System/talent_system/TalentContext.gd")
	var builder = level.builder
	for code in ["greedy_talent", "cooldown_talent", "shutdown_talent"]:
		player.add_talent(code)
	var initial: int = player.money
	level.combat_context.on_wave_start(2)
	level.combat_context.triggers.advance()
	var p_greedy: bool = player.money == initial + 200
	var p_cooldown: bool = false
	var p_shutdown: bool = false

	var skill = builder.skill_map.values()[0]
	skill.change_state(skill.SKILL_STATE.Cool_Down)
	var cooldown = player.player_talent_map["cooldown_talent"]
	main.talent_system.release(context.new(cooldown, null, builder, Vector3.ZERO))
	await physics_frame
	p_cooldown = skill.cool_down_timer.is_stopped()

	var fixture = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var target = main.unit_system.create_unit(fixture, 1)
	level.add_child(target)
	target.set_physics_process(false)
	var shutdown = player.player_talent_map["shutdown_talent"]
	main.talent_system.release(context.new(shutdown, target, builder, Vector3.ZERO))
	await physics_frame
	p_shutdown = target.health <= 0.0
	var passed: bool = p_greedy and p_cooldown and p_shutdown

	# Verify TalentResource.ability_definition declarative release & cooldown_scale
	var decl_res = load("res://System/talent_system/resources/talent_resource.gd").new()
	decl_res.code = "decl_talent_test"
	decl_res.cooldown = 10.0
	var dmg_eff := DamageEffect.new()
	dmg_eff.damage_multiplier = 0.0
	dmg_eff.flat_bonus = 5.0
	dmg_eff.apply_source_modifiers = false
	var phase := PhaseDefinition.new()
	phase.phase_id = &"cast"
	phase.max_duration = 0.2
	phase.timeout_target = &"end"
	phase.on_enter = [dmg_eff]
	var ability := AbilityDefinition.new()
	ability.ability_id = &"decl_talent_ability"
	ability.entry_phase = &"cast"
	ability.phases = [phase]
	decl_res.ability_definition = ability
	main.talent_system.talent_resources["decl_talent_test"] = decl_res
	var decl_talent = main.talent_system.initialize_talent("decl_talent_test")
	level.add_child(decl_talent)
	builder.cooldown_scale = 0.5
	decl_talent.change_state(decl_talent.TALENT_STATE.Cool_Down)
	passed = is_equal_approx(decl_talent.cool_down_timer.wait_time, 5.0) and passed
	var decl_target = main.unit_system.create_unit(fixture, 1)
	level.add_child(decl_target)
	decl_target.set_physics_process(false)
	var hp_before_decl: float = decl_target.health
	main.talent_system.release(context.new(decl_talent, decl_target, builder, Vector3.ZERO))
	await physics_frame
	passed = is_equal_approx(decl_target.health, hp_before_decl - 5.0) and passed
	decl_talent.queue_free()
	main.talent_system.talent_resources.erase("decl_talent_test")

	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	if passed:
		print("LEGACY_TALENT_EFFECTS_OK")
	else:
		push_error("Talent check failed: greedy=%s cooldown=%s shutdown=%s" % [p_greedy, p_cooldown, p_shutdown])
	quit(0 if passed else 1)
