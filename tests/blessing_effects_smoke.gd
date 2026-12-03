extends SceneTree

var main_scene
var level
var battle
var registry
var buffs
var tower
var enemy_resource
var event_serial := 0
var failures := 0


func _initialize() -> void:
	call_deferred("_run")


func _check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error("BLESSING_EFFECTS_FAILED: " + message)


func _add_enemy(position: Vector3):
	var enemy = main_scene.unit_system.create_unit(enemy_resource, 1)
	level.add_child(enemy)
	enemy.global_position = position
	enemy.set_process(false)
	enemy.set_physics_process(false)
	enemy.max_health = 1000.0
	enemy.health = 1000.0
	enemy.armor_amount = 0.0
	enemy.use_layered_defense = true
	enemy.armor_shell_remaining = 0.0
	enemy.magic_resistance = 0.0
	enemy.evasion_chance = 0.0
	battle.register_unit(enemy)
	return enemy


func _pick(id: StringName) -> void:
	var card = registry.get_blessing(id)
	battle.draft.current_offer.assign([card])
	_check(battle.draft.apply_card(card, battle), "apply %s" % id)


func _hit_event(target, attack_round: int) -> void:
	event_serial += 1
	var payload = load("res://System/combat/combat_event_payload.gd").create(&"on_primary_hit", "audit-hit-%d" % event_serial, tower, target, 0, {"attack_round": attack_round})
	battle.emit_combat_event(&"on_primary_hit", payload)
	battle.triggers.advance()


func _deal_damage(target, amount: float) -> void:
	event_serial += 1
	var damage_ctx = load("res://System/damage_system/damage_ctx.gd")
	var hit = damage_ctx.new(tower, target, amount, damage_ctx.DamageType.NORMAL, damage_ctx.DamageSourceType.SKILL)
	hit.attack_uid = "audit-damage-%d" % event_serial
	load("res://System/damage_system/damage_resolver.gd").resolve(hit, false)
	battle.triggers.advance()


func _shoot(target) -> void:
	var fire_points = load("res://Scripts/utils/CommonUtil.gd").get_fire_pos(tower)
	event_serial += 1
	await main_scene.damage_system.process_single_fire_position_async(tower, target, fire_points[0], "audit-shot-%d" % event_serial)


