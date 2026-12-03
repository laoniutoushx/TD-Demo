class_name TowerEvolutionService
extends RefCounted

const ContentRegistryScript = preload("res://System/combat/content_registry.gd")


static func can_build_tower(tower_res: Resource, active_allies: Array) -> bool:
	if tower_res == null:
		return false
	var limit: int = int(tower_res.get(&"max_instance_count")) if tower_res.get(&"max_instance_count") != null else 0
	if limit <= 0:
		return true
	var target_name: String = str(tower_res.get(&"clz_name"))
	var count := 0
	for u in active_allies:
		if not is_instance_valid(u):
			continue
		if u.get(&"is_illusion") == true:
			continue
		if u.has_method(&"is_alive") and not u.call(&"is_alive"):
			continue
		var clz: Variant = u.get(&"clazz")
		if clz != null and str(clz.get(&"clz_name")) == target_name:
			count += 1
	return count < limit


static func evolve_star(tower: BaseUnit, attr_svc: AttributeService = null, max_star: int = 4) -> bool:
	if not is_instance_valid(tower) or not tower.is_alive() or tower.player_group != 0 or tower.runtime == null or tower.is_illusion:
		return false
	if tower.runtime.star_level >= max_star:
		return false
	var next_star := tower.runtime.star_level + 1
	var growth_mult := 2.5 if next_star == 2 else (3.0 if next_star == 3 else 3.5)
	tower.runtime.apply_star_growth(growth_mult)
	if tower.runtime.star_level == 3 and attr_svc != null:
		if tower.bounce_times > 0:
			attr_svc.acquire_modifier(tower, &"bounce_times", CombatTypes.ModOp.FLAT_ADD, 1.0, &"star3_evolve")
		if tower.shell_damage_mult > 1.0:
			attr_svc.acquire_modifier(tower, &"shell_damage_mult", CombatTypes.ModOp.FLAT_ADD, 0.5, &"star3_evolve")
	if attr_svc != null:
		tower.runtime.sync_attribute_leases(tower, attr_svc)
	SignalBus.unit_item_slots_changed.emit(tower)
	return true


static func branch_attack_element(tower: BaseUnit, new_attack_element: int) -> bool:
	if not is_instance_valid(tower) or not tower.is_alive() or tower.player_group != 0 or tower.runtime == null or tower.clazz == null or tower.is_illusion:
		return false
	if tower.clazz.get(&"can_branch_element_at_star2") != true:
		return false
	if new_attack_element < 1 or new_attack_element > 6:
		return false
	if tower.runtime.star_level < 2:
		return false
	tower.attack_element_type = new_attack_element
	return true


static func devour_support_tower(carrier: BaseUnit, fodder: BaseUnit, attr_svc: AttributeService = null, ratio: float = 0.45, enforce_tier_roles: bool = true) -> bool:
	if not is_instance_valid(carrier) or not is_instance_valid(fodder) or carrier == fodder:
		return false
	if carrier.is_illusion or fodder.is_illusion:
		return false
	if not carrier.is_alive() or not fodder.is_alive() or carrier.player_group != 0 or fodder.player_group != 0:
		return false
	if carrier.runtime == null or fodder.runtime == null:
		return false
	if enforce_tier_roles:
		if carrier.clazz != null and carrier.clazz.get(&"tower_tier") != null and int(carrier.clazz.get(&"tower_tier")) != 0:
			return false
		if fodder.clazz != null and fodder.clazz.get(&"tower_tier") != null and int(fodder.clazz.get(&"tower_tier")) != 1:
			return false
	carrier.runtime.strength += fodder.runtime.strength * ratio
	carrier.runtime.agility += fodder.runtime.agility * ratio
	carrier.runtime.spirit += fodder.runtime.spirit * ratio
	carrier.runtime.constitution += fodder.runtime.constitution * ratio
	if enforce_tier_roles:
		carrier.runtime.devour_count = mini(3, carrier.runtime.devour_count + 1)
	if attr_svc != null:
		carrier.runtime.sync_attribute_leases(carrier, attr_svc)
	if fodder.has_method(&"do_logical_death"):
		fodder.do_logical_death()
	return true


