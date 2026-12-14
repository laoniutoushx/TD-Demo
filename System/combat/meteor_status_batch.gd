extends RefCounted

## Build only a callback-free prefix. After any fallback we re-check observers,
## resistance and source lifetime, including changes made by that one target.
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")

const Detail = preload("res://System/combat/cpu_detail.gd")
enum Op { NEW_GROUP, ADD_SOURCE, RENEW }

class Request:
	var operations: Array[Op] = []
	var specs := PackedInt32Array()
	var lids := PackedInt64Array()
	var tokens := PackedInt64Array()


static func diagnose(s: Variant, target: Object, definition: BuffDefinition, source: Object) -> void:
	var tid := target.get_instance_id()
	var group: Dictionary = s._groups.get(tid, {}).get(definition.group_id, {})
	var entry: Dictionary = s._leases.get(group.get("source_map", {}).get(source.get_instance_id(), -1), {})
	var reason := "same_source"
	if target.is_queued_for_deletion() or not target.is_alive():
		reason = "inactive"
	elif s._is_immune(target, definition):
		reason = "immune"
	elif group.is_empty():
		reason = "new_group"
	elif not group.source_map.has(source.get_instance_id()):
		reason = "other_source"
	elif entry.is_empty() or entry.is_alias:
		reason = "missing_or_alias"
	elif not entry.context.is_empty():
		reason = "context"
	elif target.clazz != null:
		var tier := 2 if target.clazz.is_boss else int(target.clazz.population_weight >= 2)
		if entry.definition != s._resisted_enemy_buff(definition, target.clazz, tier):
			reason = "changed_definition"
	Pressure.count("impact_full_" + reason)


static func submit(s: Variant, definition: BuffDefinition, source: Object, targets: Array, start: int, mixed := false) -> int:
	if (s._timeline == null or s._aura_catalog == null or s._aura_world == null or not is_instance_valid(source)
			or s._expiry_display_depth or not s._aura_world.has_method(&"impact_specs")
			or definition == null or definition.group_id != &"move_slow"
			or definition.stacking != CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE
			or definition.lifetime_mode != CombatTypes.LifetimeMode.TIMED
			or not definition.controls.is_empty() or not definition.cues.is_empty()
			or not definition.periodic_effects.is_empty() or not definition.max_stack_effects.is_empty()
			or definition.status_meta_flag != &"" or definition.duration <= 0.0):
		return 0
	var ids: PackedInt32Array = s._aura_world.impact_specs(targets, start)
	if Detail.active and ids.is_empty(): Pressure.count("impact_stop_native")
	if ids.is_empty() or s._aura_observable(s.attribute_service.attribute_changed, &"_on_attribute_changed"):
		return 0
	var battle: Variant = s._aura_battle.get_ref()
	if (battle == null or not battle.accepting_events or not battle.use_rule_event_shortcut
			or battle.rules.has_listeners(&"on_status_applied", null, null)
			or s._aura_observable(s.buff_applied, &"_on_service_buff_applied")
			or s._aura_observable(s.buff_updated, &"_on_service_buff_updated")):
		return 0
	var src := source.get_instance_id()
	var fresh: bool = not s._groups.get(-targets[start], {}).has(&"move_slow")
	var request := Request.new()
	var next: int = s._next_lease_id
	var generations := PackedInt64Array()
	var cache := {}
	var seen := {}
	for i in ids.size():
		var h: int = targets[start+i]
		if s._views.has(h) or seen.has(h):
			break
		seen[h] = true
		var group: Dictionary = s._groups.get(-h, {}).get(&"move_slow", {})
		if mixed:
			fresh = group.is_empty()
		if group.is_empty() != fresh:
			if Detail.active: Pressure.count("impact_stop_mix")
			break
		if not cache.has(ids[i]):
			var res: Variant = s._aura_catalog.enemy_resource(ids[i])
			if res == null or res.is_boss:
				break
			var effective: BuffDefinition = s._resisted_enemy_buff(definition, res, int(res.population_weight >= 2))
			var spec: int = s._aura_catalog.ordered_id(effective, definition)
			if not spec or effective.duration != definition.duration:
				break
			cache[ids[i]] = [effective, spec]
		var adding: bool = mixed and not fresh and not group.source_map.has(src)
		if adding and (not group.has("slows") or group.stacking != definition.stacking):
			break
		if fresh or adding:
			request.operations.append(Op.NEW_GROUP if fresh else Op.ADD_SOURCE)
			request.lids.append(next)
			next += 1
			if mixed: request.tokens.append(0)
		else:
			var lid: int = group.source_map.get(src, 0)
			var entry: Dictionary = s._leases.get(lid, {})
			if (not entry.has("ordered_token") or entry.is_alias or entry.definition != cache[ids[i]][0]
					or entry.source_ref == null or entry.source_ref.get_ref() != source or not entry.context.is_empty()):
				if Detail.active: Pressure.count("impact_stop_lease")
				break
			request.operations.append(Op.RENEW)
			request.lids.append(lid)
			request.tokens.append(entry.ordered_token)
			generations.append(entry.expire_gen + 1)
		request.specs.append(cache[ids[i]][1])
	if request.specs.is_empty():
		return 0
	var result: PackedInt64Array
	if mixed:
		result = s._aura_world.commit_mixed_slows(targets, start, request.specs, request.lids,
			request.tokens, definition.duration, s._leases)
	else:
		result = s._aura_world.commit_impact(targets, start, request.specs, request.lids, request.tokens,
			generations, definition.duration, s._combat_time, s._timeline, s._leases)
	var installed := 0
	if Detail.active: Pressure.count("impact_length_" + str(result.size()))
	for i in result.size():
		fresh = request.operations[i] == Op.NEW_GROUP
		if request.operations[i] != Op.RENEW:
			installed += 1
			var h: int = targets[start+i]
			var effective: BuffDefinition = cache[ids[i]][0]
			var group := {"lease_ids": [], "stacking": effective.stacking, "definition": effective, "source_map": {}}
			if not fresh:
				group = s._groups[-h][&"move_slow"]
				group.definition = effective
			var lid: int = s._alloc_lease_id()
			s._record_ordered(h, request.specs[i], effective, group, lid, result[i])
			s._groups.get_or_add(-h, {})[&"move_slow"] = group
			s._install_lease(effective, source, null, -h, {}, null, src, &"move_slow", group,
				group.lease_ids, fresh, lid, s.INITIAL_LEASE_GENERATION, effective.duration, true)
			if fresh: battle.prepare_rule_only_event(&"on_status_applied", null, null)
		else:
			var entry: Dictionary = s._leases[request.lids[i]]
			entry.duration = definition.duration
			if mixed:
				s._schedule_expire(request.lids[i], entry, definition.duration, true)
			elif result[i]:
				entry.expire_gen = result[i]
				entry.expires_at = s._combat_time + definition.duration
	if Pressure.enabled:
		if installed:
			Pressure.count_work(&"world_handle_slow", installed)
			Pressure.count_work(&"meteor_new_slow", installed)
		if installed < result.size():
			Pressure.count_work(&"world_handle_refresh", result.size() - installed)
			Pressure.count_work(&"meteor_renew", result.size() - installed)
	return result.size()
