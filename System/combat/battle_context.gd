extends RefCounted
const CombatCoverage = preload("res://System/combat/combat_coverage.gd")

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

signal blessing_draft_requested(trigger_kind: StringName, pick_count: int, min_rarity: int)

const WorldPose = preload("res://System/unit_system/world_pose.gd")
const STREAK_WINDOW := 2.0
const STREAK_MILESTONES := [5, 10, 20]
const KILL_BLESSING_THRESHOLDS := [
	20, 52, 92, 145, 210, 290, 385, 495, 620, 760, 915, 1085, 1275, 1485, 1715, 1965,
	2240, 2540, 2860, 3200, 3560, 3940, 4340, 4760,
]
const WAVE_BLESSING_TRIGGERS := [3, 6, 9, 12, 15, 18, 21, 24, 27, 30, 33, 36, 39]
const WaveClearGoldEffectScript = preload("res://System/combat/effects/wave_clear_gold_effect.gd")
const CombatRng = preload("res://System/combat/combat_rng.gd")

var _event_serial := 0
var session_id: int = 0
# Created once for the owning level. No global World survives session reset.
var world: Variant
var combat_specs: Variant
var accepting_events := true
static var _flat_unit_control := CombatRuntime.has(&"flat-unit-control")
var use_rule_event_shortcut := "--no-rule-event-shortcut" not in OS.get_cmdline_user_args()
var session_seed: int = 0
var rng := RandomNumberGenerator.new()
var combat_rng := RandomNumberGenerator.new()
var triggers := preload("res://System/combat/battle_trigger_queue.gd").new()
var rules := RuleService.new()
var synergies := SynergyService.new()
var draft := CardDraftService.new(rng)
var _scoped_bundles: Dictionary = {}
var _mounted_units := {}
var _self_reference: WeakRef
var _unit_bundles: Dictionary = {}  # unit_id -> Array[{bundle, key, scope}]
var _persistent_scopes: Array[CombatTypes.LeaseScope] = []
var _synergy_global_stats: Dictionary = {}  # synergy_id -> Dictionary[StringName, float]
var buff_service: BuffService = null
var _economy_port_ref: WeakRef = null
var _population_port: Object = null
var _advancing_with_statuses: bool = false
var _units: Dictionary[int, WeakRef] = {}
var _ally_units: Dictionary[int, WeakRef] = {}

var global_stats: Dictionary[StringName, float] = {
	&"wave_reward_base": 45.0,
	&"wave_reward_per_wave": 7.0,
	&"sell_refund_ratio": 0.5,
	&"tree_damage_block_per_wave": 0.0,
	&"armor_min_damage_ratio": 0.0,
	&"burn_blocks_regen": 0.0,
	&"kill_count_mult": 0.0,
	&"drop_rate_mult": 0.0,
	&"merge_great_bonus": 0.0,
	&"jam_resist_pct": 0.0,
	&"enemy_shell_suppress_pct": 0.0,
	&"slow_armor_erode": 0.0,
	&"crisis_slow_boost": 0.0,
	&"bounce_damage_retention": 1.0,
	&"shell_broken_gold": 0.0,
	&"exp_gain_mult": 0.0,
}
var free_build_vouchers: Dictionary[StringName, int] = {}
var kill_streak: int = 0
var streak_timer: float = 0.0
var _wave_streak_reached: Dictionary[int, bool] = {}
var total_kills: int = 0
var effective_kill_progress: float = 0.0
var _next_kill_threshold_idx: int = 0
static var next_session_seed: int = 0
var damage_monitor: Callable
var leak_monitor: Callable
var current_wave_index: int = 1

var _attribute_service: AttributeService = null
var _control_service: ControlService = null
var _presentation_port: PresentationPort = null
var _local_ticker: CombatTicker = null


func _init(id: int, seed_value: int = 0, attr_svc: AttributeService = null, ctrl_svc: ControlService = null) -> void:
	session_id = id
	if seed_value == 0 and next_session_seed != 0:
		seed_value = next_session_seed
		next_session_seed = 0
	session_seed = seed_value if seed_value != 0 else (id * 2654435761)
	rng.seed = session_seed
	combat_rng.seed = session_seed ^ 0x517CC1B7
	CombatRng.current = combat_rng
	_attribute_service = attr_svc
	_control_service = ctrl_svc
	rules.set_battle_context(self)


func open_world() -> void:
	if world != null or not CombatRuntime.has(&"native-vitals"):
		return
	var instance: Variant = ClassDB.instantiate(&"TDCombatWorld")
	if instance != null and instance.start_session(session_id, 2048):
		world = instance
	else:
		push_error("TDCombatWorld session creation failed")


