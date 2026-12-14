class_name AttributeService
extends RefCounted

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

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
	&"hit_chance": &"base_hit_chance",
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
	&"strength": &"base_strength",
	&"agility": &"base_agility",
	&"spirit": &"base_spirit",
	&"constitution": &"base_constitution",
	&"element_power": &"base_element_power",
	&"exp_gain_mult": &"base_exp_gain_mult",
	&"cast_range_bonus": &"base_cast_range_bonus",
	&"cast_range_scale": &"base_cast_range_scale",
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
	&"hit_chance": Vector2(0.0, 2.0),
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
	&"strength": Vector2(0.0, 9999.0),
	&"agility": Vector2(0.0, 9999.0),
	&"spirit": Vector2(0.0, 9999.0),
	&"constitution": Vector2(0.0, 9999.0),
	&"element_power": Vector2(-0.5, 3.0),
	&"exp_gain_mult": Vector2(0.0, 5.0),
	&"cast_range_bonus": Vector2(-10.0, 30.0),
	&"cast_range_scale": Vector2(0.25, 3.0),
}

const INT_ATTRIBUTES: Dictionary = {
	&"attack_num": true,
	&"pierce_count": true,
	&"bounce_times": true,
}

const BASE_GROUP_IDS: Dictionary = {
	&"unit_four_stats": true,
	&"unit_star_tier": true,
	&"star3_evolve": true,
	&"tower_fusion": true,
	&"magic_form": true,
	&"unit_devour_bonus": true,
}

const FOUR_STAT_ATTRS: Dictionary = {
	&"strength": true,
	&"agility": true,
	&"spirit": true,
	&"constitution": true,
}

var _compact_modifiers := CombatRuntime.has(&"compact-modifiers")
var _next_id: int = 1
# IDs increase for the service lifetime, including across clear(). Never recycle them.
const INITIAL_LEASE_GENERATION := 1
var _entries: Dictionary = {}     # lease_id -> Dictionary
var _target_leases: Dictionary = {} # target_id -> Dictionary(lease_id -> true)
# Borrowed views expose the immutable, earlier passive layer without
# manufacturing script Attribute leases or retaining the view.
var _native_layers: Dictionary = {} # proxy ID -> attribute -> immutable modifiers
var _target_attr_leases: Dictionary = {} # target_id -> { attribute -> Dictionary(lease_id -> true) }
var use_expiry_strongest_index := "--no-expiry-strongest-index" not in OS.get_cmdline_user_args()
var _expiry_index_depth := 0
var _expiry_winners: Dictionary = {}
var _targets: Dictionary = {}     # target_id -> WeakRef
var _syncing_four_stats: Dictionary = {}
var _batch_depth: Dictionary = {} # target_id -> int
var _batch_dirty_attrs: Dictionary = {} # target_id -> Dictionary(attribute -> true)

static var _affix_caps_cache: Dictionary = {}
static var _affix_caps_loaded: bool = false


func begin_expiry_index() -> void:
	_expiry_index_depth += 1


func end_expiry_index() -> void:
	_expiry_index_depth -= 1
	if _expiry_index_depth == 0:
		_expiry_winners.clear()


static func _get_affix_cap(attribute: StringName) -> float:
	if not _affix_caps_loaded:
		_affix_caps_loaded = true
		var bp := load("res://System/combat/balance_profile.gd")
		if bp != null:
			var raw_caps: Variant = bp.call(&"section", "equipment").get("affix_caps", {})
			if raw_caps is Dictionary:
				for k in (raw_caps as Dictionary).keys():
					_affix_caps_cache[StringName(str(k))] = float(raw_caps[k])
	return float(_affix_caps_cache.get(attribute, INF))


func begin_batch(target_id: int) -> void:
	_batch_depth[target_id] = int(_batch_depth.get(target_id, 0)) + 1


func end_batch(target: Object) -> void:
	if not is_instance_valid(target):
		return
	var target_id: int = target.get_instance_id()
	var depth: int = int(_batch_depth.get(target_id, 0)) - 1
	if depth > 0:
		_batch_depth[target_id] = depth
		return
	_batch_depth.erase(target_id)
	if not _batch_dirty_attrs.has(target_id):
		return
	var dirty: Dictionary = _batch_dirty_attrs[target_id]
	_batch_dirty_attrs.erase(target_id)
	for attr in dirty.keys():
		recalculate(target, attr)


func _request_recalculate(target: Object, target_id: int, attribute: StringName) -> void:
	if int(_batch_depth.get(target_id, 0)) > 0:
		if not _batch_dirty_attrs.has(target_id):
			_batch_dirty_attrs[target_id] = {}
		_batch_dirty_attrs[target_id][attribute] = true
		return
	recalculate(target, attribute)


