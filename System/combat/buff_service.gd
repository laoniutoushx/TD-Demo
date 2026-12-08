class_name BuffService
extends RefCounted

signal buff_applied(target: Object, buff_id: StringName, group_id: StringName)
signal buff_updated(target: Object, buff_id: StringName, group_id: StringName)
signal buff_removed(target: Object, buff_id: StringName, group_id: StringName)
signal periodic_triggered(target: Object, definition: BuffDefinition, context: Dictionary)

var attribute_service: AttributeService
var control_service: ControlService
var presentation_port: PresentationPort = null
var presents_lease_cues := true

var _combat_time := 0.0
var _hard_control_windows: Dictionary = {}

var _next_lease_id: int = 1
var _generations: Dictionary = {}       # lease_id -> generation
var _leases: Dictionary = {}            # lease_id -> {target_id, group_key, source_key, generation, attr_leases, ctrl_leases, remaining, period_accum, definition, context}
const HIT_HITCH := 1
const HIT_MANA_SHIELD := 2
const HIT_DETONATE := 4
var _hit_traits: Dictionary = {}
var _burn_cache: Dictionary = {}
var _validated_assets: Dictionary = {}
var _groups: Dictionary = {}            # target_id -> {group_key -> {lease_ids: Array[int], stacking, definition, source_map: {source_key -> lease_id}}}
var _targets: Dictionary = {}           # target_id -> WeakRef
var _hooked_targets: Dictionary = {}    # target_id -> true
var _source_leases: Dictionary = {}     # source_id -> Dictionary(lease_id -> true)
var _hooked_sources: Dictionary = {}    # source_id -> true
var _active_sustained: Array[Dictionary] = []
var _dying_targets: Dictionary = {}     # target_id -> true (death hook re-entrancy guard)
var _resist_def_cache: Dictionary = {}  # deterministic enemy resist cache (move_slow / periodic_debuff only)
var _source_present_lids: Dictionary = {} # lease_id -> true (WHILE_SOURCE_PRESENT leases)
# Parallel min-heap columns. Lease IDs and generations keep their full integer range.
var _heap_times := PackedFloat64Array()
var _heap_lids := PackedInt64Array()
var _heap_generations := PackedInt64Array()
var _expiry_heap_indices: Dictionary[int, int] = {}
var _heap_kinds := PackedByteArray()

const _HEAP_KIND_PERIODIC := 0
const _HEAP_KIND_EXPIRE := 1


func _init(attr_svc: AttributeService = null, ctrl_svc: ControlService = null) -> void:
	attribute_service = attr_svc if attr_svc != null else AttributeService.new()
	control_service = ctrl_svc if ctrl_svc != null else ControlService.new()


