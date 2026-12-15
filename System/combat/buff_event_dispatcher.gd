extends RefCounted
const CombatCoverage = preload("res://System/combat/combat_coverage.gd")


static func _ensure_target_hooks(service: BuffService, target: Object, target_id: int) -> void:
	if service._hooked_targets.has(target_id):
		return
	var registered: ControlService.UnitControls = service.control_service._registered_units.get(target_id)
	service._targets[target_id] = registered.target_ref if registered != null else preload("res://System/combat/unit_reference.gd").of(target)
	service._hooked_targets[target_id] = true
	if target.has_signal(&"logical_death"):
		var cb := service._on_unit_target_ended if target.has_method(&"_cached_combat_reference") else Callable(service, &"_on_target_ended").bind(target_id)
		if not target.is_connected(&"logical_death", cb):
			target.connect(&"logical_death", cb, CONNECT_ONE_SHOT)
	if target is Node:
		var exit_cb := Callable(service, &"_on_target_tree_exiting").bind(target_id)
		if not (target as Node).tree_exiting.is_connected(exit_cb):
			(target as Node).tree_exiting.connect(exit_cb, CONNECT_ONE_SHOT)


static func _on_unit_target_ended(service: BuffService, unit: Object) -> void:
	var tid := unit.get_instance_id()
	service._on_target_ended(unit, tid)
	if service._attached.has(tid):
		service.retire_handle(service._attached[tid])


static func _on_target_ended(service: BuffService, _arg: Variant, target_id: int) -> void:
	if service._dying_targets.has(target_id):
		return
	var timing := BuffService.Pressure.sample_damage_sources and BuffService.Pressure.death_depth > 0
	var started := BuffService.Pressure.death_clock() if timing else -1
	service._dying_targets[target_id] = true
	var trigger_base := service._trigger_top
	var target: Object = service._get_target(target_id)
	if service._groups.has(target_id) and is_instance_valid(target):
		var groups: Dictionary = service._groups[target_id]
		for key in groups:
			var grp: Dictionary = groups[key]
			var def: BuffDefinition = grp.definition
			var lids: Array = grp.lease_ids
			if def != null and not def.on_owner_death_effects.is_empty() and not lids.is_empty():
				if service._trigger_top >= service._death_entries.size():
					service.reserve_cleanup(maxi(16, service._death_entries.size()))
					service.cleanup_growths += 1
				service._death_entries[service._trigger_top] = def
				service._death_entries[service._trigger_top + 1] = service._leases.get(int(lids[0]))
				service._trigger_top += 2
	service.clear_target(target_id)
	if timing:
		started = BuffService.Pressure.death_mark(&"buff_cleanup", started)
	for i in range(trigger_base, service._trigger_top, 2):
		var definition: BuffDefinition = service._death_entries[i]
		var entry: Variant = service._death_entries[i + 1]
		service._death_entries[i] = null
		service._death_entries[i + 1] = null
		service._execute_effect_list(definition.on_owner_death_effects, target, definition, entry if entry != null else {})
	service._trigger_top = trigger_base
	service._dying_targets.erase(target_id)
	if timing:
		BuffService.Pressure.death_mark(&"buff_triggers", started)


static func _on_target_tree_exiting(service: BuffService, target_id: int) -> void:
	service.clear_target(target_id)


static func _register_source_hook(service: BuffService, source_token: Variant, lid: int, definition: BuffDefinition) -> void:
	if definition.lifetime_mode != CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
		return
	if not (source_token is Object) or not is_instance_valid(source_token):
		return
	var source_id: int = (source_token as Object).get_instance_id()
	if not service._source_leases.has(source_id):
		service._source_leases[source_id] = {}
	service._source_leases[source_id][lid] = true
	if source_token is Node and not service._hooked_sources.has(source_id):
		service._hooked_sources[source_id] = true
		var exit_cb := Callable(service, &"_on_source_tree_exiting").bind(source_id)
		if not (source_token as Node).tree_exiting.is_connected(exit_cb):
			(source_token as Node).tree_exiting.connect(exit_cb, CONNECT_ONE_SHOT)
		if source_token.has_signal(&"logical_death"):
			var death_cb := Callable(service, &"_on_source_logical_death").bind(source_id)
			if not source_token.is_connected(&"logical_death", death_cb):
				source_token.connect(&"logical_death", death_cb, CONNECT_ONE_SHOT)


