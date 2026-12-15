extends RefCounted


static func _execute_periodic_effects(service: BuffService, target: Object, def: BuffDefinition, entry: Dictionary) -> void:
	var damage_scale := 1.0
	if BuffService._is_enemy_target(target) and (&"debuff" in def.tags or &"curse" in def.tags):
		var enemy_type: Variant = target.get(&"clazz")
		if enemy_type != null:
			var tier := 2 if enemy_type.get(&"is_boss") == true else int(int(enemy_type.get(&"population_weight")) >= 2)
			damage_scale -= service._enemy_resistance(enemy_type, &"periodic_debuff_resist", tier)
	service._execute_effect_list(def.periodic_effects, target, def, entry, damage_scale)


static func _execute_effect_list(service: BuffService, effects: Array, target: Object, _def: BuffDefinition, entry: Dictionary, damage_scale: float = 1.0) -> void:
	if effects.is_empty() or not is_instance_valid(target):
		return
	var s_ref: Variant = entry.get("source_ref")
	var source: Object = (s_ref as WeakRef).get_ref() if s_ref is WeakRef else null
	var saved_ctx: Dictionary = entry.get("context", {})
	var payload: CombatEventPayload = saved_ctx.get("event_payload") as CombatEventPayload
	var exec_ctx: ExecutionContext = null
	const WorldPose = preload("res://System/unit_system/world_pose.gd")
	var t_pos: Vector3 = WorldPose.position_of(target) if (target is Node3D and (target as Node3D).is_inside_tree()) else Vector3.ZERO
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
	exec_ctx.source_snapshot.merge(saved_ctx, true)
	exec_ctx.source_snapshot[&"periodic_damage_scale"] = damage_scale
	for eff in effects:
		if eff is EffectDefinition:
			var rt := (eff as EffectDefinition).create_runtime(exec_ctx)
			if rt != null:
				var top := BuffService.Pressure.sample_damage_sources and BuffService.Pressure.death_depth > 0
				var start := BuffService.Pressure.death_clock() if top else 0
				rt.start(exec_ctx)
				if top:
					BuffService.Pressure.death_mark(StringName(eff.get_script().resource_path.get_file()), start)
				if rt.is_sustained():
					var max_dur: float = float(eff.get(&"duration")) if eff.get(&"duration") != null and float(eff.get(&"duration")) > 0.0 else 10.0
					service._active_sustained.append({"runtime": rt, "elapsed": 0.0, "max_duration": max_dur})
				else:
					rt.dispose()


static func _is_immune(service: BuffService, target: Object, definition: BuffDefinition) -> bool:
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


static func _resisted_control_duration(service: BuffService, definition: BuffDefinition, enemy: Object, enemy_type: Variant, tier: int) -> float:
	var id := -int(enemy.get_meta(&"_world_proxy")) if enemy.has_meta(&"_world_proxy") else enemy.get_instance_id()
	return service._control_duration_for_id(definition, id, service.control_service.is_allowed(enemy, &"CanMove"), enemy_type, tier)


static func _control_duration_for_id(service: BuffService, definition: BuffDefinition, id: int, mobile: bool, enemy_type: Variant, tier: int) -> float:
	var cap: float = BuffService.CONTROL_DURATION_CAP[tier]
	var window: float = service._hard_control_windows.get(id, -1.0)
	if mobile and (window < 0.0 or service._combat_time < window or service._combat_time >= window + BuffService.CONTROL_RESIST_WINDOW[tier]):
		window = service._combat_time + cap
		service._hard_control_windows[id] = window
	if service._combat_time >= window:
		return -1.0
	return minf(definition.duration * (1.0 - service._enemy_resistance(enemy_type, &"hard_control_resist", tier)), window - service._combat_time)


