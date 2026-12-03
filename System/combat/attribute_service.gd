class_name AttributeService
extends RefCounted

signal attribute_changed(target: Object, attribute: StringName, effective: float, base_val: float)

const ATTRIBUTE_BASE_MAP: Dictionary = {
	&"move_speed": &"base_move_speed",
	&"attack_value": &"base_attack_value",
	&"attack_rate": &"base_attack_rate",
	&"attack_range": &"base_attack_range",
	&"max_health": &"base_max_health",
	&"max_mana": &"base_max_mana",
	&"damage_dealt_mult": &"base_damage_dealt_mult",
	&"damage_taken_mult": &"base_damage_taken_mult",
	&"shell_damage_mult": &"base_shell_damage_mult",
	&"crit_chance": &"base_crit_chance",
	&"crit_multiplier": &"base_crit_multiplier",
	&"spell_crit_chance": &"base_spell_crit_chance",
	&"spell_crit_multiplier": &"base_spell_crit_multiplier",
	&"evasion_chance": &"base_evasion_chance",
	&"splash_radius": &"base_splash_radius",
	&"attack_num": &"base_attack_num",
	&"pierce_count": &"base_pierce_count",
	&"bounce_times": &"base_bounce_times",
	&"bounce_distance": &"base_bounce_distance",
	&"cooldown_scale": &"base_cooldown_scale",
	&"boss_dmg": &"base_boss_dmg",
	&"armor_pen": &"base_armor_pen",
	&"armor_amount": &"base_armor_amount",
	&"magic_resistance": &"base_magic_resistance",
	&"magic_pen": &"base_magic_pen",
	&"crit_chance_resist": &"base_crit_chance_resist",
	&"crit_damage_reduction": &"base_crit_damage_reduction",
	&"percent_hp_damage_resist": &"base_percent_hp_damage_resist",
	&"max_hit_hp_ratio": &"base_max_hit_hp_ratio",
	&"health_recove_rate_factor": &"base_health_recove_rate_factor",
	&"health_regen_pct": &"base_health_regen_pct",
	&"mana_recove_rate_factor": &"base_mana_recove_rate_factor",
}

const ATTRIBUTE_CLAMP_MAP: Dictionary = {
	&"max_health": Vector2(1.0, 999999999.0),
	&"move_speed": Vector2(0.0, 20.0),
	&"attack_value": Vector2(0.0, 999999.0),
	&"attack_rate": Vector2(0.1, 12.0),
	&"attack_range": Vector2(1.0, 40.0),
	&"max_mana": Vector2(0.0, 99999999.0),
	&"damage_dealt_mult": Vector2(0.1, 20.0),
	&"damage_taken_mult": Vector2(0.2, 3.0),
	&"shell_damage_mult": Vector2(0.1, 5.0),
	&"crit_chance": Vector2(0.0, 1.0),
	&"crit_multiplier": Vector2(1.0, 10.0),
	&"spell_crit_chance": Vector2(0.0, 1.0),
	&"spell_crit_multiplier": Vector2(1.0, 10.0),
	&"evasion_chance": Vector2(0.0, 0.85),
	&"splash_radius": Vector2(0.0, 12.0),
	&"attack_num": Vector2(1.0, 8.0),
	&"pierce_count": Vector2(0.0, 6.0),
	&"bounce_times": Vector2(0.0, 10.0),
	&"cooldown_scale": Vector2(0.20, 3.0),
	&"boss_dmg": Vector2(0.0, 3.0),
	&"armor_pen": Vector2(0.0, 0.85),
	&"armor_amount": Vector2(-60.0, 400.0),
	&"magic_resistance": Vector2(-0.65, 0.90),
	&"magic_pen": Vector2(0.0, 0.85),
	&"crit_chance_resist": Vector2(0.0, 0.75),
	&"crit_damage_reduction": Vector2(0.0, 0.75),
	&"percent_hp_damage_resist": Vector2(0.0, 0.95),
	&"max_hit_hp_ratio": Vector2(0.0, 1.0),
	&"health_recove_rate_factor": Vector2(0.0, 100000.0),
	&"health_regen_pct": Vector2(0.0, 0.25),
	&"mana_recove_rate_factor": Vector2(0.0, 10000.0),
}

const INT_ATTRIBUTES: Dictionary = {
	&"attack_num": true,
	&"pierce_count": true,
	&"bounce_times": true,
}