func register_wave_specs(waves: Array, extra_roots: Array = []) -> bool:
	if world == null:
		return true
	var catalog: Variant = load("res://System/combat/combat_spec_registry.gd").new()
	if not catalog.compile_waves(waves, extra_roots):
		push_error("Campaign specification errors " + str(catalog.errors))
		return false
	if not world.register_specs(catalog.SCHEMA, catalog.enemy_rows, catalog.buff_rows, catalog.modifier_rows):
		push_error("Campaign specification ABI mismatch")
		return false
	combat_specs = catalog
	return true


func set_economy_port(port: Object) -> void:
	_economy_port_ref = weakref(port) if is_instance_valid(port) else null


func set_population_port(port: Object) -> void:
	_population_port = port


func set_buff_service(svc: BuffService) -> void:
	buff_service = svc


func resolve_buff_service() -> BuffService:
	if buff_service != null:
		return buff_service
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(su) and su.get(&"buff_system") != null:
			return su.get(&"buff_system").get(&"buff_service") as BuffService
	return null


func grant_feathers(delta: int) -> bool:
	if delta == 0:
		return false
	var port: Variant = _economy_port_ref.get_ref() if _economy_port_ref != null else null
	if not is_instance_valid(port):
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
			if is_instance_valid(sos) and sos.get(&"main") != null:
				port = sos.get(&"main").get(&"player_controller")
	if is_instance_valid(port) and port.has_method(&"set_money"):
		port.call(&"set_money", self, maxi(0, int(port.get(&"money")) + delta))
		return true
	return false


func reset_population_grace() -> void:
	if _population_port != null and _population_port.has_method(&"reset_grace"):
		_population_port.call(&"reset_grace")
		return
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
		if is_instance_valid(sos) and sos.get(&"main") != null:
			var lc: Variant = sos.get(&"main").get(&"level_controller")
			var lvl: Variant = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
			if is_instance_valid(lvl) and lvl.get(&"wave_manager") != null:
				var pop_svc: Variant = lvl.get(&"wave_manager").get(&"population_service")
				if pop_svc != null and pop_svc.has_method(&"reset_grace"):
					pop_svc.call(&"reset_grace")


func is_population_crisis(threshold_ratio: float = 0.60) -> bool:
	var pop_svc: Variant = _population_port
	if pop_svc == null:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
			if is_instance_valid(sos) and sos.get(&"main") != null:
				var lc: Variant = sos.get(&"main").get(&"level_controller")
				var lvl: Variant = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
				if is_instance_valid(lvl) and lvl.get(&"wave_manager") != null:
					pop_svc = lvl.get(&"wave_manager").get(&"population_service")
	if pop_svc == null:
		return false
	var max_pop := int(pop_svc.get(&"max_population"))
	if max_pop <= 0:
		return false
	return float(int(pop_svc.get(&"current_population"))) / float(max_pop) >= threshold_ratio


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
	if not accepting_events or not is_instance_valid(unit) or not unit.is_alive() or unit.is_queued_for_deletion():
		return
	if unit.has_method(&"activate_combat") and unit.get(&"lifecycle_phase") == BaseUnit.LifecyclePhase.CONSTRUCTED:
		if not bool(unit.call(&"activate_combat", null)):
			return
	var id := unit.get_instance_id()
	if _units.has(id):
		return
	_units[id] = preload("res://System/combat/unit_reference.gd").of(unit)
	var is_illu: bool = unit.get(&"is_illusion") == true
	if unit.player_group == 0 and not is_illu:
		_ally_units[id] = _units[id]
		_allies_cache_dirty = true
	unit.runtime.session_id = session_id
	unit.runtime.instance_id = id
	if _self_reference == null:
		_self_reference = weakref(self)
	unit.set_meta(&"_combat_context_ref", _self_reference)
	if _flat_unit_control:
		var control := _get_control_service()
		if control != null:
			control.register_unit_target(unit, unit.update_control_block_mask, unit._on_control_state_changed)
		var buffs := resolve_buff_service()
		if buffs != null and buffs.control_service != control:
			buffs.control_service.register_unit_target(unit, unit.update_control_block_mask, unit._on_control_state_changed)
	unit.logical_death.connect(_on_unit_left, CONNECT_ONE_SHOT)
	unit.tree_exiting.connect(_on_unit_tree_exiting.bind(id), CONNECT_ONE_SHOT)
	if unit.player_group == 0 and not is_illu:
		var attr_svc := _get_attribute_service()
		if attr_svc != null and unit.get(&"runtime") != null:
			unit.runtime.sync_attribute_leases(unit, attr_svc)
		if unit.clazz != null and unit.clazz.get(&"attack_orb") != null and unit.get(&"runtime") != null:
			unit.runtime.register_attack_orb("clazz_orb", unit.clazz.get(&"attack_orb"), true)
		for subscription in _scoped_bundles.values():
			_mount_scoped_bundle(subscription, unit)
		_mount_unit_declarative_economy_bundle(unit)
		recompute_synergies()
	elif unit.player_group != 0 and unit.clazz != null:
		var init_buffs: Variant = unit.clazz.get(&"initial_buffs")
		var bs := resolve_buff_service()
		if bs != null and init_buffs is Array:
			for b_def in init_buffs:
				if b_def is BuffDefinition:
					bs.acquire(b_def as BuffDefinition, unit, unit)