static func _on_source_logical_death(service: BuffService, _source: Variant, source_id: int) -> void:
	var timing := BuffService.Pressure.sample_damage_sources and BuffService.Pressure.death_depth > 0
	var started := BuffService.Pressure.death_clock() if timing else -1
	service._on_source_tree_exiting(source_id)
	if timing:
		BuffService.Pressure.death_mark(&"buff_source", started)


static func _on_source_tree_exiting(service: BuffService, source_id: int) -> void:
	service._hooked_sources.erase(source_id)
	if not service._source_leases.has(source_id):
		return
	var lids: Array = service._source_leases[source_id].keys()
	service._source_leases.erase(source_id)
	for lid in lids:
		if service._leases.has(int(lid)):
			service._remove_lease_entry(int(lid))


static func notify_damage_taken(service: BuffService, target: Object, dmg: float) -> void:
	if dmg <= 0.0 or not is_instance_valid(target):
		return
	var target_id: int = target.get_instance_id()
	if not (service._get_hit_traits(target_id) & BuffService.HIT_DETONATE):
		return
	var to_detonate: Array[Dictionary] = []
	for gkey in service._groups[target_id].keys():
		var grp: Dictionary = service._groups[target_id][gkey]
		for raw_lid in grp.get("lease_ids", []):
			var lid: int = int(raw_lid)
			if not service._leases.has(lid):
				continue
			var entry: Dictionary = service._leases[lid]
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
		if service._leases.has(dlid):
			service._remove_lease_entry(dlid)
			service._execute_effect_list(ddef.detonate_effects, target, ddef, dentry)