static func _resisted_enemy_buff(service: BuffService, definition: BuffDefinition, enemy_type: Variant, tier: int) -> BuffDefinition:
	if definition.group_id == &"move_slow":
		var resist := service._enemy_resistance(enemy_type, &"slow_resist", tier)
		# Preserve the authored cache's rounding when the duration changes.
		# Avoid formatting a lookup string for every same-source refresh.
		var variants: Dictionary = service._slow_by_resistance.get_or_add(definition, {})
		var key := roundi(resist * 1000.0)
		var cached := variants.get(key) as BuffDefinition
		if cached != null and cached.duration == definition.duration:
			return cached
		var ckey := "slow:%d:%d:%.4f" % [definition.get_instance_id(), key, definition.duration]
		if service._resist_def_cache.has(ckey):
			variants[key] = service._resist_def_cache[ckey]
			return variants[key]
		var effective := definition.duplicate() as BuffDefinition
		effective.modifiers = []
		for original in definition.modifiers:
			var modifier := original.duplicate() as AttributeModifierDef
			if modifier.attribute == &"move_speed" and modifier.op == CombatTypes.ModOp.MULTIPLY and modifier.value < 1.0:
				modifier.value = lerpf(modifier.value, 1.0, resist)
			effective.modifiers.append(modifier)
		variants[key] = effective
		service._slow_origin[effective] = definition
		service._resist_def_cache[ckey] = effective
		return effective
	if not definition.periodic_effects.is_empty() and (&"debuff" in definition.tags or &"curse" in definition.tags):
		var resist := service._enemy_resistance(enemy_type, &"periodic_debuff_resist", tier)
		var ckey := "per:%d:%d:%.4f" % [definition.get_instance_id(), roundi(resist * 1000.0), definition.duration]
		if service._resist_def_cache.has(ckey):
			return service._resist_def_cache[ckey] as BuffDefinition
		var effective := definition.duplicate() as BuffDefinition
		effective.duration = definition.duration * (1.0 - resist)
		service._resist_def_cache[ckey] = effective
		return effective
	return definition


static func _should_tick_lease(service: BuffService, def: BuffDefinition) -> bool:
	return (
		def.lifetime_mode == CombatTypes.LifetimeMode.TIMED
		or def.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
		or (def.period > 0.0 and not def.periodic_effects.is_empty())
	)


static func _enemy_resistance(service: BuffService, enemy_type: Object, property: StringName, tier: int) -> float:
	var configured: Variant = enemy_type.get(property) if enemy_type != null else null
	if configured != null and float(configured) >= 0.0:
		return clampf(float(configured), 0.0, 0.95)
	return BuffService.ENEMY_RESISTANCE[tier]


