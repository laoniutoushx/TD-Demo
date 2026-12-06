class_name ItemMergeService
extends RefCounted

const ContentRegistryScript = preload("res://System/combat/content_registry.gd")

enum RarityTier {
	WHITE = 0,
	GREEN = 1,
	BLUE = 2,
	RED = 3,
	PURPLE = 4,
	ORANGE = 5,
}

const STAT_MULT := [1.00, 1.25, 1.55, 1.95, 2.45, 3.10]
const AFFIX_COUNTS := [1, 2, 3, 3, 4, 4]
const SALVAGE_DUST := [5, 12, 24, 48, 95, 180]

const AFFIX_POOL := [
	{"id": &"attack_value", "min": 0.07, "max": 0.12},
	{"id": &"attack_rate", "min": 0.07, "max": 0.12},
	{"id": &"crit_chance", "min": 0.035, "max": 0.07},
	{"id": &"crit_multiplier", "min": 0.13, "max": 0.22},
	{"id": &"damage_dealt_mult", "min": 0.05, "max": 0.095},
	{"id": &"shell_damage_mult", "min": 0.09, "max": 0.17},
	{"id": &"splash_radius", "min": 0.30, "max": 0.55},
	{"id": &"boss_dmg", "min": 0.085, "max": 0.15},
	{"id": &"armor_pen", "min": 0.07, "max": 0.12},
	{"id": &"cooldown_scale", "min": -0.05, "max": -0.085},
	{"id": &"attack_range", "min": 1.0, "max": 2.0},
	{"id": &"bounce_times", "min": 1.0, "max": 1.0},
	{"id": &"spell_crit_chance", "min": 0.045, "max": 0.085},
	{"id": &"spell_crit_multiplier", "min": 0.15, "max": 0.26},
	{"id": &"magic_pen", "min": 0.07, "max": 0.13},
	{"id": &"constitution", "min": 2.0, "max": 4.0},
	{"id": &"spirit", "min": 2.0, "max": 4.0},
	{"id": &"agility", "min": 2.0, "max": 4.0},
	{"id": &"element_power", "min": 0.06, "max": 0.12},
	{"id": &"cast_range_bonus", "min": 1.0, "max": 2.5},
	{"id": &"exp_gain_mult", "min": 0.12, "max": 0.25},
]

const AFFIX_NAME_PREFIX := {
	&"attack_value": "破军",
	&"attack_rate": "疾风",
	&"crit_chance": "鹰眼",
	&"crit_multiplier": "诛心",
	&"damage_dealt_mult": "战意",
	&"shell_damage_mult": "碎甲",
	&"splash_radius": "焚天",
	&"boss_dmg": "屠神",
	&"armor_pen": "蚀骨",
	&"cooldown_scale": "时光",
	&"attack_range": "追星",
	&"bounce_times": "惊雷",
	&"spell_crit_chance": "秘法",
	&"spell_crit_multiplier": "星陨",
	&"magic_pen": "破魔",
	&"constitution": "磐石",
	&"spirit": "灵蕴",
	&"agility": "飞燕",
	&"element_power": "五行",
	&"cast_range_bonus": "通玄",
	&"exp_gain_mult": "悟道",
}

const TIER_WEAPON_NOUN := ["短刃", "战符", "灵宝", "玄兵", "仙器", "神兵"]