static func _remove_lease_entry(service: BuffService, lid: int, notify_update := true, alias_already_unlinked := false, expired := false) -> void:
	if not service._leases.has(lid):
		return
	var entry: Dictionary = service._leases[lid]
	if entry.has("handle"):
		service.release_handle_aura(lid)
		return
	var target_id: int = int(entry["target_id"])
	var group_key: StringName = entry["group_key"]
	var def: BuffDefinition = entry["definition"]
	var is_alias: bool = entry.get("is_alias", false)
	service._cancel_expiry(lid)
	if service._index_auras:
		service._unindex_stack(target_id, group_key)
	if BuffService.Pressure.proof != null:
		BuffService.Pressure.proof.removed(lid)
	service._leases.erase(lid)
	if BuffService.CombatRuntime.cpu_closure: service._lifetimes.unbind(lid)
	service._source_present_lids.erase(lid)
	var reference: WeakRef = entry.get("source_ref")
	if reference != null and service._stack_sources.has(reference):
		var live: Dictionary = service._stack_sources[reference]
		live.erase(lid)
		if live.is_empty():
			service._stack_sources.erase(reference)
	var source_key: Variant = entry["source_key"]
	if service._source_leases.has(source_key):
		var owned: Dictionary = service._source_leases[source_key]
		owned.erase(lid)
		if owned.is_empty():
			service._source_leases.erase(source_key)
	service._invalidate_hit_traits(target_id)
	service._burn_cache.erase(target_id)

	var promoted_lid := 0
	if is_alias:
		var owner: Dictionary = service._groups.get(target_id, {}).get(group_key, {})
		if owner.has("numeric") and service._aura_world.remove_ordered_owner(owner.numeric, lid) < 0:
			push_error("Stale ordered alias %d" % lid)
	var next_entry: Variant = null
	if not is_alias and (def.stacking == CombatTypes.StackingPolicy.REFRESH or def.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING):
		var target_groups: Variant = service._groups.get(target_id)
		var group_to_promote: Variant = target_groups.get(group_key) if target_groups != null else null
		if group_to_promote != null:
			var members: Array = group_to_promote["lease_ids"]
			if members.size() > 1 and members[0] == lid:
				if entry.has("ordered_token"):
					promoted_lid = service._aura_world.remove_ordered_owner(entry.ordered_token, lid)
					assert(promoted_lid == members[1])
				else:
					promoted_lid = members[1]
				next_entry = service._leases.get(promoted_lid)
	if next_entry != null:
		if entry.has("ordered_token"):
			next_entry["ordered_token"] = entry.ordered_token
			service._aura_world.renew_ordered_buff(entry.ordered_token, service._get_remaining(next_entry))
		next_entry["attr_leases"] = entry["attr_leases"]
		next_entry["ctrl_leases"] = entry["ctrl_leases"]
		entry["attr_leases"] = []
		entry["ctrl_leases"] = []
		var next_def: BuffDefinition = next_entry["definition"]
		if entry.has("cue_handles") and def.cues == next_def.cues:
			next_entry["cue_handles"] = entry["cue_handles"]
			entry.erase("cue_handles")

	if entry.has("cue_handles") and not entry["cue_handles"].is_empty():
		var cue_started := BuffService.Pressure.expiry_begin()
		service._stop_entry_cues(entry, &"buff_removed")
		BuffService.Pressure.expiry_end(&"cue_cleanup", cue_started)
	if entry.has("stun_slot"):
		var ctrl_started := BuffService.Pressure.expiry_begin()
		service._take_stun(entry, true)
		BuffService.Pressure.expiry_end(&"control_callbacks", ctrl_started)
	elif not is_alias:
		var attr_arr: Array = entry["attr_leases"]
		var attr_started := BuffService.Pressure.expiry_begin() if not attr_arr.is_empty() else -1
		if attr_arr.size() > 1:
			service.attribute_service.begin_batch(target_id)
		for a_lease in attr_arr:
			service.attribute_service.release(a_lease)
		if attr_arr.size() > 1:
			var t_batch := service._get_target(target_id)
			if is_instance_valid(t_batch):
				service.attribute_service.end_batch(t_batch)
		BuffService.Pressure.expiry_end(&"attribute_recalc", attr_started)
		for c_lease in entry["ctrl_leases"]:
			var ctrl_started := BuffService.Pressure.expiry_begin()
			service.control_service.release(c_lease)
			BuffService.Pressure.expiry_end(&"control_callbacks", ctrl_started)

	if service._groups.has(target_id) and service._groups[target_id].has(group_key):
		var group: Dictionary = service._groups[target_id][group_key]
		var lease_ids: Array = group["lease_ids"]
		if not alias_already_unlinked:
			lease_ids.erase(lid)
		if group["source_map"].get(entry["source_key"]) == lid:
			group["source_map"].erase(entry["source_key"])

		service._publish_observed_status(target_id, def, group_key)
		if is_alias and not notify_update and not lease_ids.is_empty():
			return
		if next_entry != null:
			var next_lid: int = int(lease_ids[0])
			var next_def: BuffDefinition = next_entry["definition"]
			next_entry["is_alias"] = false
			group["definition"] = next_def
			service._publish_observed_status(target_id, next_def, group_key)
			if service._definition_effects_differ(def, next_def):
				service._reapply_entry_effects(next_entry, service._get_target(target_id), group_key, next_def)
			if next_def.period > 0.0 and not next_def.periodic_effects.is_empty():
				service._schedule_periodic(next_lid, next_entry, service._combat_time + next_def.period)

		var target: Object = service._get_target(target_id)
		if expired and CombatCoverage.active and group.has("numeric"):
			var releasing: bool = lease_ids.is_empty() or (group.has("slows") and group.slows.has(lid))
			CombatCoverage.finish_numeric(lid, "numeric" if releasing else "retained_slot")
		if group.has("slows"):
			service._release_ordered(target_id, group_key, group, expired, lid)
		if lease_ids.is_empty():
			if group.has("numeric"):
				service._release_ordered(target_id, group_key, group, expired)
			service._groups[target_id].erase(group_key)
			if group_key == &"move_slow":
				service._publish_slow(target, false)
			if service._groups[target_id].is_empty():
				service._groups.erase(target_id)
			if is_instance_valid(target):
				if def.status_meta_flag != &"" and not service._has_active_status_meta_flag(target_id, def.status_meta_flag):
					if target.has_method(&"set_status_meta"):
						target.set_status_meta(def.status_meta_flag, false)
					else:
						target.set_meta(def.status_meta_flag, false)
				service._burn_cache.erase(target_id)
				service._publish_script_recovery(target)
				var signal_started := BuffService.Pressure.expiry_begin()
				service.buff_removed.emit(target, def.buff_id, group_key)
				BuffService.Pressure.expiry_end(&"buff_removed_signal", signal_started)
		elif notify_update and is_instance_valid(target):
			service._burn_cache.erase(target_id)
			service._publish_script_recovery(target)
			var signal_started := BuffService.Pressure.expiry_begin()
			service.buff_updated.emit(target, def.buff_id, group_key)
			BuffService.Pressure.expiry_end(&"buff_updated_signal", signal_started)