func acquire(definition: BuffDefinition, source_token: Variant, target: Object, context: Dictionary = {}) -> CombatTypes.Lease:
	if definition == null or not is_instance_valid(target):
		return CombatTypes.Lease.invalid(&"buff")
	if target is Node and target.is_queued_for_deletion():
		return CombatTypes.Lease.invalid(&"buff")
	if definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT and typeof(source_token) == TYPE_OBJECT and is_instance_valid(source_token) and source_token.has_method(&"is_alive"):
		if not source_token.is_alive() or source_token.is_queued_for_deletion():
			return CombatTypes.Lease.invalid(&"buff")
	var definition_id := definition.get_instance_id()
	var known: WeakRef = _validated_assets.get(definition_id)
	if known == null or known.get_ref() != definition:
		var diag := CombatCompiler.validate_buff(definition)
		if not diag.is_ok():
			push_error("Invalid BuffDefinition '%s': %s" % [String(definition.buff_id), str(diag.errors)])
			return CombatTypes.Lease.invalid(&"buff")
		_validated_assets[definition_id] = weakref(definition)
	if target.has_method(&"is_alive") and not target.call(&"is_alive"):
		return CombatTypes.Lease.invalid(&"buff")
	if _is_immune(target, definition):
		return CombatTypes.Lease.invalid(&"buff")

	var target_id: int = target.get_instance_id()
	var duration := definition.duration
	if target is Node and target.is_in_group(&"enemy") and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
		var enemy_type: Variant = target.get(&"clazz")
		var tier := 0
		if enemy_type != null:
			tier = 2 if enemy_type.get(&"is_boss") == true else int(int(enemy_type.get(&"population_weight")) >= 2)
		if &"CanMove" in definition.controls:
			duration = _resisted_control_duration(definition, target, enemy_type, tier)
			if duration < 0.0:
				return CombatTypes.Lease.invalid(&"buff")
		else:
			definition = _resisted_enemy_buff(definition, enemy_type, tier)
			duration = definition.duration
	_hit_traits.erase(target_id)
	_burn_cache.erase(target_id)
	_ensure_target_hooks(target, target_id)

	var group_key: StringName = definition.group_id if definition.group_id != &"" else definition.buff_id
	var source_key: Variant = _normalize_source_key(source_token)

	if not _groups.has(target_id):
		_groups[target_id] = {}
	var target_groups: Dictionary = _groups[target_id]

	if target_groups.has(group_key) and int(target_groups[group_key]["stacking"]) != int(definition.stacking):
		push_error("Conflicting StackingPolicy on Buff group '%s': existing=%s incoming=%s" % [
			String(group_key), str(target_groups[group_key]["stacking"]), str(definition.stacking)
		])
		return CombatTypes.Lease.invalid(&"buff")

	# Idempotent per (target, group_key, source_key) for non-stacking/non-independent policies.
	if definition.stacking != CombatTypes.StackingPolicy.INDEPENDENT and definition.stacking != CombatTypes.StackingPolicy.STACK and target_groups.has(group_key):
		var grp: Dictionary = target_groups[group_key]
		if grp["source_map"].has(source_key):
			var existing_lid: int = int(grp["source_map"][source_key])
			if _leases.has(existing_lid):
				var existing: Dictionary = _leases[existing_lid]
				var old_def: BuffDefinition = existing.get("definition") as BuffDefinition
				existing["definition"] = definition
				existing["duration"] = duration
				if not context.is_empty() or not (existing["context"] as Dictionary).is_empty():
					existing["context"] = context.duplicate()
				if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
					var new_rem := maxf(_get_remaining(existing), duration) if definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING else duration
					_schedule_expire(existing_lid, existing, new_rem)
				if not bool(existing.get("is_alias", false)):
					grp["definition"] = definition
					if _definition_effects_differ(old_def, definition):
						_reapply_entry_effects(existing, target, group_key, definition)
				elif definition.stacking == CombatTypes.StackingPolicy.REFRESH or definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING:
					var primary_lid: int = int(grp["lease_ids"][0])
					if _leases.has(primary_lid):
						var primary: Dictionary = _leases[primary_lid]
						if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
							var p_rem := maxf(_get_remaining(primary), duration) if definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING else duration
							_schedule_expire(primary_lid, primary, p_rem)
						if definition.stacking == CombatTypes.StackingPolicy.REFRESH:
							var p_old_def: BuffDefinition = primary.get("definition") as BuffDefinition
							primary["definition"] = definition
							primary["duration"] = duration
							primary["context"] = context.duplicate()
							primary["source_ref"] = existing.get("source_ref")
							grp["definition"] = definition
							if _definition_effects_differ(p_old_def, definition):
								_reapply_entry_effects(primary, target, group_key, definition)
				_burn_cache.erase(target_id)
				buff_updated.emit(target, definition.buff_id, group_key)
				return CombatTypes.Lease.create(existing_lid, int(existing["generation"]), &"buff")

	var is_new_group: bool = not target_groups.has(group_key)
	if is_new_group:
		target_groups[group_key] = {
			"lease_ids": [],
			"stacking": definition.stacking,
			"definition": definition,
			"source_map": {},
		}
	var group: Dictionary = target_groups[group_key]
	var lease_ids: Array = group["lease_ids"]

	# REFRESH and LONGEST_REMAINING reuse a single group instance, updating duration and tracking active sources.
	if (definition.stacking == CombatTypes.StackingPolicy.REFRESH or definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING) and not is_new_group and not lease_ids.is_empty():
		var primary_lid: int = int(lease_ids[0])
		var primary_entry: Dictionary = _leases[primary_lid]
		if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
			var p_dur := maxf(_get_remaining(primary_entry), duration) if definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING else duration
			_schedule_expire(primary_lid, primary_entry, p_dur)
		var new_src_ref: Variant = weakref(source_token) if (source_token is Object and is_instance_valid(source_token)) else null
		if definition.stacking == CombatTypes.StackingPolicy.REFRESH:
			var p_old_def: BuffDefinition = primary_entry.get("definition") as BuffDefinition
			primary_entry["definition"] = definition
			primary_entry["duration"] = duration
			primary_entry["context"] = context.duplicate()
			primary_entry["source_ref"] = new_src_ref
			group["definition"] = definition
			if _definition_effects_differ(p_old_def, definition):
				_reapply_entry_effects(primary_entry, target, group_key, definition)
		var new_lid: int = _alloc_lease_id()
		var new_gen: int = _generations[new_lid]
		var alias_entry := {
			"target_id": target_id,
			"group_key": group_key,
			"source_key": source_key,
			"source_ref": new_src_ref,
			"generation": new_gen,
			"definition": definition,
			"context": context.duplicate(),
			"duration": duration,
			"expires_at": (_combat_time + duration) if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED else INF,
			"expire_gen": 0,
			"is_alias": true,
		}
		_leases[new_lid] = alias_entry
		if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
			_schedule_expire(new_lid, alias_entry, duration)
		elif definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
			_source_present_lids[new_lid] = true
		_register_source_hook(source_token, new_lid, definition)
		lease_ids.append(new_lid)
		group["source_map"][source_key] = new_lid
		_burn_cache.erase(target_id)
		buff_updated.emit(target, definition.buff_id, group_key)
		return CombatTypes.Lease.create(new_lid, new_gen, &"buff")

	# STACK cap check: refresh oldest stack (or all stacks if configured) instead of exceeding max_stacks
	if definition.stacking == CombatTypes.StackingPolicy.STACK and definition.refresh_all_stacks_on_apply and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
		for existing_lid in lease_ids:
			var e_id: int = int(existing_lid)
			if _leases.has(e_id):
				var e_entry: Dictionary = _leases[e_id]
				_schedule_expire(e_id, e_entry, maxf(_get_remaining(e_entry), duration))
	if definition.stacking == CombatTypes.StackingPolicy.STACK and definition.max_stacks > 0 and lease_ids.size() >= definition.max_stacks:
		var oldest_lid: int = int(lease_ids[0])
		for lid in lease_ids:
			var candidate_lid: int = int(lid)
			if _leases.has(candidate_lid) and (not _leases.has(oldest_lid) or _get_remaining(_leases[candidate_lid]) < _get_remaining(_leases[oldest_lid])):
				oldest_lid = candidate_lid
		if _leases.has(oldest_lid) and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
			var o_entry: Dictionary = _leases[oldest_lid]
			_schedule_expire(oldest_lid, o_entry, maxf(_get_remaining(o_entry), duration))
		_burn_cache.erase(target_id)
		buff_updated.emit(target, definition.buff_id, group_key)
		return CombatTypes.Lease.invalid(&"buff")

	var lid: int = _alloc_lease_id()
	var gen: int = _generations[lid]
	var attr_leases: Array[CombatTypes.Lease] = []
	var ctrl_leases: Array[CombatTypes.Lease] = []

	if definition.modifiers.size() > 1:
		attribute_service.begin_batch(target_id)
	for mod in definition.modifiers:
		var a_lease := attribute_service.acquire_modifier(
			target,
			mod.attribute,
			mod.op,
			mod.value,
			group_key,
			definition.stacking,
			mod.affects_base
		)
		if a_lease.is_valid():
			attr_leases.append(a_lease)
	if definition.modifiers.size() > 1:
		attribute_service.end_batch(target)
	for cap in definition.controls:
		var c_lease := control_service.acquire(target, cap)
		if c_lease.is_valid():
			ctrl_leases.append(c_lease)

	var cue_handles: Array = []
	var port := _resolve_presentation_port() if presents_lease_cues and not definition.cues.is_empty() else null
	if port != null:
		var cue_ctx := ExecutionContext.create_for_cast(0, 0, target, target)
		for cue in definition.cues:
			if cue is PresentationDefinition:
				var h: Dictionary = port.emit(cue as PresentationDefinition, cue_ctx)
				if not h.is_empty():
					cue_handles.append(h)

	var new_entry := {
		"target_id": target_id,
		"group_key": group_key,
		"source_key": source_key,
		"source_ref": weakref(source_token) if (source_token is Object and is_instance_valid(source_token)) else null,
		"generation": gen,
		"definition": definition,
		"context": context.duplicate(),
		"duration": duration,
		"expires_at": (_combat_time + duration) if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED else INF,
		"expire_gen": 0,
		"periodic_gen": 0,
		"attr_leases": attr_leases,
		"ctrl_leases": ctrl_leases,
		"cue_handles": cue_handles,
		"accum_damage": 0.0,
		"is_alias": false,
		"primary_lid": lid,
	}
	_leases[lid] = new_entry
	if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
		_schedule_expire(lid, new_entry, duration)
	elif definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
		_source_present_lids[lid] = true
	if definition.period > 0.0 and not definition.periodic_effects.is_empty():
		if definition.lifetime_mode != CombatTypes.LifetimeMode.TIMED or definition.period <= duration + 1e-6:
			_schedule_periodic(lid, new_entry, _combat_time + definition.period)
	_register_source_hook(source_token, lid, definition)
	lease_ids.append(lid)
	if definition.stacking != CombatTypes.StackingPolicy.INDEPENDENT and definition.stacking != CombatTypes.StackingPolicy.STACK:
		group["source_map"][source_key] = lid

	if is_new_group:
		if definition.status_meta_flag != &"" and is_instance_valid(target):
			target.set_meta(definition.status_meta_flag, true)
		_burn_cache.erase(target_id)
		buff_applied.emit(target, definition.buff_id, group_key)
	else:
		if definition.status_meta_flag != &"" and is_instance_valid(target):
			target.set_meta(definition.status_meta_flag, true)
		_burn_cache.erase(target_id)
		buff_updated.emit(target, definition.buff_id, group_key)

	var created_lease := CombatTypes.Lease.create(lid, gen, &"buff")
	if definition.stacking == CombatTypes.StackingPolicy.STACK and definition.max_stacks > 0 and lease_ids.size() >= definition.max_stacks and not definition.max_stack_effects.is_empty():
		var primary_entry: Dictionary = _leases.get(lid, {})
		_execute_effect_list(definition.max_stack_effects, target, definition, primary_entry)
		if definition.consume_on_max_stacks and _groups.has(target_id) and _groups[target_id].has(group_key):
			for g_lid in _groups[target_id][group_key]["lease_ids"].duplicate():
				if _leases.has(int(g_lid)):
					_remove_lease_entry(int(g_lid))
	return created_lease


