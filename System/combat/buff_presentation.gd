extends RefCounted


static func get_group_display_definition(service: BuffService, target: Object, group_key: StringName) -> BuffDefinition:
	if not is_instance_valid(target):
		return null
	var target_id := target.get_instance_id()
	if service._timed.by_target.has(target_id):
		var i: int = service._timed.by_target[target_id]
		return service._timed.definitions[i] if service._timed.groups[i] == group_key else null
	var groups: Dictionary = service._groups.get(target_id, {})
	var group: Dictionary = groups.get(group_key, {})
	if group.is_empty():
		return null
	var lease_ids: Array = group["lease_ids"]
	if lease_ids.is_empty():
		return null
	var stacking: int = group["stacking"]
	if service._expiry_display_depth > 0 and stacking == CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE and lease_ids.size() >= 16:
		var shared := service._shared_display_definition(target_id, group_key, lease_ids)
		if shared != null:
			return shared
	if BuffService.Pressure.expiry_depth > 0:
		var checked := lease_ids.size() if stacking == CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE else 1
		if BuffService.Pressure.record_expiry_work(&"display_scan", target_id, group_key, checked) and checked > 1:
			var definitions: Dictionary = {}
			for lid in lease_ids:
				if service._leases.has(lid):
					var definition: BuffDefinition = service._leases[lid]["definition"]
					definitions[definition.get_instance_id()] = true
			var scan: Dictionary = BuffService.Pressure.expiry_work[&"display_scan"]
			scan["max_distinct_definitions"] = maxi(scan.get("max_distinct_definitions", 0), definitions.size())
			if definitions.size() == 1:
				scan["homogeneous_groups"] = int(scan.get("homogeneous_groups", 0)) + 1
	var entry := service._pick_display_entry(lease_ids, stacking)
	return entry.get("definition", group["definition"]) as BuffDefinition


static func _shared_display_definition(service: BuffService, target_id: int, group_key: StringName, lease_ids: Array) -> BuffDefinition:
	if not service._leases.has(lease_ids[0]):
		return null
	var proofs: Dictionary = service._expiry_display_groups.get_or_add(target_id, {})
	if proofs.has(group_key):
		return proofs[group_key]
	# Removing leases preserves shared identity. Acquire invalidates the proof.
	var shared: BuffDefinition = service._leases[lease_ids[0]]["definition"]
	for lid in lease_ids:
		if service._leases.has(lid) and service._leases[lid]["definition"] != shared:
			proofs[group_key] = null
			return null
	proofs[group_key] = shared
	return shared


static func get_group_snapshot(service: BuffService, target: Object, group_key: StringName) -> Dictionary:
	if not is_instance_valid(target):
		return {}
	var target_id: int = target.get_instance_id()
	if service._timed.by_target.has(target_id):
		var index: int = service._timed.by_target[target_id]
		if service._timed.groups[index] != group_key:
			return {}
		return service._snapshot(group_key, service._timed.definitions[index], maxf(0.0, service._timed.deadlines[index] - service._combat_time),
			service._timed.durations[index], 1, true)
	if not service._groups.has(target_id) or not service._groups[target_id].has(group_key):
		return {}
	var grp: Dictionary = service._groups[target_id][group_key]
	var lease_ids: Array = grp["lease_ids"]
	if lease_ids.is_empty():
		return {}
	var display_entry: Dictionary = service._pick_display_entry(lease_ids, int(grp["stacking"]))
	var def: BuffDefinition = display_entry.get("definition", grp["definition"]) as BuffDefinition
	var best_remaining: float = -1.0
	var is_timed: bool = def.lifetime_mode == CombatTypes.LifetimeMode.TIMED
	if is_timed:
		if int(grp["stacking"]) == CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE:
			best_remaining = service._get_remaining(display_entry)
		else:
			best_remaining = 0.0
			for lid in lease_ids:
				var e: Dictionary = service._leases.get(int(lid), {})
				if not e.is_empty():
					best_remaining = maxf(best_remaining, service._get_remaining(e))
	elif not display_entry.is_empty():
		best_remaining = service._get_remaining(display_entry)

	var stacks := lease_ids.size() if def.stacking in [CombatTypes.StackingPolicy.STACK, CombatTypes.StackingPolicy.INDEPENDENT] else 1
	return service._snapshot(group_key, def, best_remaining, float(display_entry.get("duration", def.duration)), stacks, is_timed)


