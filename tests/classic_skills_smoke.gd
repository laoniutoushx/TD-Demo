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

	var tower_res: Variant = load("res://Unit/turret/resources/classic_skills_test_tower.tres")
	if tower_res == null:
		failures.append("failed_to_load_classic_skills_test_tower")
		_finish(main, failures)
		return

	var tower: Node3D = main.unit_system.create_unit(tower_res, 0)
	level.turret_manager.add_child(tower)
	tower.global_position = Vector3.ZERO
	tower.mana = 3000.0
	ctx.register_unit(tower)

	var ally: Node3D = main.unit_system.create_unit(tower_res, 0)
	level.turret_manager.add_child(ally)
	ally.global_position = Vector3(4.0, 0.0, 0.0)
	ally.health = 1000.0
	ally.max_health = 3000.0
	ctx.register_unit(ally)
	await process_frame

	var expected := [
		"frost_nova", "endurance_aura", "unholy_aura", "devotion_aura",
		"berserk_strength", "magnus_shockwave", "war_stomp", "starfall", "moon_starfall",
	]
	for code in expected:
		if not tower.skill_map.has(code):
			failures.append("missing_skill_%s" % code)
	if not failures.is_empty():
		_finish(main, failures)
		return

	# 1. Frost Nova: primary bonus damage + AOE + slow + freeze
	var fn_main := _spawn_enemy(main, level, Vector3(8.0, 0.0, 0.0))
	var fn_side := _spawn_enemy(main, level, Vector3(11.0, 0.0, 2.0))
	var fn_sk: Variant = tower.skill_map["frost_nova"]
	fn_sk.skill_context.target = fn_main
	fn_sk.skill_context.target_position = fn_main.global_position
	fn_sk.change_state(fn_sk.SKILL_STATE.Release)
	_advance_sim(ticker, 0.75, 0.05)
	if fn_main.health >= fn_side.health or fn_side.health >= 5000.0:
		failures.append("frost_nova_damage_mismatch: main=%.1f side=%.1f" % [fn_main.health, fn_side.health])
	if not buff_svc.has_active_group(fn_side, &"move_slow"):
		failures.append("frost_nova_missing_slow")
	if not buff_svc.has_active_group(fn_main, &"stun"):
		failures.append("frost_nova_missing_primary_freeze")
	fn_main.queue_free(); fn_side.queue_free()
	await process_frame

	# 2. Three Auras: Endurance, Unholy (+HP regen), Devotion
	var hp_before_unholy: float = ally.health
	for acode in ["endurance_aura", "unholy_aura", "devotion_aura"]:
		var ask: Variant = tower.skill_map[acode]
		ask.skill_context.target = tower
		ask.skill_context.target_position = tower.global_position
		ask.change_state(ask.SKILL_STATE.Release)
	_advance_sim(ticker, 0.65, 0.05)
	for grp in [&"endurance_aura", &"unholy_aura", &"devotion_aura"]:
		if not buff_svc.has_active_group(ally, grp):
			failures.append("ally_missing_%s" % String(grp))
	if ally.health <= hp_before_unholy:
		failures.append("unholy_aura_did_not_heal_ally")

	# 3. Berserk Strength: self buff + overlay ONLY on body meshes (never RangeIndicator/FadedCircle3D/FoundationBase!)
	var range_ind := tower.get_node_or_null("RangeIndicator")
	if is_instance_valid(range_ind):
		range_ind.visible = true
	var bs_sk: Variant = tower.skill_map["berserk_strength"]
	bs_sk.skill_context.target = tower
	bs_sk.skill_context.target_position = tower.global_position
	bs_sk.change_state(bs_sk.SKILL_STATE.Release)
	_advance_sim(ticker, 0.25, 0.05)
	if not buff_svc.has_active_group(tower, &"berserk_strength"):
		failures.append("berserk_strength_missing_buff")
	var turret_base := tower.get_node_or_null("TurretBase") as MeshInstance3D
	if turret_base == null or turret_base.material_overlay == null:
		failures.append("berserk_strength_missing_body_overlay")
	var proj_vol := tower.get_node_or_null("RangeIndicator/ProjectionVolume") as MeshInstance3D
	if proj_vol != null and proj_vol.material_overlay != null:
		failures.append("berserk_strength_leaked_overlay_onto_range_indicator")
	var fc := tower.get_node_or_null("FadedCircle3D")
	if is_instance_valid(fc):
		for child_mi in fc.find_children("*", "MeshInstance3D", true, false):
			if (child_mi as MeshInstance3D).material_overlay != null:
				failures.append("berserk_strength_leaked_overlay_onto_faded_circle")
	var skirt := tower.get_node_or_null("FoundationBase/SkirtMesh") as MeshInstance3D
	if skirt != null and skirt.material_overlay != null:
		failures.append("berserk_strength_leaked_overlay_onto_foundation")

	# 4. Magnus Shockwave: hits enemies in a straight line + stagger
	var sw_e1 := _spawn_enemy(main, level, Vector3(6.0, 0.0, 0.0))
	var sw_e2 := _spawn_enemy(main, level, Vector3(14.0, 0.0, 0.5))
	var sw_sk: Variant = tower.skill_map["magnus_shockwave"]
	sw_sk.skill_context.target = sw_e1
	sw_sk.skill_context.target_position = Vector3(15.0, 0.0, 0.0)
	sw_sk.change_state(sw_sk.SKILL_STATE.Release)
	_advance_sim(ticker, 1.35, 0.05)
	if sw_e1.health >= 5000.0 or sw_e2.health >= 5000.0:
		failures.append("magnus_shockwave_missed_line: e1=%.1f e2=%.1f" % [sw_e1.health, sw_e2.health])
	sw_e1.queue_free(); sw_e2.queue_free()
	await process_frame

	# 5. War Stomp: AOE damage + 2.0s stun + stun stars
	var ws_e := _spawn_enemy(main, level, Vector3(5.0, 0.0, 0.0))
	var ws_sk: Variant = tower.skill_map["war_stomp"]
	ws_sk.skill_context.target = tower
	ws_sk.skill_context.target_position = tower.global_position
	ws_sk.change_state(ws_sk.SKILL_STATE.Release)
	_advance_sim(ticker, 0.50, 0.05)
	if ws_e.health >= 5000.0:
		failures.append("war_stomp_dealt_no_damage")
	if not buff_svc.has_active_group(ws_e, &"stun"):
		failures.append("war_stomp_missing_stun")
	ws_e.queue_free()
	await process_frame

	# 6. Starfall: primary bonus + wave hits in zone
	var sf_main := _spawn_enemy(main, level, Vector3(10.0, 0.0, 0.0))
	var sf_side := _spawn_enemy(main, level, Vector3(14.0, 0.0, 3.0))
	var sf_sk: Variant = tower.skill_map["starfall"]
	sf_sk.skill_context.target = sf_main
	sf_sk.skill_context.target_position = sf_main.global_position
	sf_sk.change_state(sf_sk.SKILL_STATE.Release)
	_advance_sim(ticker, 2.65, 0.05)
	if sf_main.health >= sf_side.health or sf_side.health >= 5000.0:
		failures.append("starfall_damage_mismatch: main=%.1f side=%.1f" % [sf_main.health, sf_side.health])
	sf_main.queue_free(); sf_side.queue_free()
	_advance_sim(ticker, 2.2, 0.1) # Allow previous Starfall ability to finish cleanly
	await process_frame

	# 7. Moon Starfall (群星坠落): periodic single-target homing meteor strikes within radius 16m, NO AOE!
	var msf_e1 := _spawn_enemy(main, level, Vector3(7.0, 0.0, 0.0))
	var msf_e2 := _spawn_enemy(main, level, Vector3(9.0, 0.0, 2.0))
	var msf_far := _spawn_enemy(main, level, Vector3(24.0, 0.0, 0.0))
	var msf_sk: Variant = tower.skill_map["moon_starfall"]
	if msf_sk.title != "群星坠落":
		failures.append("moon_starfall_wrong_title: %s" % str(msf_sk.title))
	msf_sk.skill_context.target = tower
	msf_sk.skill_context.target_position = tower.global_position
	msf_sk.change_state(msf_sk.SKILL_STATE.Release)
	# First strike spawns at t=0.30s and impacts at t=1.10s; advance to 1.25s -> exactly 1 in-range target hit!
	_advance_sim(ticker, 1.25, 0.05)
	var hit_count_1 := (1 if msf_e1.health < 5000.0 else 0) + (1 if msf_e2.health < 5000.0 else 0)
	if hit_count_1 != 1:
		failures.append("moon_starfall_expected_exact_single_hit_1: e1=%.1f e2=%.1f" % [msf_e1.health, msf_e2.health])
	if msf_far.health < 5000.0:
		failures.append("moon_starfall_hit_out_of_range_enemy")
	var total_dmg_1: float = (5000.0 - msf_e1.health) + (5000.0 - msf_e2.health)
	# Advance another 1.75s (to 3.00s) -> second periodic strike lands!
	_advance_sim(ticker, 1.75, 0.05)
	var total_dmg_2: float = (5000.0 - msf_e1.health) + (5000.0 - msf_e2.health)
	if total_dmg_2 <= total_dmg_1 + 10.0:
		failures.append("moon_starfall_missing_periodic_second_strike: d1=%.1f d2=%.1f" % [total_dmg_1, total_dmg_2])
	msf_e1.queue_free(); msf_e2.queue_free(); msf_far.queue_free()
	await process_frame

	_finish(main, failures)


func _finish(main: Node, failures: Array[String]) -> void:
	if is_instance_valid(main):
		main.queue_free()
	await process_frame
	if failures.is_empty():
		print("CLASSIC_SKILLS_SMOKE_PASS")
		quit(0)
	else:
		print("CLASSIC_SKILLS_SMOKE_FAIL: ", failures)
		quit(1)
