extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	await process_frame

	var barrage = main.barrage_system
	var tower_def = load("res://Unit/turret/resources/prototype_repeater.tres")
	var enemy_def = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")

	var tower = main.unit_system.create_unit(tower_def, 0)
	level.turret_manager.add_child(tower)
	tower.global_position = Vector3.ZERO
	tower.projectile_speed = 60.0
	tower.set_physics_process(false)

	var enemy = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(enemy)
	enemy.global_position = Vector3(4.0, 0.0, 0.0)
	enemy.set_physics_process(false)

	var fire_marks = load("res://Scripts/utils/CommonUtil.gd").get_fire_pos(tower)
	assert(not fire_marks.is_empty(), "Tower must have fire_pos mark")
	var mark: Marker3D = fire_marks[0]

	# 1. Tinted flight arrival & return to pool
	var res1: Array = await barrage.action(tower, tower.global_position, enemy, mark, "pool-1", true, Color(1.0, 0.2, 0.2, 1.0))
	assert(res1.size() == 3 and res1[2] == enemy, "Tinted flight must arrive cleanly")
	var scene_key: String = mark.fire_projectile.resource_path
	assert(barrage._visual_pools.has(scene_key) and barrage._visual_pools[scene_key].size() == 1, "Visual must return to pool on arrival")
	var pooled_vis: Node3D = barrage._visual_pools[scene_key][0]
	assert(not pooled_vis.visible, "Pooled visual must be hidden while idle")

	# 2. Second reuse with Color.WHITE must reuse same node and restore material
	var res2: Array = await barrage.action(tower, tower.global_position, enemy, mark, "pool-2", true, Color.WHITE)
	assert(res2.size() == 3, "Untinted reuse flight must arrive cleanly")
	assert(barrage._visual_pools[scene_key].size() == 1 and barrage._visual_pools[scene_key][0] == pooled_vis, "Second flight must reuse pooled visual node")

	# 3. Target-death cancellation must return visual to pool
	var dying_enemy = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(dying_enemy)
	dying_enemy.global_position = Vector3(20.0, 0.0, 0.0)
	dying_enemy.set_physics_process(false)
	var cancel_state := {"done": false, "res": []}
	var run_cancel := func() -> void:
		cancel_state["res"] = await barrage.action(tower, tower.global_position, dying_enemy, mark, "pool-cancel", true, Color.WHITE)
		cancel_state["done"] = true
	run_cancel.call()
	await physics_frame
	dying_enemy.do_logical_death("killed")
	await physics_frame
	await physics_frame
	assert(cancel_state["done"] and (cancel_state["res"] as Array).is_empty(), "Target death must cancel flight cleanly")
	assert(barrage._visual_pools[scene_key].size() == 1, "Cancelled flight must return visual to pool")

	# 4. reset_session() must free all pooled visuals (get_child_count() == 0)
	await main.level_controller.return_to_menu()
	await process_frame
	assert(barrage.get_child_count() == 0, "BarrageSystem must have 0 children after reset_session()")
	main.queue_free()
	await process_frame
	print("BARRAGE_POOL_SMOKE PASS")
	quit(0)