const AFFIX_ICONS := {
	&"attack_value": "res://Asserts/Images/icon/item/axe.png",
	&"attack_rate": "res://Asserts/Images/icon/skill/ack_speed_up.png",
	&"crit_chance": "res://Asserts/Images/icon/skill/critical_hit.png",
	&"crit_multiplier": "res://Asserts/Images/icon/skill/critical_hit.png",
	&"damage_dealt_mult": "res://Asserts/Images/icon/skill/rage_power.png",
	&"shell_damage_mult": "res://Asserts/Images/icon/skill/storm_hammer.png",
	&"splash_radius": "res://Asserts/Images/icon/skill/fire_rain.png",
	&"boss_dmg": "res://Asserts/Images/icon/skill/zeus_lightning_bolt.png",
	&"armor_pen": "res://Asserts/Images/icon/skill/scream_pain.png",
	&"cooldown_scale": "res://Asserts/Images/icon/skill/force_field.png",
	&"attack_range": "res://Asserts/Images/icon/skill/mult_attack.png",
	&"bounce_times": "res://Asserts/Images/icon/skill/thunder_chain.png",
	&"spell_crit_chance": "res://Asserts/Images/icon/skill/starfall.png",
	&"spell_crit_multiplier": "res://Asserts/Images/icon/skill/starfall.png",
	&"magic_pen": "res://Asserts/Images/icon/skill/ice_storm.png",
	&"constitution": "res://Asserts/Images/icon/skill/force_field.png",
	&"spirit": "res://Asserts/Images/icon/skill/starfall.png",
	&"agility": "res://Asserts/Images/icon/skill/ack_speed_up.png",
	&"element_power": "res://Asserts/Images/icon/skill/rage_power.png",
	&"cast_range_bonus": "res://Asserts/Images/icon/skill/mult_attack.png",
	&"exp_gain_mult": "res://Asserts/Images/icon/skill/starfall.png",
}


static func get_legendary_recipes() -> Dictionary:
	return ContentRegistryScript.get_legendary_item_recipes()


static func generate_random_item(rarity: int, rng: RandomNumberGenerator = null, forced_first_affix: StringName = &"") -> ItemResource:
	var r := rng if rng != null else RandomNumberGenerator.new()
	if rng == null:
		r.randomize()
	var tier := clampi(rarity, RarityTier.WHITE, RarityTier.ORANGE)
	var item := ItemResource.new()
	item.rarity_tier = tier
	var mult: float = STAT_MULT[tier] * float(preload("res://System/combat/balance_profile.gd").section("equipment").get("affix_scale_by_tier", [1,1,1,1,1,1])[tier])
	var settings := preload("res://System/combat/balance_profile.gd").section("equipment")
	var cnt: int = int(settings.get("affix_counts", {}).get(str(tier), AFFIX_COUNTS[tier]))
	var pool := AFFIX_POOL.duplicate(true)
	for entry in pool:
		var bounds: Dictionary = settings.get("affix_bounds", {}).get(String(entry.id), {})
		entry.min = bounds.get("min", entry.min)
		entry.max = bounds.get("max", entry.max)
	var affixes: Dictionary = {}

	if forced_first_affix != &"":
		for i in pool.size():
			if pool[i]["id"] == forced_first_affix:
				var entry: Dictionary = pool[i]
				affixes[forced_first_affix] = snappedf(r.randf_range(entry["min"], entry["max"]) * mult, 0.001)
				pool.remove_at(i)
				break

	while affixes.size() < cnt and not pool.is_empty():
		var idx := r.randi_range(0, pool.size() - 1)
		var af: Dictionary = pool[idx]
		pool.remove_at(idx)
		var conflict := false
		for group in settings.get("exclusive_affixes", []):
			if not String(af.id) in group:
				continue
			for selected in affixes:
				if String(selected) in group:
					conflict = true
		if conflict:
			continue
		affixes[af["id"]] = snappedf(r.randf_range(af["min"], af["max"]) * mult, 0.001)

	item.random_affixes = affixes
	if not affixes.is_empty():
		var lead_key: StringName = StringName(str(affixes.keys()[0]))
		var prefix: String = str(AFFIX_NAME_PREFIX.get(lead_key, "神匠"))
		var noun: String = TIER_WEAPON_NOUN[tier]
		item.title = "%s%s" % [prefix, noun]
		item.code = "gen_%s_t%d_%d" % [String(lead_key), tier, r.randi_range(100, 999)]
		item.icon_path = str(AFFIX_ICONS.get(lead_key, "res://Asserts/Images/icon/item/axe.png"))
	if tier == RarityTier.ORANGE:
		item.is_growth_equip = true
		item.equip_max_level = 15
		item.stat_per_level = {"agi": 1.5, "str": 0.5}
	return item


