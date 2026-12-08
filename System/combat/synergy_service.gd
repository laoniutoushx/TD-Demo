class_name SynergyService
extends RefCounted

signal synergy_changed(synergy_id: StringName, active_tier_index: int, count: int)

var _definitions: Dictionary = {}       # synergy_id -> SynergyDefinition
var _active_tiers: Dictionary = {}      # synergy_id -> int (-1 = inactive)
var _active_scopes: Dictionary = {}     # synergy_id -> unit instance ID -> LeaseScope
var _active_bundles: Dictionary = {}
var _count_bonuses: Dictionary = {}     # synergy_id -> int (from SYNERGY_BOOST cards)
var _external_counts: Dictionary = {}   # tag -> int (e.g. pantheon blessings taken)


func set_external_count(tag: StringName, count: int) -> void:
	_external_counts[tag] = count


func register_definition(def: SynergyDefinition) -> void:
	if def == null or def.synergy_id == &"":
		return
	_definitions[def.synergy_id] = def
	if not _active_tiers.has(def.synergy_id):
		_active_tiers[def.synergy_id] = -1


func add_count_bonus(synergy_id: StringName, delta: int) -> void:
	_count_bonuses[synergy_id] = int(_count_bonuses.get(synergy_id, 0)) + delta


func get_active_tier(synergy_id: StringName) -> int:
	return int(_active_tiers.get(synergy_id, -1))


func recompute(ally_units: Array, apply_bundle_fn: Callable) -> void:
	for sid in _definitions.keys():
		var def: SynergyDefinition = _definitions[sid]
		var matching_units: Array = []
		var unique_types: Dictionary = {}
		for unit in ally_units:
			if not is_instance_valid(unit):
				continue
			if unit.has_method(&"is_alive") and not unit.call(&"is_alive"):
				continue
			if _unit_has_tag(unit, def.required_tag):
				matching_units.append(unit)
				var clazz: Variant = unit.get(&"clazz")
				var type_key: String = str(clazz.get(&"clz_name")) if clazz != null else str(unit.get_instance_id())
				unique_types[type_key] = true

		var base_count: int = unique_types.size() if def.count_unique_types else matching_units.size()
		var total_count: int = base_count + int(_count_bonuses.get(sid, 0)) + int(_external_counts.get(def.required_tag, 0))
		var best_tier: int = -1
		var best_req: int = -1
		for idx in def.tiers.size():
			var tier_dict: Dictionary = def.tiers[idx]
			var req: int = int(tier_dict.get("required_count", 0))
			if req > 0 and total_count >= req and req >= best_req:
				best_req = req
				best_tier = idx

		var prev_tier: int = int(_active_tiers.get(sid, -1))
		var bundle: ModifierBundle = def.tiers[best_tier].get("bundle") as ModifierBundle if best_tier >= 0 else null
		if best_tier != prev_tier or _active_bundles.get(sid) != bundle:
			_release_synergy(sid)
		if bundle != null and apply_bundle_fn.is_valid():
			_sync_synergy_targets(sid, bundle, ally_units if def.apply_to_all_allies else matching_units, apply_bundle_fn)
		else:
			_release_synergy(sid)

		_active_tiers[sid] = best_tier
		if prev_tier != best_tier:
			synergy_changed.emit(sid, best_tier, total_count)


func _sync_synergy_targets(sid: StringName, bundle: ModifierBundle, candidates: Array, apply_bundle_fn: Callable) -> void:
	var targets: Dictionary = {}
	for target in candidates:
		if is_instance_valid(target) and (not target.has_method(&"is_alive") or target.call(&"is_alive")):
			targets[target.get_instance_id()] = target

	var scopes: Dictionary = _active_scopes.get_or_add(sid, {})
	_active_bundles[sid] = bundle
	for id in scopes.keys():
		if not targets.has(id):
			var scope: CombatTypes.LeaseScope = scopes[id]
			scopes.erase(id)
			scope.release_all()
	for id in targets:
		if scopes.has(id):
			continue
		var scope: CombatTypes.LeaseScope = apply_bundle_fn.call(bundle, targets[id], "synergy:%s:%d" % [String(sid), id])
		if scope != null:
			scopes[id] = scope


func _unit_has_tag(unit: Object, tag: StringName) -> bool:
	if tag == &"":
		return false
	var unit_tags: Variant = unit.get(&"synergy_tags")
	if unit_tags is Array and tag in unit_tags:
		return true
	var clazz: Variant = unit.get(&"clazz")
	if clazz != null:
		var res_tags: Variant = clazz.get(&"synergy_tags")
		if res_tags is Array and tag in res_tags:
			return true
	return false


func _release_synergy(sid: StringName) -> void:
	if not _active_scopes.has(sid):
		return
	for scope in _active_scopes[sid].values():
		if scope != null:
			(scope as CombatTypes.LeaseScope).release_all()
	_active_scopes.erase(sid)
	_active_bundles.erase(sid)


func clear() -> void:
	for sid in _active_scopes.keys():
		_release_synergy(sid)
	_active_tiers.clear()
	_count_bonuses.clear()
