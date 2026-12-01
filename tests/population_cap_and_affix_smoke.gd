extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var pop_svc = load("res://System/combat/population_cap_service.gd").new()
	pop_svc.configure(10, 5.0)

	# Normal units weight=1, Boss weight=6
	for i in range(4):
		pop_svc.register_unit(i + 1, 1)
	assert(pop_svc.current_population == 4)
	assert(not pop_svc.tick(1.0))

	pop_svc.register_unit(99, 6)
	assert(pop_svc.current_population == 10)
	# Grace timer ticks down, not yet exceeded at 4.0s
	assert(not pop_svc.tick(4.0))
	# Drop below cap resets grace timer
	pop_svc.unregister_unit(1)
	assert(pop_svc.current_population == 9)
	assert(is_equal_approx(pop_svc.grace_elapsed, 0.0))

	# Re-exceed cap and reach 5.0s -> fail trigger
	pop_svc.register_unit(1, 1)
	assert(not pop_svc.tick(4.9))
	assert(pop_svc.tick(0.2))

	# Verify EnemyResource affixes & Boss fields compile cleanly
	var enemy_res = load("res://Unit/enemy/EnemyResource.gd").new()
	enemy_res.population_weight = 6
	enemy_res.is_boss = true
	enemy_res.affixes.assign([&"splitter", &"regen"])
	assert(enemy_res.population_weight == 6 and enemy_res.is_boss)

	print("POPULATION_CAP_AND_AFFIX_OK")
	quit(0)
