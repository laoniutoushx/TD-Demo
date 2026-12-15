extends RefCounted

var session_id := 0
var instance_id := 0

const ARMOR_SHELL := 1
const SHIELD := 2
var defense_mask: int:
	get:
		if vitals != null:
			return vitals.layers(vitals_handle)
		return (ARMOR_SHELL if armor_shell_remaining != 0.0 else 0) | (SHIELD if shield_remaining != 0.0 else 0)
var armor_shell_remaining := 0.0:
	get:
		return armor_shell_remaining if vitals == null else float(vitals.shell_at(vitals_handle))
	set(value):
		if vitals == null:
			armor_shell_remaining = value
		else:
			vitals.set_shell(vitals_handle, value)
var shield_remaining := 0.0:
	get:
		return shield_remaining if vitals == null else float(vitals.shield_at(vitals_handle))
	set(value):
		if vitals == null:
			shield_remaining = value
		else:
			vitals.set_shield(vitals_handle, value)
# One authority per unit. A detached or dead actor retains its last HP so
# death observers and references held by queued rules can still inspect it.
var vitals: Object
var vitals_handle := 0
var vitals_borrowed := false
var health := 0.0:
	get:
		return health if vitals == null else float(vitals.health(vitals_handle))
	set(value):
		if vitals == null:
			health = value
		else:
			vitals.set_health(vitals_handle, value)


func borrow_vitals(store: Object, handle: int) -> bool:
	if vitals != null or not is_instance_valid(store) or not store.valid(handle):
		return false
	vitals_handle = handle
	vitals = store
	vitals_borrowed = true
	return true


func release_borrowed() -> void:
	if not vitals_borrowed:
		return
	# Preserve the terminal values for post-hit and queued rule observers.
	# Only TDCombatWorld's owner may recycle this generation.
	var hp := health
	var shell := armor_shell_remaining
	var shield := shield_remaining
	vitals = null
	vitals_handle = 0
	vitals_borrowed = false
	health = hp
	armor_shell_remaining = shell
	shield_remaining = shield


func bind_vitals(store: Object) -> void:
	if vitals_borrowed:
		if store == null:
			release_borrowed()
		return
	if vitals == store:
		return
	var shell := armor_shell_remaining
	var shield := shield_remaining
	if vitals != null:
		var last := health
		vitals.retire(vitals_handle)
		vitals = null
		vitals_handle = 0
		health = last
		armor_shell_remaining = shell
		shield_remaining = shield
	if store != null:
		var handle: int = store.attach(health)
		if handle > 0:
			vitals_handle = handle
			vitals = store
			if shell != 0.0:
				store.set_shell(handle, shell)
			if shield != 0.0:
				store.set_shield(handle, shield)


var temporary_shields: Dictionary[int, float] = {}:
	set(value):
		invalidate_view_inputs()
		temporary_shields = value
var shield_expiry: Dictionary[int, Callable] = {}
var legacy_critical_rolls: Dictionary[int, ProbabilityController] = {}
var legacy_critical_multipliers: Dictionary[int, float] = {}
var legacy_evasion_rolls: Dictionary[int, ProbabilityController] = {}:
	set(value):
		invalidate_view_inputs()
		legacy_evasion_rolls = value


func invalidate_view_inputs() -> void:
	# Replacing an exported container severs the native read-through alias.
	# Keep the handle borrowed but require a new binding before batching.
	if vitals_borrowed and vitals != null and vitals.has_method(&"set_view"):
		vitals.set_view(vitals_handle, true)


func publish_observer(bit: StringName, active: bool) -> void:
	if vitals_borrowed and vitals != null and vitals.has_method(&"set_observer"):
		vitals.set_observer(vitals_handle, ClassDB.class_get_integer_constant(&"TDCombatWorld", bit), active)


func set_temporary_shield(id: int, amount: float) -> void:
	temporary_shields[id] = amount
	publish_observer(&"OBS_TEMP_SHIELD", true)


func remove_temporary_shield(id: int) -> void:
	if temporary_shields.erase(id) and temporary_shields.is_empty():
		publish_observer(&"OBS_TEMP_SHIELD", false)


