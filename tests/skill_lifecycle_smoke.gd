extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame

	var level = main.level_controller.start_prototype()
	if level == null:
		_fail("failed to start prototype")
		return
	await process_frame

	var builder = level.builder
	var hammer_meta = load("res://System/skill_system/resources/damage/storm_hammer.tres")
	var ice_meta = load("res://System/skill_system/resources/damage/ice_strom.tres")
	var hammer_skill = main.skill_system.grant_skill(builder, hammer_meta)
	var ice_skill = main.skill_system.grant_skill(builder, ice_meta)
	if hammer_skill == null or ice_skill == null:
		_fail("failed to grant storm_hammer or ice_storm")
		return

	var enemy_def = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var target = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(target)
	target.set_physics_process(false)
	target.max_health = 500.0
	target.health = 500.0
	target.global_position = builder.global_position + Vector3(8.0, 0.0, 0.0)

	# 0. CanCast forbidden lease must gate both change_state(Release) (no mana/CD) and SkillSystem.release()
	hammer_skill.projection_speed = 60.0
	var hp_before: float = target.health
	var mana_before: float = builder.mana
	var ctx_cls = load("res://System/skill_system/domain/SkillContext.gd")
	var lock_lease = main.buff_system.control_service.acquire(builder, &"CanCast")
	hammer_skill.skill_context.target = target
	hammer_skill.skill_context.target_position = target.global_position
	hammer_skill.change_state(hammer_skill.SKILL_STATE.Release)
	if not is_equal_approx(builder.mana, mana_before):
		_fail("Locked caster spent mana on change_state(Release)")
		return
	if hammer_skill.current_state != hammer_skill.SKILL_STATE.Idle:
		_fail("Locked caster entered cooldown/non-Idle state on change_state(Release)")
		return
	main.skill_system.release(ctx_cls.new(hammer_skill, target, builder, target.global_position))
	if main.skill_system.combat_ticker.active_count() != 0:
		_fail("Locked caster spawned active ability runner")
		return
	await create_timer(0.18).timeout
	if target.health < hp_before:
		_fail("Locked caster dealt damage via StormHammer")
		return
	main.buff_system.control_service.release(lock_lease)

	# 0b. Interrupting during 0.1s windup must cancel before projectile launch
	main.skill_system.release(ctx_cls.new(hammer_skill, target, builder, target.global_position))
	await create_timer(0.03).timeout
	var mid_lease = main.buff_system.control_service.acquire(builder, &"CanCast")
	await create_timer(0.18).timeout
	if target.health < hp_before:
		_fail("StormHammer launched before 0.1s windup or survived windup interrupt")
		return
	main.buff_system.control_service.release(mid_lease)

	# 1. Normal StormHammer windup -> flight -> hit + BuffService stun
	var h_ctx = ctx_cls.new(hammer_skill, target, builder, target.global_position)
	main.skill_system.release(h_ctx)
	var deadline := Time.get_ticks_msec() + 3000
	while target.health >= hp_before and Time.get_ticks_msec() < deadline:
		await physics_frame
	if target.health >= hp_before:
		_fail("StormHammer did not hit target")
		return
	if main.buff_system.control_service.is_allowed(target, &"CanMove"):
		_fail("StormHammer did not apply BuffService stun")
		return

	# 2. Launch slow StormHammer + IceStorm, then return_to_menu() mid-flight -> delayed hits MUST be blocked
	var detached_target = main.unit_system.create_unit(enemy_def, 1)
	root.add_child(detached_target)
	detached_target.set_physics_process(false)
	detached_target.max_health = 500.0
	detached_target.health = 500.0
	detached_target.global_position = builder.global_position + Vector3(25.0, 0.0, 0.0)

	hammer_skill.projection_speed = 4.0
	main.skill_system.release(ctx_cls.new(hammer_skill, detached_target, builder, detached_target.global_position))
	main.skill_system.release(ctx_cls.new(ice_skill, null, builder, detached_target.global_position))
	await create_timer(0.2).timeout

	# Verify cancelling an in-progress upgrade unfreezes a surviving turret
	var cannon_res = load("res://Unit/turret/resources/Cannon1.tres")
	var upgrade_turret = main.unit_system.create_unit(cannon_res, 0)
	level.turret_manager.add_child(upgrade_turret)
	upgrade_turret.change_state(1)
	var up_skill = upgrade_turret.skill_map["building_level_up"]
	main.skill_system.release(ctx_cls.new(up_skill, null, upgrade_turret, Vector3.ZERO))
	await physics_frame
	if not upgrade_turret.is_upgrading or upgrade_turret.current_state != 6:
		_fail("Upgrade start did not freeze turret")
		return
	main.skill_system.combat_ticker.cancel_all(&"test_cancel")
	if upgrade_turret.is_upgrading or upgrade_turret.current_state != 1 or not upgrade_turret.is_physics_processing():
		_fail("Cancelling upgrade left turret frozen, is_upgrading=true, or physics_process disabled")
		return
	upgrade_turret.queue_free()

	await main.level_controller.return_to_menu()
	await create_timer(0.9).timeout
	if detached_target.health < 500.0:
		_fail("Delayed StormHammer/IceStorm hit leaked across return_to_menu!")
		return
	detached_target.queue_free()

	main.queue_free()
	await process_frame
	print("SKILL_LIFECYCLE_OK")
	quit(0)


func _fail(reason: String) -> void:
	push_error(reason)
	quit(1)
