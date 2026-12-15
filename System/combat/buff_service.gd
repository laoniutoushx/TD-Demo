class_name BuffService
extends RefCounted
const CombatCoverage = preload("res://System/combat/combat_coverage.gd")
const BuffScriptRuntime = preload("res://System/combat/buff_script_runtime.gd")
const BuffProxyBridge = preload("res://System/combat/buff_proxy_bridge.gd")
const BuffEventDispatcher = preload("res://System/combat/buff_event_dispatcher.gd")
const BuffPresentation = preload("res://System/combat/buff_presentation.gd")

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const CpuDetail = preload("res://System/combat/cpu_detail.gd")
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
const ENEMY_RESISTANCE := [0.10, 0.25, 0.45]
const CONTROL_DURATION_CAP := [2.5, 2.0, 1.5]
const CONTROL_RESIST_WINDOW := [0.8, 1.0, 1.2]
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
# IDs increase for the service lifetime, including across clear(). Never recycle them.
const INITIAL_LEASE_GENERATION := 1
var _leases: Dictionary = {}            # lease_id -> {target_id, group_key, source_key, generation, attr_leases, ctrl_leases, remaining, period_accum, definition, context}
var use_shared_expiry_display := "--no-expiry-shared-display" not in OS.get_cmdline_user_args()
var _expiry_display_depth := 0
var _expiry_display_groups: Dictionary = {}
const HIT_HITCH := 1
const HIT_MANA_SHIELD := 2
const HIT_DETONATE := 4
var _hit_traits: Dictionary = {}
var hit_traits_revision := 0
static var _track_hit_traits_revision := CombatRuntime.has(&"reuse-hit-traits") or CombatRuntime.has(&"batch-simple-hits")
static var _compact_stuns := "--compact-stuns" in OS.get_cmdline_user_args()
var _stun_controls := ControlService.MovementLocks.new()
var _free_stuns: Array[int] = []
const TimedStore = preload("res://System/combat/timed_control_store.gd")
var _timed := TimedStore.new()
var use_timed_store := CombatRuntime.has(&"timed-control-store")


## A passive aura belongs to the generation, never to a transient view.
## The emitter owns its canonical lease. Script views borrow group metadata in
## insertion order so a later slow, dispel or death sees exactly the old order.
var _aura_world: Variant
var _aura_catalog: Variant
var _aura_battle: WeakRef
var _aura_pool: Node
var _aura_layers: Dictionary = {}
var _passive: Dictionary = {} # generation -> ordered passive groups
var _attached: Dictionary[int, int] = {} # proxy ID -> generation
var _views: Dictionary[int, int] = {} # generation -> proxy ID
var _aura_scan_serial := 0
var _quiet_view_scan := 0
var _quiet_cap_scan := 0
var _quiet_cap_spec := 0
var _quiet_apply_scan := 0
var _leaving_handles := PackedInt64Array()
var _ordered_target := PackedInt64Array([0])


## One primary claim per REFRESH group. Aliases retain their distinct
## ordered timeline IDs, including when the original caster disappears.
## First application on a dormant unit. Preserve the lease sequence, source,
## global expiry order and status event serial without creating a Node.
## Refresh, aliases and observers enter the regular acquisition path.
func enter_zone_run(roster: Object, epoch: int, members: Array, cursor: int, definition: BuffDefinition,
		source: Object, snapshot: Dictionary, occupants: Dictionary, admitted: Array) -> int:
	admitted.clear()
	if (_aura_catalog == null or not is_instance_valid(source)
			or definition.group_id not in [&"doom_mark", &"chrono_slow", &"faerie_fire", &"weak_curse"]):
		return cursor
	var spec: int = _aura_catalog.ordered_id(definition)
	if not spec or _aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed") or (
			_aura_observable(buff_applied, &"_on_service_buff_applied")):
		return cursor
	var battle: Variant = _aura_battle.get_ref()
	if battle == null or (battle.accepting_events and (not battle.use_rule_event_shortcut
			or battle.rules.has_listeners(&"on_status_applied", null, null))):
		return cursor
	var src := source.get_instance_id()
	var end: int = _aura_world.enter_ordered_zone(roster, epoch, members, cursor, src, spec, definition.duration, admitted)
	if end <= cursor:
		return cursor
	var key := definition.group_id
	for i in range(0, admitted.size(), 2):
		var h: int = admitted[i]
		var token: int = admitted[i + 1]
		if not token:
			break
		var ids := []
		var group := {"lease_ids": ids, "stacking": definition.stacking, "definition": definition, "source_map": {}}
		var lid := _alloc_lease_id()
		_record_ordered(h, spec, definition, group, lid, token)
		if not _groups.has(-h):
			_groups[-h] = {}
		_groups[-h][key] = group
		occupants[-h] = _install_lease(definition, source, null, -h, snapshot, null, src,
				key, group, ids, true, lid, INITIAL_LEASE_GENERATION, definition.duration, true)
		battle.prepare_rule_only_event(&"on_status_applied", null, null)
	return end


func _claim_ordered(target: Object, tid: int, definition: BuffDefinition, duration: float, group: Dictionary, lid: int) -> bool:
	if not _attached.has(tid) or _aura_catalog == null:
		return false
	var spec: int = _aura_catalog.ordered_id(definition, _slow_origin.get(definition))
	if not spec or _aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed"):
		return false
	var h: int = _attached[tid]
	var active: Dictionary = attribute_service._target_attr_leases.get(tid, {})
	for mod in definition.modifiers:
		if active.has(mod.attribute) or mod.affects_base:
			return false
	if not definition.controls.is_empty():
		if control_service.control_changed.has_connections() or control_service._target_caps.has(tid):
			return false
		if target.clazz != null and &"splitter" in target.clazz.affixes:
			return false
	if not _submit_ordered(h, spec, definition, duration, group, lid):
		return false
	_link_passive(target, tid, group)
	target.refresh_from_world(target.runtime.unit_level)
	return true


func _submit_ordered(h: int, spec: int, definition: BuffDefinition, duration: float, group: Dictionary, lid: int) -> bool:
	_ordered_target[0] = h
	var tokens: PackedInt64Array = _aura_world.submit_buff_batch(_ordered_target, lid, spec, duration, true)
	if tokens.is_empty() or not tokens[0]:
		return false
	_record_ordered(h, spec, definition, group, lid, tokens[0])
	return true


func _bind_numeric_lease(token: int, lid: int, source: Variant) -> void:
	if not _aura_world.bind_ordered_lease(token, lid, source if source is int else 0):
		push_error("Stale numeric Buff lease %d" % lid)


func _record_ordered(h: int, spec: int, definition: BuffDefinition, group: Dictionary, lid: int, token: int) -> void:
	if not definition.controls.is_empty():
		group["control_bits"] = int(_aura_catalog.buff_rows[(spec - 1) * _aura_catalog.BUFF_STRIDE + 6])
	group["numeric"] = token
	if definition.group_id == &"move_slow":
		if not group.has("slows"):
			group["slows"] = {}
		group.slows[lid] = [token, definition]
	group["owner_handle"] = h
	if not _passive.has(h):
		_passive[h] = {}
	_passive[h][definition.group_id] = group
	if not _aura_layers.has(definition):
		var modifiers := {}
		for mod in definition.modifiers:
			if not modifiers.has(mod.attribute):
				modifiers[mod.attribute] = []
			modifiers[mod.attribute].append({"op": mod.op, "value": mod.value, "group_id": definition.group_id})
		_aura_layers[definition] = modifiers


func _restore_layer(tid: int, h: int, attr: StringName) -> void:
	BuffProxyBridge._restore_layer(self, tid, h, attr)


func _release_ordered(tid: int, key: StringName, group: Dictionary, expired: bool, lid := 0) -> void:
	var h: int = group.owner_handle
	if group.has("slows"):
		if not group.slows.has(lid):
			return
		_aura_world.release_ordered_buff(group.slows[lid][0], expired)
		group.slows.erase(lid)
		if not group.slows.is_empty():
			_restore_layer(tid, h, &"move_speed")
			var view := _get_target(tid)
			if is_instance_valid(view) and view.is_alive():
				# A script modifier may have joined after the native slow.
				# The native winner alone does not include that layer.
				if attribute_service._target_attr_leases.get(tid, {}).has(&"move_speed"):
					attribute_service.recalculate(view, &"move_speed")
				view.refresh_from_world(view.runtime.unit_level)
			return
		group.erase("slows")
	else:
		_aura_world.release_ordered_buff(group.numeric, expired)
	if group.has("control_bits"):
		control_service.world_controls.erase(tid)
		group.erase("control_bits")
	group.erase("numeric")
	_passive[h].erase(key)
	if _passive[h].is_empty():
		_passive.erase(h)
	var target := _get_target(tid)
	if not is_instance_valid(target):
		return
	for mod in group.definition.modifiers:
		_restore_layer(tid, h, mod.attribute)
		attribute_service.recalculate(target, mod.attribute)
	if target.is_alive():
		target.refresh_from_world(target.runtime.unit_level)


func bind_handle_auras(battle: Object, pool: Node) -> void:
	_aura_world = battle.world
	_aura_catalog = battle.combat_specs
	_aura_battle = weakref(battle)
	_aura_pool = pool


# Avoid loading the UI and its autoload dependencies when the service is
# used by standalone headless contracts before SceneTree initialization.
static var _slot_listener: Script
static var _status_listener: Script
static var _bar_listener: Script


func _aura_observable(event: Signal, method: StringName) -> bool:
	if _slot_listener == null:
		_slot_listener = load("res://Components/slot_indicator/unit_slot_indicator.gd")
		_status_listener = load("res://System/buff_system/BuffSystem.gd")
		_bar_listener = load("res://Components/action_bar/action_bar.gd").BuffBarComponent
	for connection in event.get_connections():
		var cb: Callable = connection.callable
		var owner := cb.get_object()
		if connection.flags != 0 or not is_instance_valid(owner) or cb != Callable(owner, method):
			return true
		# Only inactive selection widgets and the built-in no-cue relay
		# have no observable work for an unborrowed, unselected unit.
		if method == &"_on_attribute_changed":
			if owner.get_script() != _slot_listener:
				return true
		elif owner.get_script() != _status_listener and owner.get_script() != _bar_listener:
			return true
	return false


func _link_passive(target: Object, tid: int, group: Dictionary) -> void:
	BuffProxyBridge._link_passive(self, target, tid, group)


func attach_proxy(unit: Object, handle: int) -> void:
	BuffProxyBridge.attach_proxy(self, unit, handle)


func _unlink_proxy(tid: int) -> void:
	BuffProxyBridge._unlink_proxy(self, tid)


func _passive_only(tid: int) -> bool:
	return BuffProxyBridge._passive_only(self, tid)