func set_evasion_roll(id: int, roll: ProbabilityController) -> void:
	if roll == null:
		legacy_evasion_rolls.erase(id)
	else:
		legacy_evasion_rolls[id] = roll
	publish_observer(&"OBS_LEGACY_EVASION", not legacy_evasion_rolls.is_empty())


func absorb_temporary_shield_damage(amount: float) -> float:
	if temporary_shields.is_empty():
		return 0.0
	var remaining := amount
	for id in temporary_shields.keys():
		if remaining <= 0.0:
			break
		var spent := minf(temporary_shields[id], remaining)
		remaining -= spent
		temporary_shields[id] -= spent
		if temporary_shields[id] <= 0.0:
			remove_temporary_shield(id)
			var expiry: Callable = shield_expiry.get(id, Callable())
			if expiry.is_valid():
				expiry.call_deferred()
	return amount - remaining

var upgrade_tier := 0
var paid_feathers := 0
var attack_counter := 0
var focus_target_id := 0
var focus_elapsed := 0.0
var wave_flags: Dictionary[StringName, int] = {}
var _guaranteed_crit_leases: Dictionary = {}  # lease_key -> {"interval": int, "count": int}
var _guaranteed_crit_uid: String = ""
var _attack_orbs: Dictionary = {}  # orb_key -> {"orb": Resource, "enabled": bool}
var _empowered_orbs: Dictionary = {}  # attack_uid -> Resource
var _empowered_orb_order: Array[String] = []
var devour_count: int = 0


func register_attack_orb(lease_key: String, orb: Resource, enabled: bool = true) -> void:
	if lease_key.is_empty() or orb == null:
		return
	_attack_orbs[lease_key] = {"orb": orb, "enabled": enabled}


func unregister_attack_orb(lease_key: String) -> void:
	_attack_orbs.erase(lease_key)


func set_attack_orb_enabled(lease_key: String, enabled: bool) -> void:
	if _attack_orbs.has(lease_key):
		_attack_orbs[lease_key]["enabled"] = enabled


func get_best_enabled_orb() -> Resource:
	var best: Resource = null
	var best_prio := -999999
	for entry in _attack_orbs.values():
		if not bool(entry.get("enabled", false)):
			continue
		var orb: Resource = entry.get("orb") as Resource
		if orb == null:
			continue
		var prio := int(orb.get(&"priority")) if orb.get(&"priority") != null else 0
		if best == null or prio > best_prio:
			best = orb
			best_prio = prio
	return best


func consume_orb_for_attack(attack_uid: String, unit: Object) -> Resource:
	if attack_uid.is_empty() or not is_instance_valid(unit):
		return null
	var orb := get_best_enabled_orb()
	if orb == null:
		return null
	var cost := maxf(0.0, float(orb.get(&"mana_cost")) if orb.get(&"mana_cost") != null else 0.0)
	var cur_mp := float(unit.get(&"mana")) if unit.get(&"mana") != null else 0.0
	if cur_mp + 0.0001 < cost:
		return null
	if cost > 0.0:
		unit.set(&"mana", maxf(0.0, cur_mp - cost))
	_empowered_orbs[attack_uid] = orb
	_empowered_orb_order.append(attack_uid)
	while _empowered_orb_order.size() > 32:
		var old_uid: String = _empowered_orb_order.pop_front()
		_empowered_orbs.erase(old_uid)
	return orb


func get_empowered_orb(attack_uid: String) -> Resource:
	if attack_uid.is_empty():
		return null
	return _empowered_orbs.get(attack_uid) as Resource


func register_guaranteed_crit_interval(lease_key: String, interval: int) -> void:
	if lease_key.is_empty() or interval <= 0:
		return
	_guaranteed_crit_leases[lease_key] = {"interval": interval, "count": 0}


func unregister_guaranteed_crit_interval(lease_key: String) -> void:
	if _guaranteed_crit_leases.has(lease_key):
		_guaranteed_crit_leases.erase(lease_key)
	if _guaranteed_crit_leases.is_empty():
		_guaranteed_crit_uid = ""


