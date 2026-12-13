class_name RuleService
extends RefCounted

signal rule_triggered(rule_id: StringName, payload: CombatEventPayload)

var _next_lease_id: int = 1
# IDs increase for the service lifetime, including across clear(). Never recycle them.
const INITIAL_LEASE_GENERATION := 1
var _entries: Dictionary = {}          # lease_id -> Dictionary
var _by_unit_event: Dictionary = {}
var _by_event: Dictionary = {}         # event_name -> Array[int]
var _listener_snapshots: Array[Array] = []
const EMPTY_LISTENERS: Array = []
var _wave_counts: Dictionary = {}      # counter_key -> int (persists across equipment re-mount)
var _hit_counts: Dictionary = {}       # counter_key -> int
var _cooldowns: Dictionary = {}        # counter_key -> float
var _custom_actions: Dictionary = {}   # lease_id -> Callable (optional test/script hook)
var presentation_port: PresentationPort = null
var _battle_context_ref: WeakRef = null
var _active_sustained: Array[Dictionary] = []  # [{runtime: EffectRuntime, elapsed: float, max_duration: float}]
var _active_rule_cues: Array[Dictionary] = []  # [{handle: Dictionary, remaining: float}]


func set_battle_context(ctx: Object) -> void:
	_battle_context_ref = weakref(ctx) if is_instance_valid(ctx) else null


func register_rule(
	definition: TriggerRuleDefinition,
	owner: Object = null,
	instance_key: String = "",
	custom_action: Callable = Callable()
) -> CombatTypes.Lease:
	if definition == null or definition.event_name == &"":
		return CombatTypes.Lease.invalid(&"rule")
	var lid: int = _next_lease_id
	_next_lease_id += 1
	var gen: int = INITIAL_LEASE_GENERATION

	var owner_id: int = owner.get_instance_id() if is_instance_valid(owner) else 0
	var resolved_key: String = instance_key
	if resolved_key.is_empty():
		resolved_key = "%s:%d:%d" % [String(definition.rule_id), owner_id, lid]

	_entries[lid] = {
		"definition": definition,
		"owner_ref": weakref(owner) if is_instance_valid(owner) else null,
		"owner_id": owner_id,
		"counter_key": resolved_key,
		"generation": gen,
	}
	if custom_action.is_valid():
		_custom_actions[lid] = custom_action
	var bucket := _by_event
	var key: Variant = definition.event_name
	if definition.scope == TriggerRuleDefinition.RuleScope.UNIT:
		bucket = _by_unit_event.get_or_add(definition.event_name, {})
		key = owner_id
	bucket.get_or_add(key, []).append(lid)
	return CombatTypes.Lease.create(lid, gen, &"rule")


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
	var def: TriggerRuleDefinition = entry["definition"]
	_entries.erase(lease.id)
	_custom_actions.erase(lease.id)
	var bucket := _by_event
	var key: Variant = def.event_name
	if def.scope == TriggerRuleDefinition.RuleScope.UNIT:
		bucket = _by_unit_event.get(def.event_name, {})
		key = entry["owner_id"]
	if bucket.has(key):
		bucket[key].erase(lease.id)
		if bucket[key].is_empty():
			bucket.erase(key)
	lease.invalidate()


func advance(delta: float) -> void:
	if delta <= 0.0:
		return
	for key in _cooldowns.keys():
		var remaining: float = float(_cooldowns[key]) - delta
		if remaining <= 0.0:
			_cooldowns.erase(key)
		else:
			_cooldowns[key] = remaining
	for i in range(_active_sustained.size() - 1, -1, -1):
		var entry: Dictionary = _active_sustained[i]
		var rt: EffectRuntime = entry.get("runtime") as EffectRuntime
		if rt == null or rt.disposed:
			_active_sustained.remove_at(i)
			continue
		entry["elapsed"] = float(entry.get("elapsed", 0.0)) + delta
		rt.advance(delta)
		if rt.disposed or float(entry["elapsed"]) >= float(entry.get("max_duration", 10.0)):
			rt.dispose()
			_active_sustained.remove_at(i)
	for i in range(_active_rule_cues.size() - 1, -1, -1):
		var cue_entry: Dictionary = _active_rule_cues[i]
		cue_entry["remaining"] = float(cue_entry.get("remaining", 0.0)) - delta
		if float(cue_entry["remaining"]) <= 0.0:
			if presentation_port != null:
				presentation_port.stop(cue_entry.get("handle", {}), &"rule_cue_timeout")
			_active_rule_cues.remove_at(i)


