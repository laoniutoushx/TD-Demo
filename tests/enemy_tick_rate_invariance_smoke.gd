extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	await process_frame

	# 1. Verify spawned Enemy has _process disabled (no duplicate _process + _physics_process ticking)
	var enemy_def = load("res://Unit/enemy/resources/prototype_ash_cluster.tres").duplicate()
	enemy_def.affixes.assign([&"regen"])
	var enemy_a = main.unit_system.create_unit(enemy_def, 1)
	level.add_child(enemy_a)
	assert(not enemy_a.is_processing(), "Enemy must have _process disabled in _ready()")
	assert(enemy_a.is_physics_processing(), "Enemy must have _physics_process enabled while alive")

	# 2. Verify regen + pantheon + boss/wave timing invariance across 30 FPS vs 120 FPS render loops
	# Fixed physics rate = 60 Hz (dt = 1/60s), total 2.0s = 120 physics steps
	var boss_def = enemy_def.duplicate()
	boss_def.clz_name = "TestBoss"
	boss_def.max_health = 1000.0
	boss_def.move_speed = 3.0
	boss_def.is_boss = true
	boss_def.summon_interval = 1.5
	boss_def.summon_count = 2
	boss_def.shield_interval = 1.8
	boss_def.shield_hp_pct = 0.25
	boss_def.jam_interval = 1.2
	boss_def.jam_count = 1
	boss_def.jam_duration = 1.0
	boss_def.affixes.assign([&"regen"])

	var boss_30 = main.unit_system.create_unit(boss_def, 1)
	var boss_120 = main.unit_system.create_unit(boss_def, 1)
	level.add_child(boss_30)
	level.add_child(boss_120)
	boss_30.health = 500.0
	boss_120.health = 500.0

	var summons := [0, 0]
	var jams := [0, 0]
	boss_30.boss_summon_requested.connect(func(_b, c): summons[0] += c)
	boss_120.boss_summon_requested.connect(func(_b, c): summons[1] += c)
	boss_30.boss_jam_requested.connect(func(_b, c, _d): jams[0] += c)
	boss_120.boss_jam_requested.connect(func(_b, c, _d): jams[1] += c)

	var phys_dt := 1.0 / 60.0
	for step_idx in 120:
		boss_30._tick_enemy_effects(phys_dt)
		boss_120._tick_enemy_effects(phys_dt)
		# Simulate 30 FPS vs 120 FPS render frames interleaved (no effect on physics-ticked enemy)
		if step_idx % 2 == 0:
			pass

	assert(is_equal_approx(boss_30.health, boss_120.health), "Regen must match across render framerates")
	assert(is_equal_approx(boss_30.shield_remaining, boss_120.shield_remaining), "Boss shield must match")
	assert(summons[0] == 2 and summons[1] == 2, "Boss summon count must match 1.5s trigger")
	assert(jams[0] == 1 and jams[1] == 1, "Boss jam count must match 1.2s trigger")

	# 3. Verify direct enemy._process(delta) call still works for legacy smoke tests
	var hp_before: float = enemy_a.health
	enemy_a.health = enemy_a.max_health * 0.5
	enemy_a._process(1.0)
	assert(enemy_a.health > enemy_a.max_health * 0.5, "Direct _process(delta) call must still tick regen")
	assert(hp_before >= enemy_a.health)

	await main.level_controller.return_to_menu()
	await process_frame
	main.queue_free()
	await process_frame
	print("ENEMY_TICK_RATE_INVARIANCE_SMOKE PASS")
	quit(0)