func acquire_modifier(
	target: Object,
	attribute: StringName,
	op: CombatTypes.ModOp,
	value: float,
	group_id: StringName = &"",
	stacking: CombatTypes.StackingPolicy = CombatTypes.StackingPolicy.INDEPENDENT,
	affects_base: bool = false
) -> CombatTypes.Lease:
	if not is_instance_valid(target):
		return CombatTypes.Lease.invalid(&"attribute")

	var target_id: int = target.get_instance_id()
	_ensure_base_seeded(target, target_id, attribute)
	var lease_id: int = _next_id
	_next_id += 1
	var gen: int = INITIAL_LEASE_GENERATION

	var lease := CombatTypes.Lease.create(lease_id, gen, &"attribute")
	_entries[lease_id] = {
		"target_id": target_id,
		"attribute": attribute,
		"op": op,
		"value": value,
		"group_id": group_id,
		"stacking": stacking,
		"affects_base": affects_base or BASE_GROUP_IDS.has(group_id),
		"generation": gen,
	}
	if not _target_leases.has(target_id):
		_target_leases[target_id] = {}
	_target_leases[target_id][lease_id] = true
	if not _target_attr_leases.has(target_id):
		_target_attr_leases[target_id] = {}
	if not _target_attr_leases[target_id].has(attribute):
		_target_attr_leases[target_id][attribute] = {}
	_target_attr_leases[target_id][attribute][lease_id] = true
	if _expiry_index_depth > 0 and _expiry_winners.has(target_id):
		_expiry_winners[target_id].erase(attribute)
	_targets[target_id] = preload("res://System/combat/unit_reference.gd").of(target)

	_request_recalculate(target, target_id, attribute)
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
	if _target_attr_leases.has(target_id) and _target_attr_leases[target_id].has(attribute):
		_target_attr_leases[target_id][attribute].erase(lease.id)
		if _target_attr_leases[target_id][attribute].is_empty():
			_target_attr_leases[target_id].erase(attribute)
			if _target_attr_leases[target_id].is_empty():
				_target_attr_leases.erase(target_id)
	lease.invalidate()

	var target: Object = _get_target(target_id)
	if is_instance_valid(target):
		_request_recalculate(target, target_id, attribute)
	else:
		_targets.erase(target_id)
		_batch_depth.erase(target_id)
		_batch_dirty_attrs.erase(target_id)


func clear_target(target_id: int) -> void:
	_batch_depth.erase(target_id)
	_batch_dirty_attrs.erase(target_id)
	if not _target_leases.has(target_id):
		_target_attr_leases.erase(target_id)
		_targets.erase(target_id)
		return
	for lid in _target_leases[target_id]:
		_entries.erase(lid)
	_target_leases.erase(target_id)
	var affected_attrs: Variant = _target_attr_leases.get(target_id)
	_target_attr_leases.erase(target_id)
	var target: Object = _get_target(target_id)
	if is_instance_valid(target):
		var skip_recalc := (target is Node and (target as Node).is_queued_for_deletion()) or (target.has_method(&"is_alive") and not bool(target.call(&"is_alive")))
		if not skip_recalc and affected_attrs != null:
			for attr in affected_attrs:
				recalculate(target, attr)
	_targets.erase(target_id)


func clear_all() -> void:
	_native_layers.clear()
	var targets_to_recalc: Array = []
	for tid in _target_leases.keys():
		var t: Object = _get_target(int(tid))
		if is_instance_valid(t):
			var attrs: Array = _target_attr_leases[tid].keys() if _target_attr_leases.has(tid) else []
			targets_to_recalc.append([t, attrs])
	_entries.clear()
	_target_leases.clear()
	_target_attr_leases.clear()
	_targets.clear()
	_batch_depth.clear()
	_batch_dirty_attrs.clear()
	for item in targets_to_recalc:
		var t: Object = item[0]
		if not is_instance_valid(t) or (t is Node and (t as Node).is_queued_for_deletion()):
			continue
		for attr in item[1]:
			recalculate(t, attr)


func recalculate_all(target: Object) -> void:
	if not is_instance_valid(target):
		return
	for attr in ATTRIBUTE_BASE_MAP.keys():
		if target.get(attr) != null:
			recalculate(target, attr)