func _mount_unit_declarative_economy_bundle(unit: BaseUnit) -> void:
	if not is_instance_valid(unit) or unit.clazz == null:
		return
	var base_g: int = int(unit.clazz.get(&"wave_clear_gold_base")) if unit.clazz.get(&"wave_clear_gold_base") != null else 0
	var per_star_g: int = int(unit.clazz.get(&"wave_clear_gold_per_star")) if unit.clazz.get(&"wave_clear_gold_per_star") != null else 0
	if base_g <= 0 and per_star_g <= 0:
		return
	var eff := WaveClearGoldEffectScript.new()
	eff.base_gold = base_g
	eff.per_star_gold = per_star_g
	var rule := TriggerRuleDefinition.new()
	rule.rule_id = &"unit_wave_clear_gold"
	rule.event_name = &"on_wave_clear"
	rule.scope = TriggerRuleDefinition.RuleScope.GLOBAL
	rule.effects.assign([eff])
	var bundle := ModifierBundle.new()
	bundle.bundle_id = &"unit_wave_clear_gold"
	bundle.trigger_rules.assign([rule])
	apply_unit_bundle(bundle, unit, "wave_clear_gold")


func _release_unit_bundles(id: int) -> void:
	if not _unit_bundles.has(id):
		return
	var entries: Array = _unit_bundles[id]
	for entry in entries:
		var scope: CombatTypes.LeaseScope = entry.get("scope") as CombatTypes.LeaseScope
		if scope != null:
			scope.release_all()
	_unit_bundles.erase(id)


func _on_unit_left(unit: BaseUnit) -> void:
	var id := unit.get_instance_id()
	const DeathMetrics = preload("res://System/combat/combat_pressure_metrics.gd")
	var timing := DeathMetrics.sample_damage_sources and DeathMetrics.death_depth > 0
	var started := DeathMetrics.death_clock() if timing else -1
	_unregister_unit(id, unit)
	if timing:
		DeathMetrics.death_mark(&"unregister", started)


func _on_unit_tree_exiting(id: int) -> void:
	var ref: WeakRef = _units.get(id)
	if ref != null:
		_unregister_unit(id, ref.get_ref() as BaseUnit)


func _unregister_unit(id: int, unit: BaseUnit) -> void:
	if not _units.erase(id):
		return
	var was_ally := _ally_units.erase(id)
	if was_ally:
		_allies_cache_dirty = true
	if is_instance_valid(unit) and unit.has_method(&"on_removed_from_battle_context"):
		unit.call(&"on_removed_from_battle_context")
	_release_unit_bundles(id)
	# Ordinary enemies have no scoped mounts. Record actual recipients
	# since an explicit element refresh can also mount a non-ally.
	var had_mount := _mounted_units.erase(id)
	if not was_ally and not had_mount:
		return
	for subscription in _scoped_bundles.values():
		var mounts: Dictionary = subscription.mounts
		if mounts.has(id):
			mounts[id].release_all()
			mounts.erase(id)
	if was_ally and accepting_events:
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


func release_unit_bundle(id: int, scope: CombatTypes.LeaseScope) -> bool:
	if scope == null or not _unit_bundles.has(id):
		return false
	var entries: Array = _unit_bundles[id]
	for i in entries.size():
		if entries[i].get("scope") != scope:
			continue
		# Stop tracking this exact scope before any synchronous release
		# observer can install a new bundle or remove the unit.
		entries.remove_at(i)
		if entries.is_empty():
			_unit_bundles.erase(id)
		scope.release_all()
		return true
	return false