func record_primary_attack_round(attack_uid: String) -> bool:
	if _guaranteed_crit_leases.is_empty():
		return false
	var triggered := false
	for k in _guaranteed_crit_leases.keys():
		var entry: Dictionary = _guaranteed_crit_leases[k]
		var interval: int = int(entry.get("interval", 0))
		if interval <= 0:
			continue
		var next_cnt: int = int(entry.get("count", 0)) + 1
		entry["count"] = next_cnt
		if next_cnt % interval == 0:
			triggered = true
	if triggered:
		_guaranteed_crit_uid = attack_uid
	elif _guaranteed_crit_uid == attack_uid:
		_guaranteed_crit_uid = ""
	return triggered


func is_guaranteed_crit_round(attack_uid: String) -> bool:
	return not attack_uid.is_empty() and not _guaranteed_crit_leases.is_empty() and _guaranteed_crit_uid == attack_uid


func clear_guaranteed_crit_leases() -> void:
	_guaranteed_crit_leases.clear()
	_guaranteed_crit_uid = ""

# Unit 4-attribute & level growth (力量 / 敏捷 / 灵性 / 根骨)
var can_level_up: bool = true
var max_level: int = 25
var unit_level := 1
var unit_exp := 0.0
var star_level := 1
var equip_slots_unlocked := 2
var base_item_slots := 2
var max_item_slots := 3
var slot_unlock_stars: Array[int] = [3]
var _slot_bonus_leases: Dictionary = {}
var _unlock_all_slots_leases: Dictionary = {}
var strength := 0.0
var agility := 0.0
var spirit := 0.0
var constitution := 0.0
var effective_spirit := 0.0
var effective_constitution := 0.0
var growth_rates: Dictionary = {"str": 1.0, "agi": 1.0, "spi": 1.0, "con": 1.0}
var element_affinities: Dictionary = {}
var _item_element_affinities: Dictionary = {}
var _stat_leases: Array[CombatTypes.Lease] = []


func get_element_affinity(elem: int) -> float:
	var total := float(element_affinities.get(elem, 0.0))
	for item_map in _item_element_affinities.values():
		if item_map is Dictionary:
			total += float(item_map.get(elem, 0.0))
	return total


func add_element_affinity(elem: int, delta: float, target_unit_element: int = 0) -> void:
	if is_zero_approx(delta):
		return
	if elem >= 1 and elem <= 5:
		element_affinities[elem] = float(element_affinities.get(elem, 0.0)) + delta
		return
	if target_unit_element >= 1 and target_unit_element <= 5:
		element_affinities[target_unit_element] = float(element_affinities.get(target_unit_element, 0.0)) + delta
	else:
		for i in range(1, 6):
			element_affinities[i] = float(element_affinities.get(i, 0.0)) + delta * 0.5


func get_total_growth_rate() -> float:
	if not can_level_up:
		return 0.0
	return float(growth_rates.get("str", 0.0)) + float(growth_rates.get("agi", 0.0)) + float(growth_rates.get("spi", 0.0)) + float(growth_rates.get("con", 0.0))


func get_required_exp_for_next_level(base_exp: float = 60.0, exp_growth: float = 1.26) -> float:
	if not can_level_up or unit_level >= max_level:
		return 0.0
	return base_exp * pow(exp_growth, unit_level - 1)


func sync_base_four_stats_to_unit(unit: Object) -> void:
	if not is_instance_valid(unit):
		return
	unit.set(&"can_level_up", can_level_up)
	unit.set(&"max_unit_level", max_level)
	unit.set(&"unit_growth_factor", get_total_growth_rate())
	unit.set(&"base_strength", strength)
	unit.set(&"base_agility", agility)
	unit.set(&"base_spirit", spirit)
	unit.set(&"base_constitution", constitution)
	if float(unit.get(&"strength")) <= 0.0 and strength > 0.0:
		unit.set(&"strength", strength)
	if float(unit.get(&"agility")) <= 0.0 and agility > 0.0:
		unit.set(&"agility", agility)
	if float(unit.get(&"spirit")) <= 0.0 and spirit > 0.0:
		unit.set(&"spirit", spirit)
	if float(unit.get(&"constitution")) <= 0.0 and constitution > 0.0:
		unit.set(&"constitution", constitution)