static func get_star_up_cost(tower: BaseUnit) -> int:
	if not is_instance_valid(tower) or tower.runtime == null or tower.clazz == null:
		return 80
	var base_cost := float(tower.clazz.get(&"money_cost")) if tower.clazz.get(&"money_cost") != null else 80.0
	if base_cost <= 0.0:
		base_cost = 80.0
	return int(round(base_cost * 0.85 * float(tower.runtime.star_level)))


static func get_fusion_recipes() -> Dictionary:
	return ContentRegistryScript.get_tower_fusion_recipes()


static func request_evolve_star(tower: BaseUnit, player_ctrl: Object, attr_svc: AttributeService = null, max_star: int = 4) -> bool:
	if not is_instance_valid(tower) or not tower.is_alive() or tower.player_group != 0 or tower.runtime == null or tower.clazz == null:
		return false
	if tower.runtime.star_level >= max_star:
		return false
	var upgrade_cost := get_star_up_cost(tower)
	if is_instance_valid(player_ctrl):
		var cur_money := int(player_ctrl.get(&"money"))
		if cur_money < upgrade_cost:
			return false
		player_ctrl.call(&"set_money", tower, cur_money - upgrade_cost)
	return evolve_star(tower, attr_svc, max_star)


static func request_fuse_recipe(primary: BaseUnit, secondary: BaseUnit, recipe_id: StringName, attr_svc: AttributeService = null, enforce_recipe_types: bool = true, battle_ctx: Object = null) -> bool:
	if not is_instance_valid(primary) or not is_instance_valid(secondary) or primary.is_illusion or secondary.is_illusion:
		return false
	if primary.runtime == null or secondary.runtime == null:
		return false
	var recipe: Resource = ContentRegistryScript.get_tower_fusion_recipe(recipe_id)
	if recipe == null:
		return false
	var min_star: int = int(recipe.get(&"min_star_level")) if recipe.get(&"min_star_level") != null else 2
	if primary.runtime.star_level < min_star or secondary.runtime.star_level < min_star:
		return false
	if enforce_recipe_types and primary.clazz != null and secondary.clazz != null:
		var p_type := str(primary.clazz.get(&"clz_name"))
		var s_type := str(secondary.clazz.get(&"clz_name"))
		var req_types: Array = recipe.get(&"required_tower_types")
		if not (p_type in req_types) or not (s_type in req_types) or p_type == s_type:
			return false
	if not fuse_towers(primary, secondary, int(recipe.get(&"result_attack_element")), attr_svc):
		return false
	var ability_id := StringName(str(recipe.get(&"ability_id")))
	primary.set_meta(&"fused_recipe_id", recipe_id)
	primary.set_meta(&"fused_ability_id", ability_id)
	if primary.clazz != null:
		var fused_res: Resource = primary.clazz.duplicate()
		fused_res.set(&"title", str(recipe.get(&"title")))
		fused_res.set(&"clz_name", String(recipe_id))
		fused_res.set(&"tower_tier", int(recipe.get(&"result_tower_tier")))
		fused_res.set(&"can_branch_element_at_star2", false)
		primary.clazz = fused_res
	if attr_svc != null:
		var mods: Variant = recipe.get(&"stat_modifiers")
		if mods is Array:
			for mod in mods:
				if mod is AttributeModifierDef:
					attr_svc.acquire_modifier(primary, mod.attribute, mod.op, mod.value, &"tower_fusion")
	var bctx: Object = battle_ctx
	if bctx == null and primary.has_meta(&"_combat_context_ref"):
		var wr: Variant = primary.get_meta(&"_combat_context_ref")
		if wr is WeakRef:
			bctx = (wr as WeakRef).get_ref()
	var ability_bundle: ModifierBundle = recipe.get(&"ability_bundle") as ModifierBundle
	if bctx != null and bctx.has_method(&"apply_unit_bundle") and ability_bundle != null:
		bctx.call(&"apply_unit_bundle", ability_bundle, primary, "fused_ability:" + String(ability_id))
	return true


static func fuse_towers(primary: BaseUnit, secondary: BaseUnit, fused_attack_element: int, attr_svc: AttributeService = null) -> bool:
	if not is_instance_valid(primary) or not is_instance_valid(secondary) or primary == secondary:
		return false
	if not devour_support_tower(primary, secondary, attr_svc, 0.50, false):
		return false
	primary.attack_element_type = fused_attack_element
	evolve_star(primary, attr_svc, 4)
	return true