func unit_card_level(unit: BaseUnit, key: String) -> int:
	for entry in _unit_bundles.get(unit.get_instance_id(), []):
		if entry.get("key") == key:
			return int(entry.get("level", 1))
	return 0


func set_unit_card_level(unit: BaseUnit, key: String, level: int, bundle: ModifierBundle) -> void:
	if not is_instance_valid(unit):
		return
	var tid: int = unit.get_instance_id()
	var entries: Array = _unit_bundles.get(tid, [])
	for entry in entries.duplicate():
		if entry.get("key") == key:
			var sc: Variant = entry.get("scope")
			if sc != null:
				sc.release_all()
			entries.erase(entry)
	if bundle != null:
		apply_unit_bundle(bundle, unit, key)
		(_unit_bundles[tid] as Array).back()["level"] = level
	else:
		if not _unit_bundles.has(tid):
			_unit_bundles[tid] = []
		(_unit_bundles[tid] as Array).append({"bundle": null, "key": key, "scope": CombatTypes.LeaseScope.new(), "level": level})


func has_unit_bundle(unit: BaseUnit, key: String) -> bool:
	for entry in _unit_bundles.get(unit.get_instance_id(), []):
		if entry.get("key") == key:
			return true
	return false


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
			if entry.has("level"):
				set_unit_card_level(new_unit, k, int(entry.level), b)
			elif b != null:
				apply_unit_bundle(b, new_unit, k)


var _active_allies_cache: Array = []
var _allies_cache_dirty: bool = true


func get_active_allies() -> Array:
	if not _allies_cache_dirty:
		var all_valid := true
		for u: BaseUnit in _active_allies_cache:
			if not is_instance_valid(u) or not u.is_alive():
				all_valid = false
				break
		if all_valid:
			return _active_allies_cache
	_active_allies_cache.clear()
	for id in _ally_units.keys():
		var wr: WeakRef = _ally_units[id]
		var u = wr.get_ref() if wr != null else null
		if is_instance_valid(u) and (not u.has_method(&"is_alive") or u.call(&"is_alive")):
			_active_allies_cache.append(u)
	_allies_cache_dirty = false
	return _active_allies_cache


func recompute_synergies() -> void:
	for p_tag in draft.pantheon_counts.keys():
		synergies.set_external_count(p_tag, int(draft.pantheon_counts[p_tag]))
	synergies.recompute(get_active_allies(), Callable(self, &"apply_bundle"))
	for sid in synergies._definitions.keys():
		var is_active: bool = synergies.get_active_tier(sid) >= 0
		var def: SynergyDefinition = synergies._definitions[sid]
		if is_active and not _synergy_global_stats.has(sid):
			var applied: Dictionary = {}
			for stat_key in def.global_stat_deltas.keys():
				var sk := StringName(str(stat_key))
				var delta := float(def.global_stat_deltas[stat_key])
				global_stats[sk] = float(global_stats.get(sk, 0.0)) + delta
				applied[sk] = delta
			if not applied.is_empty():
				_synergy_global_stats[sid] = applied
		elif not is_active and _synergy_global_stats.has(sid):
			var prev: Dictionary = _synergy_global_stats[sid]
			for sk in prev.keys():
				global_stats[sk] = float(global_stats.get(sk, 0.0)) - float(prev[sk])
			_synergy_global_stats.erase(sid)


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
			var a_lease := attr_svc.acquire_modifier(target, mod.attribute, mod.op, mod.value, bundle.bundle_id, CombatTypes.StackingPolicy.INDEPENDENT, mod.affects_base)
			if a_lease.is_valid():
				scope.track(a_lease, Callable(attr_svc, &"release"))

	if is_instance_valid(target) and ctrl_svc != null:
		for cap in bundle.control_locks:
			var c_lease := ctrl_svc.acquire(target, cap)
			if c_lease.is_valid():
				scope.track(c_lease, Callable(ctrl_svc, &"release"))

	if is_instance_valid(target) and target.get(&"runtime") != null:
		if bundle.item_slot_unlock_bonus != 0 or bundle.unlock_all_item_slots:
			var slot_key := "bundle:%s:%d:%s" % [String(bundle.bundle_id), target.get_instance_id(), instance_key]
			var rt: Object = target.get(&"runtime")
			rt.call(&"acquire_slot_lease", slot_key, bundle.item_slot_unlock_bonus, bundle.unlock_all_item_slots)
			scope.track(CombatTypes.Lease.create(1, 1, &"slot_unlock"), func(_lease: CombatTypes.Lease) -> void:
				if is_instance_valid(target) and target.get(&"runtime") != null:
					target.get(&"runtime").call(&"release_slot_lease", slot_key)
					if target is BaseUnit:
						SignalBus.unit_item_slots_changed.emit(target)
			)
			if target is BaseUnit:
				SignalBus.unit_item_slots_changed.emit(target)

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
		emitter.reconcile_interval = 0.25
		emitter.unordered_overlap_query = true
		emitter.on_enter_damage_once = false
		emitter.on_enter_buff = bundle.aura_buff
		if bundle.aura_selector != null:
			emitter.targets = bundle.aura_selector
		else:
			var default_sel := TargetSelector.new()
			default_sel.team = CombatTypes.TeamFilter.ALLY
			default_sel.exclude_source = true
			emitter.targets = default_sel
		var origin_pos: Vector3 = WorldPose.position_of(target) if (target is Node3D and (target as Node3D).is_inside_tree()) else Vector3.ZERO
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