func roll_initial_attributes(clazz: Resource, rng: RandomNumberGenerator = null) -> void:
	if clazz == null:
		return
	var r: RandomNumberGenerator = rng if rng != null else RandomNumberGenerator.new()
	if rng == null:
		r.randomize()
	var can_lvl_v: Variant = clazz.get(&"can_level_up")
	can_level_up = bool(can_lvl_v) if can_lvl_v != null else true
	var max_lvl_v: Variant = clazz.get(&"max_unit_level")
	max_level = maxi(1, int(max_lvl_v)) if max_lvl_v != null else 25
	var sr: Variant = clazz.get(&"strength_range")
	var ar: Variant = clazz.get(&"agility_range")
	var spr: Variant = clazz.get(&"spirit_range")
	var cr: Variant = clazz.get(&"constitution_range")
	if sr is Vector2:
		strength = snappedf(r.randf_range(sr.x, sr.y), 0.1)
	if ar is Vector2:
		agility = snappedf(r.randf_range(ar.x, ar.y), 0.1)
	if spr is Vector2:
		spirit = snappedf(r.randf_range(spr.x, spr.y), 0.1)
	if cr is Vector2:
		constitution = snappedf(r.randf_range(cr.x, cr.y), 0.1)
	effective_spirit = spirit
	effective_constitution = constitution
	if can_level_up:
		var grr: Variant = clazz.get(&"growth_rate_ranges")
		if grr is Dictionary:
			for k in ["str", "agi", "spi", "con"]:
				var v: Variant = grr.get(k)
				if v is Vector2:
					growth_rates[k] = snappedf(r.randf_range(v.x, v.y), 0.05)
	else:
		growth_rates = {"str": 0.0, "agi": 0.0, "spi": 0.0, "con": 0.0}
		unit_exp = 0.0
	if clazz.get(&"initial_item_slots") != null:
		base_item_slots = clampi(int(clazz.get(&"initial_item_slots")), 0, 3)
		var max_v: Variant = clazz.get(&"max_item_slots")
		max_item_slots = clampi(int(max_v) if max_v != null else 3, base_item_slots, 3)
		var sus: Variant = clazz.get(&"slot_unlock_stars")
		slot_unlock_stars = []
		if sus is Array:
			for s in sus:
				slot_unlock_stars.append(int(s))
		recompute_item_slots()


func grant_exp(amount: float, max_level_cap: int = 25, base_exp: float = 60.0, exp_growth: float = 1.26) -> int:
	if not can_level_up or amount <= 0.0:
		return 0
	var cap := mini(max_level_cap, max_level) if max_level > 0 else max_level_cap
	if unit_level >= cap:
		return 0
	unit_exp += amount
	var levels_gained := 0
	var req := base_exp * pow(exp_growth, unit_level - 1)
	while unit_exp >= req and unit_level < cap:
		unit_exp -= req
		unit_level += 1
		levels_gained += 1
		strength += float(growth_rates.get("str", 1.0))
		agility += float(growth_rates.get("agi", 1.0))
		spirit += float(growth_rates.get("spi", 1.0))
		constitution += float(growth_rates.get("con", 1.0))
		req = base_exp * pow(exp_growth, unit_level - 1)
	return levels_gained


func force_level_up(levels: int, max_level_cap: int = -1) -> int:
	if not can_level_up or levels <= 0:
		return 0
	var cap := mini(max_level_cap, max_level) if max_level_cap > 0 else max_level
	var gained := 0
	while gained < levels and unit_level < cap:
		unit_level += 1
		gained += 1
		strength += float(growth_rates.get("str", 1.0))
		agility += float(growth_rates.get("agi", 1.0))
		spirit += float(growth_rates.get("spi", 1.0))
		constitution += float(growth_rates.get("con", 1.0))
	return gained


func apply_star_growth(mult: float = 2.5) -> void:
	star_level += 1
	strength += float(growth_rates.get("str", 1.0)) * mult
	agility += float(growth_rates.get("agi", 1.0)) * mult
	spirit += float(growth_rates.get("spi", 1.0)) * mult
	constitution += float(growth_rates.get("con", 1.0)) * mult
	recompute_item_slots()