static func merge_three_to_one(items: Array, great_success_chance: float = 0.15, rng: RandomNumberGenerator = null) -> ItemResource:
	if items.size() < 3:
		return null
	var base_tier: int = int(items[0].rarity_tier)
	if base_tier >= RarityTier.ORANGE:
		return null
	for i in range(1, 3):
		if int(items[i].rarity_tier) != base_tier:
			return null
	var r := rng if rng != null else RandomNumberGenerator.new()
	if rng == null:
		r.randomize()
	var next_tier := base_tier + 1
	if next_tier < RarityTier.ORANGE and r.randf() < great_success_chance:
		next_tier += 1
	return generate_random_item(next_tier, r)


static func directed_merge(main_item: ItemResource, sacrifices: Array, dust_available: int, dust_cost: int = 25, rng: RandomNumberGenerator = null) -> Dictionary:
	if main_item == null or sacrifices.size() < 2 or dust_available < dust_cost:
		return {"item": null, "dust_spent": 0}
	var base_tier := main_item.rarity_tier
	if base_tier >= RarityTier.ORANGE:
		return {"item": null, "dust_spent": 0}
	for i in range(2):
		if int(sacrifices[i].rarity_tier) != base_tier:
			return {"item": null, "dust_spent": 0}
	var first_key: StringName = &""
	if not main_item.random_affixes.is_empty():
		first_key = StringName(str(main_item.random_affixes.keys()[0]))
	var forged := generate_random_item(base_tier + 1, rng, first_key)
	return {"item": forged, "dust_spent": dust_cost}


static func craft_legendary_recipe(item_a: ItemResource, item_b: ItemResource, recipe_id: StringName, dust_available: int, dust_cost: int = -1) -> Dictionary:
	if item_a == null or item_b == null:
		return {"item": null, "dust_spent": 0}
	var recipe: Resource = ContentRegistryScript.get_legendary_item_recipe(recipe_id)
	if recipe == null:
		return {"item": null, "dust_spent": 0}
	var req_rarity: int = int(recipe.get(&"required_material_rarity"))
	var effective_cost: int = dust_cost if dust_cost >= 0 else int(recipe.get(&"dust_cost"))
	if dust_available < effective_cost:
		return {"item": null, "dust_spent": 0}
	if item_a.rarity_tier != req_rarity or item_b.rarity_tier != req_rarity:
		return {"item": null, "dust_spent": 0}
	var orange := ItemResource.new()
	orange.code = String(recipe_id)
	orange.title = str(recipe.get(&"title"))
	orange.desc = str(recipe.get(&"desc"))
	orange.rarity_tier = RarityTier.ORANGE
	orange.is_growth_equip = true
	orange.equip_max_level = int(recipe.get(&"equip_max_level"))
	orange.random_affixes = (recipe.get(&"affixes") as Dictionary).duplicate()
	orange.stat_per_level = (recipe.get(&"stat_per_level") as Dictionary).duplicate()
	var elem_aff: Variant = recipe.get(&"element_affinity_bonuses")
	if elem_aff is Dictionary:
		orange.element_affinity_bonuses = (elem_aff as Dictionary).duplicate()
	orange.guaranteed_crit_interval = int(recipe.get(&"guaranteed_crit_interval"))
	var umods: Array[AttributeModifierDef] = []
	var src_mods: Variant = recipe.get(&"unique_modifiers")
	if src_mods is Array:
		for um in src_mods:
			if um is AttributeModifierDef:
				umods.append(um)
	orange.unique_modifiers = umods
	var b: Variant = recipe.get(&"modifier_bundle")
	if b is ModifierBundle:
		orange.modifier_bundle = b as ModifierBundle
	return {"item": orange, "dust_spent": effective_cost}


static func salvage_item(item: ItemResource) -> int:
	if item == null:
		return 0
	var tier := clampi(item.rarity_tier, RarityTier.WHITE, RarityTier.ORANGE)
	return int(preload("res://System/combat/balance_profile.gd").section("equipment").get("salvage_dust", SALVAGE_DUST)[tier])