func install_scoped_bundle(bundle: ModifierBundle, key: String, tower_type: StringName = &"", element: int = 0) -> bool:
	if bundle == null or _scoped_bundles.has(key):
		return false
	if bundle.stat_modifiers.is_empty() and bundle.control_locks.is_empty() and bundle.trigger_rules.is_empty() and bundle.item_slot_unlock_bonus == 0 and not bundle.unlock_all_item_slots:
		return true
	var subscription := {"bundle": bundle, "tower_type": tower_type, "element": element, "key": key, "mounts": {}, "rule_scope": null}
	_scoped_bundles[key] = subscription
	var scope := CombatTypes.LeaseScope.new()
	for index in (bundle.trigger_rules.size() if element == 0 else 0):
		var rule := bundle.trigger_rules[index]
		if rule == null:
			continue
		var scoped := rule.duplicate() as TriggerRuleDefinition
		scoped.scope = TriggerRuleDefinition.RuleScope.GLOBAL if tower_type == &"" else TriggerRuleDefinition.RuleScope.TOWER_TYPE
		scoped.tower_type_filter = tower_type
		scope.track(rules.register_rule(scoped, null, "%s:%d" % [key, index]), Callable(rules, &"release"))
	subscription["rule_scope"] = scope
	track_persistent_scope(scope)
	for unit in get_active_allies():
		_mount_scoped_bundle(subscription, unit)
	return true


func uninstall_scoped_bundle(key: String) -> bool:
	if not _scoped_bundles.has(key):
		return false
	var subscription: Dictionary = _scoped_bundles[key]
	_scoped_bundles.erase(key)
	var rule_scope = subscription.get("rule_scope", null)
	if rule_scope != null:
		if rule_scope.has_method(&"release_all"):
			rule_scope.release_all()
		_persistent_scopes.erase(rule_scope)
	var mounts: Dictionary = subscription.get("mounts", {})
	for mount_scope in mounts.values():
		if mount_scope != null and mount_scope.has_method(&"release_all"):
			mount_scope.release_all()
	mounts.clear()
	return true


func refresh_element_bundles(unit: BaseUnit) -> void:
	for subscription in _scoped_bundles.values():
		if int(subscription.get("element", 0)) == 0:
			continue
		var mounts: Dictionary = subscription.mounts
		var id := unit.get_instance_id()
		if mounts.has(id):
			mounts[id].release_all()
			mounts.erase(id)
		_mount_scoped_bundle(subscription, unit)


func _mount_scoped_bundle(subscription: Dictionary, unit: BaseUnit) -> void:
	var tower_type: StringName = subscription.tower_type
	if tower_type != &"" and (unit.clazz == null or StringName(unit.clazz.clz_name) != tower_type):
		return
	var element: int = subscription.get("element", 0)
	if element > 0 and unit.attack_element_type != element:
		return
	var bundle: ModifierBundle = subscription.bundle
	var unit_bundle := ModifierBundle.new()
	unit_bundle.bundle_id = bundle.bundle_id
	unit_bundle.stat_modifiers = bundle.stat_modifiers
	if element > 0:
		unit_bundle.trigger_rules = bundle.trigger_rules
	unit_bundle.control_locks = bundle.control_locks
	unit_bundle.item_slot_unlock_bonus = bundle.item_slot_unlock_bonus
	unit_bundle.unlock_all_item_slots = bundle.unlock_all_item_slots
	var id := unit.get_instance_id()
	subscription.mounts[id] = apply_bundle(unit_bundle, unit)
	_mounted_units[id] = true