func _compute_attribute_layers(target: Object, attribute: StringName) -> Dictionary:
	var target_id: int = target.get_instance_id()
	var raw_base: float = _read_base_attribute(target, attribute)
	var active_mods: Array[Dictionary] = _collect_active_modifiers(target_id, attribute)

	var base_flat: float = 0.0
	var base_percent: float = 0.0
	var base_mult: float = 1.0
	var bonus_flat: float = 0.0
	var bonus_percent: float = 0.0
	var bonus_mult: float = 1.0
	var item_cap := _get_affix_cap(attribute)
	var item_flat := 0.0
	var item_percent := 0.0
	for mod in active_mods:
		var op: int = int(mod["op"])
		var val: float = float(mod["value"])
		var is_base: bool = bool(mod.get("affects_base", false))
		if not is_base and mod["group_id"] == &"item_affix" and is_finite(item_cap):
			if op == CombatTypes.ModOp.FLAT_ADD:
				item_flat += val
				continue
			if op == CombatTypes.ModOp.PERCENT_ADD:
				item_percent += val
				continue
		if is_base:
			match op:
				CombatTypes.ModOp.FLAT_ADD:
					base_flat += val
				CombatTypes.ModOp.PERCENT_ADD:
					base_percent += val
				CombatTypes.ModOp.MULTIPLY:
					base_mult *= val
		else:
			match op:
				CombatTypes.ModOp.FLAT_ADD:
					bonus_flat += val
				CombatTypes.ModOp.PERCENT_ADD:
					bonus_percent += val
				CombatTypes.ModOp.MULTIPLY:
					bonus_mult *= val

	bonus_flat += minf(item_flat, item_cap)
	bonus_percent += minf(item_percent, item_cap)

	var white_raw: float = (raw_base + base_flat) * (1.0 + base_percent) * base_mult
	var percent_bonus: float = white_raw * bonus_percent
	var effective_raw: float = (white_raw + percent_bonus + bonus_flat) * bonus_mult
	var bounds: Vector2 = ATTRIBUTE_CLAMP_MAP.get(attribute, Vector2(0.0, INF))
	var white: float = clampf(white_raw, bounds.x, bounds.y)
	var effective: float = clampf(effective_raw, bounds.x, bounds.y)
	if INT_ATTRIBUTES.has(attribute):
		white = float(int(roundf(white)))
		effective = float(int(roundf(effective)))
	var bonus: float = effective - white
	return {
		"raw_base": raw_base,
		"white_raw": white_raw,
		"white": white,
		"bonus": bonus,
		"effective": effective,
		"base_flat": base_flat,
		"base_percent": base_percent,
		"base_mult": base_mult,
		"bonus_flat": bonus_flat,
		"bonus_percent": bonus_percent,
		"bonus_mult": bonus_mult,
		"bounds": bounds,
	}


func get_attribute_breakdown(target: Object, attribute: StringName) -> Dictionary:
	if not is_instance_valid(target) or not ATTRIBUTE_BASE_MAP.has(attribute):
		return {"raw_base": 0.0, "white": 0.0, "bonus": 0.0, "effective": 0.0}
	if not _has_active_attribute_modifier(target.get_instance_id(), attribute):
		var cur_v: Variant = target.get(attribute)
		var cur := float(cur_v) if cur_v != null else 0.0
		return {"raw_base": cur, "white": cur, "bonus": 0.0, "effective": cur}
	var layers := _compute_attribute_layers(target, attribute)
	return {
		"raw_base": float(layers["raw_base"]),
		"white": float(layers["white"]),
		"bonus": float(layers["bonus"]),
		"effective": float(layers["effective"]),
	}