func recompute_item_slots() -> int:
	if not _unlock_all_slots_leases.is_empty():
		equip_slots_unlocked = clampi(max_item_slots, 0, 3)
		return equip_slots_unlocked
	var star_unlocks := 0
	for req_star in slot_unlock_stars:
		if star_level >= int(req_star):
			star_unlocks += 1
	var bonus := 0
	for v in _slot_bonus_leases.values():
		bonus += int(v)
	equip_slots_unlocked = clampi(base_item_slots + star_unlocks + bonus, 0, max_item_slots)
	return equip_slots_unlocked


func acquire_slot_lease(key: String, bonus: int, unlock_all: bool) -> void:
	if bonus != 0:
		_slot_bonus_leases[key] = bonus
	if unlock_all:
		_unlock_all_slots_leases[key] = true
	recompute_item_slots()


func release_slot_lease(key: String) -> void:
	_slot_bonus_leases.erase(key)
	_unlock_all_slots_leases.erase(key)
	recompute_item_slots()


func get_unlocked_item_slots() -> int:
	return clampi(equip_slots_unlocked, 0, max_item_slots)


func get_max_item_slots() -> int:
	return clampi(max_item_slots, 0, 3)


func get_spirit_skill_mult(per_spi: float = 0.025) -> float:
	return 1.0 + maxf(0.0, maxf(effective_spirit, spirit)) * per_spi


func get_jam_resistance(per_con: float = 0.012) -> float:
	return minf(0.50, maxf(0.0, maxf(effective_constitution, constitution)) * per_con)


