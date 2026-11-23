extends RefCounted

const STREAK_WINDOW := 2.0
const STREAK_MILESTONES := [5, 10, 20]

var _event_serial := 0
var session_id: int = 0
var session_seed: int = 0
var rng := RandomNumberGenerator.new()
var triggers := preload("res://System/combat/battle_trigger_queue.gd").new()
var rules := RuleService.new()
var synergies := SynergyService.new()
var draft := CardDraftService.new(rng)
var _scoped_bundles: Dictionary = {}
var _unit_bundles: Dictionary = {}  # unit_id -> Array[{bundle, key, scope}]
var _persistent_scopes: Array[CombatTypes.LeaseScope] = []
var _units: Dictionary[int, WeakRef] = {}
var _ally_units: Dictionary[int, WeakRef] = {}

var global_stats: Dictionary[StringName, float] = {
	&"wave_reward_base": 45.0,
	&"sell_refund_ratio": 0.5,
	&"tree_damage_block_per_wave": 0.0,
}
var free_build_vouchers: Dictionary[StringName, int] = {}
var kill_streak: int = 0
var streak_timer: float = 0.0
var _wave_streak_reached: Dictionary[int, bool] = {}

var _attribute_service: AttributeService = null
var _control_service: ControlService = null
var _presentation_port: PresentationPort = null
var _local_ticker: CombatTicker = null


func _init(id: int, seed_value: int = 0, attr_svc: AttributeService = null, ctrl_svc: ControlService = null) -> void:
	session_id = id
	session_seed = seed_value if seed_value != 0 else (id * 2654435761)
	rng.seed = session_seed
	_attribute_service = attr_svc
	_control_service = ctrl_svc


func _get_attribute_service() -> AttributeService:
	if _attribute_service != null:
		return _attribute_service
	if is_instance_valid(SystemUtil.buff_system):
		return SystemUtil.buff_system.attribute_service
	return null


func _get_control_service() -> ControlService:
	if _control_service != null:
		return _control_service
	if is_instance_valid(SystemUtil.buff_system):
		return SystemUtil.buff_system.control_service
	return null


func _get_presentation_port() -> PresentationPort:
	if is_instance_valid(SystemUtil.skill_system) and SystemUtil.skill_system.presentation_port != null:
		return SystemUtil.skill_system.presentation_port
	if _presentation_port == null:
		_presentation_port = PresentationPort.new()
	return _presentation_port


func _get_ticker() -> CombatTicker:
	if is_instance_valid(SystemUtil.skill_system) and SystemUtil.skill_system.combat_ticker != null:
		return SystemUtil.skill_system.combat_ticker
	if _local_ticker == null:
		_local_ticker = CombatTicker.new()
	return _local_ticker


func register_unit(unit: BaseUnit) -> void:
	if not is_instance_valid(unit):
		return
	var id := unit.get_instance_id()
	if _units.has(id):
		return
	_units[id] = weakref(unit)
	if unit.player_group == 0:
		_ally_units[id] = weakref(unit)
	unit.runtime.session_id = session_id
	unit.runtime.instance_id = id
	unit.logical_death.connect(_on_unit_left.bind(id), CONNECT_ONE_SHOT)
	unit.tree_exiting.connect(_on_unit_tree_exiting.bind(id), CONNECT_ONE_SHOT)
	if unit.player_group == 0:
		for subscription in _scoped_bundles.values():
			_mount_scoped_bundle(subscription, unit)
		recompute_synergies()


func _release_unit_bundles(id: int) -> void:
	if not _unit_bundles.has(id):
		return
	var entries: Array = _unit_bundles[id]
	for entry in entries:
		var scope: CombatTypes.LeaseScope = entry.get("scope") as CombatTypes.LeaseScope
		if scope != null:
			scope.release_all()
	_unit_bundles.erase(id)


func _on_unit_left(_unit: BaseUnit, id: int) -> void:
	_release_unit_bundles(id)
	for subscription in _scoped_bundles.values():
		var mounts: Dictionary = subscription.mounts
		if mounts.has(id):
			mounts[id].release_all()
			mounts.erase(id)
	var was_ally := _ally_units.has(id)
	_units.erase(id)
	_ally_units.erase(id)
	if was_ally:
		recompute_synergies()