func release(lease: CombatTypes.Lease) -> void:
	if lease == null or not lease.is_valid():
		return
	if not _leases.has(lease.id):
		lease.invalidate()
		return
	var entry: Dictionary = _leases[lease.id]
	if int(entry.get("generation", -1)) != lease.generation:
		lease.invalidate()
		return
	_remove_lease_entry(lease.id)
	lease.invalidate()


func release_scope(scope: CombatTypes.LeaseScope) -> void:
	if scope != null:
		scope.release_all()


func _enemy_resistance(enemy_type: Object, property: StringName, tier: int) -> float:
	var configured: Variant = enemy_type.get(property) if enemy_type != null else null
	if configured != null and float(configured) >= 0.0:
		return clampf(float(configured), 0.0, 0.95)
	return [0.10, 0.25, 0.45][tier]


func _should_tick_lease(def: BuffDefinition) -> bool:
	return (
		def.lifetime_mode == CombatTypes.LifetimeMode.TIMED
		or def.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
		or (def.period > 0.0 and not def.periodic_effects.is_empty())
	)


func _resisted_control_duration(definition: BuffDefinition, enemy: Object, enemy_type: Variant, tier: int) -> float:
	var id := enemy.get_instance_id()
	var cap := float([2.5, 2.0, 1.5][tier])
	var window: float = _hard_control_windows.get(id, -1.0)
	if control_service.is_allowed(enemy, &"CanMove") and (window < 0.0 or _combat_time < window or _combat_time >= window + [0.8, 1.0, 1.2][tier]):
		window = _combat_time + cap
		_hard_control_windows[id] = window
	if _combat_time >= window:
		return -1.0
	return minf(definition.duration * (1.0 - _enemy_resistance(enemy_type, &"hard_control_resist", tier)), window - _combat_time)


func _resisted_enemy_buff(definition: BuffDefinition, enemy_type: Variant, tier: int) -> BuffDefinition:
	if definition.group_id == &"move_slow":
		var resist := _enemy_resistance(enemy_type, &"slow_resist", tier)
		var ckey := "slow:%d:%d:%.4f" % [definition.get_instance_id(), roundi(resist * 1000.0), definition.duration]
		if _resist_def_cache.has(ckey):
			return _resist_def_cache[ckey] as BuffDefinition
		var effective := definition.duplicate() as BuffDefinition
		effective.modifiers = []
		for original in definition.modifiers:
			var modifier := original.duplicate() as AttributeModifierDef
			if modifier.attribute == &"move_speed" and modifier.op == CombatTypes.ModOp.MULTIPLY and modifier.value < 1.0:
				modifier.value = lerpf(modifier.value, 1.0, resist)
			effective.modifiers.append(modifier)
		_resist_def_cache[ckey] = effective
		return effective
	if not definition.periodic_effects.is_empty() and (&"debuff" in definition.tags or &"curse" in definition.tags):
		var resist := _enemy_resistance(enemy_type, &"periodic_debuff_resist", tier)
		var ckey := "per:%d:%d:%.4f" % [definition.get_instance_id(), roundi(resist * 1000.0), definition.duration]
		if _resist_def_cache.has(ckey):
			return _resist_def_cache[ckey] as BuffDefinition
		var effective := definition.duplicate() as BuffDefinition
		effective.duration = definition.duration * (1.0 - resist)
		_resist_def_cache[ckey] = effective
		return effective
	return definition


func _get_remaining(entry: Dictionary) -> float:
	var exp_at: float = float(entry.get("expires_at", INF))
	if exp_at == INF:
		return -1.0
	return maxf(0.0, exp_at - _combat_time)


func _schedule_expire(lid: int, entry: Dictionary, delay: float) -> void:
	var exp_at := _combat_time + maxf(0.0, delay)
	var index: int = _expiry_heap_indices.get(lid, -1)
	if index >= 0 and absf(_heap_times[index] - exp_at) <= 1e-7:
		return
	entry["expires_at"] = exp_at
	var egen := int(entry.get("expire_gen", 0)) + 1
	entry["expire_gen"] = egen
	if index < 0:
		_heap_push(exp_at, lid, egen, _HEAP_KIND_EXPIRE)
	else:
		var old_time := _heap_times[index]
		_heap_times[index] = exp_at
		_heap_generations[index] = egen
		if exp_at < old_time:
			_heap_sift_up(index)
		else:
			_heap_sift_down(index)


func _schedule_periodic(lid: int, entry: Dictionary, fire_time: float) -> void:
	var pgen := int(entry.get("periodic_gen", 0)) + 1
	entry["periodic_gen"] = pgen
	_heap_push(fire_time, lid, pgen, _HEAP_KIND_PERIODIC)


func _heap_less(a: int, b: int) -> bool:
	var ta := _heap_times[a]
	var tb := _heap_times[b]
	if absf(ta - tb) > 1e-7:
		return ta < tb
	var la := _heap_lids[a]
	var lb := _heap_lids[b]
	if la == lb and _heap_kinds[a] != _heap_kinds[b]:
		var entry: Dictionary = _leases.get(la, {})
		var def: BuffDefinition = entry.get("definition") as BuffDefinition
		if def != null and def.expire_before_periodic_tick:
			return _heap_kinds[a] == _HEAP_KIND_EXPIRE
		return _heap_kinds[a] == _HEAP_KIND_PERIODIC
	if ta != tb:
		return ta < tb
	return la < lb


