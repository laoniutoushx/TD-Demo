extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	if level == null:
		_fail("prototype entry")
		return
	var waves = level.wave_manager
	var player = main.player_controller
	if waves.wave_resources.size() != 5 or not waves.ready_for_wave or player.money != 140 or level.get_node("Base").current_life != 30:
		_fail("initial prototype configuration")
		return
	for code in ["prototype_repeater", "prototype_shell_cannon", "prototype_ember_tower"]:
		if not level.builder.skill_map.has(code):
			_fail("missing prototype build command: " + code)
			return
		var tower = level.builder.skill_map[code].skill_meta_res.building_res.model_path.instantiate()
		var has_fire_point: bool = not tower.fire_poses.is_empty()
		tower.free()
		if not has_fire_point:
			_fail("missing projectile markers: " + code)
			return
	var manager = level.turret_manager
	var build = level.builder.skill_map["prototype_repeater"]
	manager._on_building_floor_indicator_show(build.skill_context)
	await process_frame
	var placed := false
	for x in range(-16, 16):
		for z in range(-16, 16):
			var cell := Vector3i(x, 0, z)
			if manager.placement_reason(cell) == "":
				placed = manager.confirm_build(cell)
				break
		if placed:
			break
	if not placed or player.money != 80:
		_fail("prototype tower did not reserve cells and charge 60 feathers")
		return
	if level.draft_overlay == null or not level.draft_overlay.open_draft(level, 3):
		_fail("prototype draft overlay must open with 3 cards")
		return
	level.draft_overlay.close_draft()
	var extra_mgr = level.spawn_extra_builder()
	if not is_instance_valid(extra_mgr):
		_fail("spawn_extra_builder must instantiate test manager unit")
		return
	var built = build.skill_context.building
	var damage_context = load("res://System/damage_system/damage_ctx.gd")
	Engine.time_scale = 5.0
	for index in range(1, 6):
		if not waves.ready_for_wave or waves.cur_wave_index != index - 1:
			_fail("wave started outside preparation")
			return
		if index in [3, 5]:
			if not level.draft_overlay.visible or await waves.start_next_wave():
				_fail("scheduled draft must block opening the next wave")
				return
			level.draft_overlay.close_draft()
		var balance: int = player.money
		waves.start_next_wave()
		if await waves.start_next_wave():
			_fail("duplicate start succeeded")
			return
		for frame in range(1000):
			await physics_frame
			for enemy in get_nodes_in_group("enemy"):
				if enemy.has_method("is_alive") and enemy.is_alive():
					enemy.take_damage(damage_context.new(null, enemy, 10000.0))
			if waves.cleared_waves.has(index):
				break
		if not waves.cleared_waves.has(index) or player.money < balance + 45:
			_fail("wave did not clear and pay its reward")
			return
		if index == 1:
			var interval: float = built.attack_speed
			var attack: float = built.attack_value
			var before_trade: int = player.money
			if not manager.toggle_prototype_gear(built) or not is_equal_approx(built.attack_speed, interval * 0.8):
				_fail("equipment must change effective attack interval")
				return
			if not manager.upgrade_prototype_tower(built) or manager.upgrade_prototype_tower(built) or not is_equal_approx(built.attack_value, attack * 1.3):
				_fail("upgrade must apply and charge once")
				return
			if not manager.toggle_prototype_gear(built) or not is_equal_approx(built.attack_speed, interval):
				_fail("equipment removal must restore attack interval")
				return
			var fixture = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
			var target = main.unit_system.create_unit(fixture, 1)
			level.add_child(target)
			target.set_physics_process(false)
			target.global_position = built.global_position + Vector3(6.0, 0.0, 0.0)
			target.max_health = 1000.0
			target.health = 1000.0
			built.projectile_speed = 4.0
			main.damage_system.action(built, target)
			var launched := false
			for frame in 180:
				await physics_frame
				for projectile in main.barrage_system.get_children():
					if projectile.target == target:
						launched = true
						break
				if launched:
					break
			if not launched:
				_fail("prototype projectile did not launch")
				return
			if not manager.sell_prototype_tower(built) or manager.sell_prototype_tower(built) or player.money != before_trade - 90 + 75 or not manager.occupied.is_empty():
				_fail("sale must refund half the actual investment and release cells once")
				return
			var impact_deadline := Time.get_ticks_msec() + 7000
			while target.health >= 1000.0 and Time.get_ticks_msec() < impact_deadline:
				await physics_frame
			if target.health >= 1000.0:
				_fail("released projectile must hit after sale")
				return
			target.queue_free()
	await process_frame
	if not main.level_controller.result.get("is_win", false):
		_fail("fifth wave did not win")
		return
	Engine.time_scale = 1.0
	await main.level_controller.return_to_menu()
	if main.level_controller.prototype_active:
		_fail("return_to_menu must clear prototype_active")
		return
	main.queue_free()
	await process_frame
	print("PROTOTYPE_WAVE_FLOW_OK")
	quit()


func _fail(reason: String) -> void:
	push_error(reason)
	quit(1)