# A captured command verified the global and per-target rule filters.
# Reserve the exact same serial range before the next external callback.
func reserve_unobserved_damage(count: int) -> void:
	_event_serial += count


func publish_filtered_critical(source: Object, handle: int, parent: int) -> void:
	_event_serial += 1
	if not rules.has_listeners(&"on_damage_dealt", source, null):
		return
	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
	if Pressure.profile_scale_work:
		Pressure.count_work(&"rule_events_emitted", 1)
	if rules.presentation_port == null:
		rules.presentation_port = _get_presentation_port()
	if Pressure.proof != null:
		Pressure.proof.world_event(&"on_damage_dealt", _event_serial, parent, source, handle)


# The synchronous zone caller has checked the rule listeners once.
func reserve_zone_events(count: int) -> void:
	_event_serial += count


func prepare_rule_only_event(event_name: StringName, source: Object, target: Object, normal_damage := false) -> bool:
	if not accepting_events:
		return false
	if not use_rule_event_shortcut:
		return true
	if normal_damage and event_name == &"on_damage_dealt":
		if rules.observes_normal_damage(source, target):
			return true
	elif rules.has_listeners(event_name, source, target):
		# A cooldown affects trigger eligibility, never event publication.
		return true
	# Preserve event IDs and generated root IDs for subsequent events.
	_event_serial += 1
	return false


func emit_combat_event(event_name: StringName, payload: CombatEventPayload) -> int:
	if not accepting_events or (payload != null and payload.session_id != 0 and payload.session_id != session_id):
		return 0
	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
	if Pressure.profile_scale_work:
		Pressure.count_work(&"rule_events_emitted", 1)
	if rules.presentation_port == null:
		rules.presentation_port = _get_presentation_port()
	if payload == null:
		payload = CombatEventPayload.create(event_name)
	else:
		payload.event_name = event_name
	_event_serial += 1
	payload.event_id = _event_serial
	payload.session_id = session_id
	if Pressure.proof != null:
		Pressure.proof.event(event_name, payload)
	if payload.root_id.is_empty():
		payload.root_id = "%d:event:%d" % [session_id, _event_serial]
	if event_name == &"on_enemy_leaked" and leak_monitor.is_valid():
		var tree_dmg := int(payload.meta.get("tree_damage", 1))
		leak_monitor.call(payload.source, tree_dmg)
	if CpuDetail.damage: CpuDetail.push("rule_dispatch")
	var dispatched := rules.dispatch(payload, triggers)
	if CpuDetail.damage: CpuDetail.pop()
	return dispatched


# Called only after confirming that no rule needs the dead unit object.
# The handle is used for ordering/proof only and is never dereferenced.
func _record_handle_event(name: StringName, payload: CombatEventPayload, handle: int) -> void:
	if not accepting_events:
		return
	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
	_event_serial += 1
	if rules.presentation_port == null:
		rules.presentation_port = _get_presentation_port()
	if Pressure.profile_scale_work:
		Pressure.count_work(&"rule_events_emitted", 1)
	if Pressure.proof != null:
		Pressure.proof.world_event(name, _event_serial, payload.parent_event_id, payload.source, handle)


