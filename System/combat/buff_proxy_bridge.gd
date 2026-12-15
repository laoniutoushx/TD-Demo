extends RefCounted


static func _restore_layer(service: BuffService, tid: int, h: int, attr: StringName) -> void:
	if not service.attribute_service._native_layers.has(tid):
		return
	var normal := []
	var strongest: Dictionary = {}
	for group: Dictionary in service._passive.get(h, {}).values():
		if group.has("slows"):
			for claim in group.slows.values():
				var item: Dictionary = service._aura_layers[claim[1]][&"move_speed"][0]
				if attr == &"move_speed" and (strongest.is_empty() or service.attribute_service._is_stronger(item, strongest)):
					strongest = item
		elif service._aura_layers[group.definition].has(attr):
			normal.append_array(service._aura_layers[group.definition][attr])
	if not strongest.is_empty():
		normal.append(strongest)
	if normal.is_empty():
		service.attribute_service._native_layers[tid].erase(attr)
	else:
		service.attribute_service._native_layers[tid][attr] = normal


static func _link_passive(service: BuffService, target: Object, tid: int, group: Dictionary) -> void:
	service._ensure_target_hooks(target, tid)
	var def: BuffDefinition = group.definition
	if not service._groups.has(tid):
		service._groups[tid] = {}
	service._groups[tid][def.group_id] = group
	if group.has("control_bits"):
		service.control_service.world_controls[tid] = group.control_bits
	if not service.attribute_service._native_layers.has(tid):
		service.attribute_service._native_layers[tid] = {}
	var layers: Dictionary = service.attribute_service._native_layers[tid]
	for attr in service._aura_layers[def]:
		if target.has_method(&"seed_aura_base"):
			target.seed_aura_base(attr)
		if layers.has(attr) or group.has("slows"):
			service._restore_layer(tid, service._attached[tid], attr)
		else:
			layers[attr] = service._aura_layers[def][attr]


static func attach_proxy(service: BuffService, unit: Object, handle: int) -> void:
	var tid := unit.get_instance_id()
	service._groups.erase(-handle)
	service._attached[tid] = handle
	service._views[handle] = tid
	if service._passive.has(handle):
		for key in service._passive[handle]:
			var group: Dictionary = service._passive[handle][key]
			if group.has("numeric"):
				for lid in group.lease_ids:
					service._leases[lid].target_id = tid
			service._link_passive(unit, tid, group)


static func _unlink_proxy(service: BuffService, tid: int) -> void:
	if not service._attached.has(tid):
		return
	var h: int = service._attached[tid]
	service._attached.erase(tid)
	service.control_service.world_controls.erase(tid)
	service._views.erase(h)
	service.attribute_service._native_layers.erase(tid)
	if service._passive.has(h) and service._groups.has(tid):
		for key in service._passive[h]:
			var group: Dictionary = service._passive[h][key]
			if group.has("numeric"):
				if not service._groups.has(-h):
					service._groups[-h] = {}
				service._groups[-h][key] = group
				for lid in group.lease_ids:
					service._leases[lid].target_id = -h
			service._groups[tid].erase(key)
		if service._groups[tid].is_empty():
			service._groups.erase(tid)
	service._hit_traits.erase(tid)
	service._burn_cache.erase(tid)


static func _passive_only(service: BuffService, tid: int) -> bool:
	if not service._attached.has(tid) or service._timed.by_target.has(tid):
		return false
	var h: int = service._attached[tid]
	return service._passive.has(h) and service._groups.has(tid) and service._passive[h].size() == service._groups[tid].size()


static func has_script_state(service: BuffService, unit_id: int) -> bool:
	return (service.has_target_leases(unit_id) and not service._passive_only(unit_id)) or service.has_source_leases(unit_id) \
		or service.control_service._target_caps.has(unit_id) or service.attribute_service._target_leases.has(unit_id)