func get_attack_damage_breakdown(target: Object) -> Dictionary:
	if not is_instance_valid(target):
		return {"white_min": 0.0, "white_max": 0.0, "white": 0.0, "eff_min": 0.0, "eff_max": 0.0, "effective": 0.0, "bonus": 0.0}
	if not _has_active_attribute_modifier(target.get_instance_id(), &"attack_value"):
		var bounds: Vector2 = target.call(&"get_attack_damage_bounds") if target.has_method(&"get_attack_damage_bounds") else Vector2(float(target.get(&"attack_value")), float(target.get(&"attack_value")))
		var atk_v := float(target.get(&"attack_value")) if target.get(&"attack_value") != null else 0.0
		return {"white_min": bounds.x, "white_max": bounds.y, "white": atk_v, "eff_min": bounds.x, "eff_max": bounds.y, "effective": atk_v, "bonus": 0.0}
	var layers := _compute_attribute_layers(target, &"attack_value")
	var raw_base := float(layers["raw_base"])
	var b_min_v: Variant = target.get(&"base_attack_value_min")
	var b_max_v: Variant = target.get(&"base_attack_value_max")
	var b_min := float(b_min_v) if b_min_v != null else 0.0
	var b_max := float(b_max_v) if b_max_v != null else 0.0
	if b_max <= 0.0 and raw_base > 0.0:
		var spr_v: Variant = target.get(&"attack_spread_ratio")
		var spr := clampf(float(spr_v) if spr_v != null else 0.15, 0.0, 0.5)
		b_min = raw_base * (1.0 - spr)
		b_max = raw_base * (1.0 + spr)
	var clamp_b: Vector2 = layers["bounds"]
	var bf := float(layers["base_flat"])
	var bp := float(layers["base_percent"])
	var bm := float(layers["base_mult"])
	var gf := float(layers["bonus_flat"])
	var gp := float(layers["bonus_percent"])
	var gm := float(layers["bonus_mult"])
	var w_min_raw := (b_min + bf) * (1.0 + bp) * bm
	var w_max_raw := (b_max + bf) * (1.0 + bp) * bm
	var w_min := clampf(w_min_raw, clamp_b.x, clamp_b.y)
	var w_max := maxf(w_min, clampf(w_max_raw, clamp_b.x, clamp_b.y))
	var e_min := clampf((w_min_raw + w_min_raw * gp + gf) * gm, clamp_b.x, clamp_b.y)
	var e_max := maxf(e_min, clampf((w_max_raw + w_max_raw * gp + gf) * gm, clamp_b.x, clamp_b.y))
	var white_v := float(layers["white"])
	var eff_v := float(layers["effective"])
	return {
		"white_min": w_min,
		"white_max": w_max,
		"white": white_v,
		"eff_min": e_min,
		"eff_max": e_max,
		"effective": eff_v,
		"bonus": eff_v - white_v,
	}


func recalculate(target: Object, attribute: StringName = &"move_speed") -> float:
	if not is_instance_valid(target):
		return 0.0
	if not ATTRIBUTE_BASE_MAP.has(attribute):
		return 0.0

	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
	var total_started := Pressure.begin() if Pressure.profile_scale_work else -1
	var layers_started := Pressure.expiry_begin()
	# Empty or singleton lists have no stacking competition. Preserve the
	# original arithmetic order and the common property / signal commit.
	var layers: Dictionary
	var base_val := 0.0
	var effective := 0.0
	var compact := false
	if (_compact_modifiers and attribute != &"attack_value" and target.get_script() != null
			and target.get_script().resource_path == "res://Unit/enemy/enemy.gd"
			and _get_affix_cap(attribute) >= 0.0):
		var tid := target.get_instance_id()
		var by_attr: Variant = _target_attr_leases.get(tid)
		var leases: Variant = by_attr.get(attribute) if by_attr != null else null
		if leases == null or leases.size() <= 1:
			base_val = _read_base_attribute(target, attribute)
			effective = base_val
			compact = true
			if leases != null:
				if Pressure.expiry_depth > 0:
					Pressure.record_expiry_work(&"attribute_scan", tid, attribute, leases.size())
				for id in leases:
					var mod: Dictionary = _entries[id]
					if mod.group_id == &"item_affix":
						compact = false
						break
					var value: float = mod.value
					match mod.op:
						CombatTypes.ModOp.FLAT_ADD:
							effective += value
						CombatTypes.ModOp.PERCENT_ADD:
							effective = base_val * (1.0 + value) if mod.affects_base else base_val + base_val * value
						CombatTypes.ModOp.MULTIPLY:
							effective *= value
			var bounds: Vector2 = ATTRIBUTE_CLAMP_MAP.get(attribute, Vector2(0.0, INF))
			effective = clampf(effective, bounds.x, bounds.y)
	if not compact:
		layers = _compute_attribute_layers(target, attribute)
		base_val = float(layers["raw_base"])
		effective = float(layers["effective"])
	Pressure.expiry_end(&"attribute_layer_compute", layers_started)
	var commit_started := Pressure.expiry_begin()
	var prev_max_hp := 0.0
	var prev_hp := -1.0
	if attribute == &"max_health":
		var pm: Variant = target.get(&"max_health")
		var ph: Variant = target.get(&"health")
		if pm != null:
			prev_max_hp = float(pm)
		if ph != null:
			prev_hp = float(ph)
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
		var bounds: Vector2 = layers["bounds"]
		var bf := float(layers["base_flat"])
		var bp := float(layers["base_percent"])
		var bm := float(layers["base_mult"])
		var gf := float(layers["bonus_flat"])
		var gp := float(layers["bonus_percent"])
		var gm := float(layers["bonus_mult"])
		var w_min := (b_min + bf) * (1.0 + bp) * bm
		var w_max := (b_max + bf) * (1.0 + bp) * bm
		var eff_min := clampf((w_min + w_min * gp + gf) * gm, bounds.x, bounds.y)
		var eff_max := clampf((w_max + w_max * gp + gf) * gm, bounds.x, bounds.y)
		if eff_max < eff_min:
			eff_max = eff_min
		target.set(&"attack_value_min", eff_min)
		target.set(&"attack_value_max", eff_max)
		target.set(&"_synced_attack_value", effective)
	if FOUR_STAT_ATTRS.has(attribute):
		var tid := target.get_instance_id()
		if not _syncing_four_stats.has(tid) and target.get(&"runtime") != null:
			_syncing_four_stats[tid] = true
			target.runtime.sync_attribute_leases(target, self)
			_syncing_four_stats.erase(tid)
	Pressure.expiry_end(&"attribute_property_commit", commit_started)
	var notify_started := Pressure.expiry_begin()
	attribute_changed.emit(target, attribute, effective, base_val)
	Pressure.expiry_end(&"attribute_changed_signal", notify_started)
	if total_started >= 0:
		Pressure.end("attribute_total", total_started)
		Pressure.count("attribute_recalculations")
	return effective