func record_kill(payload: CombatEventPayload, handle := 0) -> void:
	if not accepting_events or (is_instance_valid(payload.target) and payload.target.has_meta(&"resource_enemy")):
		return
	if CombatCoverage.active:
		var kind := "native" if handle else CombatCoverage.identity(payload.target)
		if not handle and payload.damage_result != null and "coverage_kind" in payload.damage_result:
			kind = payload.damage_result.coverage_kind
		CombatCoverage.add_event("kills", kind)
	if handle:
		_record_handle_event(&"on_unit_killed", payload, handle)
	else:
		emit_combat_event(&"on_unit_killed", payload)
	total_kills += 1
	var kill_mult := float(global_stats.get(&"kill_count_mult", 0.0))
	effective_kill_progress += 1.0 + kill_mult
	while _next_kill_threshold_idx < KILL_BLESSING_THRESHOLDS.size() and effective_kill_progress >= float(KILL_BLESSING_THRESHOLDS[_next_kill_threshold_idx]):
		_next_kill_threshold_idx += 1
		blessing_draft_requested.emit(&"kill_milestone", 3, 0)

	if is_instance_valid(payload.target) and payload.target.get(&"clazz") != null:
		var t_clz_boss: Variant = payload.target.get(&"clazz")
		if t_clz_boss.get(&"is_boss") == true:
			blessing_draft_requested.emit(&"boss_killed", 4, 2 if current_wave_index >= 10 else 1)

	# Grant unit EXP to killing source (100%) and other levelable allied towers (75%)
	var wave_step := float(maxi(0, current_wave_index - 1))
	var exp_amt := 10.0 + wave_step * 0.6
	if is_instance_valid(payload.target) and payload.target.get(&"clazz") != null:
		var t_clz: Variant = payload.target.get(&"clazz")
		if t_clz.get(&"is_boss") == true:
			exp_amt = 150.0 + wave_step * 12.0
		elif int(t_clz.get(&"population_weight")) >= 2:
			exp_amt = 40.0 + wave_step * 2.5

	var attr_svc := _get_attribute_service()
	var global_exp_bonus := float(global_stats.get(&"exp_gain_mult", 0.0))
	if is_instance_valid(payload.source):
		_grant_unit_kill_exp(payload.source, exp_amt, 1.0, global_exp_bonus, attr_svc)
		# Grant EXP to equipped growth equipment
		var item_map_val: Variant = payload.source.get(&"item_map")
		if item_map_val is Dictionary:
			for eq in item_map_val.values():
				if is_instance_valid(eq) and eq.has_method(&"grant_equip_exp"):
					var milestone := false
					if eq is Item and eq.is_growth_equip:
						eq.equip_kills += 1
						milestone = eq.equip_kills == 30 or eq.equip_kills == 100
						if eq.item_res != null:
							eq.item_res.equip_kills = eq.equip_kills
					var eq_gained: int = eq.call(&"grant_equip_exp", exp_amt)
					if (eq_gained > 0 or milestone) and attr_svc != null and is_instance_valid(SystemUtil.item_system):
						SystemUtil.item_system.sync_item_affix_leases(eq, payload.source, attr_svc)

	# Keep grant order and synchronous level-ups. XP is observable on the next hit.
	var shared_exp := exp_amt * 0.75
	for ally: BaseUnit in get_active_allies():
		if not is_instance_valid(ally) or ally == payload.source or ally.is_illusion or not ally.can_level_up:
			continue
		var state := ally.runtime
		if state == null or not state.can_level_up or not ally.is_alive():
			continue
		if state.grant_exp(shared_exp * maxf(0.0, ally.exp_gain_mult + global_exp_bonus)) > 0:
			_publish_level_up(ally, attr_svc)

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
			if handle:
				_record_handle_event(&"on_kill_streak", streak_payload, handle)
			else:
				emit_combat_event(&"on_kill_streak", streak_payload)


var _tree_block_spent := 0


func _grant_unit_kill_exp(u: Object, base_exp: float, share_ratio: float, global_exp_bonus: float, attr_svc: AttributeService) -> int:
	if not is_instance_valid(u) or u.get(&"runtime") == null:
		return 0
	if u.get(&"is_illusion") == true or u.get(&"can_level_up") == false or not u.runtime.can_level_up:
		return 0
	if u.has_method(&"is_alive") and not u.call(&"is_alive"):
		return 0
	var unit_mult := float(u.get(&"exp_gain_mult")) if u.get(&"exp_gain_mult") != null else 1.0
	var final_exp := base_exp * share_ratio * maxf(0.0, unit_mult + global_exp_bonus)
	if final_exp <= 0.0:
		return 0
	var gained: int = u.runtime.grant_exp(final_exp)
	if gained > 0:
		_publish_level_up(u, attr_svc)
	return gained


func _publish_level_up(u: Object, attr_svc: AttributeService) -> void:
	if attr_svc != null:
		u.runtime.sync_attribute_leases(u, attr_svc)
	else:
		u.runtime.sync_base_four_stats_to_unit(u)
	if u.has_signal(&"level_up"):
		u.level_up.emit(u, u.runtime.unit_level)
	if is_instance_valid(SignalBus):
		SignalBus.unit_level_up.emit(u.get_instance_id(), u, u.runtime.unit_level)
	if u.has_signal(&"level_changed"):
		u.level_changed.emit(u, u.runtime.unit_level)
	if u.has_method(&"notify_hud_state_changed"):
		u.call(&"notify_hud_state_changed")
	elif u.has_signal(&"hud_state_changed"):
		u.hud_state_changed.emit(u)


func adjust_leak_damage(amount: int) -> int:
	var available := maxi(0, floori(global_stats.get(&"tree_damage_block_per_wave", 0.0)) - _tree_block_spent)
	var blocked := mini(maxi(0, amount), available)
	_tree_block_spent += blocked
	return maxi(0, amount - blocked)


