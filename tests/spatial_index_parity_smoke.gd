extends SceneTree

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	await process_frame

	var skill_sys = main.skill_system
	var idx = skill_sys.spatial_index
	var enemy_def = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var tower_def = load("res://Unit/turret/resources/prototype_repeater.tres").duplicate()
	tower_def.attack_num = 3

	var enemies: Array = []
	var positions := [
		Vector3(2.0, 0.0, 0.0),
		Vector3(2.0, 5.0, 0.0),
		Vector3(9.5, 0.0, 0.0),
		Vector3(16.0, 0.0, 0.0),
	]
	for i in positions.size():
		var e = main.unit_system.create_unit(enemy_def, 1)
		e.set_meta(&"_sim_order", 10 + i)
		level.add_child(e)
		e.global_position = positions[i]
		e.set_physics_process(false)
		idx.update_unit(&"enemy", e)
		enemies.append(e)

	# A unit can die before its first query while its corpse is still in the tree.
	var early = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(early)
	early.global_position = positions[0]
	idx.register_unit(&"enemy", early)
	var early_id: int = early.get_instance_id()
	var pool := CombatRuntime.has(&"unit-pool") and CombatRuntime.has(&"timed-control-store")
	var controls: ControlService = main.buff_system.buff_service.control_service
	if pool:
		assert(controls._registered_units.has(early_id))
	early.do_logical_death("killed")
	if pool:
		assert(not controls._registered_units.has(early_id))
		assert(early._sim_row == -1 and early._visual_row == -1 and early._shadow_row == -1)
		var free_before := controls._bank_top
		early.do_logical_death("killed")
		assert(controls._bank_top == free_before)
		print("M4_IDLE_RETIRE_OK")
	assert(not idx._groups[&"enemy"].unit_cell.has(early_id))
	idx.query_radius(&"enemy", Vector3.ZERO, 4.0, true)
	assert(not idx._groups[&"enemy"].unit_cell.has(early_id))
	assert(not idx.get_all_units(&"enemy").has(early))
	print("M4_PENDING_DEATH_OK")

	# 1. Planar vs 3D distance parity
	var planar_hits: Array = skill_sys.query_combat_units(&"enemy", Vector3.ZERO, 4.0, true)
	assert(planar_hits.size() == 2, "Planar query must include elevated unit within XZ radius")
	assert(planar_hits[0] == enemies[0] and planar_hits[1] == enemies[1], "Registration order preserved")

	var hits_3d: Array = skill_sys.query_combat_units(&"enemy", Vector3.ZERO, 4.0, false)
	assert(hits_3d.size() == 1 and hits_3d[0] == enemies[0], "3D query must exclude unit at y=5")

	# 2. Cell movement update
	enemies[2].global_position = Vector3(3.0, 0.0, 0.0)
	idx.update_unit(&"enemy", enemies[2])
	var moved_hits: Array = skill_sys.query_combat_units(&"enemy", Vector3.ZERO, 4.0, true)
	assert(moved_hits.size() == 3, "Moved unit must appear in new cell query")

	# 3. Turret FIRST / _sim_order tie-break & multi-target ordering
	var tower = main.unit_system.create_unit(tower_def, 0)
	level.turret_manager.add_child(tower)
	tower.global_position = Vector3.ZERO
	tower.attack_range = 12.0
	var ranked: Array = tower._ranked_targets()
	assert(ranked.size() == 3, "Turret _ranked_targets must find 3 enemies in range")

	# 4. Same-frame logical death unregisters from spatial index immediately
	enemies[0].do_logical_death("killed")
	var after_death: Array = skill_sys.query_combat_units(&"enemy", Vector3.ZERO, 4.0, true)
	assert(not after_death.has(enemies[0]), "Dead unit must be excluded immediately on same frame")

	await main.level_controller.return_to_menu()
	await process_frame
	main.queue_free()
	await process_frame
	print("SPATIAL_INDEX_PARITY_SMOKE PASS")
	quit(0)