static func _snapshot(service: BuffService, group_key: StringName, def: BuffDefinition, best_remaining: float, duration: float, stacks: int, is_timed: bool) -> Dictionary:
	return {
		"group_key": group_key,
		"buff_id": def.buff_id,
		"title": def.title if def.title != "" else String(def.buff_id),
		"desc": def.desc,
		"icon_path": def.icon_path,
		"remaining": best_remaining,
		"duration": duration,
		"stacks": stacks,
		"is_timed": is_timed,
		"tags": def.tags.duplicate(),
		"stacking": def.stacking,
		"definition": def,
	}


static func _pick_display_entry(service: BuffService, lease_ids: Array, stacking: int) -> Dictionary:
	var best_entry: Dictionary = service._leases.get(int(lease_ids[0]), {})
	if stacking != CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE or lease_ids.size() <= 1:
		return best_entry
	if service.attribute_service.use_expiry_strongest_index:
		var best_score := service._display_strength(best_entry)
		for i in range(1, lease_ids.size()):
			var candidate: Dictionary = service._leases.get(int(lease_ids[i]), {})
			var score := service._display_strength(candidate)
			if score != -INF and (best_score == -INF or score > best_score):
				best_entry = candidate
				best_score = score
		return best_entry
	for i in range(1, lease_ids.size()):
		var cand: Dictionary = service._leases.get(int(lease_ids[i]), {})
		if cand.is_empty():
			continue
		if service._is_stronger_entry(cand, best_entry):
			best_entry = cand
	return best_entry


static func _display_strength(service: BuffService, entry: Dictionary) -> float:
	var definition := entry.get("definition") as BuffDefinition
	if definition == null or definition.modifiers.is_empty():
		return -INF
	var modifier: AttributeModifierDef = definition.modifiers[0]
	return absf(modifier.value - 1.0) if modifier.op == CombatTypes.ModOp.MULTIPLY else absf(modifier.value)


static func _is_stronger_entry(service: BuffService, cand: Dictionary, current: Dictionary) -> bool:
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


static func get_active_buff_snapshots(service: BuffService, target: Object) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	if not is_instance_valid(target):
		return result
	var target_id: int = target.get_instance_id()
	if service._timed.by_target.has(target_id):
		result.append(service.get_group_snapshot(target, service._timed.groups[service._timed.by_target[target_id]]))
		return result
	if not service._groups.has(target_id):
		return result
	for gkey in service._groups[target_id].keys():
		var snap := service.get_group_snapshot(target, gkey)
		if not snap.is_empty():
			result.append(snap)
	return result


static func _resolve_presentation_port(service: BuffService) -> PresentationPort:
	if service.presentation_port != null:
		return service.presentation_port
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(sys_util):
			var skill_sys: Variant = sys_util.get(&"skill_system")
			if is_instance_valid(skill_sys):
				return skill_sys.get(&"presentation_port") as PresentationPort
	return null


static func _stop_entry_cues(service: BuffService, entry: Dictionary, reason: StringName = &"buff_removed") -> void:
	var handles: Variant = entry.get("cue_handles")
	if handles == null or handles.is_empty():
		return
	var port := service._resolve_presentation_port()
	if port != null:
		for h in handles:
			if h is Dictionary and not (h as Dictionary).is_empty():
				port.stop(h as Dictionary, reason)
	handles.clear()