func on_wave_start(wave_index: int) -> void:
	current_wave_index = wave_index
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


func on_wave_cleared_check(wave_index: int) -> void:
	if wave_index in WAVE_BLESSING_TRIGGERS:
		var min_rar := 2 if wave_index >= 21 else 1
		blessing_draft_requested.emit(&"wave_clear", 4, min_rar)


var performance_sampling := false
var performance_ticks := 0
var performance_total_usec := Vector3i.ZERO
var performance_peak_usec := Vector3i.ZERO


func advance(delta: float, ticker: CombatTicker, statuses: BuffService) -> void:
	if not accepting_events:
		return
	if statuses != null:
		buff_service = statuses
	var start := Time.get_ticks_usec() if performance_sampling else 0
	if ticker != null:
		if CpuDetail.active: CpuDetail.push("skills")
		ticker.advance(delta)
		if CpuDetail.active: CpuDetail.pop()
	var after_skills := Time.get_ticks_usec() if performance_sampling else 0
	if world != null:
		if CpuDetail.active: CpuDetail.push("world_status")
		world.advance_status(delta)
		if CpuDetail.active: CpuDetail.pop()
	if statuses != null:
		if CpuDetail.active: CpuDetail.push("buffs")
		statuses.advance(delta)
		if CpuDetail.active: CpuDetail.pop()
	var after_buffs := Time.get_ticks_usec() if performance_sampling else 0
	_advancing_with_statuses = statuses != null
	if CpuDetail.active: CpuDetail.push("rules")
	advance_rules_only(delta)
	if CpuDetail.active: CpuDetail.pop()
	_advancing_with_statuses = false
	if performance_sampling:
		var elapsed := Vector3i(after_skills - start, after_buffs - after_skills, Time.get_ticks_usec() - after_buffs)
		performance_ticks += 1
		performance_total_usec += elapsed
		performance_peak_usec = performance_peak_usec.max(elapsed)
		var pressure := preload("res://System/combat/combat_pressure_metrics.gd")
		if pressure.enabled:
			pressure.step_usec["skills"] = elapsed.x
			pressure.step_usec["buffs"] = elapsed.y
			pressure.step_usec["rules"] = elapsed.z


func advance_rules_only(delta: float) -> void:
	if not accepting_events:
		return
	if _local_ticker != null:
		_local_ticker.advance(delta)
	if not _advancing_with_statuses and buff_service != null:
		buff_service.advance(delta)
	if streak_timer > 0.0:
		streak_timer = maxf(0.0, streak_timer - delta)
		if streak_timer <= 0.0:
			kill_streak = 0
	rules.advance(delta)
	triggers.advance()


func track_persistent_scope(scope: CombatTypes.LeaseScope) -> void:
	if scope != null:
		_persistent_scopes.append(scope)


func stop_accepting_events() -> void:
	accepting_events = false
	triggers.clear()


func clear() -> void:
	stop_accepting_events()
	if _local_ticker != null:
		_local_ticker.cancel_all(&"session_reset")
	for uid in _unit_bundles.keys():
		_release_unit_bundles(int(uid))
	_unit_bundles.clear()
	for subscription in _scoped_bundles.values():
		for scope in subscription.mounts.values():
			scope.release_all()
	_scoped_bundles.clear()
	_mounted_units.clear()
	for scope in _persistent_scopes:
		if scope != null:
			scope.release_all()
	_persistent_scopes.clear()
	for sid in _synergy_global_stats.keys():
		var prev: Dictionary = _synergy_global_stats[sid]
		for sk in prev.keys():
			global_stats[sk] = float(global_stats.get(sk, 0.0)) - float(prev[sk])
	_synergy_global_stats.clear()
	draft.clear()
	synergies.clear()
	rules.clear()
	triggers.clear()
	for wr in _units.values():
		var u: Variant = wr.get_ref() if wr != null else null
		if is_instance_valid(u) and u.has_method(&"on_removed_from_battle_context"):
			u.call(&"on_removed_from_battle_context")
	_units.clear()
	_ally_units.clear()
	_active_allies_cache.clear()
	_allies_cache_dirty = true
	_wave_streak_reached.clear()
	free_build_vouchers.clear()
	kill_streak = 0
	streak_timer = 0.0
	if CombatRng.current == combat_rng:
		CombatRng.current = null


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
					_ctx.params[&"position"] = WorldPose.position_of(host)
			_rt.advance(delta)

	func cancel(_reason: StringName = &"cancelled") -> void:
		if _rt != null:
			_rt.dispose()
			_rt = null