func reset_wave_counters() -> void:
	_wave_counts.clear()


func has_listeners(event_name: StringName, source: Object, target: Object) -> bool:
	if _by_event.has(event_name):
		return true
	var owners: Variant = _by_unit_event.get(event_name)
	return owners != null and (
		(is_instance_valid(source) and owners.has(source.get_instance_id()))
		or (is_instance_valid(target) and owners.has(target.get_instance_id()))
	)


# Only skip a dispatch when every possible listener fails its first, built-in
# predicate. Re-read live definitions so runtime edits do not stale a cache.
func observes_normal_damage(source: Object, target: Object) -> bool:
	var owners: Variant = _by_unit_event.get(&"on_damage_dealt")
	if owners != null and ((is_instance_valid(source) and owners.has(source.get_instance_id()))
			or (is_instance_valid(target) and owners.has(target.get_instance_id()))):
		return true
	var globals: Array = _by_event.get(&"on_damage_dealt", EMPTY_LISTENERS)
	for lid in globals:
		var entry: Dictionary = _entries[lid]
		var owner: WeakRef = entry.owner_ref
		if owner != null and owner.get_ref() == null:
			return true # dispatch also reclaims invalid owners
		var rule: TriggerRuleDefinition = entry.definition
		if rule.conditions.is_empty():
			return true
		var first := rule.conditions[0]
		if first == null or first.get_script() != RuleCondition or not first.bool_value:
			return true
		if first.kind != RuleCondition.Kind.IS_CRITICAL and first.kind != RuleCondition.Kind.IS_SPELL_CRITICAL:
			return true
	return false


# Only global rules with pure built-in conditions can be rejected before
# payload construction. Read live cooldowns: queued actions set them on
# execution, and may have been canceled or re-entered since the previous hit.
func all_damage_rules_cooling(source: Object, target: Object) -> bool:
	if _cooldowns.is_empty():
		return false
	var owners: Variant = _by_unit_event.get(&"on_damage_dealt")
	if owners != null and ((is_instance_valid(source) and owners.has(source.get_instance_id()))
			or (is_instance_valid(target) and owners.has(target.get_instance_id()))):
		return false
	var globals: Array = _by_event.get(&"on_damage_dealt", EMPTY_LISTENERS)
	for lid in globals:
		var entry: Dictionary = _entries[lid]
		var owner: WeakRef = entry.owner_ref
		if owner != null and owner.get_ref() == null:
			return false
		var rule: TriggerRuleDefinition = entry.definition
		if (rule.get_script() != TriggerRuleDefinition or rule.scope != TriggerRuleDefinition.RuleScope.GLOBAL
				or rule.cooldown_per_target or rule.cooldown <= 0.0
				or float(_cooldowns.get(entry.counter_key, 0.0)) <= 0.0):
			return false
		for condition in rule.conditions:
			if condition != null and (condition.get_script() != RuleCondition or (
					condition.kind != RuleCondition.Kind.IS_CRITICAL and condition.kind != RuleCondition.Kind.IS_SPELL_CRITICAL)):
				return false
	return not globals.is_empty()