## A scan token lives only on an emitter's stack. Never reuse listener
## checks across scans, actor calls, nested emitters or visible proxies.
func begin_handle_aura_scan() -> int:
	_aura_scan_serial += 1
	return _aura_scan_serial


## Only the synchronous caller of an unobserved cap may continue in C++.
## A nested scan, including one entered by buff_updated, revokes the token.
func quiet_cap_spec(scan: int) -> int:
	return _quiet_cap_spec if scan and scan == _aura_scan_serial and scan == _quiet_cap_scan else 0


func enter_handle_aura(h: int, def: BuffDefinition, source: RefCounted, _context: Dictionary, scan := 0, owner := 0) -> int:
	if _aura_catalog == null or not _aura_world.is_node_free(h):
		return -1
	var spec: int = _aura_catalog.buff_id(def)
	if spec == 0 or not def.cues.is_empty() or not def.max_stack_effects.is_empty() or def.status_meta_flag != &"":
		return -1
	var key := def.group_id
	var tid: int = _views.get(h, 0)
	var target: Variant = instance_from_id(tid) if tid else null
	if tid and (not is_instance_valid(target) or not target.immune_tags.is_empty() or _timed.by_target.has(tid)):
		return -1
	if (_passive.has(h) and _passive[h].has(key)) or (tid and _groups.has(tid) and _groups[tid].has(key)):
		if tid:
			_invalidate_hit_traits(tid)
			_burn_cache.erase(tid)
			if (scan and scan == _aura_scan_serial and scan == _quiet_cap_scan
					and _attached.get(tid) == h and _passive.has(h) and _passive[h].has(key)
					and not attribute_service._target_attr_leases.has(tid)
					and target.get_meta(&"_world_proxy", 0) == h and not target.is_queued_for_deletion()
					and _aura_world.impact_view_clear(h, target.world_session, tid)
					and (scan == _quiet_view_scan or _quiet_updates())):
				_quiet_view_scan = scan
				if CpuDetail.active: Pressure.count("aura_quiet_view_caps")
			else:
				_quiet_apply_scan = 0
				_quiet_cap_scan = 0
				_aura_scan_serial += 1
				if CpuDetail.active: Pressure.count("aura_observed_view_caps")
				buff_updated.emit(target, def.buff_id, key)
		elif not scan or scan != _quiet_cap_scan or scan != _aura_scan_serial:
			if Pressure.profile_scale_work:
				Pressure.count("world_aura_cap_probes")
			if _aura_observable(buff_updated, &"_on_service_buff_updated"):
				return -1
			_quiet_cap_scan = scan
		if not tid:
			_quiet_cap_spec = spec
		if Pressure.profile_scale_work:
			Pressure.count("world_aura_capped")
		return 0
	if tid:
		_quiet_apply_scan = 0
		_aura_scan_serial += 1
	# A lease interrupts the cap span. A series of unobserved additions
	# can still share its own apply checks until a script boundary.
	_quiet_cap_scan = 0
	if not _aura_layers.has(def):
		var layers := {}
		for mod in def.modifiers:
			if not layers.has(mod.attribute):
				layers[mod.attribute] = []
			layers[mod.attribute].append({"op": mod.op, "value": mod.value, "group_id": key})
		_aura_layers[def] = layers
	# A preceding script modifier must stay first in its arithmetic layer.
	if tid and attribute_service._target_attr_leases.has(tid):
		for attr in _aura_layers[def]:
			if attribute_service._target_attr_leases[tid].has(attr):
				return -1
	var battle: Variant = _aura_battle.get_ref()
	if battle == null:
		return -1
	if not scan or scan != _quiet_apply_scan or scan != _aura_scan_serial:
		if Pressure.profile_scale_work:
			Pressure.count("world_aura_apply_probes")
		if (_aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed")
				or _aura_observable(buff_applied, &"_on_service_buff_applied")):
			return -1
		if not tid and battle.accepting_events and (not battle.use_rule_event_shortcut
				or battle.rules.has_listeners(&"on_status_applied", null, null)):
			return -1
		if not tid:
			_quiet_apply_scan = scan
	if not _aura_world.enter_handle_aura(h, spec, owner):
		return -1
	var lid := _record_projection(h, spec, def, source)
	var group: Dictionary = _passive[h][key]
	if tid:
		_invalidate_hit_traits(tid)
		_burn_cache.erase(tid)
		_link_passive(target, tid, group)
		target.refresh_from_world(target.runtime.unit_level)
		buff_applied.emit(target, def.buff_id, key)
	else:
		# The built-in BuffSystem relay reserves one event serial even
		# when no rule consumes this status. Preserve that gap.
		battle.prepare_rule_only_event(&"on_status_applied", null, null)
	return lid


func _record_projection(h: int, spec: int, def: BuffDefinition, source: RefCounted) -> int:
	var key := def.group_id
	var lid := _alloc_lease_id()
	var group := {"lease_ids": [lid], "stacking": def.stacking, "definition": def, "source_map": {}}
	if not _passive.has(h):
		_passive[h] = {}
	_passive[h][key] = group
	_leases[lid] = {"handle": h, "spec": spec, "definition": def, "group_key": key,
		"source_key": source.get_instance_id(), "generation": INITIAL_LEASE_GENERATION}
	if Pressure.proof != null:
		Pressure.proof.world_lease(lid, h, source, def, def.duration)
	if Pressure.profile_scale_work:
		Pressure.count("world_aura_leases")
	return lid


# An actor, borrowed view or nested listener invalidates these scan tokens.
func can_project_zone(scan: int, def: BuffDefinition, initial := false) -> bool:
	if not scan or scan != _aura_scan_serial or not _aura_layers.has(def):
		return false
	if initial and (_aura_catalog == null or not _aura_catalog.buff_id(def) or not def.cues.is_empty()
			or not def.max_stack_effects.is_empty() or def.status_meta_flag != &""):
		return false
	if not initial and scan != _quiet_cap_scan and scan != _quiet_apply_scan:
		return false
	var battle: Variant = _aura_battle.get_ref()
	if battle == null or not battle.accepting_events:
		return false
	if scan != _quiet_apply_scan:
		if initial and Pressure.profile_scale_work: Pressure.count("world_aura_apply_probes")
		if (_aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed")
				or _aura_observable(buff_applied, &"_on_service_buff_applied")
				or not battle.use_rule_event_shortcut or battle.rules.has_listeners(&"on_status_applied", null, null)):
			return false
		_quiet_apply_scan = scan
	if initial and Pressure.profile_scale_work: Pressure.count("world_aura_cap_probes")
	if scan != _quiet_cap_scan and _aura_observable(buff_updated, &"_on_service_buff_updated"):
		return false
	_quiet_cap_scan = scan
	return true


func project_zone(handles: Array, owned: Dictionary, spec: int, def: BuffDefinition, source: RefCounted) -> void:
	var battle: Variant = _aura_battle.get_ref()
	var lid := _next_lease_id
	_next_lease_id += handles.size()
	var key := def.group_id
	var source_key := source.get_instance_id()
	for h: int in handles:
		owned[-h] = lid
		_passive.get_or_add(h, {})[key] = {"lease_ids": [lid], "stacking": def.stacking,
			"definition": def, "source_map": {}}
		_leases[lid] = {"handle": h, "spec": spec, "definition": def, "group_key": key,
			"source_key": source_key, "generation": INITIAL_LEASE_GENERATION}
		if Pressure.proof != null:
			Pressure.proof.world_lease(lid, h, source, def, def.duration)
		lid += 1
	battle.reserve_zone_events(handles.size())
	if Pressure.profile_scale_work:
		Pressure.count_work(&"world_aura_leases", handles.size())
	if CpuDetail.active:
		Pressure.count("aura_projection_runs")
		Pressure.count_work(&"aura_projection_rows", handles.size())


## The first entry proves there are no external observers. Revoke on
## reentry or any script view. Proofs record each admitted lease. Never allocate a second
## timed lease for an aura which already owns a projected column.
func submit_mixed_buff_batch(scan: int, owner: int, spec: int, epoch: int, members: Array, cursor: int,
		low: float, high: float, admitted: Array, owned: Dictionary, def: BuffDefinition, source: RefCounted) -> int:
	admitted.clear()
	if not owner or not scan or scan != _aura_scan_serial or cursor >= members.size():
		return cursor
	var battle: Variant = _aura_battle.get_ref()
	if battle == null or not battle.accepting_events:
		return cursor
	if scan != _quiet_apply_scan:
		# A cap proves only update safety. Independently validate additions.
		if (scan != _quiet_cap_scan or _quiet_cap_spec != spec or not _aura_layers.has(def)
				or _aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed")
				or _aura_observable(buff_applied, &"_on_service_buff_applied")
				or not battle.use_rule_event_shortcut or battle.rules.has_listeners(&"on_status_applied", null, null)):
			if Pressure.profile_scale_work:
				Pressure.count("aura_stop_observer_or_scan")
			return cursor
		_quiet_apply_scan = scan
	var end: int
	if _aura_world.has_method(&"submit_mixed_buff_span"):
		var quiet_caps := scan == _quiet_cap_scan or not _aura_observable(buff_updated, &"_on_service_buff_updated")
		if quiet_caps:
			_quiet_cap_scan = scan
			_quiet_cap_spec = spec
		end = _aura_world.submit_mixed_buff_span(owner, spec, epoch, members, cursor, low, high, admitted, quiet_caps)
	else:
		end = _aura_world.submit_mixed_buff_batch(owner, spec, epoch, members, cursor, low, high, admitted)
	if Pressure.profile_scale_work and end < members.size():
		if not members[end] is int:
			Pressure.count("aura_stop_actor")
		elif _views.has(members[end]):
			Pressure.count("aura_stop_view")
		elif not admitted.is_empty() and admitted.back() is int and admitted.back() < 0:
			Pressure.count("aura_stop_membership")
		else:
			Pressure.count("aura_stop_cap_or_epoch")
	var caps := 0
	for h: int in admitted:
		if h < 0:
			break
		if h == 0:
			caps += 1
			continue
		owned[-h] = _record_projection(h, spec, def, source)
		battle.prepare_rule_only_event(&"on_status_applied", null, null)
	if caps and Pressure.profile_scale_work:
		Pressure.count_work(&"world_aura_capped", caps)
		Pressure.count_work(&"world_aura_capped_in_span", caps)
	return end