func _on_unit_tree_exiting(id: int) -> void:
	_release_unit_bundles(id)
	for subscription in _scoped_bundles.values():
		var mounts: Dictionary = subscription.mounts
		if mounts.has(id):
			mounts[id].release_all()
			mounts.erase(id)
	var was_ally := _ally_units.has(id)
	_units.erase(id)
	_ally_units.erase(id)
	if was_ally:
		recompute_synergies()


func apply_unit_bundle(bundle: ModifierBundle, target: Object, key: String = "") -> CombatTypes.LeaseScope:
	if bundle == null or not is_instance_valid(target):
		return CombatTypes.LeaseScope.new()
	var tid: int = target.get_instance_id()
	var inst_key := "%s:%d" % [key, tid] if not key.is_empty() else ""
	var scope := apply_bundle(bundle, target, inst_key)
	if not _unit_bundles.has(tid):
		_unit_bundles[tid] = []
	(_unit_bundles[tid] as Array).append({"bundle": bundle, "key": key, "scope": scope})
	return scope


func transfer_unit_state(old_unit: BaseUnit, new_unit: BaseUnit) -> void:
	if not is_instance_valid(old_unit) or not is_instance_valid(new_unit):
		return
	register_unit(new_unit)
	var old_id: int = old_unit.get_instance_id()
	if _unit_bundles.has(old_id):
		var carried: Array = (_unit_bundles[old_id] as Array).duplicate()
		_release_unit_bundles(old_id)
		for entry in carried:
			var b: ModifierBundle = entry.get("bundle") as ModifierBundle
			var k: String = str(entry.get("key", ""))
			if b != null:
				apply_unit_bundle(b, new_unit, k)


func get_active_allies() -> Array:
	var result: Array = []
	for id in _ally_units.keys():
		var wr: WeakRef = _ally_units[id]
		var u = wr.get_ref() if wr != null else null
		if is_instance_valid(u) and (not u.has_method(&"is_alive") or u.call(&"is_alive")):
			result.append(u)
	return result


func recompute_synergies() -> void:
	synergies.recompute(get_active_allies(), Callable(self, &"apply_bundle"))


func apply_bundle(bundle: ModifierBundle, target: Object = null, instance_key: String = "") -> CombatTypes.LeaseScope:
	var scope := CombatTypes.LeaseScope.new()
	if bundle == null:
		return scope
	var attr_svc := _get_attribute_service()
	var ctrl_svc := _get_control_service()

	if is_instance_valid(target) and attr_svc != null:
		for mod in bundle.stat_modifiers:
			if mod == null:
				continue
			var a_lease := attr_svc.acquire_modifier(target, mod.attribute, mod.op, mod.value, bundle.bundle_id)
			if a_lease.is_valid():
				scope.track(a_lease, Callable(attr_svc, &"release"))

	if is_instance_valid(target) and ctrl_svc != null:
		for cap in bundle.control_locks:
			var c_lease := ctrl_svc.acquire(target, cap)
			if c_lease.is_valid():
				scope.track(c_lease, Callable(ctrl_svc, &"release"))

	for idx in bundle.trigger_rules.size():
		var rule: TriggerRuleDefinition = bundle.trigger_rules[idx]
		if rule == null:
			continue
		var rkey := "%s:%d" % [instance_key, idx] if not instance_key.is_empty() else ""
		var r_lease := rules.register_rule(rule, target, rkey)
		if r_lease.is_valid():
			scope.track(r_lease, Callable(rules, &"release"))

	if is_instance_valid(target) and not bundle.cues.is_empty():
		var port := _get_presentation_port()
		var cue_ctx := ExecutionContext.create_for_cast(session_id, 0, target, target)
		for cue in bundle.cues:
			if cue is PresentationDefinition:
				var handle: Dictionary = port.emit(cue as PresentationDefinition, cue_ctx)
				if not handle.is_empty():
					var c_lease := CombatTypes.Lease.create(int(handle.get("id", 0)), int(handle.get("generation", 0)), &"cue")
					scope.track(c_lease, func(_l: CombatTypes.Lease) -> void:
						port.stop(handle, &"bundle_released")
					)

	if is_instance_valid(target) and bundle.aura_buff != null:
		var emitter := AreaEffectEmitter.new()
		emitter.radius = bundle.aura_radius if bundle.aura_radius > 0.0 else 4.0
		emitter.on_enter_damage_once = false
		emitter.on_enter_buff = bundle.aura_buff
		if bundle.aura_selector != null:
			emitter.targets = bundle.aura_selector
		else:
			var default_sel := TargetSelector.new()
			default_sel.team = CombatTypes.TeamFilter.ALLY
			default_sel.exclude_source = true
			emitter.targets = default_sel
		var origin_pos: Vector3 = (target as Node3D).global_position if (target is Node3D and (target as Node3D).is_inside_tree()) else Vector3.ZERO
		var aura_ctx := ExecutionContext.create_for_cast(session_id, 0, target, null, origin_pos)
		var aura_rt := emitter.create_runtime(aura_ctx)
		if aura_rt != null:
			aura_rt.start(aura_ctx)
			var aura_zone := _AuraZoneAdapter.new(aura_rt, aura_ctx, target)
			_get_ticker().register_zone(aura_zone, 0)
			var a_id := aura_rt.get_instance_id()
			var aura_lease := CombatTypes.Lease.create(a_id if a_id > 0 else 1, 1, &"aura")
			scope.track(aura_lease, func(_l: CombatTypes.Lease) -> void:
				aura_zone.cancel(&"bundle_released")
			)

	return scope