func sync_attribute_leases(unit: Object, attr_svc: AttributeService) -> void:
	if not is_instance_valid(unit) or attr_svc == null:
		return
	sync_base_four_stats_to_unit(unit)
	var tid := unit.get_instance_id()
	var was_syncing := attr_svc._syncing_four_stats.has(tid)
	attr_svc._syncing_four_stats[tid] = true
	for k in [&"strength", &"agility", &"spirit", &"constitution"]:
		attr_svc.recalculate(unit, k)
	if not was_syncing:
		attr_svc._syncing_four_stats.erase(tid)

	var str_bd: Dictionary = attr_svc.get_attribute_breakdown(unit, &"strength")
	var agi_bd: Dictionary = attr_svc.get_attribute_breakdown(unit, &"agility")
	var spi_bd: Dictionary = attr_svc.get_attribute_breakdown(unit, &"spirit")
	var con_bd: Dictionary = attr_svc.get_attribute_breakdown(unit, &"constitution")

	var str_w := float(str_bd["white"])
	var str_b := float(str_bd["bonus"])
	var agi_w := float(agi_bd["white"])
	var agi_b := float(agi_bd["bonus"])
	var spi_w := float(spi_bd["white"])
	var spi_b := float(spi_bd["bonus"])
	var con_w := float(con_bd["white"])
	var con_b := float(con_bd["bonus"])

	effective_spirit = float(spi_bd["effective"])
	effective_constitution = float(con_bd["effective"])

	attr_svc.begin_batch(tid)
	for l in _stat_leases:
		if l != null and l.is_valid():
			attr_svc.release(l)
	_stat_leases.clear()

	if not is_zero_approx(str_w):
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"attack_value", CombatTypes.ModOp.FLAT_ADD, str_w * 1.8, &"unit_four_stats", CombatTypes.StackingPolicy.INDEPENDENT, true))
	if not is_zero_approx(str_b):
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"attack_value", CombatTypes.ModOp.FLAT_ADD, str_b * 1.8, &"unit_four_stats_bonus", CombatTypes.StackingPolicy.INDEPENDENT, false))

	if not is_zero_approx(agi_w):
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"attack_rate", CombatTypes.ModOp.PERCENT_ADD, agi_w * 0.015, &"unit_four_stats", CombatTypes.StackingPolicy.INDEPENDENT, true))
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"crit_chance", CombatTypes.ModOp.FLAT_ADD, agi_w * 0.0025, &"unit_four_stats", CombatTypes.StackingPolicy.INDEPENDENT, true))
	if not is_zero_approx(agi_b):
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"attack_rate", CombatTypes.ModOp.PERCENT_ADD, agi_b * 0.015, &"unit_four_stats_bonus", CombatTypes.StackingPolicy.INDEPENDENT, false))
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"crit_chance", CombatTypes.ModOp.FLAT_ADD, agi_b * 0.0025, &"unit_four_stats_bonus", CombatTypes.StackingPolicy.INDEPENDENT, false))

	if not is_zero_approx(spi_w):
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"spell_crit_chance", CombatTypes.ModOp.FLAT_ADD, spi_w * 0.002, &"unit_four_stats", CombatTypes.StackingPolicy.INDEPENDENT, true))
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"mana_recove_rate_factor", CombatTypes.ModOp.FLAT_ADD, spi_w * 0.15, &"unit_four_stats", CombatTypes.StackingPolicy.INDEPENDENT, true))
	if not is_zero_approx(spi_b):
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"spell_crit_chance", CombatTypes.ModOp.FLAT_ADD, spi_b * 0.002, &"unit_four_stats_bonus", CombatTypes.StackingPolicy.INDEPENDENT, false))
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"mana_recove_rate_factor", CombatTypes.ModOp.FLAT_ADD, spi_b * 0.15, &"unit_four_stats_bonus", CombatTypes.StackingPolicy.INDEPENDENT, false))

	if not is_zero_approx(con_w):
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"shell_damage_mult", CombatTypes.ModOp.FLAT_ADD, con_w * 0.02, &"unit_four_stats", CombatTypes.StackingPolicy.INDEPENDENT, true))
	if not is_zero_approx(con_b):
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"shell_damage_mult", CombatTypes.ModOp.FLAT_ADD, con_b * 0.02, &"unit_four_stats_bonus", CombatTypes.StackingPolicy.INDEPENDENT, false))

	if star_level >= 2:
		var atk_m := 1.32 if star_level == 2 else (1.75 if star_level == 3 else 2.35)
		var rate_m := 1.10 if star_level == 2 else (1.22 if star_level == 3 else 1.38)
		var dmg_m := 1.08 if star_level == 2 else (1.18 if star_level == 3 else 1.32)
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"attack_value", CombatTypes.ModOp.MULTIPLY, atk_m, &"unit_star_tier", CombatTypes.StackingPolicy.INDEPENDENT, true))
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"attack_rate", CombatTypes.ModOp.MULTIPLY, rate_m, &"unit_star_tier", CombatTypes.StackingPolicy.INDEPENDENT, true))
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"damage_dealt_mult", CombatTypes.ModOp.MULTIPLY, dmg_m, &"unit_star_tier", CombatTypes.StackingPolicy.INDEPENDENT, true))
		if star_level >= 4:
			_stat_leases.append(attr_svc.acquire_modifier(unit, &"crit_chance", CombatTypes.ModOp.FLAT_ADD, 0.06, &"unit_star_tier", CombatTypes.StackingPolicy.INDEPENDENT, true))
			_stat_leases.append(attr_svc.acquire_modifier(unit, &"spell_crit_chance", CombatTypes.ModOp.FLAT_ADD, 0.06, &"unit_star_tier", CombatTypes.StackingPolicy.INDEPENDENT, true))
			_stat_leases.append(attr_svc.acquire_modifier(unit, &"armor_pen", CombatTypes.ModOp.FLAT_ADD, 0.10, &"unit_star_tier", CombatTypes.StackingPolicy.INDEPENDENT, true))
			_stat_leases.append(attr_svc.acquire_modifier(unit, &"magic_pen", CombatTypes.ModOp.FLAT_ADD, 0.10, &"unit_star_tier", CombatTypes.StackingPolicy.INDEPENDENT, true))
	if devour_count > 0:
		_stat_leases.append(attr_svc.acquire_modifier(unit, &"damage_dealt_mult", CombatTypes.ModOp.FLAT_ADD, 0.08 * float(mini(devour_count, 3)), &"unit_devour_bonus", CombatTypes.StackingPolicy.INDEPENDENT, true))
	attr_svc.end_batch(unit)



func reset_wave_flags() -> void:
	wave_flags.clear()