## Retire only a contiguous run of numeric leases with no observable work.
## The two dictionaries stay in their owning script layer. Commit native
## columns before the caller can touch a facade, listener or later actor.
func release_quiet_handle_auras(keys: Array, cursor: int, owned: Dictionary) -> int:
	if Pressure.proof != null or _aura_world == null:
		# The caller advances by the number consumed, not an absolute index.
		return 0
	var first := cursor
	var count := 0
	var spec := 0
	while cursor < keys.size():
		var key: int = keys[cursor]
		if key >= 0 or not owned.has(key):
			break
		var h := -key
		var lid: int = owned[key]
		var entry: Variant = _leases.get(lid)
		if entry == null:
			# A dispel or death already released this exact lease.
			owned.erase(key)
			cursor += 1
			continue
		if _views.has(h) or entry.handle != h:
			break
		if count == 0:
			if Pressure.profile_scale_work:
				Pressure.count("world_aura_release_probes")
			if (_aura_observable(buff_removed, &"_on_service_buff_removed")
					or _aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed")):
				break
			spec = entry.spec
		elif entry.spec != spec:
			break
		if count == _leaving_handles.size():
			_leaving_handles.resize(maxi(32, count * 2))
		_leaving_handles[count] = h
		count += 1
		owned.erase(key)
		_leases.erase(lid)
		var groups: Dictionary = _passive[h]
		groups.erase(entry.group_key)
		if groups.is_empty():
			_passive.erase(h)
		cursor += 1
	if count:
		_aura_world.leave_handle_aura_batch(_leaving_handles, count, spec)
		if Pressure.profile_scale_work:
			Pressure.count_work(&"world_aura_batch_releases", count)
	return cursor - first


func release_handle_aura(lid: int) -> void:
	var entry: Variant = _leases.get(lid)
	if entry == null or not entry.has("handle"):
		return
	var h: int = entry.handle
	var key: StringName = entry.group_key
	var def: BuffDefinition = entry.definition
	var tid: int = _views.get(h, 0)
	var target: Variant = instance_from_id(tid) if tid else null
	if not tid and is_instance_valid(_aura_pool) and (_aura_observable(buff_removed, &"_on_service_buff_removed")
			or _aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed")):
		target = _aura_pool.borrow(h, &"aura_leave")
		if is_instance_valid(target):
			tid = target.get_instance_id()
	if not _leases.erase(lid):
		return
	if Pressure.proof != null:
		Pressure.proof.removed(lid)
	_passive[h].erase(key)
	if _passive[h].is_empty():
		_passive.erase(h)
	# A live script modifier may share the health layer. Restore the
	# pre-removal HP before AttributeService commits the combined limit
	# and rescales from the old, visible max. Do not scale the wound twice.
	var keep_hp: bool = tid != 0 and is_instance_valid(target) and _aura_layers[def].has(&"max_health")
	var old_hp: float = target.health if keep_hp else 0.0
	_aura_world.leave_handle_aura(h, entry.spec)
	if not tid or not is_instance_valid(target):
		return
	if keep_hp:
		_aura_world.set_health(h, old_hp)
	_invalidate_hit_traits(tid)
	_burn_cache.erase(tid)
	for attr in _aura_layers[def]:
		_restore_layer(tid, h, attr)
	# Like AttributeService.end_batch, remove every modifier first. A
	# listener may inspect the other columns before buff_removed fires.
	for attr in _aura_layers[def]:
		if (keep_hp or not target.is_alive() or attribute_service.attribute_changed.has_connections()
				or attribute_service._has_active_attribute_modifier(tid, attr)):
			attribute_service.recalculate(target, attr)
	# After logical death the row no longer receives writes. Refreshing the
	# whole view would undo an earlier speed/HP release before a split.
	if target.is_alive():
		target.refresh_from_world(target.runtime.unit_level)
	if _groups.has(tid):
		_groups[tid].erase(key)
		if _groups[tid].is_empty():
			_groups.erase(tid)
	buff_removed.emit(target, def.buff_id, key)


func active_lease_count() -> int:
	return _leases.size() + _timed.by_lease.size()


## Compatibility facades remain stable for the lifetime of their script
## leases, including immutable source-presence and compact timed controls.
func has_target_leases(unit_id: int) -> bool:
	return _groups.has(unit_id) or _timed.by_target.has(unit_id)


func has_source_leases(unit_id: int) -> bool:
	return _source_leases.has(unit_id)


func has_script_state(unit_id: int) -> bool:
	return BuffProxyBridge.has_script_state(self, unit_id)


## Boundary-only diagnostics. Deduplicate groups by owner so one emitter
## with many targets does not look like many retained adapters.
func proxy_hold_reasons(unit_id: int, reasons: Dictionary) -> void:
	BuffProxyBridge.proxy_hold_reasons(self, unit_id, reasons)


func orphan_control_targets() -> int:
	var count := 0
	for id in control_service._target_caps:
		if not is_instance_id_valid(id):
			count += 1
	return count


func detach_proxy(unit_id: int) -> void:
	BuffProxyBridge.detach_proxy(self, unit_id)


## A proxy can disappear between control attempts. Keep the cooldown by
## generation until logical retirement, independently of the temporary Node.
func retire_handle(handle: int) -> void:
	BuffProxyBridge.retire_handle(self, handle)


static func _is_enemy_target(target: Object) -> bool:
	return target is Node and (target.is_in_group(&"enemy") or target.has_meta(&"_world_proxy"))


func _materialize_control(tid: int) -> void:
	BuffProxyBridge._materialize_control(self, tid)


func _remove_control(i: int) -> void:
	var tid := _timed.targets[i]
	var key := _timed.groups[i]
	var definition := _timed.definitions[i]
	var id := _timed.ids[i]
	var version := _timed.generations[i]
	if Pressure.proof != null:
		Pressure.proof.removed(_timed.leases[i])
	_cancel_expiry(_timed.leases[i])
	_timed.erase(i)
	_invalidate_hit_traits(tid)
	_burn_cache.erase(tid)
	var started := Pressure.expiry_begin()
	control_service.release_movement(id, version)
	Pressure.expiry_end(&"control_callbacks", started)
	if started >= 0 and Pressure.profile_strike:
		Pressure.strike_mark(&"release_inline" if id >= ControlService.INLINE_MOVE_BASE else &"release_other", started)
	var target := _get_target(tid)
	if is_instance_valid(target):
		_publish_script_recovery(target)
		buff_removed.emit(target, definition.buff_id, key)


func _take_stun(entry: Dictionary, release_now := false) -> CombatTypes.Lease:
	var slot: int = entry["stun_slot"]
	entry.erase("stun_slot")
	var id := _stun_controls.ids[slot]
	var generation := _stun_controls.generations[slot]
	_stun_controls.ids[slot] = 0
	_stun_controls.generations[slot] = 0
	_free_stuns.append(slot)
	if release_now:
		control_service.release_movement(id, generation)
		return null
	return CombatTypes.Lease.create(id, generation, &"control")


var _burn_cache: Dictionary = {}
var _validated_assets: Dictionary = {}
var _groups: Dictionary = {}            # target_id -> {group_key -> {lease_ids: Array[int], stacking, definition, source_map: {source_key -> lease_id}}}
var _targets: Dictionary = {}           # target_id -> WeakRef

# Only one definition per key is indexed. Mixed groups stay on the scalar path.
# Store the same target weak references used by the service, never actor owners.
class AuraMembers:
	var definition: BuffDefinition
	var refs := {}

var _aura_members := {}
var _index_auras := CombatRuntime.has(&"native-capped-aura")


func _index_single_stack(target_id: int, key: StringName, definition: BuffDefinition, group: Dictionary) -> void:
	var index: AuraMembers = _aura_members.get(key)
	if index != null:
		index.refs.erase(target_id)
	if (definition.max_stacks != 1 or definition.lifetime_mode != CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
			or group.lease_ids.size() != 1 or group.definition != definition
			or not _groups.has(target_id) or not is_same(_groups[target_id].get(key), group)
			or not _targets.has(target_id) or (index != null and index.definition != definition)):
		return
	if index == null:
		index = AuraMembers.new()
		index.definition = definition
		_aura_members[key] = index
	index.refs[target_id] = _targets[target_id]


func _unindex_stack(target_id: int, key: StringName) -> void:
	var index: AuraMembers = _aura_members.get(key)
	if index != null:
		index.refs.erase(target_id)
		if index.refs.is_empty():
			_aura_members.erase(key)


var _hooked_targets: Dictionary = {}    # target_id -> true
var _source_leases: Dictionary = {}     # source_id -> Dictionary(lease_id -> true)
var _hooked_sources: Dictionary = {}    # source_id -> true
var _active_sustained: Array[Dictionary] = []
var _dying_targets: Dictionary = {}     # target_id -> true (death hook re-entrancy guard)
var _slow_origin := {}
var _slow_by_resistance := {}
var _resist_def_cache: Dictionary = {}  # deterministic enemy resist cache (move_slow / periodic_debuff only)
# Prepared STACK leases share one weak source. REFRESH can replace its
# source independently, so it keeps using the per-lease validity check.
const LifetimeIndex = preload("res://System/combat/buff_lifetime_index.gd")
var _lifetimes := LifetimeIndex.new()
var _stack_sources: Dictionary = {} # WeakRef -> set of live lease ids
var _source_present_lids: Dictionary = {} # lease_id -> true (WHILE_SOURCE_PRESENT leases)
# Parallel min-heap columns. Lease IDs and generations keep their full integer range.
var _use_native_timeline := CombatRuntime.has(&"native-buff-timeline")
var _timeline: Object
var _heap_times := PackedFloat64Array()
var _heap_lids := PackedInt64Array()
var _heap_generations := PackedInt64Array()
var _expiry_heap_indices: Dictionary[int, int] = {}
var _heap_kinds := PackedByteArray()

const _HEAP_KIND_PERIODIC := 0
const _HEAP_KIND_EXPIRE := 1


func _init(attr_svc: AttributeService = null, ctrl_svc: ControlService = null) -> void:
	if CombatRuntime.has(&"unit-pool"):
		reserve_cleanup(2048)
	attribute_service = attr_svc if attr_svc != null else AttributeService.new()
	control_service = ctrl_svc if ctrl_svc != null else ControlService.new()


var _asset_validation_epoch := 0

class PreparedSource extends RefCounted:
	var instance_id: int
	var reference: WeakRef
	var validated_definition: BuffDefinition
	var validation_owner_id := 0
	var validation_epoch := -1

	func _init(source: Object) -> void:
		instance_id = source.get_instance_id()
		reference = preload("res://System/combat/unit_reference.gd").of(source)


static func is_isolated_control(definition: BuffDefinition) -> bool:
	return (definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED and definition.period == 0.0
		and definition.controls.size() == 1 and definition.controls[0] in ControlService.KNOWN_CAPABILITIES
		and definition.modifiers.is_empty() and definition.cues.is_empty()
		and definition.status_meta_flag == &"" and definition.max_stack_effects.is_empty()
		and definition.on_expire_effects.is_empty() and definition.on_owner_death_effects.is_empty()
		and definition.damage_threshold_to_detonate == 0.0 and definition.hitch_share_ratio == 0.0
		and definition.mana_shield_absorb_ratio == 0.0)


func reserve_timed_controls(count: int) -> void:
	if use_timed_store:
		_timed.reserve(count)
		if _timeline != null and _timeline.has_method(&"reserve_stuns"):
			_timeline.reserve_stuns(count)


func prepare_source(source: Object) -> PreparedSource:
	return PreparedSource.new(source) if is_instance_valid(source) else null


func _insert_control(target: Object, target_id: int, source_key: int, source_ref: WeakRef,
		definition: BuffDefinition, group_key: StringName, duration: float,
		retain_handle: bool, capability := -1) -> CombatTypes.Lease:
	var token := _alloc_lease_id()
	var version: int = INITIAL_LEASE_GENERATION
	var row_index := _timed.insert(target_id, source_key, source_ref, definition,
		group_key, token, version, duration, _combat_time, capability)
	if Pressure.proof != null:
		Pressure.proof.lease(token, target_id, source_key, definition, duration)
	_heap_push(_timed.deadlines[row_index], token, 1, _HEAP_KIND_EXPIRE)
	control_service.acquire_registered(target, _timed, row_index, _timed.capabilities[row_index])
	if _timed.by_lease.has(token) or _leases.has(token):
		_publish_script_recovery(target)
		buff_applied.emit(target, definition.buff_id, group_key)
	Pressure.peak("timed_control_slots", _timed.by_lease.size())
	return CombatTypes.Lease.create(token, version, &"buff") if retain_handle else null


# Internal only. CombatBatchKernel verifies the entire unobservable span.
# Timers still use the ordinary heap and IDs, including after promotion.
static var _group_deadlines := CombatRuntime.has(&"group-deadlines")


func acquire_timed_control_batch(definition: BuffDefinition, prepared: PreparedSource,
		group: StringName, targets: Array, durations: PackedFloat64Array, count := -1) -> bool:
	if count == -1:
		count = targets.size()
	if (count <= 0 or count > targets.size() or count > durations.size() or _timeline == null or not _timeline.has_method(&"insert_stuns_shared")
			or not use_timed_store or _expiry_display_depth != 0 or control_service.control_changed.has_connections()
			or prepared.validated_definition != definition or prepared.validation_owner_id != get_instance_id()
			or prepared.validation_epoch != _asset_validation_epoch):
		return false
	var ids := PackedInt64Array()
	for i in count:
		if not is_instance_valid(targets[i]):
			return false
		var id: int = targets[i].get_instance_id()
		if not can_install_cohort(id):
			return false
		ids.append(id)
	if not _timeline.insert_stuns_shared(ids, durations, count, _next_lease_id, _combat_time, _group_deadlines, _leases):
		return false
	install_timed_controls(definition, prepared, group, targets, 0, durations, count)
	return true


func can_install_cohort(id: int) -> bool:
	var controls: ControlService.UnitControls = control_service._registered_units.get(id)
	return (controls != null and controls.move_generation == 0 and not control_service._target_caps.has(id)
			and not _timed.by_target.has(id))


func install_timed_controls(definition: BuffDefinition, prepared: PreparedSource, group: StringName,
		targets: Array, start: int, durations: PackedFloat64Array, count: int) -> void:
	_timed.reserve(count)
	for i in count:
		var actor: Object = targets[start + i]
		var id := actor.get_instance_id()
		_ensure_target_hooks(actor, id)
		_hard_control_windows[id] = _combat_time + CONTROL_DURATION_CAP[0]
		_hit_traits.erase(id)
		_burn_cache.erase(id)
		var row: int = _timed.insert(id, prepared.instance_id, prepared.reference, definition, group,
			_next_lease_id, INITIAL_LEASE_GENERATION, durations[i], _combat_time, ControlService.MOVE_CAPABILITY)
		_next_lease_id += 1
		control_service.install_cohort_move(control_service._registered_units[id], _timed, row)
	if _track_hit_traits_revision:
		hit_traits_revision += count


# Ordered portion of a validated, unobserved single-capability cohort. Never
# delay activation across another hit. A second owner uses ordinary promotion.
func try_cohort_stun(definition: BuffDefinition, prepared: PreparedSource, target: Node,
		group: StringName) -> bool:
	var mark := Time.get_ticks_usec() if Pressure.profile_strike else -1
	var id := target.get_instance_id()
	if (_attached.has(id) or prepared.validated_definition != definition or prepared.validation_owner_id != get_instance_id()
			or prepared.validation_epoch != _asset_validation_epoch or _expiry_display_depth > 0
			or not target.is_in_group(&"enemy") or target.is_queued_for_deletion()
			or control_service._target_caps.has(id) or not target.immune_tags.is_empty()
			or target.is_magic_immune()):
		return false
	var window: float = _hard_control_windows.get(id, -1.0)
	if window >= 0.0 and _combat_time >= window and _combat_time < window + CONTROL_RESIST_WINDOW[0]:
		return false
	var controls: ControlService.UnitControls = control_service._registered_units[id]
	if controls.move_generation != 0 or id <= 0 or id >= ControlService.FLAT_LEASE_BASE:
		return false
	if controls.movement_transition != target._apply_movement_control:
		return false
	window = _combat_time + CONTROL_DURATION_CAP[0]
	_hard_control_windows[id] = window
	var configured: float = target.clazz.hard_control_resist
	var resistance := clampf(configured, 0.0, 0.95) if configured >= 0.0 else ENEMY_RESISTANCE[0]
	var duration := minf(definition.duration * (1.0 - resistance), window - _combat_time)
	if duration < 0.0:
		return false
	if mark >= 0:
		mark = Pressure.strike_mark(&"control_check", mark)
	_invalidate_hit_traits(id)
	_burn_cache.erase(id)
	if not _hooked_targets.has(id):
		_ensure_target_hooks(target, id)
	if mark >= 0:
		mark = Pressure.strike_mark(&"control_hook", mark)
	var token := _alloc_lease_id()
	var row: int = _timed.insert(id, prepared.instance_id, prepared.reference, definition, group, token,
			INITIAL_LEASE_GENERATION, duration, _combat_time, ControlService.MOVE_CAPABILITY)
	if Pressure.proof != null:
		Pressure.proof.lease(token, id, prepared.instance_id, definition, duration)
	_heap_push(_timed.deadlines[row], token, 1, _HEAP_KIND_EXPIRE)
	if mark >= 0:
		mark = Pressure.strike_mark(&"control_store", mark)
	control_service.acquire_cohort_move(controls, _timed, row)
	if mark >= 0:
		Pressure.strike_mark(&"control_move", mark)
	return true


# The caller has already checked isolated CanMove, normal enemy and registered
# control state. Validate the first application through the full service.
func apply_prepared_stun(definition: BuffDefinition, prepared: PreparedSource, target: Node,
		ordinary_enemy := false) -> void:
	var id := target.get_instance_id()
	if (_attached.has(id) or prepared.validated_definition != definition or prepared.validation_owner_id != get_instance_id()
			or prepared.validation_epoch != _asset_validation_epoch or _expiry_display_depth > 0
			or not target.is_in_group(&"enemy") or target.is_queued_for_deletion()):
		acquire(definition, prepared.reference.get_ref(), target, {}, prepared, false)
		return
	var duration: float
	if (ControlService.direct_movement and ordinary_enemy
			and not control_service._target_caps.has(id) and not _hard_control_windows.has(id)
			and target.immune_tags.is_empty() and &"buff" not in definition.tags):
		# The first unopposed lock opens a full tier-zero resistance window.
		var immune: bool = target.is_invulnerable() if definition.pierces_magic_immune else target.is_magic_immune()
		if immune:
			return
		var configured: float = target.clazz.hard_control_resist
		var resistance: float = clampf(configured, 0.0, 0.95) if configured >= 0.0 else ENEMY_RESISTANCE[0]
		var window: float = _combat_time + CONTROL_DURATION_CAP[0]
		_hard_control_windows[id] = window
		duration = minf(definition.duration * (1.0 - resistance), window - _combat_time)
	else:
		if _is_immune(target, definition):
			return
		duration = _resisted_control_duration(definition, target, target.get(&"clazz"), 0)
	if duration < 0.0:
		return
	_invalidate_hit_traits(id)
	_burn_cache.erase(id)
	if not _hooked_targets.has(id):
		_ensure_target_hooks(target, id)
	var group := definition.group_id if definition.group_id != &"" else definition.buff_id
	_insert_control(target, id, prepared.instance_id, prepared.reference, definition, group, duration,
		false, ControlService.MOVE_CAPABILITY)


# An already-full, non-timed STACK does not acquire a lease. Preserve
# immunity, invalidation and synchronous buff_updated, including reentry.
# Only emitters which do not expose an invalid handle may take this path.
func notify_full_stack(definition: BuffDefinition, prepared: PreparedSource, target: Object, tid: int) -> bool:
	if (prepared == null or prepared.validated_definition != definition
			or prepared.validation_epoch != _asset_validation_epoch or prepared.validation_owner_id != get_instance_id()
			or definition.lifetime_mode != CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
			or definition.stacking != CombatTypes.StackingPolicy.STACK or definition.max_stacks <= 0
			or _expiry_display_depth > 0 or not _hooked_targets.has(tid)):
		return false
	var groups: Variant = _groups.get(tid)
	if groups == null:
		return false
	var key := definition.group_id if definition.group_id != &"" else definition.buff_id
	var group: Variant = groups.get(key)
	if group == null or group.definition != definition or group.stacking != CombatTypes.StackingPolicy.STACK:
		return false
	if group.lease_ids.size() < definition.max_stacks:
		return false
	if (target is Node and target.is_queued_for_deletion()) or (target.has_method(&"is_alive") and not target.call(&"is_alive")) or _is_immune(target, definition):
		return true
	_invalidate_hit_traits(tid)
	_burn_cache.erase(tid)
	if Pressure.profile_scale_work:
		Pressure.count("capped_stacks")
		Pressure.count("capped_shortcuts")
	buff_updated.emit(target, definition.buff_id, key)
	return true


# Use the same timeline and source map as a projected enemy. No node
# may be skipped if an observer, immunity or script-owned group is present.
func _add_alias(target_id: int, target: Object, definition: BuffDefinition, source_token: Variant,
		source_key: Variant, new_src_ref: WeakRef, group_key: StringName, group: Dictionary,
		context: Dictionary, duration: float) -> CombatTypes.Lease:
	return BuffScriptRuntime._add_alias(self, target_id, target, definition, source_token, source_key, new_src_ref, group_key, group, context, duration)

func try_handle_status(h: int, definition: BuffDefinition, source: Object, snapshot: Dictionary) -> CombatTypes.Lease:
	if (_aura_catalog == null or _views.has(h) or not is_instance_valid(source)
			or definition == null
			or definition.group_id not in [&"move_slow", &"chrono_slow", &"faerie_fire", &"weak_curse", &"doom_mark", &"frost_stun"] or _expiry_display_depth != 0
			or not definition.cues.is_empty() or not definition.periodic_effects.is_empty()
			or not definition.max_stack_effects.is_empty() or definition.status_meta_flag != &""
			or _aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed")):
		return null
	var key := definition.group_id
	var group: Dictionary = _groups.get(-h, {}).get(key, {})
	var fresh := group.is_empty()
	var src := source.get_instance_id()
	var previous: int = group.source_map.get(src, 0) if not fresh else 0
	var add_source: bool = not fresh and not previous and group.definition == definition and group.has("numeric") and definition.stacking == CombatTypes.StackingPolicy.REFRESH
	if not fresh and not previous and not add_source and (key != &"move_slow" or not group.has("slows")):
		return null
	if fresh:
		var battle: Variant = _aura_battle.get_ref()
		if (battle == null or not battle.accepting_events or not battle.use_rule_event_shortcut
				or battle.rules.has_listeners(&"on_status_applied", null, null)
				or _aura_observable(buff_applied, &"_on_service_buff_applied")):
			return null
	elif _aura_observable(buff_updated, &"_on_service_buff_updated"):
		return null
	var target_spec: int = _aura_world.status_target_spec(h, key == &"frost_stun")
	if not target_spec:
		return null
	var effective := definition
	var duration := definition.duration
	if definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
		var res: Variant = _aura_catalog.enemy_resource(target_spec)
		if res == null or res.is_boss:
			return null
		var tier := int(res.population_weight >= 2)
		if key == &"frost_stun":
			if (not fresh or control_service.control_changed.has_connections() or &"splitter" in res.affixes
					or not _aura_catalog.ordered_id(definition)):
				return null
			duration = _control_duration_for_id(definition, -h, true, res, tier)
			if duration < 0.0:
				return CombatTypes.Lease.invalid(&"buff")
		else:
			effective = _resisted_enemy_buff(definition, res, tier)
			duration = effective.duration
	var spec: int = _aura_catalog.ordered_id(effective, definition)
	if not spec:
		return null
	if add_source and effective == definition:
		var primary_id: int = group.lease_ids[0]
		var primary: Dictionary = _leases[primary_id]
		var reference := _source_weakref(source)
		_schedule_expire(primary_id, primary, duration)
		primary.context = snapshot.duplicate()
		primary.source_ref = reference
		if CombatRuntime.cpu_closure and effective.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
			_lifetimes.bind(primary_id, reference)
		return _add_alias(-h, null, effective, source, src, reference, key, group, snapshot, duration)
	if add_source:
		return null
	# Reuse only the exact primary claim. Aliases, transfers and changes
	# in resistance still need the full acquire path.
	if previous:
		var entry: Dictionary = _leases.get(previous, {})
		if (entry.get("definition") != effective or not entry.has("ordered_token")
				or entry.is_alias or entry.source_ref == null or entry.source_ref.get_ref() != source
				or effective.lifetime_mode != CombatTypes.LifetimeMode.TIMED):
			return null
		if not snapshot.is_empty() or not entry.context.is_empty():
			entry.context = snapshot.duplicate()
		entry.duration = effective.duration
		_schedule_expire(previous, entry, effective.duration)
		if Pressure.enabled:
			Pressure.count("world_handle_refresh")
		return CombatTypes.Lease.create(previous, entry.generation, &"buff")
	if fresh:
		group = {"lease_ids": [], "stacking": definition.stacking, "definition": effective, "source_map": {}}
	var lid := _next_lease_id
	if not _submit_ordered(h, spec, effective, duration, group, lid):
		return null
	_alloc_lease_id()
	if fresh:
		_groups.get_or_add(-h, {})[key] = group
	group.definition = effective
	var lease := _install_lease(effective, source, null, -h, snapshot, null, src, key,
		group, group.lease_ids, fresh, lid, INITIAL_LEASE_GENERATION, duration, true)
	if fresh:
		_aura_battle.get_ref().prepare_rule_only_event(&"on_status_applied", null, null)
	if Pressure.enabled:
		Pressure.count("world_handle_slow" if key == &"move_slow" else "world_handle_debuff")
	return lease


# Probe the live listener list only for a callback-free run. A non-empty
# Cue registry may still contain a handle from an earlier display definition.
func _quiet_updates() -> bool:
	if _aura_observable(buff_updated, &"_on_service_buff_updated"):
		return false
	for connection in buff_updated.get_connections():
		var owner: Variant = connection.callable.get_object()
		if owner.get_script() == _bar_listener:
			if not is_instance_valid(owner._action_bar) or is_instance_valid(owner._action_bar.active_unit):
				return false
		elif not owner._service_cue_handles.is_empty():
			return false
	return true


func _impact_prefix(def: BuffDefinition, prepared: PreparedSource, source: Object,
		targets: Array, start: int, index: Object, request: Object, result: Object, ids: Array[int]) -> int:
	if (not is_instance_valid(source) or prepared.reference.get_ref() != source
			or prepared.validation_epoch != _asset_validation_epoch or _expiry_display_depth
			or def.group_id != &"move_slow" or not def.controls.is_empty() or not def.cues.is_empty()
			or def.stacking != CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE
			or def.lifetime_mode != CombatTypes.LifetimeMode.TIMED or not _quiet_updates()):
		return 0
	var battle: Variant = _aura_battle.get_ref()
	if battle == null or not battle.accepting_events or (source.has_method(&"is_alive") and not source.is_alive()):
		return 0
	ids.clear()
	var effective: BuffDefinition
	var enemy_type: Variant
	var session := 0
	for i in range(start, targets.size()):
		var h: Variant = targets[i]
		if not h is int or not _views.has(h):
			break
		var tid: int = _views[h]
		var target: Variant = index.existing_proxy(h)
		if (not is_instance_valid(target) or target.get_instance_id() != tid or _attached.get(tid) != h
				or target.get_script() == null or target.get_script().resource_path != "res://System/unit_system/combat_enemy_proxy.gd"
				or target.world_handle != h or target._world != _aura_world or target.get_meta(&"_world_proxy", 0) != h
				or not target.immune_tags.is_empty() or _timed.by_target.has(tid) or _expiry_display_groups.has(tid)
				or not _hooked_targets.has(tid) or battle.rules.has_damage_owner(tid) or hit_traits_for_damage(tid)
				or target.clazz == null or target.clazz.is_boss or target.clazz.population_weight >= 2):
			break
		var group: Variant = _groups.get(tid, {}).get(&"move_slow")
		if group == null or group.lease_ids.size() != 1 or not group.has("numeric") or group.stacking != def.stacking:
			break
		var lid: int = group.source_map.get(prepared.instance_id, 0)
		var entry: Variant = _leases.get(lid)
		if (entry == null or entry.is_alias or not entry.context.is_empty() or entry.source_ref == null
				or entry.source_ref.get_ref() != source or entry.get("ordered_token") != group.numeric):
			break
		if ids.is_empty():
			enemy_type = target.clazz
			effective = _resisted_enemy_buff(def, enemy_type, 0)
			var spec: int = _aura_catalog.ordered_id(effective, def)
			if not spec:
				break
			session = target.world_session
			request.begin(session, prepared.instance_id, spec, effective.duration, _combat_time)
		if (target.world_session != session or entry.definition != effective or group.definition != effective
				or (target.clazz != enemy_type and _resisted_enemy_buff(def, target.clazz, 0) != effective)):
			break
		request.append_target(h, tid, lid, group.numeric)
		ids.append(tid)
	if ids.is_empty():
		return 0
	var count: int = _aura_world.refresh_impact_span(request, result, _timeline, _leases)
	# Only already attached, live views can commit. Acquire PICK exactly once
	# per committed row. The blocked suffix is still owned by the scalar loop.
	for i in count:
		var unit: Variant = index.resolve_member(targets[start + i], &"impact_observer")
		_invalidate_hit_traits(ids[i])
		_burn_cache.erase(ids[i])
		_publish_script_recovery(unit)
	if CpuDetail.active:
		Pressure.count("impact_span_calls")
		Pressure.count_work(&"impact_span_rows", count)
		if count < ids.size():
			Pressure.count("impact_stop_" + str(result.blocked_reason()))
	if Pressure.enabled:
		Pressure.count_work(&"impact_view_fast", count)
	return count


# The caller owns a captured, ordered list. Never group by resistance or
# deduplicate targets: each update can synchronously remove the next lease.
func acquire_impact_batch(definition: BuffDefinition, source: Object, targets: Array, index: Object = null) -> void:
	var detail := CpuDetail.active
	var prepared := prepare_source(source)
	var empty := {}
	var refreshed := 0
	var cursor := 0
	var request: Variant
	var result: Variant
	var ids: Array[int] = []
	var spans: bool = CombatRuntime.candidate and _timeline != null and _aura_catalog != null and index != null and index.get_script() != null and index.get_script().resource_path == "res://System/unit_system/spatial_unit_index.gd"
	while cursor < targets.size():
		var member: Variant = targets[cursor]
		if (spans and member is int and _views.has(member) and prepared != null
				and prepared.validated_definition == definition):
			if request == null:
				request = ClassDB.instantiate(&"TDImpactRefreshRequest")
				result = ClassDB.instantiate(&"TDImpactRefreshResult")
			if detail: CpuDetail.push("refresh")
			var committed := _impact_prefix(definition, prepared, source, targets, cursor, index, request, result, ids)
			if detail: CpuDetail.pop()
			if committed:
				cursor += committed
				refreshed += committed
				continue

		cursor += 1
		var target: Variant = member
		if member is int:
			if detail: CpuDetail.push("handle_status")
			var handled := try_handle_status(member, definition, source, empty) != null
			if detail: CpuDetail.pop()
			if handled:
				continue
			if detail:
				Pressure.count("impact_attached" if _views.has(member) else "impact_unattached")
				CpuDetail.push("resolve")
			target = index.resolve_member(member, &"impact_observer") if index != null else null
			if detail: CpuDetail.pop()
		if not is_instance_valid(target):
			continue
		var proxy: bool = target is Node and target.has_meta(&"_world_proxy")
		if detail:
			Pressure.count("impact_proxy" if proxy else "impact_actor")
			CpuDetail.push("refresh")
		var renewed: bool = (prepared != null and is_instance_valid(source) and target is Node
				and target.get_script() != null
				and (target.get_script().resource_path == "res://Unit/enemy/enemy.gd"
					or (CombatRuntime.candidate and proxy and _valid_impact_view(target, member)))
				and prepared.validated_definition == definition
				and prepared.validation_epoch == _asset_validation_epoch and _expiry_display_depth == 0
				and definition.group_id == &"move_slow" and definition.controls.is_empty()
				and definition.stacking == CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE
				and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED
				and _refresh_impact_slow(definition, prepared.instance_id, target, source, proxy))
		if detail: CpuDetail.pop()
		if renewed:
			refreshed += 1
			continue
		if detail:
			BuffScriptRuntime.diagnose_impact(self, target, definition, source)
			CpuDetail.push("acquire")
		acquire(definition, source, target, empty, prepared, false)
		if detail: CpuDetail.pop()
	if Pressure.sample_damage_sources:
		Pressure.count_work(&"impact_targets", targets.size())
		Pressure.count_work(&"impact_refreshes", refreshed)


func _valid_impact_view(target: Variant, member: Variant) -> bool:
	return BuffProxyBridge._valid_impact_view(self, target, member)


func _refresh_impact_slow(definition: BuffDefinition, source_id: int, target: Node, source: Object, proxy: bool) -> bool:
	var tid := target.get_instance_id()
	var groups: Variant = _groups.get(tid)
	if groups == null or not groups.has(&"move_slow") or not _hooked_targets.has(tid):
		return false
	var group: Dictionary = groups[&"move_slow"]
	if group.stacking != definition.stacking:
		return false
	var lid: int = group.source_map.get(source_id, -1)
	if lid < 0 or not _leases.has(lid):
		return false
	var entry: Dictionary = _leases[lid]
	if (entry.get("is_alias", false) or not entry.get("context", {}).is_empty() or target.is_queued_for_deletion()
			or not _is_enemy_target(target) or not target.has_method(&"is_alive")):
		return false
	if proxy and (entry.target_id != tid or entry.source_ref == null or entry.source_ref.get_ref() != source
			or _timed.by_target.has(tid) or _expiry_display_groups.has(tid)):
		return false
	if not target.is_alive() or _is_immune(target, definition):
		return false
	var enemy_type: Variant = target.get(&"clazz")
	if enemy_type == null:
		return false
	var tier := 2 if enemy_type.get(&"is_boss") == true else int(int(enemy_type.get(&"population_weight")) >= 2)
	var effective := _resisted_enemy_buff(definition, enemy_type, tier)
	if entry.definition != effective:
		return false
	_invalidate_hit_traits(tid)
	_burn_cache.erase(tid)
	entry.duration = effective.duration
	group.definition = effective
	# C4.1 keeps the public timeline in charge of borrowed view refreshes.
	if proxy and Pressure.enabled:
		Pressure.count("impact_view_fast")
	_schedule_expire(lid, entry, effective.duration, false)
	if proxy:
		_publish_script_recovery(target)
	buff_updated.emit(target, effective.buff_id, &"move_slow")
	return true


func acquire(definition: BuffDefinition, source_token: Variant, target: Object, context: Dictionary = {}, prepared_source: PreparedSource = null, retain_handle := true) -> CombatTypes.Lease:
	return BuffScriptRuntime.acquire(self, definition, source_token, target, context, prepared_source, retain_handle)


# Called from a validated emitter. Use the regular commit so setters, hooks,
# source disposal and synchronous buff_applied callbacks have identical order.
func enter_passive_aura(definition: BuffDefinition, source: RefCounted, target: Node,
		target_id: int, context: Dictionary, prepared: PreparedSource) -> CombatTypes.Lease:
	if (prepared == null or prepared.validated_definition != definition
			or prepared.validation_epoch != _asset_validation_epoch or prepared.validation_owner_id != get_instance_id()
			or prepared.reference.get_ref() != source or source.has_method(&"is_alive")
			or definition.lifetime_mode != CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
			or definition.stacking != CombatTypes.StackingPolicy.STACK or definition.max_stacks != 1
			or _expiry_display_depth > 0 or _timed.by_target.has(target_id)
			or not definition.controls.is_empty() or &"buff" not in definition.tags
			or &"debuff" in definition.tags or &"curse" in definition.tags
			or not target.immune_tags.is_empty() or not target.is_alive() or target.is_queued_for_deletion()):
		return null
	var key := definition.group_id if definition.group_id != &"" else definition.buff_id
	var groups: Variant = _groups.get(target_id)
	if groups != null and groups.has(key):
		return null
	_invalidate_hit_traits(target_id)
	_burn_cache.erase(target_id)
	_ensure_target_hooks(target, target_id)
	if groups == null:
		groups = {}
		_groups[target_id] = groups
	var ids := []
	var group := {"lease_ids": ids, "stacking": definition.stacking, "definition": definition, "source_map": {}}
	groups[key] = group
	if Pressure.profile_scale_work:
		Pressure.count("passive_aura_leases")
	return _install_lease(definition, source, target, target_id, context, prepared.reference, prepared.instance_id,
		key, group, ids, true, _alloc_lease_id(), INITIAL_LEASE_GENERATION, definition.duration, true)


func _install_lease(definition: BuffDefinition, source_token: Variant, target: Object, target_id: int,
		context: Dictionary, source_ref: WeakRef, source_key: Variant, group_key: StringName, group: Dictionary,
		lease_ids: Array, is_new_group: bool, lid: int, gen: int, duration: float, retain_handle: bool) -> CombatTypes.Lease:
	return BuffScriptRuntime._install_lease(self, definition, source_token, target, target_id, context, source_ref, source_key, group_key, group, lease_ids, is_new_group, lid, gen, duration, retain_handle)


func release(lease: CombatTypes.Lease) -> void:
	if lease == null or not lease.is_valid():
		return
	if _timed.by_lease.has(lease.id):
		var i: int = _timed.by_lease[lease.id]
		if _timed.versions[i] == lease.generation:
			_remove_control(i)
		lease.invalidate()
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
	return BuffScriptRuntime._enemy_resistance(self, enemy_type, property, tier)


func _should_tick_lease(def: BuffDefinition) -> bool:
	return BuffScriptRuntime._should_tick_lease(self, def)


func _resisted_control_duration(definition: BuffDefinition, enemy: Object, enemy_type: Variant, tier: int) -> float:
	return BuffScriptRuntime._resisted_control_duration(self, definition, enemy, enemy_type, tier)


func _control_duration_for_id(definition: BuffDefinition, id: int, mobile: bool, enemy_type: Variant, tier: int) -> float:
	return BuffScriptRuntime._control_duration_for_id(self, definition, id, mobile, enemy_type, tier)


func _resisted_enemy_buff(definition: BuffDefinition, enemy_type: Variant, tier: int) -> BuffDefinition:
	return BuffScriptRuntime._resisted_enemy_buff(self, definition, enemy_type, tier)


func _get_remaining(entry: Dictionary) -> float:
	var exp_at: float = float(entry.get("expires_at", INF))
	if exp_at == INF:
		return -1.0
	return maxf(0.0, exp_at - _combat_time)


func pending_timer_count() -> int:
	return _timeline.size() if _timeline != null else _heap_times.size()


func _cancel_expiry(lid: int) -> void:
	if _timeline != null:
		_timeline.cancel(lid, _leases)
	else:
		var index: int = _expiry_heap_indices.get(lid, -1)
		if index >= 0:
			_heap_remove(index)


func _schedule_expire(lid: int, entry: Dictionary, delay: float, already_renewed := false) -> void:
	if not already_renewed and entry.has("ordered_token"):
		_aura_world.renew_ordered_buff(entry.ordered_token, delay)
	var exp_at := _combat_time + maxf(0.0, delay)
	if _timeline != null:
		var generation := int(entry.get("expire_gen", 0)) + 1
		if _timeline.schedule(exp_at, lid, generation, true, _leases):
			entry["expires_at"] = exp_at
			entry["expire_gen"] = generation
		return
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
	var definition: BuffDefinition = entry.get("definition")
	entry["expire_before_periodic_tick"] = definition != null and definition.expire_before_periodic_tick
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
	# Early timers can precede movement setup. Replay in heap order so parents
	# exist before their children, including any stale periodic generations.
	if _timeline == null and _use_native_timeline and ClassDB.class_exists(&"TDBuffTimeline"):
		_timeline = ClassDB.instantiate(&"TDBuffTimeline")
		if _timeline.has_method(&"reserve_events"):
			_timeline.reserve_events(8192 if not _clear_keys.is_empty() else 1024)
		for i in _heap_times.size():
			_timeline.schedule(_heap_times[i], _heap_lids[i], _heap_generations[i], _heap_kinds[i] == _HEAP_KIND_EXPIRE, _leases)
		_heap_times.clear()
		_heap_lids.clear()
		_heap_generations.clear()
		_heap_kinds.clear()
		_expiry_heap_indices.clear()
	if _timeline != null:
		_timeline.schedule(time, lid, generation, kind == _HEAP_KIND_EXPIRE, _leases)
		return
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
	if delta <= 0.0 or (pending_timer_count() == 0 and _lifetimes.owners.is_empty() and _source_present_lids.is_empty() and _stack_sources.is_empty() and _active_sustained.is_empty()):
		return
	var frame: LifetimeIndex.Frame = _lifetimes.begin() if CombatRuntime.cpu_closure else LifetimeIndex.Frame.new()
	var expired_lids: Array[int] = frame.expired
	if CpuDetail.active and CombatRuntime.cpu_closure:
		Pressure.count_work(&"buff_source_probes", _lifetimes.owners.size())
		Pressure.count_work(&"buff_source_claims", _lifetimes.by_lease.size())
	if not _source_present_lids.is_empty():
		for lid in _source_present_lids:
			var s_ref: Variant = _leases[lid].get("source_ref")
			if s_ref is WeakRef and not is_instance_valid((s_ref as WeakRef).get_ref()):
				expired_lids.append(int(lid))

	var expired_before := expired_lids.size()
	for reference: WeakRef in _stack_sources:
		if reference.get_ref() == null:
			for lid in _stack_sources[reference]:
				expired_lids.append(lid)
	if expired_lids.size() > expired_before:
		expired_lids.sort() # Merge with ordinary source deaths in original lease order.

	# A single equal-deadline cohort has the same order as ascending lease
	# IDs. Remove the whole heap before firing any reentrant listener.
	if (use_timed_store and _heap_times.size() >= 32 and _heap_times.size() == _timed.by_lease.size()
			and _heap_times[0] <= _combat_time + 1e-6 and _heap_times.count(_heap_times[0]) == _heap_times.size()):
		_heap_lids.sort()
		for lid in _heap_lids:
			expired_lids.append(lid)
		_heap_times.clear()
		_heap_lids.clear()
		_heap_generations.clear()
		_heap_kinds.clear()
		_expiry_heap_indices.clear()
	while true:
		var ev_time: float
		var lid: int
		var gen: int
		var kind := _HEAP_KIND_PERIODIC
		if _timeline != null:
			if _timeline.next_time() > _combat_time + 1e-6:
				break
			var tick: Array = _timeline.drain(_combat_time + 1e-6, _leases, _timed.by_lease if use_timed_store else {}, expired_lids)
			if tick.is_empty():
				break
			ev_time = tick[0]
			lid = tick[1]
			gen = tick[2]
		else:
			if _heap_times.is_empty() or _heap_times[0] > _combat_time + 1e-6:
				break
			ev_time = _heap_times[0]
			lid = _heap_lids[0]
			kind = _heap_kinds[0]
			gen = _heap_generations[0]
			_heap_remove(0)
			if use_timed_store and _timed.by_lease.has(lid):
				expired_lids.append(lid)
				continue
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
			var periodic_started := Pressure.begin()
			periodic_triggered.emit(target, def, entry["context"])
			_execute_periodic_effects(target, def, entry)
			Pressure.end("buff_periodic", periodic_started)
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
	var expiry_started := Pressure.begin() if not expired_lids.is_empty() else -1
	var profile_expiry := Pressure.profile_buff_expiry and expiry_started >= 0
	var index_expiry := attribute_service.use_expiry_strongest_index and not expired_lids.is_empty()
	var index_display := use_shared_expiry_display and not expired_lids.is_empty()
	if index_expiry:
		attribute_service.begin_expiry_index()
	if index_display:
		_expiry_display_depth += 1
	if profile_expiry:
		Pressure.expiry_depth += 1
	# A dormant target needs a view only for an observable expiry action.
	# Bind before alias compaction so both paths see the same target ID.
	for lid in expired_lids:
		if _leases.has(lid):
			var tid := int(_leases[lid].get("target_id", 0))
			if tid < 0 and is_instance_valid(_aura_pool):
				var pending: Dictionary = _leases[lid]
				var pending_def: BuffDefinition = pending.definition
				var reason := &""
				if not pending.is_alias and not pending_def.on_expire_effects.is_empty() and not _expiry_bridge().supported(pending, _aura_world):
					reason = &"expiry_effect"
				elif CombatRuntime.cpu_closure:
					# No script dispatch between these tests. Borrowing invalidates
					# every cached answer before the next target is inspected.
					if frame.removed < 0:
						frame.removed = int(_aura_observable(buff_removed, &"_on_service_buff_removed"))
					if frame.removed:
						reason = &"expiry_removed"
					elif _groups.get(tid, {}).get(pending.group_key, {}).get("lease_ids", []).size() > 1:
						if frame.updated < 0:
							frame.updated = int(_aura_observable(buff_updated, &"_on_service_buff_updated"))
						if frame.updated: reason = &"expiry_updated"
					if reason == &"" and not pending_def.modifiers.is_empty():
						if frame.attribute < 0:
							frame.attribute = int(_aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed"))
						if frame.attribute: reason = &"expiry_attribute"
					if reason == &"" and not pending_def.controls.is_empty():
						if frame.control < 0: frame.control = int(control_service.control_changed.has_connections())
						if frame.control: reason = &"expiry_control"
				elif _aura_observable(buff_removed, &"_on_service_buff_removed"):
					reason = &"expiry_removed"
				elif (_groups.get(tid, {}).get(pending.group_key, {}).get("lease_ids", []).size() > 1
						and _aura_observable(buff_updated, &"_on_service_buff_updated")):
					reason = &"expiry_updated"
				elif not pending_def.modifiers.is_empty() and _aura_observable(attribute_service.attribute_changed, &"_on_attribute_changed"):
					reason = &"expiry_attribute"
				elif not pending_def.controls.is_empty() and control_service.control_changed.has_connections():
					reason = &"expiry_control"
				if reason != &"":
					if Pressure.enabled:
						Pressure.count(reason)
					if CombatRuntime.cpu_closure: frame.invalidate()
					_aura_pool.borrow(-tid, &"expiry")
	var due: Dictionary[int, bool] = frame.due
	var due_indexed := false
	var compacted_groups: Dictionary[int, bool] = frame.compacted
	for lid in expired_lids:
		if _leases.has(lid) and bool(_leases[lid].get("is_alias", false)):
			var alias_started := Pressure.expiry_begin()
			if not due_indexed:
				for due_lid in expired_lids:
					due[due_lid] = true
				due_indexed = true
			var alias: Dictionary = _leases[lid]
			if CombatCoverage.active: CombatCoverage.add_event("expirations", "alias")
			var lease_ids: Array = _groups[alias["target_id"]][alias["group_key"]]["lease_ids"]
			var primary_lid: int = lease_ids[0]
			var primary_due := due.has(primary_lid)
			if primary_due and not compacted_groups.has(primary_lid):
				# Keep survivor order for promotion and remove due aliases in one pass.
				var write := 1
				for i in range(1, lease_ids.size()):
					var member: int = lease_ids[i]
					if not due.has(member):
						lease_ids[write] = member
						write += 1
				lease_ids.resize(write)
				compacted_groups[primary_lid] = true
			Pressure.count("buff_expirations")
			_remove_lease_entry(lid, not primary_due, primary_due)
			Pressure.expiry_end(&"alias_cleanup_inclusive", alias_started)

	var offset := 0
	while offset < expired_lids.size():
		var lid := expired_lids[offset]
		if use_timed_store and _timed.by_lease.has(lid):
			if _timed.resume_prefix.is_valid() and _timed.cohort_crowds[_timed.by_lease[lid]] != null:
				var resumed: int = _timed.resume_prefix.call(self, expired_lids, offset)
				if resumed > 0:
					if Pressure.proof != null:
						for n in resumed:
							Pressure.proof.removed(expired_lids[offset + n])
					if _track_hit_traits_revision:
						hit_traits_revision += resumed
					if Pressure.enabled:
						Pressure.count_work(&"buff_expirations", resumed)
						if CombatCoverage.active: CombatCoverage.add_event("expirations", "control", resumed)
						Pressure.peak("native_stun_prefix", resumed)
					_timed.resumed_count += resumed
					offset += resumed
					continue
			Pressure.count("buff_expirations")
			if CombatCoverage.active: CombatCoverage.add_event("expirations", "control")
			_remove_control(_timed.by_lease[lid])
		elif _leases.has(lid):
			Pressure.count("buff_expirations")
			var exp_entry: Dictionary = _leases[lid]
			if CombatCoverage.active:
				var group: Dictionary = _groups.get(exp_entry.target_id, {}).get(exp_entry.group_key, {})
				if group.has("numeric"):
					CombatCoverage.pending_numeric[lid] = true
				else:
					CombatCoverage.add_event("expirations", "script" if exp_entry.target_id < 0 else "actor")
			var exp_def: BuffDefinition = exp_entry.get("definition") as BuffDefinition
			if exp_def != null and not bool(exp_entry.get("is_alias", false)) and not exp_def.on_expire_effects.is_empty():
				var exp_id: int = exp_entry.target_id
				if exp_id < 0 and is_instance_valid(_aura_pool):
					if _expiry_bridge().expire(exp_entry, _aura_world, -exp_id):
						if Pressure.enabled:
							Pressure.count("handle_expiry_damage")
						# Death may already have retired this entire generation.
						if is_same(_leases.get(lid), exp_entry):
							_remove_lease_entry(lid, true, false, true)
						if CombatCoverage.active: CombatCoverage.finish_numeric(lid)
						offset += 1
						continue
					_aura_pool.borrow(-exp_id, &"expiry_fallback")
				var exp_target: Object = _get_target(int(exp_entry["target_id"]))
				if is_instance_valid(exp_target) and (not exp_target.has_method(&"is_alive") or exp_target.call(&"is_alive")):
					var effect_started := Pressure.expiry_begin()
					_execute_effect_list(exp_def.on_expire_effects, exp_target, exp_def, exp_entry)
					Pressure.expiry_end(&"on_expire_effects", effect_started)
			if _leases.has(lid):
				_remove_lease_entry(lid, true, false, true)
			if CombatCoverage.active: CombatCoverage.finish_numeric(lid)
		offset += 1
	if CombatRuntime.cpu_closure:
		if CpuDetail.active: Pressure.count_work(&"buff_due_rows", expired_lids.size())
		_lifetimes.finish(frame)
	Pressure.end("buff_expiry", expiry_started)
	if profile_expiry:
		Pressure.expiry_depth -= 1
	if index_expiry:
		attribute_service.end_expiry_index()
	if index_display:
		_expiry_display_depth -= 1
		if _expiry_display_depth == 0:
			_expiry_display_groups.clear()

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
	BuffScriptRuntime._execute_periodic_effects(self, target, def, entry)


static var _bridge_script: Script


static func _expiry_bridge() -> Variant:
	if _bridge_script == null:
		_bridge_script = load("res://System/combat/native_buff_bridge.gd")
	return _bridge_script


func _execute_effect_list(effects: Array, target: Object, _def: BuffDefinition, entry: Dictionary, damage_scale: float = 1.0) -> void:
	BuffScriptRuntime._execute_effect_list(self, effects, target, _def, entry, damage_scale)


func get_group_stacks(target: Object, group_key: StringName) -> int:
	if not is_instance_valid(target):
		return 0
	var target_id: int = target.get_instance_id()
	if _timed.by_target.has(target_id):
		return int(_timed.groups[_timed.by_target[target_id]] == group_key)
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
	return _count_curses(target.get_instance_id())


func _count_curses(target_id: int) -> int:
	if _timed.by_target.has(target_id):
		return int(&"curse" in _timed.definitions[_timed.by_target[target_id]].tags)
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


# Publish only at group transitions. The pooled view already reflects all
# projected groups when bound. Passive aura layers cannot alter these fields.
func _publish_observed_status(tid: int, def: BuffDefinition, key: StringName) -> void:
	if tid <= 0 or not _attached.has(tid):
		return
	if (&"curse" not in def.tags and key != &"five_deity_burn" and def.hitch_share_ratio == 0.0
			and def.mana_shield_absorb_ratio == 0.0 and def.damage_threshold_to_detonate == 0.0):
		return
	if _aura_world.has_method(&"set_observed_status"):
		_hit_traits.erase(tid)
		_aura_world.set_observed_status(_attached[tid], _get_hit_traits(tid) != 0, _count_curses(tid) >= 2,
			has_active_group(instance_from_id(tid), &"five_deity_burn"))


func _invalidate_hit_traits(target_id: int) -> void:
	_hit_traits.erase(target_id)
	if _track_hit_traits_revision:
		hit_traits_revision += 1


func hit_traits_for_damage(target_id: int) -> int:
	return _get_hit_traits(target_id)


func _get_hit_traits(target_id: int) -> int:
	if not _groups.has(target_id):
		return 0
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
	BuffEventDispatcher.notify_damage_taken(self, target, dmg)


# Membership, rather than final speed alone, drives pantheon effects.
# Haste can offset a slow while the debuff group remains active.
func _publish_slow(target: Object, active: bool) -> void:
	if is_instance_valid(target) and target.has_method(&"sync_recovery_row"):
		var rt: Variant = target.runtime
		if rt != null and rt.vitals != null:
			rt.vitals.set_slow_group(rt.vitals_handle, active)


func has_active_group(target: Object, group_key: StringName) -> bool:
	if not is_instance_valid(target):
		return false
	var target_id: int = target.get_instance_id()
	if _timed.by_target.has(target_id):
		var i: int = _timed.by_target[target_id]
		return _timed.groups[i] == group_key
	return _groups.has(target_id) and _groups[target_id].has(group_key) and not _groups[target_id][group_key]["lease_ids"].is_empty()


func remove_group(target: Object, group_key: StringName) -> int:
	if not is_instance_valid(target):
		return 0
	var target_id: int = target.get_instance_id()
	if _timed.by_target.has(target_id):
		var i: int = _timed.by_target[target_id]
		if _timed.groups[i] != group_key:
			return 0
		_remove_control(i)
		return 1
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


## Publish the committed group and status flags before observers, including
## a synchronous spawn, heal or removal in the same callback. No per-frame
## scan, extra signal listener or mirror lease for a native enemy.
func _publish_script_recovery(target: Object) -> void:
	BuffProxyBridge._publish_script_recovery(self, target)


func has_active_burn(target: Object) -> bool:
	if not is_instance_valid(target):
		return false
	var target_id := target.get_instance_id()
	if _timed.by_target.has(target_id):
		var index: int = _timed.by_target[target_id]
		return "burn" in str(_timed.groups[index]).to_lower() or "burn" in str(_timed.definitions[index].buff_id).to_lower()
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


func get_group_display_definition(target: Object, group_key: StringName) -> BuffDefinition:
	return BuffPresentation.get_group_display_definition(self, target, group_key)


func _shared_display_definition(target_id: int, group_key: StringName, lease_ids: Array) -> BuffDefinition:
	return BuffPresentation._shared_display_definition(self, target_id, group_key, lease_ids)


func get_group_snapshot(target: Object, group_key: StringName) -> Dictionary:
	return BuffPresentation.get_group_snapshot(self, target, group_key)


func _snapshot(group_key: StringName, def: BuffDefinition, best_remaining: float, duration: float, stacks: int, is_timed: bool) -> Dictionary:
	return BuffPresentation._snapshot(self, group_key, def, best_remaining, duration, stacks, is_timed)


func _pick_display_entry(lease_ids: Array, stacking: int) -> Dictionary:
	return BuffPresentation._pick_display_entry(self, lease_ids, stacking)


func _display_strength(entry: Dictionary) -> float:
	return BuffPresentation._display_strength(self, entry)


func _is_stronger_entry(cand: Dictionary, current: Dictionary) -> bool:
	return BuffPresentation._is_stronger_entry(self, cand, current)


# Snapshot only event data before a shell break or a lethal hit. Group order,
# duplicate group names and the strongest display lease match the HUD snapshots.
func capture_damage_tags(target_id: int, tags: Array[StringName], stacks: Dictionary) -> void:
	var row: int = _timed.by_target.get(target_id, -1)
	if row >= 0:
		_append_damage_tags(_timed.groups[row], _timed.definitions[row], 1, tags, stacks)
		return
	var groups: Variant = _groups.get(target_id)
	if groups == null:
		return
	for key in groups:
		var group: Dictionary = groups[key]
		var ids: Array = group.lease_ids
		if ids.is_empty():
			continue
		var display := _pick_display_entry(ids, group.stacking)
		var definition: BuffDefinition = display.get("definition", group.definition)
		_append_damage_tags(key, definition, ids.size(), tags, stacks)


static func _append_damage_tags(key: StringName, definition: BuffDefinition, count: int,
		tags: Array[StringName], stacks: Dictionary) -> void:
	tags.append(key)
	stacks[key] = count if (definition.stacking == CombatTypes.StackingPolicy.STACK
			or definition.stacking == CombatTypes.StackingPolicy.INDEPENDENT) else 1
	for tag in definition.tags:
		if tag not in tags:
			tags.append(tag)


func get_active_buff_snapshots(target: Object) -> Array[Dictionary]:
	return BuffPresentation.get_active_buff_snapshots(self, target)


# Three independent LIFO scratch ranges. A removal can synchronously kill
# another owner and a death effect can start another chain. Never keep a
# mutable dictionary iterator alive across either callback boundary.
var _clear_keys: Array = []
var _clear_lids := PackedInt64Array()
var _death_entries: Array = []
var _key_top := 0
var _lid_top := 0
var _trigger_top := 0
var cleanup_growths := 0


func reserve_cleanup(rows: int) -> void:
	if rows > _clear_keys.size():
		_clear_keys.resize(rows)
		_clear_lids.resize(rows)
		_death_entries.resize(rows * 2)


func clear_target(target_id: int) -> void:
	if _timed.by_target.has(target_id):
		_remove_control(_timed.by_target[target_id])
	_hard_control_windows.erase(target_id)
	if _groups.has(target_id):
		var key_base := _key_top
		var groups: Dictionary = _groups[target_id]
		var required := key_base + groups.size()
		if required > _clear_keys.size():
			reserve_cleanup(maxi(required, maxi(16, _clear_keys.size() * 2)))
			cleanup_growths += 1
		for key in groups:
			_clear_keys[_key_top] = key
			_key_top += 1
		for k in range(key_base, _key_top):
			var key: StringName = _clear_keys[k]
			_clear_keys[k] = null
			if not _groups.has(target_id) or not _groups[target_id].has(key):
				continue
			var lids: Array = _groups[target_id][key]["lease_ids"]
			if lids.size() == 1:
				_remove_lease_entry(int(lids[0]))
				continue
			var base := _lid_top
			required = base + lids.size()
			if required > _clear_lids.size():
				reserve_cleanup(maxi(required, _clear_lids.size() * 2))
				cleanup_growths += 1
			for lid in lids:
				_clear_lids[_lid_top] = lid
				_lid_top += 1
			for j in range(base, _lid_top):
				_remove_lease_entry(_clear_lids[j])
			_lid_top = base
		_key_top = key_base
	attribute_service.clear_target(target_id)
	control_service.clear_target(target_id)
	if _index_auras and _groups.has(target_id):
		for key in _groups[target_id]:
			_unindex_stack(target_id, key)
	if _groups.has(target_id) and _groups[target_id].has(&"move_slow"):
		_publish_slow(_get_target(target_id), false)
	_groups.erase(target_id)
	_targets.erase(target_id)
	_hooked_targets.erase(target_id)


func _resolve_presentation_port() -> PresentationPort:
	return BuffPresentation._resolve_presentation_port(self)


func _stop_entry_cues(entry: Dictionary, reason: StringName = &"buff_removed") -> void:
	BuffPresentation._stop_entry_cues(self, entry, reason)


func clear_all() -> void:
	_aura_scan_serial += 1
	_leaving_handles.clear()
	for h in _passive:
		for group in _passive[h].values():
			if group.has("slows"):
				for claim in group.slows.values():
					_aura_world.release_ordered_buff(claim[0], false)
			elif group.has("numeric"):
				_aura_world.release_ordered_buff(group.numeric, false)
			else:
				_aura_world.leave_handle_aura(h, _leases[group.lease_ids[0]].spec)
	_passive.clear()
	_aura_layers.clear()
	_attached.clear()
	control_service.world_controls.clear()
	_views.clear()
	_aura_world = null
	_aura_catalog = null
	_aura_battle = null
	_aura_pool = null
	_timed = TimedStore.new()
	_hit_traits.clear()
	if _track_hit_traits_revision:
		hit_traits_revision += 1
	_burn_cache.clear()
	_validated_assets.clear()
	_asset_validation_epoch += 1
	_slow_origin.clear()
	_resist_def_cache.clear()
	_slow_by_resistance.clear()
	_lifetimes.clear()
	_stack_sources.clear()
	_source_present_lids.clear()
	if _timeline != null:
		_timeline.clear()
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
	_stun_controls.ids.clear()
	_stun_controls.generations.clear()
	_free_stuns.clear()
	_groups.clear()
	_aura_members.clear()
	_targets.clear()
	_hooked_targets.clear()
	_source_leases.clear()
	_hooked_sources.clear()
	attribute_service.clear_all()
	control_service.clear_all()


func _remove_lease_entry(lid: int, notify_update := true, alias_already_unlinked := false, expired := false) -> void:
	BuffEventDispatcher._remove_lease_entry(self, lid, notify_update, alias_already_unlinked, expired)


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
	return lid


func _is_immune(target: Object, definition: BuffDefinition) -> bool:
	return BuffScriptRuntime._is_immune(self, target, definition)


func _source_weakref(source_token: Variant) -> WeakRef:
	return preload("res://System/combat/unit_reference.gd").of(source_token) if source_token is Object else null


func _normalize_source_key(source_token: Variant) -> Variant:
	if source_token is Object and is_instance_valid(source_token):
		return (source_token as Object).get_instance_id()
	return source_token


func _ensure_target_hooks(target: Object, target_id: int) -> void:
	BuffEventDispatcher._ensure_target_hooks(self, target, target_id)


func _on_unit_target_ended(unit: Object) -> void:
	BuffEventDispatcher._on_unit_target_ended(self, unit)


func _on_target_ended(_arg: Variant, target_id: int) -> void:
	BuffEventDispatcher._on_target_ended(self, _arg, target_id)


func _on_target_tree_exiting(target_id: int) -> void:
	BuffEventDispatcher._on_target_tree_exiting(self, target_id)


func _register_source_hook(source_token: Variant, lid: int, definition: BuffDefinition) -> void:
	BuffEventDispatcher._register_source_hook(self, source_token, lid, definition)


func _on_source_logical_death(_source: Variant, source_id: int) -> void:
	BuffEventDispatcher._on_source_logical_death(self, _source, source_id)


func _on_source_tree_exiting(source_id: int) -> void:
	BuffEventDispatcher._on_source_tree_exiting(self, source_id)


## A strongest-wins group must have exactly one comparison domain.
## Restore all prior claims before accepting a script-only modifier.
func _materialize_slows(target: Object, tid: int, group: Dictionary) -> void:
	BuffProxyBridge._materialize_slows(self, target, tid, group)


func _reapply_entry_effects(entry: Dictionary, target: Object, group_key: StringName, definition: BuffDefinition) -> void:
	BuffScriptRuntime._reapply_entry_effects(self, entry, target, group_key, definition)


func _definition_effects_differ(a: BuffDefinition, b: BuffDefinition) -> bool:
	return BuffScriptRuntime._definition_effects_differ(self, a, b)


func _get_target(target_id: int) -> Object:
	if not _targets.has(target_id):
		return null
	var wr: WeakRef = _targets[target_id]
	return wr.get_ref() if wr != null else null