var _next_id: int = 1
var _generations: Dictionary = {} # lease_id -> generation
var _entries: Dictionary = {}     # lease_id -> Dictionary
var _target_leases: Dictionary = {} # target_id -> Dictionary(lease_id -> true)
var _targets: Dictionary = {}     # target_id -> WeakRef


func acquire_modifier(
	target: Object,
	attribute: StringName,
	op: CombatTypes.ModOp,
	value: float,
	group_id: StringName = &"",
	stacking: CombatTypes.StackingPolicy = CombatTypes.StackingPolicy.INDEPENDENT
) -> CombatTypes.Lease:
	if not is_instance_valid(target):
		return CombatTypes.Lease.invalid(&"attribute")

	var target_id: int = target.get_instance_id()
	_ensure_base_seeded(target, target_id, attribute)
	var lease_id: int = _next_id
	_next_id += 1
	var gen: int = int(_generations.get(lease_id, 0)) + 1
	_generations[lease_id] = gen

	var lease := CombatTypes.Lease.create(lease_id, gen, &"attribute")
	_entries[lease_id] = {
		"target_id": target_id,
		"attribute": attribute,
		"op": op,
		"value": value,
		"group_id": group_id,
		"stacking": stacking,
		"generation": gen,
	}
	if not _target_leases.has(target_id):
		_target_leases[target_id] = {}
	_target_leases[target_id][lease_id] = true
	_targets[target_id] = weakref(target)

	recalculate(target, attribute)
	return lease


func release(lease: CombatTypes.Lease) -> void:
	if lease == null or not lease.is_valid():
		return
	if not _entries.has(lease.id):
		lease.invalidate()
		return
	var entry: Dictionary = _entries[lease.id]
	if int(entry.get("generation", -1)) != lease.generation:
		lease.invalidate()
		return

	var target_id: int = int(entry["target_id"])
	var attribute: StringName = entry["attribute"]
	_entries.erase(lease.id)
	if _target_leases.has(target_id):
		_target_leases[target_id].erase(lease.id)
		if _target_leases[target_id].is_empty():
			_target_leases.erase(target_id)
	lease.invalidate()

	var target: Object = _get_target(target_id)
	if is_instance_valid(target):
		recalculate(target, attribute)
	else:
		_targets.erase(target_id)


func clear_target(target_id: int) -> void:
	if not _target_leases.has(target_id):
		_targets.erase(target_id)
		return
	var lease_ids: Array = _target_leases[target_id].keys()
	for lid in lease_ids:
		_entries.erase(lid)
	_target_leases.erase(target_id)
	var target: Object = _get_target(target_id)
	if is_instance_valid(target):
		recalculate_all(target)
	_targets.erase(target_id)


func clear_all() -> void:
	var targets_to_recalc: Array[Object] = []
	for tid in _target_leases.keys():
		var t: Object = _get_target(int(tid))
		if is_instance_valid(t):
			targets_to_recalc.append(t)
	_entries.clear()
	_target_leases.clear()
	_targets.clear()
	for t in targets_to_recalc:
		recalculate_all(t)


func recalculate_all(target: Object) -> void:
	if not is_instance_valid(target):
		return
	for attr in ATTRIBUTE_BASE_MAP.keys():
		if target.get(attr) != null:
			recalculate(target, attr)