func _heap_swap(a: int, b: int) -> void:
	var time := _heap_times[a]
	var lid := _heap_lids[a]
	var generation := _heap_generations[a]
	var kind := _heap_kinds[a]
	_heap_times[a] = _heap_times[b]
	_heap_lids[a] = _heap_lids[b]
	_heap_generations[a] = _heap_generations[b]
	_heap_kinds[a] = _heap_kinds[b]
	_heap_times[b] = time
	_heap_lids[b] = lid
	_heap_generations[b] = generation
	_heap_kinds[b] = kind
	if _heap_kinds[a] == _HEAP_KIND_EXPIRE:
		_expiry_heap_indices[_heap_lids[a]] = a
	if kind == _HEAP_KIND_EXPIRE:
		_expiry_heap_indices[lid] = b


func _heap_push(time: float, lid: int, generation: int, kind: int) -> void:
	_heap_times.append(time)
	_heap_lids.append(lid)
	_heap_generations.append(generation)
	_heap_kinds.append(kind)
	var index := _heap_times.size() - 1
	if kind == _HEAP_KIND_EXPIRE:
		_expiry_heap_indices[lid] = index
	_heap_sift_up(index)


func _heap_sift_up(index: int) -> void:
	while index > 0:
		var parent: int = (index - 1) >> 1
		if not _heap_less(index, parent):
			break
		_heap_swap(index, parent)
		index = parent


func _heap_remove(index: int) -> void:
	var last := _heap_times.size() - 1
	if _heap_kinds[index] == _HEAP_KIND_EXPIRE:
		_expiry_heap_indices.erase(_heap_lids[index])
	if index < last:
		_heap_times[index] = _heap_times[last]
		_heap_lids[index] = _heap_lids[last]
		_heap_generations[index] = _heap_generations[last]
		_heap_kinds[index] = _heap_kinds[last]
		if _heap_kinds[index] == _HEAP_KIND_EXPIRE:
			_expiry_heap_indices[_heap_lids[index]] = index
	_heap_times.resize(last)
	_heap_lids.resize(last)
	_heap_generations.resize(last)
	_heap_kinds.resize(last)
	if index < last:
		var parent := (index - 1) >> 1
		if index > 0 and _heap_less(index, parent):
			_heap_sift_up(index)
		else:
			_heap_sift_down(index)


func _heap_sift_down(index: int) -> void:
	var size := _heap_times.size()
	while true:
		var child := (index << 1) + 1
		if child >= size:
			return
		var right := child + 1
		if right < size and _heap_less(right, child):
			child = right
		if not _heap_less(child, index):
			return
		_heap_swap(index, child)
		index = child


func advance(delta: float) -> void:
	_combat_time += delta
	if delta <= 0.0:
		return
	var expired_lids: Array[int] = []
	if not _source_present_lids.is_empty():
		for lid in _source_present_lids:
			var s_ref: Variant = _leases[lid].get("source_ref")
			if s_ref is WeakRef and not is_instance_valid((s_ref as WeakRef).get_ref()):
				expired_lids.append(int(lid))

	while not _heap_times.is_empty() and _heap_times[0] <= _combat_time + 1e-6:
		var ev_time := _heap_times[0]
		var lid := _heap_lids[0]
		var kind := _heap_kinds[0]
		var gen := _heap_generations[0]
		_heap_remove(0)
		if not _leases.has(lid):
			continue
		var entry: Dictionary = _leases[lid]
		if kind == _HEAP_KIND_EXPIRE:
			if gen != int(entry.get("expire_gen", -1)):
				continue
			expired_lids.append(lid)
			continue
		# _HEAP_KIND_PERIODIC
		if gen != int(entry.get("periodic_gen", -1)) or bool(entry.get("is_alias", false)):
			continue
		var def: BuffDefinition = entry["definition"]
		if def.period <= 0.0 or def.periodic_effects.is_empty():
			continue
		var exp_at: float = float(entry.get("expires_at", INF))
		if def.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
			if ev_time > exp_at + 1e-6:
				continue
			if def.expire_before_periodic_tick and (exp_at - ev_time) <= 0.0001:
				continue
		var target: Object = _get_target(int(entry["target_id"]))
		if is_instance_valid(target):
			periodic_triggered.emit(target, def, entry["context"])
			_execute_periodic_effects(target, def, entry)
		if _leases.has(lid):
			var cur_entry: Dictionary = _leases[lid]
			var cur_def: BuffDefinition = cur_entry["definition"]
			if not bool(cur_entry.get("is_alias", false)) and cur_def.period > 0.0 and not cur_def.periodic_effects.is_empty():
				var next_t: float = ev_time + cur_def.period
				var cur_exp: float = float(cur_entry.get("expires_at", INF))
				if cur_def.lifetime_mode != CombatTypes.LifetimeMode.TIMED or next_t <= cur_exp + 1e-6:
					_schedule_periodic(lid, cur_entry, next_t)

	# Retire due aliases before their primary lease so a batch expiry doesn't
	# repeatedly promote already-expired sources and reapply their effects.
	var due: Dictionary[int, bool] = {}
	for lid in expired_lids:
		due[lid] = true
	for lid in expired_lids:
		if _leases.has(lid) and bool(_leases[lid].get("is_alias", false)):
			var alias: Dictionary = _leases[lid]
			var primary_lid: int = _groups[alias["target_id"]][alias["group_key"]]["lease_ids"][0]
			preload("res://System/combat/combat_pressure_metrics.gd").count("buff_expirations")
			_remove_lease_entry(lid, not due.has(primary_lid))

	for lid in expired_lids:
		if _leases.has(lid):
			preload("res://System/combat/combat_pressure_metrics.gd").count("buff_expirations")
			var exp_entry: Dictionary = _leases[lid]
			var exp_def: BuffDefinition = exp_entry.get("definition") as BuffDefinition
			if exp_def != null and not bool(exp_entry.get("is_alias", false)) and not exp_def.on_expire_effects.is_empty():
				var exp_target: Object = _get_target(int(exp_entry["target_id"]))
				if is_instance_valid(exp_target) and (not exp_target.has_method(&"is_alive") or exp_target.call(&"is_alive")):
					_execute_effect_list(exp_def.on_expire_effects, exp_target, exp_def, exp_entry)
			if _leases.has(lid):
				_remove_lease_entry(lid)

	for i in range(_active_sustained.size() - 1, -1, -1):
		var s_entry: Dictionary = _active_sustained[i]
		var rt: EffectRuntime = s_entry.get("runtime") as EffectRuntime
		if rt == null or rt.disposed:
			_active_sustained.remove_at(i)
			continue
		s_entry["elapsed"] = float(s_entry.get("elapsed", 0.0)) + delta
		rt.advance(delta)
		if rt.disposed or float(s_entry["elapsed"]) >= float(s_entry.get("max_duration", 10.0)):
			rt.dispose()
			_active_sustained.remove_at(i)


