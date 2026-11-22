extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _spawn_enemy(main: Node, level: Node, enemy_def: Resource, pos: Vector3, hp: float = 1000.0) -> Node:
	var e = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(e)
	e.set_physics_process(false)
	e.max_health = hp
	e.health = hp
	e.global_position = pos
	return e


func _run() -> void:
	create_timer(25.0).timeout.connect(func() -> void: _fail("migration_parity_smoke timed out"))
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame

	var level = main.level_controller.start_prototype()
	if level == null:
		_fail("failed to start prototype")
		return
	await process_frame

	var builder = level.builder
	var enemy_def = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var ctx_cls = load("res://System/skill_system/domain/SkillContext.gd")
	var base_pos: Vector3 = builder.global_position

	# 1. storm_hammer: 0.1s windup -> projectile hit + stun
	var hammer_meta = load("res://System/skill_system/resources/damage/storm_hammer.tres")
	var hammer_skill = main.skill_system.grant_skill(builder, hammer_meta)
	hammer_skill.projection_speed = 80.0
	var e_hammer := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(6.0, 0.0, 0.0))
	main.skill_system.release(ctx_cls.new(hammer_skill, e_hammer, builder, e_hammer.global_position))
	await create_timer(0.05).timeout
	if e_hammer.health < 1000.0:
		_fail("storm_hammer hit before 0.1s windup")
		return
	var ok := await _wait_until(func() -> bool: return e_hammer.health < 1000.0, 2000)
	if not ok or main.buff_system.control_service.is_allowed(e_hammer, &"CanMove"):
		_fail("storm_hammer failed to damage or stun target")
		return
	e_hammer.queue_free()

	# 2. forked_lightning: 0.1s windup -> multi-target hit
	var forked_meta = load("res://System/skill_system/resources/damage/forked_lightning.tres")
	var forked_skill = main.skill_system.grant_skill(builder, forked_meta)
	var e_fork1 := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(6.0, 0.0, 0.0))
	var e_fork2 := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(7.0, 0.0, 2.0))
	main.skill_system.release(ctx_cls.new(forked_skill, e_fork1, builder, e_fork1.global_position))
	await create_timer(0.05).timeout
	if e_fork1.health < 1000.0:
		_fail("forked_lightning hit before 0.1s windup")
		return
	ok = await _wait_until(func() -> bool: return e_fork1.health < 1000.0 and e_fork2.health < 1000.0, 1500)
	if not ok:
		_fail("forked_lightning did not hit multi-targets after windup")
		return
	e_fork1.queue_free()
	e_fork2.queue_free()

	# 3. thunderclap: 0.1s windup -> targeted lightning pillar damage
	var clap_meta = load("res://System/skill_system/resources/damage/thunderclap.tres")
	var clap_skill = main.skill_system.grant_skill(builder, clap_meta)
	var e_clap := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(3.0, 0.0, 0.0))
	main.skill_system.release(ctx_cls.new(clap_skill, e_clap, builder, e_clap.global_position))
	await create_timer(0.05).timeout
	if e_clap.health < 1000.0:
		_fail("thunderclap hit before 0.1s windup")
		return
	ok = await _wait_until(func() -> bool: return e_clap.health < 1000.0, 1500)
	if not ok:
		_fail("thunderclap failed to deal AoE damage after windup")
		return
	e_clap.queue_free()

	# 4. fire_rain: immediate wave 0 meteor spawn -> impact damage after fall_duration (0.75s)
	var fire_meta = load("res://System/skill_system/resources/damage/fire_rain.tres")
	var fire_skill = main.skill_system.grant_skill(builder, fire_meta)
	var e_fire := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(10.0, 0.0, 0.0))
	main.skill_system.release(ctx_cls.new(fire_skill, null, builder, e_fire.global_position))
	ok = await _wait_until(func() -> bool: return e_fire.health < 1000.0, 2500)
	if not ok:
		_fail("fire_rain failed to deal meteor impact damage")
		return
	e_fire.queue_free()

	# 5. ice_storm: immediate wave 0 -> impact damage + slow
	var ice_meta = load("res://System/skill_system/resources/damage/ice_strom.tres")
	var ice_skill = main.skill_system.grant_skill(builder, ice_meta)
	var e_ice := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(-20.0, 0.0, 0.0))
	var e_ice_base_spd: float = e_ice.move_speed
	main.skill_system.release(ctx_cls.new(ice_skill, null, builder, e_ice.global_position))
	ok = await _wait_until(func() -> bool: return e_ice.health < 1000.0 and e_ice.move_speed < e_ice_base_spd, 2500)
	if not ok:
		_fail("ice_storm failed: ok=%s hp=%s spd=%s base=%s base_mv=%s buffs=%s" % [str(ok), str(e_ice.health), str(e_ice.move_speed), str(e_ice_base_spd), str(e_ice.base_move_speed), str(ice_skill.buff_map.size())])
		return
	e_ice.queue_free()

	# 6. scream_wave: immediate wave 0 -> directional damage
	var wave_meta = load("res://System/skill_system/resources/damage/scream_wave.tres")
	var wave_skill = main.skill_system.grant_skill(builder, wave_meta)
	var e_wave := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(4.0, 0.0, 0.0))
	main.skill_system.release(ctx_cls.new(wave_skill, null, builder, e_wave.global_position))
	ok = await _wait_until(func() -> bool: return e_wave.health < 1000.0, 1500)
	if not ok:
		_fail("scream_wave failed to deal wave damage")
		return
	e_wave.queue_free()

	# 7. scream_pain: immediate shockwave -> homing projectile damage
	var pain_meta = load("res://System/skill_system/resources/damage/scream_pain.tres")
	var pain_skill = main.skill_system.grant_skill(builder, pain_meta)
	var e_pain := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(5.0, 0.0, 0.0))
	main.skill_system.release(ctx_cls.new(pain_skill, null, builder, base_pos))
	ok = await _wait_until(func() -> bool: return e_pain.health < 1000.0, 2500)
	if not ok:
		_fail("scream_pain failed to hit nearby enemy")
		return
	e_pain.queue_free()

	# 8. thunder_chain: immediate bolt -> chained damage
	var chain_meta = load("res://System/skill_system/resources/damage/thunder_chain.tres")
	var chain_skill = main.skill_system.grant_skill(builder, chain_meta)
	var e_chain1 := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(6.0, 0.0, 0.0))
	var e_chain2 := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(9.0, 0.0, 0.0))
	main.skill_system.release(ctx_cls.new(chain_skill, e_chain1, builder, e_chain1.global_position))
	ok = await _wait_until(func() -> bool: return e_chain1.health < 1000.0 and e_chain2.health < 1000.0, 2000)
	if not ok:
		_fail("thunder_chain failed to chain across targets")
		return
	e_chain1.queue_free()
	e_chain2.queue_free()

	# 9. tornado_fox_i: radial tornado projectiles -> damage
	var tfi_meta = load("res://System/skill_system/resources/damage/tornado_fox_i.tres")
	var tfi_skill = main.skill_system.grant_skill(builder, tfi_meta)
	var e_tfi := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(2.5, 0.0, 0.0))
	main.skill_system.release(ctx_cls.new(tfi_skill, null, builder, e_tfi.global_position))
	ok = await _wait_until(func() -> bool: return e_tfi.health < 1000.0, 2500)
	if not ok:
		_fail("tornado_fox_i failed to damage enemy")
		return
	e_tfi.queue_free()

	# 10. tornado_fox: 3-phase forming (1.5s) -> advancing (3.0s) -> dissipating (0.5s) deals damage
	var tf_meta = load("res://System/skill_system/resources/damage/tornado_fox.tres")
	var tf_skill = main.skill_system.grant_skill(builder, tf_meta)
	var e_tf := _spawn_enemy(main, level, enemy_def, base_pos + Vector3(3.0, 0.0, 0.0))
	main.skill_system.release(ctx_cls.new(tf_skill, e_tf, builder, e_tf.global_position))
	ok = await _wait_until(func() -> bool: return e_tf.health < 1000.0, 3500)
	if not ok:
		_fail("tornado_fox failed to deal damage")
		return
	e_tf.queue_free()

	# 11. peaceful: heal aura restores wounded ally turret HP
	var peace_meta = load("res://System/skill_system/resources/heal/peaceful.tres")
	var peace_skill = main.skill_system.grant_skill(builder, peace_meta)
	var cannon_res = load("res://Unit/turret/resources/Cannon1.tres")
	var ally_turret = main.unit_system.create_unit(cannon_res, 0)
	level.turret_manager.add_child(ally_turret)
	ally_turret.global_position = base_pos + Vector3(2.0, 0.0, 0.0)
	ally_turret.max_health = 500.0
	ally_turret.health = 200.0
	await physics_frame
	main.skill_system.release(ctx_cls.new(peace_skill, builder, builder, base_pos))
	ok = await _wait_until(func() -> bool: return ally_turret.health > 200.0, 3000)
	if not ok:
		_fail("peaceful failed to heal wounded ally turret")
		return
	ally_turret.queue_free()

	main.skill_system.combat_ticker.cancel_all(&"parity_done")
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	print("MIGRATION_PARITY_OK")
	quit(0)


func _wait_until(pred: Callable, timeout_ms: int) -> bool:
	var deadline := Time.get_ticks_msec() + timeout_ms
	while not bool(pred.call()) and Time.get_ticks_msec() < deadline:
		await physics_frame
	return bool(pred.call())


func _fail(reason: String) -> void:
	push_error(reason)
	quit(1)
