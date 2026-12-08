extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	await process_frame

	var enemy_def = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var legacy_tower_def = load("res://Unit/turret/resources/prototype_repeater.tres").duplicate()
	legacy_tower_def.targeting_mode = 0 # LEGACY

	# 1. Verify Enemy AttackedScope & Turret AttackingScope/AttackedScope are disabled
	var enemy = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(enemy)
	enemy.global_position = Vector3(3.0, 0.0, 0.0)
	enemy.max_health = 1000.0
	enemy.health = 1000.0
	enemy.set_physics_process(false)
	var e_scope := enemy.find_child("AttackedScope", true, false) as Area3D
	if e_scope != null:
		assert(not e_scope.monitoring and not e_scope.monitorable, "Enemy AttackedScope must be disabled")

	var tower = main.unit_system.create_unit(legacy_tower_def, 0)
	level.turret_manager.add_child(tower)
	tower.global_position = Vector3.ZERO
	tower.attack_range = 10.0
	var t_atk_scope := tower.find_child("AttackingScope", true, false) as Area3D
	if t_atk_scope != null:
		assert(not t_atk_scope.monitoring and not t_atk_scope.monitorable, "LEGACY tower AttackingScope must be disabled")

	# 2. Verify LEGACY tower still acquires target via SpatialUnitIndex
	var acquired = tower._first_target()
	assert(acquired == enemy, "LEGACY tower must acquire enemy via SpatialUnitIndex")

	# 3. Verify AreaEffectEmitter (enter damage once, WHILE_SOURCE_PRESENT buff acquire/exit/dispose)
	var emitter = load("res://System/combat/effects/area_effect_emitter.gd").new()
	emitter.radius = 4.0
	emitter.height = 8.0
	emitter.shape_y_offset = 0.0
	emitter.on_enter_damage_once = true
	var aura_buff = load("res://System/combat/buff_definition.gd").new()
	aura_buff.buff_id = &"test_area_aura"
	aura_buff.group_id = &"test_area_aura"
	aura_buff.lifetime_mode = load("res://System/combat/combat_types.gd").LifetimeMode.WHILE_SOURCE_PRESENT
	emitter.on_enter_buff = aura_buff

	var exec_ctx_cls = load("res://System/combat/execution_context.gd")
	var ctx = exec_ctx_cls.create_for_cast(level.combat_context.session_id, 1, tower, null, Vector3(3.0, 0.0, 0.0))
	ctx.source_snapshot = {"team": 0, "source_id": tower.get_instance_id(), "base_damage": 50.0}
	var rt = emitter.create_runtime(ctx)
	rt.start(ctx)
	assert(enemy.health < 1000.0, "AreaEffectEmitter must deal enter damage immediately via SpatialUnitIndex")
	var buff_svc = main.buff_system.buff_service
	assert(buff_svc.has_active_group(enemy, &"test_area_aura"), "AreaEffectEmitter must apply WHILE_SOURCE_PRESENT buff on enter")

	# Move enemy outside radius -> buff must be released on advance()
	enemy.global_position = Vector3(15.0, 0.0, 0.0)
	main.skill_system.spatial_index.update_unit(&"enemy", enemy)
	rt.advance(0.016)
	assert(not buff_svc.has_active_group(enemy, &"test_area_aura"), "AreaEffectEmitter must release buff when unit exits radius")

	# Move enemy back inside -> buff re-applied, damage NOT re-applied (on_enter_damage_once)
	var hp_mid: float = enemy.health
	enemy.global_position = Vector3(3.0, 0.0, 0.0)
	main.skill_system.spatial_index.update_unit(&"enemy", enemy)
	rt.advance(0.016)
	assert(is_equal_approx(enemy.health, hp_mid), "on_enter_damage_once must not re-hit same unit")
	assert(buff_svc.has_active_group(enemy, &"test_area_aura"), "Buff re-applied on re-enter")

	# Dispose -> buff released
	rt.dispose()
	assert(not buff_svc.has_active_group(enemy, &"test_area_aura"), "Dispose must release active area buff")

	await main.level_controller.return_to_menu()
	await process_frame
	main.queue_free()
	await process_frame
	print("AREA_MIGRATION_PARITY_SMOKE PASS")
	quit(0)
