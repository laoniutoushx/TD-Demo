extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _spawn_enemy(main: Node, level: Node, pos: Vector3, max_hp: float = 5000.0) -> Node3D:
	var enemy_res: Variant = load("res://Unit/enemy/resources/prototype_shell_guard.tres")
	var enemy: Node3D = main.unit_system.create_unit(enemy_res, 1)
	level.add_child(enemy)
	enemy.set_physics_process(false)
	enemy.global_position = pos
	enemy.max_health = max_hp
	enemy.health = max_hp
	enemy.armor_shell_remaining = 0.0
	return enemy


func _advance_sim(ticker: Variant, total_sec: float, step: float = 0.05) -> void:
	var t := 0.0
	while t < total_sec:
		ticker.advance(step)
		t += step


func _run() -> void:
	var failures: Array[String] = []
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	var ctx: Variant = level.combat_context
	var ticker: Variant = main.skill_system.combat_ticker
	var buff_svc: BuffService = main.buff_system.buff_service

	# 1. Verify JingweiBuilder has build_thunder_test_tower and instantiate thunder_test_tower
	var builder_scene: PackedScene = load("res://Unit/player/jingwei/jingwei_builder.tscn")
	var builder_inst: Node = builder_scene.instantiate() if builder_scene != null else null
	if builder_inst == null:
		failures.append("failed_to_instantiate_jingwei_builder")
	else:
		var has_build_skill := false
		for sm in builder_inst.skill_metas:
			if sm != null and sm.code == "build_thunder_test_tower":
				has_build_skill = true
				break
		if not has_build_skill:
			failures.append("jingwei_builder_missing_build_thunder_test_tower")
		builder_inst.queue_free()

	var thunder_res: Variant = load("res://Unit/turret/resources/thunder_test_tower.tres")
	if thunder_res == null:
		failures.append("failed_to_load_thunder_test_tower_res")
		_finish(main, failures)
		return
	var tower: Node3D = main.unit_system.create_unit(thunder_res, 0)
	level.turret_manager.add_child(tower)
	tower.global_position = Vector3.ZERO
	tower.mana = 3000.0
	ctx.register_unit(tower)
	await process_frame

	var expected_codes := [
		"plasma_field",
		"eye_of_the_storm",
		"zeus_lightning_bolt",
		"thundergods_wrath",
	]
	for code in expected_codes:
		if not tower.skill_map.has(code):
			failures.append("missing_skill_%s" % code)

	if not failures.is_empty():
		_finish(main, failures)
		return

	# 2. Plasma Field: expands outward (hit 1) then contracts inward (hit 2) + slow buff
	var pf_enemy := _spawn_enemy(main, level, Vector3(6.0, 0.0, 0.0), 5000.0)
	var pf_skill: Variant = tower.skill_map["plasma_field"]
	pf_skill.skill_context.target = tower
	pf_skill.skill_context.target_position = tower.global_position
	pf_skill.change_state(pf_skill.SKILL_STATE.Release)
	_advance_sim(ticker, 0.90, 0.05)
	var hp_after_expand: float = pf_enemy.health
	if hp_after_expand >= 5000.0:
		failures.append("plasma_field_missed_expand_hit")
	if not buff_svc.has_active_group(pf_enemy, &"move_slow"):
		failures.append("plasma_field_missing_slow_buff")
	_advance_sim(ticker, 1.00, 0.05)
	var hp_after_contract: float = pf_enemy.health
	if hp_after_contract >= hp_after_expand:
		failures.append("plasma_field_missed_contract_hit: expand=%.1f contract=%.1f" % [hp_after_expand, hp_after_contract])
	pf_enemy.queue_free()
	await process_frame

	# 3. Eye of the Storm: Stage 1 summon (0.45s) -> Stage 2 first strike -> Stage 3 periodic strikes + storm_vuln
	var eots_enemy := _spawn_enemy(main, level, Vector3(8.0, 0.0, 0.0), 5000.0)
	var eots_skill: Variant = tower.skill_map["eye_of_the_storm"]
	eots_skill.skill_context.target = tower
	eots_skill.skill_context.target_position = tower.global_position
	eots_skill.change_state(eots_skill.SKILL_STATE.Release)
	_advance_sim(ticker, 0.55, 0.05)
	var hp_eots_1: float = eots_enemy.health
	_advance_sim(ticker, 1.00, 0.05)
	var hp_eots_2: float = eots_enemy.health
	if hp_eots_1 >= 5000.0:
		failures.append("eye_of_the_storm_missed_initial_strike")
	if hp_eots_2 >= hp_eots_1:
		failures.append("eye_of_the_storm_missed_periodic_strikes: hp1=%.1f hp2=%.1f" % [hp_eots_1, hp_eots_2])
	if not buff_svc.has_active_group(eots_enemy, &"storm_vuln"):
		failures.append("eye_of_the_storm_missing_vuln_buff")
	eots_enemy.queue_free()
	await process_frame

	# 4. Zeus Lightning Bolt: single-target vertical strike + ministun
	var bolt_enemy := _spawn_enemy(main, level, Vector3(12.0, 0.0, 0.0), 5000.0)
	var bolt_skill: Variant = tower.skill_map["zeus_lightning_bolt"]
	bolt_skill.skill_context.target = bolt_enemy
	bolt_skill.skill_context.target_position = bolt_enemy.global_position
	bolt_skill.change_state(bolt_skill.SKILL_STATE.Release)
	_advance_sim(ticker, 0.15, 0.05)
	if bolt_enemy.health >= 5000.0:
		failures.append("zeus_lightning_bolt_dealt_no_damage")
	if not buff_svc.has_active_group(bolt_enemy, &"stun"):
		failures.append("zeus_lightning_bolt_missing_ministun_buff")
	bolt_enemy.queue_free()
	await process_frame

	# 5. Thundergod's Wrath: global strike hitting ALL alive enemies across the map
	var wrath_near := _spawn_enemy(main, level, Vector3(25.0, 0.0, 0.0), 5000.0)
	var wrath_far := _spawn_enemy(main, level, Vector3(-60.0, 0.0, 45.0), 5000.0)
	var wrath_skill: Variant = tower.skill_map["thundergods_wrath"]
	wrath_skill.skill_context.target = tower
	wrath_skill.skill_context.target_position = tower.global_position
	wrath_skill.change_state(wrath_skill.SKILL_STATE.Release)
	_advance_sim(ticker, 0.20, 0.05)
	if wrath_near.health >= 5000.0:
		failures.append("thundergods_wrath_missed_near_enemy")
	if wrath_far.health >= 5000.0:
		failures.append("thundergods_wrath_missed_far_enemy")
	wrath_near.queue_free()
	wrath_far.queue_free()
	await process_frame

	_finish(main, failures)


func _finish(main: Node, failures: Array[String]) -> void:
	if is_instance_valid(main):
		main.queue_free()
	await process_frame
	if failures.is_empty():
		print("LIGHTNING_SKILLS_SMOKE_PASS")
		quit(0)
	else:
		print("LIGHTNING_SKILLS_SMOKE_FAIL: ", failures)
		quit(1)