func dispatch(payload: CombatEventPayload, trigger_queue) -> int:
	if payload == null:
		return 0
	var is_secondary: bool = bool(payload.meta.get("is_secondary", false))
	if payload.damage_ctx != null and payload.damage_ctx.is_secondary:
		is_secondary = true

	var global_lids: Array = _by_event.get(payload.event_name, EMPTY_LISTENERS)
	var by_owner: Variant = _by_unit_event.get(payload.event_name)
	var source := payload.source
	var target := payload.target
	var source_lids: Array = by_owner.get(source.get_instance_id(), EMPTY_LISTENERS) if by_owner != null and is_instance_valid(source) else EMPTY_LISTENERS
	var target_lids: Array = by_owner.get(target.get_instance_id(), EMPTY_LISTENERS) if by_owner != null and is_instance_valid(target) and target != source else EMPTY_LISTENERS
	if global_lids.is_empty() and source_lids.is_empty() and target_lids.is_empty():
		return 0

	var enqueued: int = 0
	# Snapshot before evaluating conditions or executing rules, which may change subscriptions.
	var lids: Array = [] if _listener_snapshots.is_empty() else _listener_snapshots.pop_back()
	var listener_count := global_lids.size() + source_lids.size() + target_lids.size()
	if lids.size() < listener_count:
		lids.resize(listener_count)
	_merge_listener_ids(global_lids, source_lids, target_lids, lids)
	var dead_lids: Array[int] = []
	for i in listener_count:
		var lid: int = lids[i]
		if not _entries.has(lid):
			continue
		var entry: Dictionary = _entries[lid]
		var def: TriggerRuleDefinition = entry["definition"]
		if def.ignore_secondary_events and is_secondary:
			continue

		var owner: Object = null
		if entry["owner_ref"] is WeakRef:
			owner = (entry["owner_ref"] as WeakRef).get_ref()
			if not is_instance_valid(owner):
				dead_lids.append(lid)
				continue

		if not _matches_scope(def, owner, payload):
			continue
		if not _evaluate_conditions(def, payload, owner):
			continue

		var ckey: String = String(entry["counter_key"])
		if def.cooldown_per_target and is_instance_valid(payload.target):
			ckey += ":%d" % payload.target.get_instance_id()
		if def.cooldown > 0.0 and float(_cooldowns.get(ckey, 0.0)) > 0.0:
			continue
		if def.max_triggers_per_wave > 0 and int(_wave_counts.get(ckey, 0)) >= def.max_triggers_per_wave:
			continue
		if def.every_n_events > 0:
			var next_hit: int = int(_hit_counts.get(ckey, 0)) + 1
			_hit_counts[ckey] = next_hit
			if next_hit % def.every_n_events != 0:
				continue

		var root_id: String = payload.root_id if not payload.root_id.is_empty() else "%s:%d" % [String(payload.event_name), lid]
		var subscription: StringName = def.merge_group if def.merge_group != &"" else StringName("%s#%d" % [String(def.rule_id) if def.rule_id != &"" else "rule", lid])
		var next_depth: int = payload.depth + 1

		var action := Callable(self, &"_execute_entry").bind(lid, ckey, payload)
		if trigger_queue != null:
			if trigger_queue.enqueue(root_id, subscription, next_depth, action):
				enqueued += 1
		else:
			action.call()
			enqueued += 1

	for dead_lid in dead_lids:
		if _entries.has(dead_lid):
			var dead_entry: Dictionary = _entries[dead_lid]
			release(CombatTypes.Lease.create(dead_lid, int(dead_entry["generation"]), &"rule"))
	_listener_snapshots.append(lids)
	return enqueued


func _merge_listener_ids(global_lids: Array, source_lids: Array, target_lids: Array, lids: Array) -> void:
	if global_lids.is_empty() and source_lids.is_empty():
		for i in target_lids.size():
			lids[i] = target_lids[i]
		return
	if global_lids.is_empty() and target_lids.is_empty():
		for i in source_lids.size():
			lids[i] = source_lids[i]
		return
	if source_lids.is_empty() and target_lids.is_empty():
		for i in global_lids.size():
			lids[i] = global_lids[i]
		return
	var global_index := 0
	var source_index := 0
	var target_index := 0
	var write := 0
	while global_index < global_lids.size() or source_index < source_lids.size() or target_index < target_lids.size():
		var global_id: int = global_lids[global_index] if global_index < global_lids.size() else 0
		var source_id: int = source_lids[source_index] if source_index < source_lids.size() else 0
		var target_id: int = target_lids[target_index] if target_index < target_lids.size() else 0
		if global_id != 0 and (source_id == 0 or global_id < source_id) and (target_id == 0 or global_id < target_id):
			lids[write] = global_id
			global_index += 1
		elif source_id != 0 and (target_id == 0 or source_id < target_id):
			lids[write] = source_id
			source_index += 1
		else:
			lids[write] = target_id
			target_index += 1
		write += 1