func _execute_periodic_effects(target: Object, def: BuffDefinition, entry: Dictionary) -> void:
	var damage_scale := 1.0
	if target is Node and target.is_in_group(&"enemy") and (&"debuff" in def.tags or &"curse" in def.tags):
		var enemy_type: Variant = target.get(&"clazz")
		if enemy_type != null:
			var tier := 2 if enemy_type.get(&"is_boss") == true else int(int(enemy_type.get(&"population_weight")) >= 2)
			damage_scale -= _enemy_resistance(enemy_type, &"periodic_debuff_resist", tier)
	_execute_effect_list(def.periodic_effects, target, def, entry, damage_scale)


func _execute_effect_list(effects: Array, target: Object, _def: BuffDefinition, entry: Dictionary, damage_scale: float = 1.0) -> void:
	if effects.is_empty() or not is_instance_valid(target):
		return
	var s_ref: Variant = entry.get("source_ref")
	var source: Object = (s_ref as WeakRef).get_ref() if s_ref is WeakRef else null
	var saved_ctx: Dictionary = entry.get("context", {})
	var payload: CombatEventPayload = saved_ctx.get("event_payload") as CombatEventPayload
	var exec_ctx: ExecutionContext = null
	var t_pos: Vector3 = (target as Node3D).global_position if (target is Node3D and (target as Node3D).is_inside_tree()) else Vector3.ZERO
	if payload != null:
		exec_ctx = ExecutionContext.from_event_payload(payload, source if is_instance_valid(source) else null, target)
		exec_ctx.target_pos = t_pos
	else:
		var sid: int = int(saved_ctx.get("session_id", 0))
		var cid: int = int(saved_ctx.get("cast_id", 0))
		exec_ctx = ExecutionContext.create_for_cast(sid, cid, source if is_instance_valid(source) else null, target, t_pos)
		exec_ctx.root_event_id = str(saved_ctx.get("root_event_id", ""))
		exec_ctx.parent_event_id = int(saved_ctx.get("parent_event_id", 0))
		exec_ctx.proc_depth = int(saved_ctx.get("proc_depth", 0))
	if not saved_ctx.is_empty():
		for k in saved_ctx.keys():
			exec_ctx.source_snapshot[k] = saved_ctx[k]
	exec_ctx.source_snapshot[&"periodic_damage_scale"] = damage_scale
	for eff in effects:
		if eff is EffectDefinition:
			var rt := (eff as EffectDefinition).create_runtime(exec_ctx)
			if rt != null:
				rt.start(exec_ctx)
				if rt.has_method(&"is_sustained") and bool(rt.call(&"is_sustained")):
					var max_dur: float = float(eff.get(&"duration")) if eff.get(&"duration") != null and float(eff.get(&"duration")) > 0.0 else 10.0
					_active_sustained.append({"runtime": rt, "elapsed": 0.0, "max_duration": max_dur})
				else:
					rt.dispose()


func get_group_stacks(target: Object, group_key: StringName) -> int:
	if not is_instance_valid(target):
		return 0
	var target_id: int = target.get_instance_id()
	if not _groups.has(target_id) or not _groups[target_id].has(group_key):
		return 0
	var grp: Dictionary = _groups[target_id][group_key]
	var def: BuffDefinition = grp.get("definition") as BuffDefinition
	var lids: Array = grp.get("lease_ids", [])
	if def != null and (def.stacking == CombatTypes.StackingPolicy.STACK or def.stacking == CombatTypes.StackingPolicy.INDEPENDENT):
		return lids.size()
	return 1 if not lids.is_empty() else 0


func count_distinct_curse_groups(target: Object) -> int:
	if not is_instance_valid(target):
		return 0
	var target_id: int = target.get_instance_id()
	if not _groups.has(target_id):
		return 0
	var count := 0
	for grp in _groups[target_id].values():
		if grp.get("lease_ids", []).is_empty():
			continue
		var def: BuffDefinition = grp.get("definition") as BuffDefinition
		if def != null and (&"curse" in def.tags):
			count += 1
	return count


func _get_hit_traits(target_id: int) -> int:
	if _hit_traits.has(target_id):
		return _hit_traits[target_id]
	var traits := 0
	var groups: Dictionary = _groups.get(target_id, {})
	for group in groups.values():
		for lid in group["lease_ids"]:
			var definition: BuffDefinition = _leases[lid]["definition"]
			if definition.hitch_share_ratio > 0.0:
				traits |= HIT_HITCH
			if definition.mana_shield_absorb_ratio > 0.0:
				traits |= HIT_MANA_SHIELD
			if definition.damage_threshold_to_detonate > 0.0 and not definition.detonate_effects.is_empty():
				traits |= HIT_DETONATE
	if not groups.is_empty():
		_hit_traits[target_id] = traits
	return traits


func get_hitch_share_ratio(target: Object) -> float:
	if not is_instance_valid(target):
		return 0.0
	var target_id: int = target.get_instance_id()
	if not (_get_hit_traits(target_id) & HIT_HITCH):
		return 0.0
	var max_ratio := 0.0
	for grp in _groups[target_id].values():
		if grp.get("lease_ids", []).is_empty():
			continue
		var def: BuffDefinition = grp.get("definition") as BuffDefinition
		if def != null and def.hitch_share_ratio > max_ratio:
			max_ratio = def.hitch_share_ratio
	return max_ratio


func get_hitch_targets(exclude_target: Object) -> Array:
	var out: Array = []
	var ex_id := exclude_target.get_instance_id() if is_instance_valid(exclude_target) else -1
	for tid in _groups.keys():
		if int(tid) == ex_id:
			continue
		var t_obj: Object = _get_target(int(tid))
		if not is_instance_valid(t_obj) or (t_obj.has_method(&"is_alive") and not t_obj.call(&"is_alive")):
			continue
		for grp in _groups[tid].values():
			if grp.get("lease_ids", []).is_empty():
				continue
			var def: BuffDefinition = grp.get("definition") as BuffDefinition
			if def != null and def.hitch_share_ratio > 0.0:
				out.append(t_obj)
				break
	return out