static func proxy_hold_reasons(service: BuffService, unit_id: int, reasons: Dictionary) -> void:
	if service._timed.by_target.has(unit_id):
		reasons["target/" + String(service._timed.groups[service._timed.by_target[unit_id]])] = true
	if service._groups.has(unit_id):
		for key in service._groups[unit_id]:
			var native: bool = service._attached.has(unit_id) and service._passive.has(service._attached[unit_id]) and service._passive[service._attached[unit_id]].has(key)
			reasons[("passive/" if native else "target/") + String(key)] = true
	if service._source_leases.has(unit_id):
		for lid in service._source_leases[unit_id]:
			var entry: Dictionary = service._leases.get(lid, {})
			reasons["source/" + String(entry.get("group_key", "unknown"))] = true
	if service.control_service._target_caps.has(unit_id):
		reasons["control"] = true
	if service.attribute_service._target_leases.has(unit_id):
		reasons["attribute"] = true


static func detach_proxy(service: BuffService, unit_id: int) -> void:
	service._unlink_proxy(unit_id)
	# Direct ControlService and AttributeService users need not own a Buff
	# lease, so there may never have been a target death/exit hook.
	if not service._hooked_targets.has(unit_id):
		if service.control_service._targets.has(unit_id):
			service.control_service.clear_target(unit_id)
		if service.attribute_service._targets.has(unit_id):
			service.attribute_service.clear_target(unit_id)


static func retire_handle(service: BuffService, handle: int) -> void:
	service._hard_control_windows.erase(-handle)
	if service._passive.has(handle):
		for group in service._passive[handle].values():
			if group.has("numeric"):
				for lid in group.lease_ids.duplicate():
					service._remove_lease_entry(lid)
			else:
				service.release_handle_aura(group.lease_ids[0])
	service._groups.erase(-handle)


static func _valid_impact_view(service: BuffService, target: Variant, member: Variant) -> bool:
	if target.get_script().resource_path != "res://System/unit_system/combat_enemy_proxy.gd":
		return false
	var h: int = target.world_handle
	var tid: int = target.get_instance_id()
	var battle: Variant = service._aura_battle.get_ref() if service._aura_battle != null else null
	return (h != 0 and (not member is int or member == h) and target.get_meta(&"_world_proxy") == h
			and service._views.get(h) == tid and service._attached.get(tid) == h and target._world == service._aura_world
			and battle != null and battle.accepting_events and not battle.rules.has_damage_owner(tid)
			and service.hit_traits_for_damage(tid) == 0 and service._aura_world != null
			and service._aura_world.impact_view_clear(h, target.world_session, tid))


static func _publish_script_recovery(service: BuffService, target: Object) -> void:
	if is_instance_valid(target) and target.has_meta(&"_world_proxy") and target.has_method(&"sync_burn_state"):
		target.sync_burn_state(service)


static func _materialize_control(service: BuffService, tid: int) -> void:
	var i: int = service._timed.by_target.get(tid, -1)
	if i < 0:
		return
	var lid := service._timed.leases[i]
	var key := service._timed.groups[i]
	var definition := service._timed.definitions[i]
	var source := service._timed.sources[i]
	var controls: Array[CombatTypes.Lease] = [
		CombatTypes.Lease.create(service._timed.ids[i], service._timed.generations[i], &"control")]
	service._leases[lid] = {"target_id": tid, "group_key": key, "source_key": source,
		"source_ref": service._timed.references[i], "generation": service._timed.versions[i],
		"definition": definition, "duration": service._timed.durations[i],
		"expires_at": service._timed.deadlines[i], "expire_gen": 1, "context": {},
		"ctrl_leases": controls, "attr_leases": [], "cue_handles": []}
	var source_map := {}
	if definition.stacking not in [CombatTypes.StackingPolicy.STACK, CombatTypes.StackingPolicy.INDEPENDENT]:
		source_map[source] = lid
	service._groups[tid] = {key: {"lease_ids": [lid], "stacking": definition.stacking,
		"definition": definition, "source_map": source_map}}
	service._timed.erase(i)


static func _materialize_slows(service: BuffService, target: Object, tid: int, group: Dictionary) -> void:
	var claims: Dictionary = group.slows.duplicate()
	service.attribute_service.begin_batch(tid)
	for lid in claims:
		service._release_ordered(tid, &"move_slow", group, false, lid)
		var previous: BuffDefinition = claims[lid][1]
		var mod := previous.modifiers[0]
		var entry: Dictionary = service._leases[lid]
		entry.erase("ordered_token")
		entry.attr_leases.append(service.attribute_service.acquire_modifier(target, mod.attribute,
				mod.op, mod.value, &"move_slow", previous.stacking, mod.affects_base))
	service.attribute_service.end_batch(target)