func _run() -> void:
	registry = load("res://System/combat/content_registry.gd")
	main_scene = load("res://Main.tscn").instantiate()
	root.add_child(main_scene)
	await process_frame
	level = main_scene.level_controller.start_campaign_20(1)
	for frame in 6:
		await process_frame
	battle = level.combat_context
	buffs = main_scene.buff_system.buff_service
	enemy_resource = level.wave_manager.wave_resources[0].enemy_spawner_resource[0].enemy_resource
	for definition in registry.get_towers().values():
		_check(definition.attack_range > 0.0 and definition.turn_speed > 0.0, "%s can acquire and aim at enemies" % definition.clz_name)

	var opening = registry.get_blessing(&"leizhenzi_chain")
	battle.draft.current_offer.assign([opening])
	level.draft_overlay._on_pick_card(opening)
	tower = main_scene.unit_system.create_unit(registry.get_tower(&"zhu_xian_crossbow"), 0)
	level.turret_manager.add_child(tower)
	level.turret_manager._finish_building(tower, Vector3.ZERO)
	tower.set_physics_process(false)
	tower.set_process(false)
	tower.crit_chance = 0.0

	var first = _add_enemy(Vector3(2, 0, 0))
	var second = _add_enemy(Vector3(4, 0, 0))
	var far = _add_enemy(Vector3(30, 0, 0))
	_check(tower.bounce_times == 1, "opening blessing reaches newly built tower")
	_check(tower.attack_range > 0.0, "formal tower has positive attack range")
	await _shoot(first)
	_check(first.health < 1000.0 and second.health < 1000.0, "real primary and bounce projectiles resolve damage")
	_check(is_equal_approx((1000.0 - second.health) / (1000.0 - first.health), 0.65), "campaign bounce retains 65% damage")
	print("BLESSING_PROJECTILE_DAMAGE primary=", 1000.0 - first.health, " bounce=", 1000.0 - second.health)
	_check(far.health == 1000.0, "bounce excludes enemies beyond range")

	var prior_range: float = tower.attack_range
	var prior_bounce: float = tower.bounce_distance
	_pick(&"leizhenzi_arc")
	var attacking_shape = tower.find_child("AttackingScope").get_child(0).shape
	_check(is_equal_approx(tower.attack_range, prior_range * 1.15), "attack range rises by 15%")
	_check(is_equal_approx(attacking_shape.radius, tower.attack_range), "effective range also updates the targeting shape")
	_check(is_equal_approx(tower.bounce_distance, prior_bounce * 1.15), "bounce range rises by 15%")

	_pick(&"leizhenzi_stun")
	_hit_event(first, 5)
	_check(not buffs.has_active_group(first, &"stun"), "round five does not trigger the six-round rule")
	_hit_event(first, 6)
	_check(buffs.has_active_group(first, &"stun"), "round six triggers the rule")
	_check(is_equal_approx(battle.global_stats[&"bounce_damage_retention"], 0.82), "thunder resonance restores 82% bounce retention")
	buffs.remove_group(first, &"stun")
	_pick(&"leizhenzi_god")
	_hit_event(first, 3)
	_check(not buffs.has_active_group(first, &"stun"), "round three does not trigger the four-round rule")
	_hit_event(first, 4)
	_check(buffs.has_active_group(first, &"stun"), "round four triggers the rule")
	buffs.remove_group(first, &"stun")

	_pick(&"gonggong_chill")
	_hit_event(first, 7)
	_check(buffs.has_active_group(first, &"move_slow") and buffs.has_active_group(second, &"move_slow"), "cold current slows both nearby enemies")
	_check(not buffs.has_active_group(far, &"move_slow"), "cold current excludes distant enemy")
	_pick(&"gonggong_tide")
	_pick(&"gonggong_buzhou")
	level.wave_manager.population_service.register_unit(-1, int(ceil(level.wave_manager.population_service.max_population * 0.62)))
	first.armor_shell_remaining = 1.0
	_deal_damage(first, 12.0)
	var stun: Dictionary = buffs.get_group_snapshot(first, &"stun")
	_check(is_equal_approx(float(stun.get("duration", 0.0)), 1.44), "breaking a slowed target's shell under pressure lengthens control")
	far.armor_shell_remaining = 1.0
	_deal_damage(far, 12.0)
	_check(not buffs.has_active_group(far, &"stun"), "shell break alone does not stun an unslowed target")
	level.wave_manager.population_service.unregister_unit(-1)
	_pick(&"gonggong_erode")
	first.armor_amount = 30.0
	first.process_pantheon_debuffs(1.0)
	_check(is_equal_approx(first.armor_amount, 23.0), "frost resonance doubles actual armor erosion")

	_pick(&"zhurong_ember")
	_pick(&"zhurong_spread")
	_hit_event(first, 7)
	_hit_event(first, 7)
	first.health = 1.0
	_deal_damage(first, 100.0)
	var spread: Dictionary = buffs.get_group_snapshot(second, &"burn")
	_check(int(spread.get("stacks", 0)) == 2, "kill event keeps the burn stack count before death cleanup")
	_check(not buffs.has_active_group(far, &"burn"), "burn remains within the area")
	_pick(&"zhurong_melt")
	var nearby = _add_enemy(Vector3(5, 0, 0))
	var extra = _add_enemy(Vector3(6, 0, 0))
	_hit_event(nearby, 7)
	nearby.health = 1.0
	var fourth = _add_enemy(Vector3(8, 0, 0))
	_deal_damage(nearby, 100.0)
	_check(buffs.has_active_group(extra, &"burn") and buffs.has_active_group(fourth, &"burn"), "fire resonance supplies an additional propagation target")
	second.armor_shell_remaining = 1.0
	var before_burst: float = extra.health
	_deal_damage(second, 10.0)
	_check(extra.health < before_burst, "shell burst damages a nearby living enemy")

	var item_system = main_scene.item_system
	var merge = load("res://System/item_system/item_merge_service.gd")
	var item = merge.generate_random_item(merge.RarityTier.PURPLE)
	var normal_dust: int = merge.salvage_item(item)
	_pick(&"zhaogongming_gold")
	_pick(&"zhaogongming_luck")
	_pick(&"zhaogongming_forge")
	item_system.backpack_items.append(item)
	_check(item_system.salvage_from_backpack(item_system.backpack_items.size() - 1, battle) == roundi(normal_dust * 1.5), "fortune resonance increases actual salvage payout")

	var previous_rounds: int = tower.runtime.attack_counter
	tower.set_physics_process(true)
	for frame in 120:
		await physics_frame
		if tower.runtime.attack_counter > previous_rounds:
			break
	_check(tower.runtime.attack_counter > previous_rounds, "tower acquires a live enemy and launches through automatic combat")

	if failures == 0 and DisplayServer.get_name() != "headless":
		registry.clear_cache()
		print("BLESSING_EFFECTS_OK")
		main_scene.request_quit()
		return
	main_scene.queue_free()
	for frame in 5:
		await process_frame
	registry.clear_cache()
	if failures == 0:
		print("BLESSING_EFFECTS_OK")
	quit(0 if failures == 0 else 1)