func _matches_scope(def: TriggerRuleDefinition, owner: Object, payload: CombatEventPayload) -> bool:
	match def.scope:
		TriggerRuleDefinition.RuleScope.GLOBAL:
			return true
		TriggerRuleDefinition.RuleScope.UNIT:
			if not is_instance_valid(owner):
				return false
			match int(def.match_owner_role):
				1:
					return payload.source == owner
				2:
					return payload.target == owner
				_:
					return payload.source == owner or payload.target == owner
		TriggerRuleDefinition.RuleScope.TOWER_TYPE:
			if def.tower_type_filter == &"":
				return is_instance_valid(payload.source)
			if not is_instance_valid(payload.source):
				return false
			var clazz: Variant = payload.source.get(&"clazz")
			if clazz == null:
				return false
			return StringName(str(clazz.get(&"clz_name"))) == def.tower_type_filter
	return false


func _evaluate_conditions(def: TriggerRuleDefinition, payload: CombatEventPayload, owner: Object) -> bool:
	for cond in def.conditions:
		if cond != null and not cond.evaluate(payload, owner):
			return false
	return true


func _execute_entry(lid: int, ckey: String, payload: CombatEventPayload) -> void:
	if not _entries.has(lid):
		return
	var entry: Dictionary = _entries[lid]
	var def: TriggerRuleDefinition = entry["definition"]
	var owner_ref: WeakRef = entry["owner_ref"]
	var owner: Object = owner_ref.get_ref() if owner_ref != null else null
	if (owner_ref != null or def.scope == TriggerRuleDefinition.RuleScope.UNIT) and not is_instance_valid(owner):
		return
	if owner is BaseUnit and (not owner.is_alive() or owner.is_queued_for_deletion()):
		return
	# Several events can enqueue before the first one consumes its allowance.
	if def.cooldown > 0.0 and float(_cooldowns.get(ckey, 0.0)) > 0.0:
		return
	if def.max_triggers_per_wave > 0 and int(_wave_counts.get(ckey, 0)) >= def.max_triggers_per_wave:
		return
	if def.cooldown > 0.0:
		_cooldowns[ckey] = def.cooldown
	if def.max_triggers_per_wave > 0:
		_wave_counts[ckey] = int(_wave_counts.get(ckey, 0)) + 1

	var exec_source: Object = owner if is_instance_valid(owner) else payload.source
	var exec_target: Object = payload.target
	var exec_ctx: ExecutionContext = null
	if not def.effects.is_empty() or not def.cues.is_empty():
		exec_ctx = ExecutionContext.from_event_payload(payload, exec_source, exec_target)
		var bctx: Object = _battle_context_ref.get_ref() if _battle_context_ref != null else null
		if is_instance_valid(bctx):
			exec_ctx.params[&"battle_context"] = bctx

	if not def.cues.is_empty() and presentation_port != null:
		for cue in def.cues:
			if cue is PresentationDefinition:
				var c := cue as PresentationDefinition
				var h := presentation_port.emit(c, exec_ctx)
				if not h.is_empty():
					var default_dur: float = 1.2 if c.end_mode == CombatTypes.CueEndMode.ON_STOP else 0.25
					var dur: float = float(c.bindings.get(&"duration", default_dur))
					_active_rule_cues.append({"handle": h, "remaining": maxf(0.05, dur)})

	if not def.effects.is_empty():
		for eff in def.effects:
			if eff is EffectDefinition:
				var rt := (eff as EffectDefinition).create_runtime(exec_ctx)
				if rt != null:
					rt.start(exec_ctx)
					if rt.has_method(&"is_sustained") and bool(rt.call(&"is_sustained")):
						var max_dur: float = float(eff.get(&"duration")) if eff.get(&"duration") != null and float(eff.get(&"duration")) > 0.0 else 10.0
						_active_sustained.append({"runtime": rt, "elapsed": 0.0, "max_duration": max_dur})
					else:
						rt.dispose()

	if _custom_actions.has(lid):
		var cb: Callable = _custom_actions[lid]
		if cb.is_valid():
			cb.call(payload)

	rule_triggered.emit(def.rule_id, payload)


func clear() -> void:
	for cue_entry in _active_rule_cues:
		if presentation_port != null:
			presentation_port.stop(cue_entry.get("handle", {}), &"rule_clear")
	_active_rule_cues.clear()
	for entry in _active_sustained:
		var rt: EffectRuntime = entry.get("runtime") as EffectRuntime
		if rt != null and not rt.disposed:
			rt.dispose()
	_active_sustained.clear()
	_entries.clear()
	_by_event.clear()
	_by_unit_event.clear()
	_wave_counts.clear()
	_hit_counts.clear()
	_cooldowns.clear()
	_custom_actions.clear()