func install_scoped_bundle(bundle: ModifierBundle, key: String, tower_type: StringName = &"") -> bool:
	if bundle == null or _scoped_bundles.has(key):
		return false
	if bundle.stat_modifiers.is_empty() and bundle.control_locks.is_empty() and bundle.trigger_rules.is_empty():
		return false
	var subscription := {"bundle": bundle, "tower_type": tower_type, "key": key, "mounts": {}}
	_scoped_bundles[key] = subscription
	var scope := CombatTypes.LeaseScope.new()
	for index in bundle.trigger_rules.size():
		var rule := bundle.trigger_rules[index]
		if rule == null:
			continue
		var scoped := rule.duplicate() as TriggerRuleDefinition
		scoped.scope = TriggerRuleDefinition.RuleScope.GLOBAL if tower_type == &"" else TriggerRuleDefinition.RuleScope.TOWER_TYPE
		scoped.tower_type_filter = tower_type
		scope.track(rules.register_rule(scoped, null, "%s:%d" % [key, index]), Callable(rules, &"release"))
	track_persistent_scope(scope)
	for unit in get_active_allies():
		_mount_scoped_bundle(subscription, unit)
	return true


func _mount_scoped_bundle(subscription: Dictionary, unit: BaseUnit) -> void:
	var tower_type: StringName = subscription.tower_type
	if tower_type != &"" and (unit.clazz == null or StringName(unit.clazz.clz_name) != tower_type):
		return
	var bundle: ModifierBundle = subscription.bundle
	var unit_bundle := ModifierBundle.new()
	unit_bundle.bundle_id = bundle.bundle_id
	unit_bundle.stat_modifiers = bundle.stat_modifiers
	unit_bundle.control_locks = bundle.control_locks
	subscription.mounts[unit.get_instance_id()] = apply_bundle(unit_bundle, unit)


func emit_combat_event(event_name: StringName, payload: CombatEventPayload) -> int:
	if rules.presentation_port == null:
		rules.presentation_port = _get_presentation_port()
	if payload == null:
		payload = CombatEventPayload.create(event_name)
	else:
		payload.event_name = event_name
	_event_serial += 1
	payload.event_id = _event_serial
	payload.session_id = session_id
	if payload.root_id.is_empty():
		payload.root_id = "%d:event:%d" % [session_id, _event_serial]
	return rules.dispatch(payload, triggers)