static func _reapply_entry_effects(service: BuffService, entry: Dictionary, target: Object, group_key: StringName, definition: BuffDefinition) -> void:
	if entry.has("ordered_token"):
		var owner: int = entry.target_id
		var group: Dictionary = service._groups[owner][group_key]
		if group.has("slows"):
			var lid: int = entry.primary_lid
			service._release_ordered(owner, group_key, group, false, lid)
			if service._claim_ordered(target, owner, definition, entry.duration, group, lid):
				service._bind_numeric_lease(group.numeric, lid, entry.source_key)
				entry.ordered_token = group.numeric
				return
			if group.has("slows"):
				service._materialize_slows(target, owner, group)
		else:
			service._release_ordered(owner, group_key, group, false)
		entry.erase("ordered_token")
	var old_attr_leases: Array = entry["attr_leases"]
	var old_ctrl_leases: Array = entry["ctrl_leases"]
	var tid: int = target.get_instance_id() if is_instance_valid(target) else 0
	var use_batch: bool = tid != 0 and (old_attr_leases.size() + definition.modifiers.size()) > 1
	var attr_started := BuffService.Pressure.expiry_begin()
	if use_batch:
		service.attribute_service.begin_batch(tid)
	for a_lease in old_attr_leases:
		service.attribute_service.release(a_lease)
	var attr_leases: Array[CombatTypes.Lease] = []
	var ctrl_leases: Array[CombatTypes.Lease] = []
	for mod in definition.modifiers:
		var a_lease := service.attribute_service.acquire_modifier(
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
		service.attribute_service.end_batch(target)
	BuffService.Pressure.expiry_end(&"attribute_recalc", attr_started)
	var ctrl_started := BuffService.Pressure.expiry_begin()
	# Acquire new control leases before releasing old ones so unchanged locks do not flicker unlocked->locked.
	for cap in definition.controls:
		var c_lease := service.control_service.acquire(target, cap)
		if c_lease.is_valid():
			ctrl_leases.append(c_lease)
	for c_lease in old_ctrl_leases:
		service.control_service.release(c_lease)
	BuffService.Pressure.expiry_end(&"control_callbacks", ctrl_started)
	entry["attr_leases"] = attr_leases
	entry["ctrl_leases"] = ctrl_leases


static func _definition_effects_differ(service: BuffService, a: BuffDefinition, b: BuffDefinition) -> bool:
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
		if ma == null or mb == null or ma.attribute != mb.attribute or ma.op != mb.op or ma.affects_base != mb.affects_base or not is_equal_approx(ma.value, mb.value):
			return true
	for i in range(a.controls.size()):
		if a.controls[i] != b.controls[i]:
			return true
	return false


static func _install_lease(service: BuffService, definition: BuffDefinition, source_token: Variant, target: Object, target_id: int,
		context: Dictionary, source_ref: WeakRef, source_key: Variant, group_key: StringName, group: Dictionary,
		lease_ids: Array, is_new_group: bool, lid: int, gen: int, duration: float, retain_handle: bool) -> CombatTypes.Lease:
	var attr_leases: Array[CombatTypes.Lease] = []
	var ctrl_leases: Array[CombatTypes.Lease] = []

	var dormant := target == null and group.has("numeric")
	var ordered := dormant or ((is_new_group or group.has("slows")) and service._claim_ordered(target, target_id, definition, duration, group, lid))
	if not ordered:
		if group.has("slows"):
			service._materialize_slows(target, target_id, group)
		if definition.modifiers.size() > 1:
			service.attribute_service.begin_batch(target_id)
		for mod in definition.modifiers:
			var a_lease := service.attribute_service.acquire_modifier(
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
			service.attribute_service.end_batch(target)
		for cap in definition.controls:
			var c_lease := service.control_service.acquire(target, cap)
			if c_lease.is_valid():
				ctrl_leases.append(c_lease)

	var cue_handles: Array = []
	var port := service._resolve_presentation_port() if service.presents_lease_cues and not definition.cues.is_empty() else null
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
		"source_ref": source_ref if source_ref != null else service._source_weakref(source_token),
		"generation": gen,
		"definition": definition,
		"context": context.duplicate(),
		"duration": duration,
		"expires_at": (service._combat_time + duration) if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED else INF,
		"expire_gen": 0,
		"periodic_gen": 0,
		"attr_leases": attr_leases,
		"ctrl_leases": ctrl_leases,
		"cue_handles": cue_handles,
		"accum_damage": 0.0,
		"is_alias": false,
		"primary_lid": lid,
	}
	if ordered:
		service._bind_numeric_lease(group.numeric, lid, source_key)
		new_entry["ordered_token"] = group.numeric
	service._leases[lid] = new_entry
	if BuffService.Pressure.proof != null:
		if dormant:
			BuffService.Pressure.proof.world_lease(lid, -target_id, source_token, definition, duration)
		else:
			BuffService.Pressure.proof.acquired(lid, new_entry)
	if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
		service._schedule_expire(lid, new_entry, duration)
	elif definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
		if BuffService.CombatRuntime.cpu_closure:
			service._lifetimes.bind(lid, new_entry.source_ref)
		elif source_ref != null and definition.stacking == CombatTypes.StackingPolicy.STACK:
			if not service._stack_sources.has(source_ref):
				service._stack_sources[source_ref] = {}
			service._stack_sources[source_ref][lid] = true
		else:
			service._source_present_lids[lid] = true
	if definition.period > 0.0 and not definition.periodic_effects.is_empty():
		if definition.lifetime_mode != CombatTypes.LifetimeMode.TIMED or definition.period <= duration + 1e-6:
			service._schedule_periodic(lid, new_entry, service._combat_time + definition.period)
	service._register_source_hook(source_token, lid, definition)
	lease_ids.append(lid)
	service._publish_observed_status(target_id, definition, group_key)
	if is_new_group and group_key == &"move_slow":
		service._publish_slow(target, true)
	if service._index_auras and definition.stacking == CombatTypes.StackingPolicy.STACK:
		service._index_single_stack(target_id, group_key, definition, group)
	if definition.stacking != CombatTypes.StackingPolicy.INDEPENDENT and definition.stacking != CombatTypes.StackingPolicy.STACK:
		group["source_map"][source_key] = lid

	if definition.status_meta_flag != &"" and is_instance_valid(target):
		if target.has_method(&"set_status_meta"):
			target.set_status_meta(definition.status_meta_flag, true)
		else:
			target.set_meta(definition.status_meta_flag, true)
	service._burn_cache.erase(target_id)
	if not dormant:
		service._publish_script_recovery(target)
		if is_new_group:
			service.buff_applied.emit(target, definition.buff_id, group_key)
		else:
			service.buff_updated.emit(target, definition.buff_id, group_key)

	var created_lease := CombatTypes.Lease.create(lid, gen, &"buff") if retain_handle else null
	if definition.stacking == CombatTypes.StackingPolicy.STACK and definition.max_stacks > 0 and lease_ids.size() >= definition.max_stacks and not definition.max_stack_effects.is_empty():
		var primary_entry: Dictionary = service._leases.get(lid, {})
		service._execute_effect_list(definition.max_stack_effects, target, definition, primary_entry)
		if definition.consume_on_max_stacks and service._groups.has(target_id) and service._groups[target_id].has(group_key):
			for g_lid in service._groups[target_id][group_key]["lease_ids"].duplicate():
				if service._leases.has(int(g_lid)):
					service._remove_lease_entry(int(g_lid))
	return created_lease


static func _add_alias(service: BuffService, target_id: int, target: Object, definition: BuffDefinition, source_token: Variant,
		source_key: Variant, new_src_ref: WeakRef, group_key: StringName, group: Dictionary,
		context: Dictionary, duration: float) -> CombatTypes.Lease:
	var lease_ids: Array = group.lease_ids
	var new_lid: int = service._alloc_lease_id()
	var new_gen: int = BuffService.INITIAL_LEASE_GENERATION
	var alias_entry := {
		"target_id": target_id,
		"group_key": group_key,
		"source_key": source_key,
		"source_ref": new_src_ref,
		"generation": new_gen,
		"definition": definition,
		"context": context.duplicate(),
		"duration": duration,
		"expires_at": (service._combat_time + duration) if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED else INF,
		"expire_gen": 0,
		"is_alias": true,
	}
	if group.has("numeric"):
		service._bind_numeric_lease(group.numeric, new_lid, source_key)
	service._leases[new_lid] = alias_entry
	if BuffService.Pressure.proof != null:
		if target == null:
			BuffService.Pressure.proof.world_lease(new_lid, -target_id, source_token, definition, duration)
		else:
			BuffService.Pressure.proof.acquired(new_lid, alias_entry)
	if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
		service._schedule_expire(new_lid, alias_entry, duration)
	elif definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
		if BuffService.CombatRuntime.cpu_closure:
			service._lifetimes.bind(new_lid, alias_entry.source_ref)
		else:
			service._source_present_lids[new_lid] = true
	service._register_source_hook(source_token, new_lid, definition)
	lease_ids.append(new_lid)
	service._publish_observed_status(target_id, definition, group_key)
	group["source_map"][source_key] = new_lid
	service._burn_cache.erase(target_id)
	if target != null:
		service._publish_script_recovery(target)
		service.buff_updated.emit(target, definition.buff_id, group_key)
	return CombatTypes.Lease.create(new_lid, new_gen, &"buff")


static func acquire(service: BuffService, definition: BuffDefinition, source_token: Variant, target: Object, context: Dictionary = {}, prepared_source: BuffService.PreparedSource = null, retain_handle := true) -> CombatTypes.Lease:
	if definition == null or not is_instance_valid(target):
		return CombatTypes.Lease.invalid(&"buff")
	if target is Node and target.is_queued_for_deletion():
		return CombatTypes.Lease.invalid(&"buff")
	if definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT and typeof(source_token) == TYPE_OBJECT and is_instance_valid(source_token) and source_token.has_method(&"is_alive"):
		if not source_token.is_alive() or source_token.is_queued_for_deletion():
			return CombatTypes.Lease.invalid(&"buff")
	var prepared_validation := (prepared_source != null and prepared_source.validated_definition == definition
		and prepared_source.validation_epoch == service._asset_validation_epoch and prepared_source.validation_owner_id == service.get_instance_id())
	if not prepared_validation:
		var definition_id := definition.get_instance_id()
		var known: WeakRef = service._validated_assets.get(definition_id)
		if known == null or known.get_ref() != definition:
			var diag := CombatCompiler.validate_buff(definition)
			if not diag.is_ok():
				push_error("Invalid BuffDefinition '%s': %s" % [String(definition.buff_id), str(diag.errors)])
				return CombatTypes.Lease.invalid(&"buff")
			service._validated_assets[definition_id] = weakref(definition)
		if prepared_source != null:
			prepared_source.validated_definition = definition
			prepared_source.validation_epoch = service._asset_validation_epoch
			prepared_source.validation_owner_id = service.get_instance_id()
	if target.has_method(&"is_alive") and not target.call(&"is_alive"):
		return CombatTypes.Lease.invalid(&"buff")
	if service._is_immune(target, definition):
		return CombatTypes.Lease.invalid(&"buff")

	var target_id: int = target.get_instance_id()
	var duration := definition.duration
	if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED and BuffService._is_enemy_target(target):
		var enemy_type: Variant = target.get(&"clazz")
		var tier := 0
		if enemy_type != null:
			tier = 2 if enemy_type.get(&"is_boss") == true else int(int(enemy_type.get(&"population_weight")) >= 2)
		if &"CanMove" in definition.controls:
			duration = service._resisted_control_duration(definition, target, enemy_type, tier)
			if duration < 0.0:
				return CombatTypes.Lease.invalid(&"buff")
		else:
			definition = service._resisted_enemy_buff(definition, enemy_type, tier)
			duration = definition.duration
	service._invalidate_hit_traits(target_id)
	service._burn_cache.erase(target_id)
	service._ensure_target_hooks(target, target_id)

	var group_key: StringName = definition.group_id if definition.group_id != &"" else definition.buff_id
	if service._expiry_display_depth > 0 and service._expiry_display_groups.has(target_id):
		service._expiry_display_groups[target_id].erase(group_key)
	var source_ref: WeakRef = null
	if prepared_source != null and source_token is Object and is_instance_valid(source_token) and prepared_source.reference.get_ref() == source_token:
		source_ref = prepared_source.reference
	var source_key: Variant = prepared_source.instance_id if source_ref != null else service._normalize_source_key(source_token)

	if service.use_timed_store:
		if service._timed.by_target.has(target_id):
			service._materialize_control(target_id)
		elif (not service._attached.has(target_id) and not service._groups.has(target_id) and source_key is int and context.is_empty()
				and service.control_service._registered_units.has(target_id)
				and BuffService.is_isolated_control(definition)):
			if source_ref == null:
				source_ref = service._source_weakref(source_token)
			return service._insert_control(target, target_id, source_key, source_ref, definition, group_key, duration, retain_handle)
	if not service._groups.has(target_id):
		service._groups[target_id] = {}
	var target_groups: Dictionary = service._groups[target_id]
	# Materialize the normal arrays before refresh, transfer or stacking.
	if BuffService._compact_stuns and target_groups.has(group_key):
		var members: Array = target_groups[group_key]["lease_ids"]
		if not members.is_empty():
			var first: Dictionary = service._leases.get(members[0], {})
			if first.has("stun_slot"):
				var restored: Array[CombatTypes.Lease] = [service._take_stun(first)]
				first["ctrl_leases"] = restored
				first["attr_leases"] = []
				first["context"] = {}
				first["cue_handles"] = []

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
			if service._leases.has(existing_lid):
				var existing: Dictionary = service._leases[existing_lid]
				var old_def: BuffDefinition = existing.get("definition") as BuffDefinition
				existing["definition"] = definition
				existing["duration"] = duration
				if not context.is_empty() or not (existing["context"] as Dictionary).is_empty():
					existing["context"] = context.duplicate()
				if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
					var new_rem := maxf(service._get_remaining(existing), duration) if definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING else duration
					service._schedule_expire(existing_lid, existing, new_rem)
				if not bool(existing.get("is_alias", false)):
					grp["definition"] = definition
					if service._definition_effects_differ(old_def, definition):
						service._reapply_entry_effects(existing, target, group_key, definition)
				elif definition.stacking == CombatTypes.StackingPolicy.REFRESH or definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING:
					var primary_lid: int = int(grp["lease_ids"][0])
					if service._leases.has(primary_lid):
						var primary: Dictionary = service._leases[primary_lid]
						if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
							var p_rem := maxf(service._get_remaining(primary), duration) if definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING else duration
							service._schedule_expire(primary_lid, primary, p_rem)
						if definition.stacking == CombatTypes.StackingPolicy.REFRESH:
							var p_old_def: BuffDefinition = primary.get("definition") as BuffDefinition
							primary["definition"] = definition
							primary["duration"] = duration
							primary["context"] = context.duplicate()
							primary["source_ref"] = existing.get("source_ref")
							if BuffService.CombatRuntime.cpu_closure and definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
								service._lifetimes.bind(primary_lid, primary.source_ref)
							grp["definition"] = definition
							if service._definition_effects_differ(p_old_def, definition):
								service._reapply_entry_effects(primary, target, group_key, definition)
				service._burn_cache.erase(target_id)
				service._publish_script_recovery(target)
				service.buff_updated.emit(target, definition.buff_id, group_key)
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
		var primary_entry: Dictionary = service._leases[primary_lid]
		if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
			var p_dur := maxf(service._get_remaining(primary_entry), duration) if definition.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING else duration
			service._schedule_expire(primary_lid, primary_entry, p_dur)
		var new_src_ref := source_ref if source_ref != null else service._source_weakref(source_token)
		if definition.stacking == CombatTypes.StackingPolicy.REFRESH:
			var p_old_def: BuffDefinition = primary_entry.get("definition") as BuffDefinition
			primary_entry["definition"] = definition
			primary_entry["duration"] = duration
			primary_entry["context"] = context.duplicate()
			primary_entry["source_ref"] = new_src_ref
			if BuffService.CombatRuntime.cpu_closure and definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
				service._lifetimes.bind(primary_lid, primary_entry.source_ref)
			group["definition"] = definition
			if service._definition_effects_differ(p_old_def, definition):
				service._reapply_entry_effects(primary_entry, target, group_key, definition)
		return service._add_alias(target_id, target, definition, source_token, source_key, new_src_ref,
				group_key, group, context, duration)

	# STACK cap check: refresh oldest stack (or all stacks if configured) instead of exceeding max_stacks
	if definition.stacking == CombatTypes.StackingPolicy.STACK and definition.refresh_all_stacks_on_apply and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
		for existing_lid in lease_ids:
			var e_id: int = int(existing_lid)
			if service._leases.has(e_id):
				var e_entry: Dictionary = service._leases[e_id]
				service._schedule_expire(e_id, e_entry, maxf(service._get_remaining(e_entry), duration))
	if definition.stacking == CombatTypes.StackingPolicy.STACK and definition.max_stacks > 0 and lease_ids.size() >= definition.max_stacks:
		if BuffService.Pressure.profile_scale_work:
			BuffService.Pressure.count("capped_stacks")
		var oldest_lid: int = int(lease_ids[0])
		for lid in lease_ids:
			var candidate_lid: int = int(lid)
			if service._leases.has(candidate_lid) and (not service._leases.has(oldest_lid) or service._get_remaining(service._leases[candidate_lid]) < service._get_remaining(service._leases[oldest_lid])):
				oldest_lid = candidate_lid
		if service._leases.has(oldest_lid) and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
			var o_entry: Dictionary = service._leases[oldest_lid]
			service._schedule_expire(oldest_lid, o_entry, maxf(service._get_remaining(o_entry), duration))
		service._burn_cache.erase(target_id)
		service.buff_updated.emit(target, definition.buff_id, group_key)
		return CombatTypes.Lease.invalid(&"buff")

	var lid: int = service._alloc_lease_id()
	var gen: int = BuffService.INITIAL_LEASE_GENERATION
	if (BuffService._compact_stuns and is_new_group and prepared_source != null and context.is_empty()
			and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED and definition.period == 0.0
			and definition.controls.size() == 1 and definition.controls[0] == &"CanMove"
			and definition.modifiers.is_empty() and definition.cues.is_empty()
			and definition.status_meta_flag == &"" and definition.max_stack_effects.is_empty()
			and definition.damage_threshold_to_detonate == 0.0):
		var slot := service._stun_controls.ids.size()
		if service._free_stuns.is_empty():
			service._stun_controls.ids.append(0)
			service._stun_controls.generations.append(0)
		else:
			slot = service._free_stuns.pop_back()
		service.control_service.acquire_movement(target, service._stun_controls, slot)
		var row := {"target_id": target_id, "group_key": group_key, "source_key": source_key,
			"source_ref": source_ref if source_ref != null else service._source_weakref(source_token),
			"generation": gen, "definition": definition, "duration": duration, "stun_slot": slot}
		service._leases[lid] = row
		if BuffService.Pressure.proof != null:
			BuffService.Pressure.proof.acquired(lid, row)
		service._schedule_expire(lid, row, duration)
		lease_ids.append(lid)
		if definition.stacking != CombatTypes.StackingPolicy.STACK and definition.stacking != CombatTypes.StackingPolicy.INDEPENDENT:
			group["source_map"][source_key] = lid
		service._burn_cache.erase(target_id)
		service._publish_script_recovery(target)
		service.buff_applied.emit(target, definition.buff_id, group_key)
		BuffService.Pressure.peak("compact_stun_slots", service._stun_controls.ids.size())
		return CombatTypes.Lease.create(lid, gen, &"buff")
	return service._install_lease(definition, source_token, target, target_id, context, source_ref, source_key,
		group_key, group, lease_ids, is_new_group, lid, gen, duration, retain_handle)


static func diagnose_impact(s: Variant, target: Object, definition: BuffDefinition, source: Object) -> void:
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
	BuffService.Pressure.count("impact_full_" + reason)