func get_mana_shield_spec(target: Object) -> Dictionary:
	if not is_instance_valid(target):
		return {}
	var target_id: int = target.get_instance_id()
	if not (_get_hit_traits(target_id) & HIT_MANA_SHIELD):
		return {}
	var best_ratio := 0.0
	var best_def: BuffDefinition = null
	for grp in _groups[target_id].values():
		if grp.get("lease_ids", []).is_empty():
			continue
		var def: BuffDefinition = grp.get("definition") as BuffDefinition
		if def != null and def.mana_shield_absorb_ratio > best_ratio:
			best_ratio = def.mana_shield_absorb_ratio
			best_def = def
	if best_def == null or best_ratio <= 0.0:
		return {}
	var x_cost := maxf(0.001, best_def.mana_shield_mana_cost)
	var n_block := maxf(0.0, best_def.mana_shield_damage_blocked)
	if n_block <= 0.0:
		return {}
	return {
		"absorb_ratio": clampf(best_ratio, 0.0, 1.0),
		"mana_cost": x_cost,
		"damage_blocked": n_block,
		"damage_per_mana": n_block / x_cost,
		"before_defense": best_def.mana_shield_before_defense,
	}


func notify_damage_taken(target: Object, dmg: float) -> void:
	if dmg <= 0.0 or not is_instance_valid(target):
		return
	var target_id: int = target.get_instance_id()
	if not (_get_hit_traits(target_id) & HIT_DETONATE):
		return
	var to_detonate: Array[Dictionary] = []
	for gkey in _groups[target_id].keys():
		var grp: Dictionary = _groups[target_id][gkey]
		for raw_lid in grp.get("lease_ids", []):
			var lid: int = int(raw_lid)
			if not _leases.has(lid):
				continue
			var entry: Dictionary = _leases[lid]
			if bool(entry.get("is_alias", false)):
				continue
			var def: BuffDefinition = entry.get("definition") as BuffDefinition
			if def != null and def.damage_threshold_to_detonate > 0.0 and not def.detonate_effects.is_empty():
				entry["accum_damage"] = float(entry.get("accum_damage", 0.0)) + dmg
				if float(entry["accum_damage"]) >= def.damage_threshold_to_detonate:
					to_detonate.append({"lid": lid, "def": def, "entry": entry})
	for item in to_detonate:
		if not is_instance_valid(target) or (target is Node and target.is_queued_for_deletion()):
			break
		var dlid: int = int(item["lid"])
		var ddef: BuffDefinition = item["def"] as BuffDefinition
		var dentry: Dictionary = item["entry"]
		if _leases.has(dlid):
			_remove_lease_entry(dlid)
			_execute_effect_list(ddef.detonate_effects, target, ddef, dentry)


func has_active_group(target: Object, group_key: StringName) -> bool:
	if not is_instance_valid(target):
		return false
	var target_id: int = target.get_instance_id()
	return _groups.has(target_id) and _groups[target_id].has(group_key) and not _groups[target_id][group_key]["lease_ids"].is_empty()


func remove_group(target: Object, group_key: StringName) -> int:
	if not is_instance_valid(target):
		return 0
	var target_id: int = target.get_instance_id()
	if not _groups.has(target_id):
		return 0
	var target_groups: Dictionary = _groups[target_id]
	if not target_groups.has(group_key):
		return 0
	var grp: Dictionary = target_groups[group_key]
	var ids: Array = (grp.get("lease_ids", []) as Array).duplicate()
	for lid in ids:
		_remove_lease_entry(int(lid))
	return ids.size()


func has_active_burn(target: Object) -> bool:
	if not is_instance_valid(target):
		return false
	var target_id := target.get_instance_id()
	if _burn_cache.has(target_id):
		return _burn_cache[target_id]
	if not _groups.has(target_id):
		return false
	var groups: Dictionary = _groups[target_id]
	for group_key in groups:
		var group: Dictionary = groups[group_key]
		var lids: Array = group["lease_ids"]
		if lids.is_empty():
			continue
		var display_entry := _pick_display_entry(lids, int(group["stacking"]))
		var definition: BuffDefinition = display_entry.get("definition", group["definition"])
		if "burn" in str(group_key).to_lower() or (definition != null and "burn" in str(definition.buff_id).to_lower()):
			_burn_cache[target_id] = true
			return true
	_burn_cache[target_id] = false
	return false


func get_group_snapshot(target: Object, group_key: StringName) -> Dictionary:
	if not is_instance_valid(target):
		return {}
	var target_id: int = target.get_instance_id()
	if not _groups.has(target_id) or not _groups[target_id].has(group_key):
		return {}
	var grp: Dictionary = _groups[target_id][group_key]
	var lease_ids: Array = grp["lease_ids"]
	if lease_ids.is_empty():
		return {}
	var display_entry: Dictionary = _pick_display_entry(lease_ids, int(grp["stacking"]))
	var def: BuffDefinition = display_entry.get("definition", grp["definition"]) as BuffDefinition
	var best_remaining: float = -1.0
	var is_timed: bool = def.lifetime_mode == CombatTypes.LifetimeMode.TIMED
	if is_timed:
		if int(grp["stacking"]) == CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE:
			best_remaining = _get_remaining(display_entry)
		else:
			best_remaining = 0.0
			for lid in lease_ids:
				var e: Dictionary = _leases.get(int(lid), {})
				if not e.is_empty():
					best_remaining = maxf(best_remaining, _get_remaining(e))
	elif not display_entry.is_empty():
		best_remaining = _get_remaining(display_entry)

	return {
		"group_key": group_key,
		"buff_id": def.buff_id,
		"title": def.title if def.title != "" else String(def.buff_id),
		"desc": def.desc,
		"icon_path": def.icon_path,
		"remaining": best_remaining,
		"duration": float(display_entry.get("duration", def.duration)),
		"stacks": lease_ids.size() if def.stacking == CombatTypes.StackingPolicy.STACK or def.stacking == CombatTypes.StackingPolicy.INDEPENDENT else 1,
		"is_timed": is_timed,
		"tags": def.tags.duplicate(),
		"stacking": def.stacking,
		"definition": def,
	}


func _pick_display_entry(lease_ids: Array, stacking: int) -> Dictionary:
	var best_entry: Dictionary = _leases.get(int(lease_ids[0]), {})
	if stacking != CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE or lease_ids.size() <= 1:
		return best_entry
	for i in range(1, lease_ids.size()):
		var cand: Dictionary = _leases.get(int(lease_ids[i]), {})
		if cand.is_empty():
			continue
		if _is_stronger_entry(cand, best_entry):
			best_entry = cand
	return best_entry


func _is_stronger_entry(cand: Dictionary, current: Dictionary) -> bool:
	var c_def: BuffDefinition = cand.get("definition") as BuffDefinition
	var cur_def: BuffDefinition = current.get("definition") as BuffDefinition
	if c_def == null or c_def.modifiers.is_empty():
		return false
	if cur_def == null or cur_def.modifiers.is_empty():
		return true
	var c_mod: AttributeModifierDef = c_def.modifiers[0]
	var cur_mod: AttributeModifierDef = cur_def.modifiers[0]
	var c_score: float = absf(c_mod.value - 1.0) if c_mod.op == CombatTypes.ModOp.MULTIPLY else absf(c_mod.value)
	var cur_score: float = absf(cur_mod.value - 1.0) if cur_mod.op == CombatTypes.ModOp.MULTIPLY else absf(cur_mod.value)
	return c_score > cur_score


