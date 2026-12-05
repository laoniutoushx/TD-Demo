extends SceneTree

var _started_at := Time.get_ticks_msec()

func _initialize() -> void:
	call_deferred("run")


func _process(_delta: float) -> bool:
	if Time.get_ticks_msec() - _started_at > 45000:
		push_error("Combat balance smoke timed out")
		quit(1)
	return false


func run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_campaign_20()
	await process_frame
	var waves = level.wave_manager
	assert(waves.start_resource_batch(true))
	assert(waves.start_resource_batch(false))
	assert(not waves.start_resource_batch(true))
	await create_timer(0.3).timeout

	var wood_enemy = get_nodes_in_group("enemy").filter(func(enemy):
		return enemy.has_meta(&"resource_enemy") and enemy.wood_reward == 1
	)[0]
	var stun = load("res://System/combat/buff_definition.gd").new()
	stun.buff_id = &"regression_stun"
	stun.duration = 10.0
	stun.controls.assign([&"CanMove"])
	var buffs = level.combat_context.resolve_buff_service()
	assert(buffs.acquire(stun, level.builder, wood_enemy).is_valid())
	await create_timer(2.6).timeout
	assert(buffs.control_service.is_allowed(wood_enemy, &"CanMove"))
	assert(not buffs.acquire(stun, level.builder, wood_enemy).is_valid())

	var starting_wood: int = main.player_controller.wood
	wood_enemy.do_logical_death("killed")
	assert(main.player_controller.wood == starting_wood + 1)
	assert(not waves.start_resource_batch(true))

	var meta = load("res://System/skill_system/resources/damage/storm_hammer.tres").duplicate()
	meta.cooldown = 0.20
	meta.mana_cost = 0.0
	main.player_controller.set_wood(self, 10)
	var skill = main.skill_system.grant_skill(level.builder, meta)
	var gold_enemy = get_nodes_in_group("enemy").filter(func(enemy):
		return enemy.has_meta(&"resource_enemy") and enemy.money_reward == 6
	)[0]
	skill.skill_context.target = gold_enemy
	skill.skill_context.target_position = gold_enemy.global_position
	assert(skill.charges_remaining == 2)
	skill.change_state(skill.SKILL_STATE.Release)
	assert(skill.charges_remaining == 1)
	skill.change_state(skill.SKILL_STATE.Release)
	assert(skill.charges_remaining == 0)
	assert(main.player_controller.wood == 6)
	await create_timer(0.24).timeout
	assert(skill.charges_remaining == 1)
	await create_timer(0.22).timeout
	assert(skill.charges_remaining == 2)
	assert(not waves.start_trial(false))
	waves.cleared_waves[5] = true
	assert(waves.start_trial(false))
	await create_timer(2.7).timeout
	var trial_units := get_nodes_in_group("enemy").filter(func(enemy):
		return enemy.has_method(&"lane_offset") and enemy.wave_index == -3
	)
	assert(trial_units.size() == 5)
	var money_before: int = main.player_controller.money
	for enemy in trial_units:
		enemy.do_logical_death("killed")
	assert(main.player_controller.money == money_before + 80)
	assert(not waves.start_trial(false))
	main.level_controller.return_to_menu()
	await process_frame
	print("COMBAT_BALANCE_RESOURCE_CHARGES_OK")
	quit()