func recalculate(target: Object, attribute: StringName = &"move_speed") -> float:
	if not is_instance_valid(target):
		return 0.0
	if not ATTRIBUTE_BASE_MAP.has(attribute):
		return 0.0

	var target_id: int = target.get_instance_id()
	var base_val: float = _read_base_attribute(target, attribute)
	var active_mods: Array[Dictionary] = _collect_active_modifiers(target_id, attribute)

	var flat_sum: float = 0.0
	var percent_sum: float = 0.0
	var multiply_prod: float = 1.0

	for mod in active_mods:
		var op: int = int(mod["op"])
		var val: float = float(mod["value"])
		match op:
			CombatTypes.ModOp.FLAT_ADD:
				flat_sum += val
			CombatTypes.ModOp.PERCENT_ADD:
				percent_sum += val
			CombatTypes.ModOp.MULTIPLY:
				multiply_prod *= val

	var prev_max_hp := 0.0
	var prev_hp := -1.0
	if attribute == &"max_health":
		var pm: Variant = target.get(&"max_health")
		var ph: Variant = target.get(&"health")
		if pm != null:
			prev_max_hp = float(pm)
		if ph != null:
			prev_hp = float(ph)
	var effective: float = (base_val + flat_sum) * (1.0 + percent_sum) * multiply_prod
	var bounds: Vector2 = ATTRIBUTE_CLAMP_MAP.get(attribute, Vector2(0.0, INF))
	effective = clampf(effective, bounds.x, bounds.y)
	if INT_ATTRIBUTES.has(attribute):
		var rounded: int = int(roundf(effective))
		effective = float(rounded)
		target.set(attribute, rounded)
	else:
		target.set(attribute, effective)
	if attribute == &"max_health" and prev_max_hp > 0.0 and prev_hp > 0.0 and not is_equal_approx(effective, prev_max_hp):
		target.set(&"health", clampf(prev_hp * (effective / prev_max_hp), 1.0, effective))
	elif attribute == &"attack_value" and target.get(&"attack_value_min") != null and target.get(&"attack_value_max") != null:
		var b_min_v: Variant = target.get(&"base_attack_value_min")
		var b_max_v: Variant = target.get(&"base_attack_value_max")
		var b_min := float(b_min_v) if b_min_v != null else 0.0
		var b_max := float(b_max_v) if b_max_v != null else 0.0
		if b_max <= 0.0 and base_val > 0.0:
			var spr_v: Variant = target.get(&"attack_spread_ratio")
			var spr := clampf(float(spr_v) if spr_v != null else 0.15, 0.0, 0.5)
			b_min = base_val * (1.0 - spr)
			b_max = base_val * (1.0 + spr)
		var eff_min := clampf((b_min + flat_sum) * (1.0 + percent_sum) * multiply_prod, bounds.x, bounds.y)
		var eff_max := clampf((b_max + flat_sum) * (1.0 + percent_sum) * multiply_prod, bounds.x, bounds.y)
		if eff_max < eff_min:
			eff_max = eff_min
		target.set(&"attack_value_min", eff_min)
		target.set(&"attack_value_max", eff_max)
		target.set(&"_synced_attack_value", effective)
	attribute_changed.emit(target, attribute, effective, base_val)
	return effective


func _collect_active_modifiers(target_id: int, attribute: StringName) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if not _target_leases.has(target_id):
		return result

	var strongest_groups: Dictionary = {} # group_id -> Dictionary(mod)
	for lid in _target_leases[target_id].keys():
		var entry: Dictionary = _entries.get(lid, {})
		if entry.is_empty() or entry["attribute"] != attribute:
			continue
		if int(entry["stacking"]) == CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE and entry["group_id"] != &"":
			var gid: StringName = entry["group_id"]
			if not strongest_groups.has(gid) or _is_stronger(entry, strongest_groups[gid]):
				strongest_groups[gid] = entry
		else:
			result.append(entry)

	for gid in strongest_groups.keys():
		result.append(strongest_groups[gid])
	return result


func _is_stronger(candidate: Dictionary, current: Dictionary) -> bool:
	var op: int = int(candidate["op"])
	var c_val: float = float(candidate["value"])
	var cur_val: float = float(current["value"])
	if op == CombatTypes.ModOp.MULTIPLY:
		return absf(c_val - 1.0) > absf(cur_val - 1.0)
	return absf(c_val) > absf(cur_val)


func _has_active_attribute_modifier(target_id: int, attribute: StringName) -> bool:
	if not _target_leases.has(target_id):
		return false
	for lid in _target_leases[target_id].keys():
		var entry: Dictionary = _entries.get(lid, {})
		if not entry.is_empty() and entry["attribute"] == attribute:
			return true
	return false


func _ensure_base_seeded(target: Object, target_id: int, attribute: StringName) -> void:
	var base_prop: StringName = ATTRIBUTE_BASE_MAP.get(attribute, &"")
	if base_prop == &"" or _has_active_attribute_modifier(target_id, attribute):
		return
	var base_val: Variant = target.get(base_prop)
	var cur_val: Variant = target.get(attribute)
	if base_val != null and float(base_val) <= 0.0 and cur_val != null and float(cur_val) > 0.0:
		target.set(base_prop, float(cur_val))


func _read_base_attribute(target: Object, attribute: StringName) -> float:
	var base_prop: StringName = ATTRIBUTE_BASE_MAP.get(attribute, &"")
	var cur_val: Variant = target.get(attribute)
	if base_prop != &"":
		var base_val: Variant = target.get(base_prop)
		if base_val != null:
			return float(base_val)
	return float(cur_val) if cur_val != null else 0.0


func _get_target(target_id: int) -> Object:
	if not _targets.has(target_id):
		return null
	var wr: WeakRef = _targets[target_id]
	return wr.get_ref() if wr != null else null