func record_kill(payload: CombatEventPayload) -> void:
	emit_combat_event(&"on_unit_killed", payload)
	kill_streak += 1
	streak_timer = STREAK_WINDOW
	for milestone in STREAK_MILESTONES:
		if kill_streak >= milestone and not _wave_streak_reached.has(milestone):
			_wave_streak_reached[milestone] = true
			var streak_payload := CombatEventPayload.create(
				&"on_kill_streak",
				"streak:%d:%d" % [session_id, milestone],
				payload.source,
				payload.target,
				payload.depth,
				{"streak": milestone}
			)
			streak_payload.position = payload.position
			emit_combat_event(&"on_kill_streak", streak_payload)


var _tree_block_spent := 0


func adjust_leak_damage(amount: int) -> int:
	var available := maxi(0, floori(global_stats.get(&"tree_damage_block_per_wave", 0.0)) - _tree_block_spent)
	var blocked := mini(maxi(0, amount), available)
	_tree_block_spent += blocked
	return maxi(0, amount - blocked)


func on_wave_start(wave_index: int) -> void:
	_tree_block_spent = 0
	kill_streak = 0
	streak_timer = 0.0
	_wave_streak_reached.clear()
	rules.reset_wave_counters()
	for id in _units.keys():
		var wr: WeakRef = _units[id]
		var u = wr.get_ref() if wr != null else null
		if is_instance_valid(u) and u.get(&"runtime") != null:
			u.runtime.reset_wave_flags()
	emit_combat_event(&"on_wave_start", CombatEventPayload.create(&"on_wave_start", "wave:%d" % wave_index, null, null, 0, {"wave_index": wave_index}))


func advance(delta: float, ticker: CombatTicker, statuses: BuffService) -> void:
	ticker.advance(delta)
	statuses.advance(delta)
	advance_rules_only(delta)


func advance_rules_only(delta: float) -> void:
	if _local_ticker != null:
		_local_ticker.advance(delta)
	if streak_timer > 0.0:
		streak_timer = maxf(0.0, streak_timer - delta)
		if streak_timer <= 0.0:
			kill_streak = 0
	rules.advance(delta)
	triggers.advance()


func track_persistent_scope(scope: CombatTypes.LeaseScope) -> void:
	if scope != null:
		_persistent_scopes.append(scope)


func clear() -> void:
	if _local_ticker != null:
		_local_ticker.cancel_all(&"session_reset")
	for uid in _unit_bundles.keys():
		_release_unit_bundles(int(uid))
	_unit_bundles.clear()
	for subscription in _scoped_bundles.values():
		for scope in subscription.mounts.values():
			scope.release_all()
	_scoped_bundles.clear()
	for scope in _persistent_scopes:
		if scope != null:
			scope.release_all()
	_persistent_scopes.clear()
	draft.clear()
	synergies.clear()
	rules.clear()
	triggers.clear()
	_units.clear()
	_ally_units.clear()
	_wave_streak_reached.clear()
	free_build_vouchers.clear()
	kill_streak = 0
	streak_timer = 0.0


class _AuraZoneAdapter extends RefCounted:
	var zone_key: String = ""
	var _rt: EffectRuntime
	var _ctx: ExecutionContext
	var _host_ref: WeakRef

	func _init(rt: EffectRuntime, ctx: ExecutionContext = null, host: Object = null) -> void:
		_rt = rt
		_ctx = ctx
		_host_ref = weakref(host) if is_instance_valid(host) else null

	func is_finished() -> bool:
		return _rt == null or _rt.disposed

	func advance(delta: float) -> void:
		if _rt != null and not _rt.disposed:
			if _ctx != null and _host_ref != null:
				var host: Object = _host_ref.get_ref()
				if is_instance_valid(host) and host is Node3D and (host as Node3D).is_inside_tree():
					_ctx.params[&"position"] = (host as Node3D).global_position
			_rt.advance(delta)

	func cancel(_reason: StringName = &"cancelled") -> void:
		if _rt != null:
			_rt.dispose()
			_rt = null
