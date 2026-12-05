extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var merge_svc = load("res://System/item_system/item_merge_service.gd")
	var rng := RandomNumberGenerator.new()
	rng.seed = 999

	# 1. Generate 3 BLUE items and merge 3-to-1 -> RED (3) or PURPLE (4)
	var blues: Array = []
	for i in range(3):
		blues.append(merge_svc.generate_random_item(merge_svc.RarityTier.BLUE, rng))
	var merged = merge_svc.merge_three_to_one(blues, 0.0, rng)
	assert(merged != null and merged.rarity_tier == merge_svc.RarityTier.RED)

	# 2. Directed merge preserves first affix of main_item
	var main_item = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE, rng, &"crit_chance")
	var sac1 = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE, rng)
	var sac2 = merge_svc.generate_random_item(merge_svc.RarityTier.PURPLE, rng)
	var res: Dictionary = merge_svc.directed_merge(main_item, [sac1, sac2], 100, 25, rng)
	var orange = res["item"]
	assert(orange != null and orange.rarity_tier == merge_svc.RarityTier.ORANGE)
	assert(orange.random_affixes.has(&"crit_chance"))
	assert(orange.is_growth_equip)

	# 3. Growth equipment EXP leveling & AttributeService lease sync
	var item_sys = load("res://System/item_system/ItemSystem.gd").new()
	var attr_svc = load("res://System/combat/attribute_service.gd").new()
	var host_unit = load("res://Scripts/base/BaseUnit.gd").new()
	host_unit.attack_value = 50.0
	host_unit.base_attack_value = 50.0
	host_unit.attack_rate = 1.0
	host_unit.base_attack_rate = 1.0

	var item_node = load("res://System/item_system/domain/Item.gd").new()
	item_node.is_growth_equip = true
	item_node.equip_max_level = 10
	item_node.item_res = orange
	item_node.random_affixes = orange.random_affixes
	item_node.stat_per_level = orange.stat_per_level
	item_sys.sync_item_affix_leases(item_node, host_unit, attr_svc)
	var atk_lv1: float = host_unit.attack_value
	var gained: int = item_node.grant_equip_exp(100.0)
	assert(gained == 1 and item_node.equip_level == 2)
	item_sys.sync_item_affix_leases(item_node, host_unit, attr_svc)
	assert(host_unit.attack_value >= atk_lv1)

	var save_service = load("res://System/save/save_profile_service.gd")
	orange.equip_kills = 30
	var restored = save_service.deserialize_item_resource(save_service.serialize_item_resource(orange))
	assert(restored.equip_level == 2 and is_equal_approx(restored.equip_exp, 20.0) and restored.equip_kills == 30)

	# 4. Salvage dust
	assert(merge_svc.salvage_item(orange) == 180)

	item_sys._release_affix_leases(item_node, attr_svc)
	item_node.free()
	host_unit.free()
	item_sys.free()
	print("ITEM_MERGE_AND_GROWTH_OK")
	quit(0)