func get_active_buff_snapshots(target: Object) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if not is_instance_valid(target):
		return result
	var target_id: int = target.get_instance_id()
	if not _groups.has(target_id):
		return result
	for gkey in _groups[target_id].keys():
		var snap := get_group_snapshot(target, gkey)
		if not snap.is_empty():
			result.append(snap)
	return result


func clear_target(target_id: int) -> void:
	_hard_control_windows.erase(target_id)
	if _groups.has(target_id):
		var group_keys: Array = _groups[target_id].keys()
		for gkey in group_keys:
			var lids: Array = _groups[target_id][gkey]["lease_ids"].duplicate()
			for lid in lids:
				_remove_lease_entry(int(lid))
	attribute_service.clear_target(target_id)
	control_service.clear_target(target_id)
	_groups.erase(target_id)
	_targets.erase(target_id)
	_hooked_targets.erase(target_id)


func _resolve_presentation_port() -> PresentationPort:
	if presentation_port != null:
		return presentation_port
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(sys_util):
			var skill_sys: Variant = sys_util.get(&"skill_system")
			if is_instance_valid(skill_sys):
				return skill_sys.get(&"presentation_port") as PresentationPort
	return null


func _stop_entry_cues(entry: Dictionary, reason: StringName = &"buff_removed") -> void:
	var handles: Array = entry.get("cue_handles", [])
	if handles.is_empty():
		return
	var port := _resolve_presentation_port()
	if port != null:
		for h in handles:
			if h is Dictionary and not (h as Dictionary).is_empty():
				port.stop(h as Dictionary, reason)
	handles.clear()


func clear_all() -> void:
	_hit_traits.clear()
	_burn_cache.clear()
	_validated_assets.clear()
	_resist_def_cache.clear()
	_source_present_lids.clear()
	_heap_times.clear()
	_heap_lids.clear()
	_heap_generations.clear()
	_heap_kinds.clear()
	_expiry_heap_indices.clear()
	_hard_control_windows.clear()
	for entry in _leases.values():
		_stop_entry_cues(entry, &"buff_clear")
	for s_entry in _active_sustained:
		var rt: EffectRuntime = s_entry.get("runtime") as EffectRuntime
		if rt != null and not rt.disposed:
			rt.dispose()
	_active_sustained.clear()
	_leases.clear()
	_groups.clear()
	_targets.clear()
	_hooked_targets.clear()
	_source_leases.clear()
	_hooked_sources.clear()
	attribute_service.clear_all()
	control_service.clear_all()


func _remove_lease_entry(lid: int, notify_update := true) -> void:
	if not _leases.has(lid):
		return
	var entry: Dictionary = _leases[lid]
	var target_id: int = int(entry["target_id"])
	var group_key: StringName = entry["group_key"]
	var def: BuffDefinition = entry["definition"]
	var expiry_index: int = _expiry_heap_indices.get(lid, -1)
	if expiry_index >= 0:
		_heap_remove(expiry_index)
	_leases.erase(lid)
	_source_present_lids.erase(lid)
	_hit_traits.erase(target_id)
	_burn_cache.erase(target_id)

	_stop_entry_cues(entry, &"buff_removed")
	if not bool(entry.get("is_alias", false)):
		var attr_arr: Array = entry["attr_leases"]
		if attr_arr.size() > 1:
			attribute_service.begin_batch(target_id)
		for a_lease in attr_arr:
			attribute_service.release(a_lease)
		if attr_arr.size() > 1:
			var t_batch := _get_target(target_id)
			if is_instance_valid(t_batch):
				attribute_service.end_batch(t_batch)
		for c_lease in entry["ctrl_leases"]:
			control_service.release(c_lease)

	if _groups.has(target_id) and _groups[target_id].has(group_key):
		var group: Dictionary = _groups[target_id][group_key]
		var lease_ids: Array = group["lease_ids"]
		lease_ids.erase(lid)
		if group["source_map"].get(entry["source_key"]) == lid:
			group["source_map"].erase(entry["source_key"])

		# If primary entry of REFRESH or LONGEST_REMAINING was removed while aliases remain, transfer remaining/sub-leases to first alias.
		if not bool(entry.get("is_alias", false)) and not lease_ids.is_empty() and (def.stacking == CombatTypes.StackingPolicy.REFRESH or def.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING):
			var next_lid: int = int(lease_ids[0])
			if _leases.has(next_lid):
				var next_entry: Dictionary = _leases[next_lid]
				next_entry["is_alias"] = false
				next_entry["attr_leases"] = []
				next_entry["ctrl_leases"] = []
				# Re-acquire attribute/control leases on promoted entry so effect stays continuous.
				var t_promote := _get_target(target_id)
				if def.modifiers.size() > 1:
					attribute_service.begin_batch(target_id)
				for mod in def.modifiers:
					var al := attribute_service.acquire_modifier(t_promote, mod.attribute, mod.op, mod.value, group_key, def.stacking, mod.affects_base)
					if al.is_valid():
						next_entry["attr_leases"].append(al)
				if def.modifiers.size() > 1 and is_instance_valid(t_promote):
					attribute_service.end_batch(t_promote)
				for cap in def.controls:
					var cl := control_service.acquire(t_promote, cap)
					if cl.is_valid():
						next_entry["ctrl_leases"].append(cl)
				if def.period > 0.0 and not def.periodic_effects.is_empty():
					_schedule_periodic(next_lid, next_entry, _combat_time + def.period)

		var target: Object = _get_target(target_id)
		if lease_ids.is_empty():
			_groups[target_id].erase(group_key)
			if _groups[target_id].is_empty():
				_groups.erase(target_id)
			if is_instance_valid(target):
				if def.status_meta_flag != &"" and not _has_active_status_meta_flag(target_id, def.status_meta_flag):
					target.set_meta(def.status_meta_flag, false)
				_burn_cache.erase(target_id)
				buff_removed.emit(target, def.buff_id, group_key)
		elif notify_update and is_instance_valid(target):
			_burn_cache.erase(target_id)
			buff_updated.emit(target, def.buff_id, group_key)


func _has_active_status_meta_flag(target_id: int, flag: StringName) -> bool:
	if flag == &"" or not _groups.has(target_id):
		return false
	for group in _groups[target_id].values():
		var lease_ids: Array = group.get("lease_ids", [])
		for lid in lease_ids:
			var e_id: int = int(lid)
			if _leases.has(e_id):
				var entry: Dictionary = _leases[e_id]
				var d: BuffDefinition = entry.get("definition") as BuffDefinition
				if d != null and d.status_meta_flag == flag:
					return true
	return false