func _collect_active_modifiers(target_id: int, attribute: StringName) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if _native_layers.has(target_id) and _native_layers[target_id].has(attribute):
		result.append_array(_native_layers[target_id][attribute])
	var by_attr: Variant = _target_attr_leases.get(target_id)
	if by_attr == null or not (by_attr as Dictionary).has(attribute):
		return result
	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
	var lease_ids: Dictionary = by_attr[attribute]
	if _expiry_index_depth > 0 and lease_ids.size() >= 16:
		var winner: Variant = _indexed_expiry_winner(target_id, attribute, lease_ids)
		if winner != null:
			result.append(winner)
			return result
	if Pressure.expiry_depth > 0:
		Pressure.record_expiry_work(&"attribute_scan", target_id, attribute, lease_ids.size())

	var strongest_groups: Dictionary = {} # group_id -> Dictionary(mod)
	for lid in lease_ids:
		var entry: Dictionary = _entries.get(lid, {})
		if entry.is_empty():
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


func _indexed_expiry_winner(target_id: int, attribute: StringName, lease_ids: Dictionary) -> Variant:
	# A single strongest group with a common operation has a total ordering.
	# Mixed groups and operations use the original order-dependent reduction.
	var by_target: Dictionary = _expiry_winners.get_or_add(target_id, {})
	if not by_target.has(attribute):
		var first: Dictionary = _entries[lease_ids.keys()[0]]
		var group: StringName = first["group_id"]
		var op: int = first["op"]
		if group == &"":
			by_target[attribute] = {}
			return null
		var ranked: Array = []
		for lid in lease_ids:
			var entry: Dictionary = _entries[lid]
			if entry["stacking"] != CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE or entry["group_id"] != group or entry["op"] != op:
				by_target[attribute] = {}
				return null
			var value: float = entry["value"]
			if is_nan(value):
				by_target[attribute] = {}
				return null
			var score := absf(value - 1.0) if op == CombatTypes.ModOp.MULTIPLY else absf(value)
			ranked.append([score, lid])
		ranked.sort_custom(func(a: Array, b: Array) -> bool:
			return a[1] < b[1] if a[0] == b[0] else a[0] > b[0]
		)
		by_target[attribute] = {"ranked": ranked, "cursor": 0}
	var index: Dictionary = by_target[attribute]
	if index.is_empty():
		return null
	var ranked: Array = index.ranked
	var cursor: int = index.cursor
	while cursor < ranked.size() and not lease_ids.has(ranked[cursor][1]):
		cursor += 1
	index.cursor = cursor
	return _entries[ranked[cursor][1]] if cursor < ranked.size() else null


func _is_stronger(candidate: Dictionary, current: Dictionary) -> bool:
	var op: int = int(candidate["op"])
	var c_val: float = float(candidate["value"])
	var cur_val: float = float(current["value"])
	if op == CombatTypes.ModOp.MULTIPLY:
		return absf(c_val - 1.0) > absf(cur_val - 1.0)
	return absf(c_val) > absf(cur_val)


func _has_active_attribute_modifier(target_id: int, attribute: StringName) -> bool:
	if _native_layers.has(target_id) and _native_layers[target_id].has(attribute):
		return true
	var by_attr: Variant = _target_attr_leases.get(target_id)
	if by_attr == null:
		return false
	var attr_leases: Variant = (by_attr as Dictionary).get(attribute)
	return attr_leases != null and not (attr_leases as Dictionary).is_empty()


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