func _alloc_lease_id() -> int:
	var lid: int = _next_lease_id
	_next_lease_id += 1
	_generations[lid] = int(_generations.get(lid, 0)) + 1
	return lid


func _is_immune(target: Object, definition: BuffDefinition) -> bool:
	var is_negative: bool = (&"debuff" in definition.tags) or (&"curse" in definition.tags) or (not (&"buff" in definition.tags) and not definition.controls.is_empty())
	if is_negative:
		if target.has_method(&"is_invulnerable") and bool(target.call(&"is_invulnerable")):
			return true
		if not definition.pierces_magic_immune and target.has_method(&"is_magic_immune") and bool(target.call(&"is_magic_immune")):
			return true
	if definition.tags.is_empty():
		return false
	var immune_tags: Variant = target.get(&"immune_tags")
	if immune_tags == null or not (immune_tags is Array):
		return false
	for tag in definition.tags:
		if tag in immune_tags:
			return true
	return false


func _normalize_source_key(source_token: Variant) -> Variant:
	if source_token is Object and is_instance_valid(source_token):
		return (source_token as Object).get_instance_id()
	return source_token


func _ensure_target_hooks(target: Object, target_id: int) -> void:
	_targets[target_id] = weakref(target)
	if _hooked_targets.has(target_id):
		return
	_hooked_targets[target_id] = true
	if target.has_signal(&"logical_death"):
		var cb := Callable(self, &"_on_target_ended").bind(target_id)
		if not target.is_connected(&"logical_death", cb):
			target.connect(&"logical_death", cb, CONNECT_ONE_SHOT)
	if target is Node:
		var exit_cb := Callable(self, &"_on_target_tree_exiting").bind(target_id)
		if not (target as Node).tree_exiting.is_connected(exit_cb):
			(target as Node).tree_exiting.connect(exit_cb, CONNECT_ONE_SHOT)


func _on_target_ended(_arg: Variant, target_id: int) -> void:
	if _dying_targets.has(target_id):
		return
	_dying_targets[target_id] = true
	var death_triggers: Array[Dictionary] = []
	var target: Object = _get_target(target_id)
	if _groups.has(target_id) and is_instance_valid(target):
		for grp in _groups[target_id].values():
			var def: BuffDefinition = grp.get("definition") as BuffDefinition
			var lids: Array = grp.get("lease_ids", [])
			if def != null and not def.on_owner_death_effects.is_empty() and not lids.is_empty():
				var first_entry: Dictionary = _leases.get(int(lids[0]), {})
				death_triggers.append({"def": def, "entry": first_entry})
	clear_target(target_id)
	for dt in death_triggers:
		var d_def: BuffDefinition = dt["def"] as BuffDefinition
		_execute_effect_list(d_def.on_owner_death_effects, target, d_def, dt["entry"])
	_dying_targets.erase(target_id)


func _on_target_tree_exiting(target_id: int) -> void:
	clear_target(target_id)


func _register_source_hook(source_token: Variant, lid: int, definition: BuffDefinition) -> void:
	if definition.lifetime_mode != CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
		return
	if not (source_token is Object) or not is_instance_valid(source_token):
		return
	var source_id: int = (source_token as Object).get_instance_id()
	if not _source_leases.has(source_id):
		_source_leases[source_id] = {}
	_source_leases[source_id][lid] = true
	if source_token is Node and not _hooked_sources.has(source_id):
		_hooked_sources[source_id] = true
		var exit_cb := Callable(self, &"_on_source_tree_exiting").bind(source_id)
		if not (source_token as Node).tree_exiting.is_connected(exit_cb):
			(source_token as Node).tree_exiting.connect(exit_cb, CONNECT_ONE_SHOT)
		if source_token.has_signal(&"logical_death"):
			var death_cb := Callable(self, &"_on_source_logical_death").bind(source_id)
			if not source_token.is_connected(&"logical_death", death_cb):
				source_token.connect(&"logical_death", death_cb, CONNECT_ONE_SHOT)


func _on_source_logical_death(_source: Variant, source_id: int) -> void:
	_on_source_tree_exiting(source_id)


func _on_source_tree_exiting(source_id: int) -> void:
	_hooked_sources.erase(source_id)
	if not _source_leases.has(source_id):
		return
	var lids: Array = _source_leases[source_id].keys()
	_source_leases.erase(source_id)
	for lid in lids:
		if _leases.has(int(lid)):
			_remove_lease_entry(int(lid))


func _reapply_entry_effects(entry: Dictionary, target: Object, group_key: StringName, definition: BuffDefinition) -> void:
	var old_attr_leases: Array = entry["attr_leases"]
	var old_ctrl_leases: Array = entry["ctrl_leases"]
	var tid: int = target.get_instance_id() if is_instance_valid(target) else 0
	var use_batch: bool = tid != 0 and (old_attr_leases.size() + definition.modifiers.size()) > 1
	if use_batch:
		attribute_service.begin_batch(tid)
	for a_lease in old_attr_leases:
		attribute_service.release(a_lease)
	var attr_leases: Array[CombatTypes.Lease] = []
	var ctrl_leases: Array[CombatTypes.Lease] = []
	for mod in definition.modifiers:
		var a_lease := attribute_service.acquire_modifier(
			target,
			mod.attribute,
			mod.op,
			mod.value,
			group_key,
			definition.stacking,
			mod.affects_base
		)
		if a_lease.is_valid():
			attr_leases.append(a_lease)
	if use_batch:
		attribute_service.end_batch(target)
	# Acquire new control leases before releasing old ones so unchanged locks do not flicker unlocked->locked.
	for cap in definition.controls:
		var c_lease := control_service.acquire(target, cap)
		if c_lease.is_valid():
			ctrl_leases.append(c_lease)
	for c_lease in old_ctrl_leases:
		control_service.release(c_lease)
	entry["attr_leases"] = attr_leases
	entry["ctrl_leases"] = ctrl_leases


func _definition_effects_differ(a: BuffDefinition, b: BuffDefinition) -> bool:
	if a == b:
		return false
	if a == null or b == null:
		return true
	if a.modifiers.size() != b.modifiers.size() or a.controls.size() != b.controls.size():
		return true
	for i in range(a.modifiers.size()):
		var ma: AttributeModifierDef = a.modifiers[i]
		var mb: AttributeModifierDef = b.modifiers[i]
		if ma == mb:
			continue
		if ma == null or mb == null or ma.attribute != mb.attribute or ma.op != mb.op or not is_equal_approx(ma.value, mb.value):
			return true
	for i in range(a.controls.size()):
		if a.controls[i] != b.controls[i]:
			return true
	return false


func _get_target(target_id: int) -> Object:
	if not _targets.has(target_id):
		return null
	var wr: WeakRef = _targets[target_id]
	return wr.get_ref() if wr != null else null
