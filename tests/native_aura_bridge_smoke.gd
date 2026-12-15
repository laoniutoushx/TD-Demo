extends SceneTree

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

var _failed := false
var _death_id := 0
var _world: Variant
var _pool: Variant
var _index: Variant
var _wm: Variant
var _battle: Variant
var _bridge: Variant
var _ticker: Variant
var _speed: Variant
var _actor: Variant
var _enters := []
var _updates := []
var _removals := []
var _release_order := []
var _cancel_handle := 0


func _initialize() -> void:
	var dir := "native-flight-stage" if "--stage" in OS.get_cmdline_user_args() else "native-flight"
	var ext := ProjectSettings.globalize_path("res://.godot/%s/flight_step.gdextension" % dir)
	if not GDExtensionManager.is_extension_loaded(ext):
		GDExtensionManager.load_extension(ext)
	call_deferred("_run")


func _check(ok: bool, message: String) -> void:
	if not ok:
		push_error("M4_NATIVE_AURA_FAILED " + message)
		_failed = true


func _death(actor: Object) -> void:
	_death_id = actor.get_instance_id()


func _entered(target: Object, _buff: StringName, group: StringName) -> void:
	if group == &"enemy_aura_speed":
		_enters.append(target.get_meta(&"_world_proxy", 0))
		if _cancel_handle:
			var handle := _cancel_handle
			_cancel_handle = 0
			_bridge.detach(handle)


func _capped(target: Object, _buff: StringName, group: StringName) -> void:
	if group == &"enemy_aura_speed":
		_updates.append(target.get_meta(&"_world_proxy", 0))
		_check(target.move_speed == 5, "cap observer sees winner")


func _removed(target: Object, _buff: StringName, group: StringName) -> void:
	if group == &"enemy_aura_speed":
		_removals.append(target.get_meta(&"_world_proxy", 0))
		_check(target.move_speed == 4, "release observer sees restored value")
	_release_order.append([target.get_meta(&"_world_proxy", 0), "removed", group])


func _attribute_changed(target: Object, attr: StringName, value: float, _base: float) -> void:
	_release_order.append([target.get_meta(&"_world_proxy", 0), "attribute", attr])
	_check(target.get(attr) == value, "attribute observer sees committed value")


func _run() -> void:
	var util := root.get_node("SystemUtil")
	var old_skills: Variant = util.skill_system
	var old_buffs: Variant = util.buff_system
	var skills = load("res://System/skill_system/SkillSystem.gd").new()
	var buffs = load("res://System/buff_system/BuffSystem.gd").new()
	root.add_child(skills)
	root.add_child(buffs)
	skills.set_physics_process(false)
	buffs.set_physics_process(false)
	_index = skills.spatial_index
	_ticker = skills.combat_ticker
	_battle = load("res://System/combat/battle_context.gd").new(147, 543, buffs.attribute_service, buffs.control_service)
	_battle.set_buff_service(buffs.buff_service)
	_world = ClassDB.instantiate(&"TDCombatWorld")
	_battle.world = _world
	_check(_world.start_session(147, 1024), "session")
	var enemy = load("res://Unit/enemy/resources/prototype_ash_cluster.tres").duplicate(false)
	var registry = load("res://System/combat/content_registry.gd")
	var catalog = load("res://System/combat/combat_spec_registry.gd").new()
	var roots: Array = [enemy]
	roots.append_array(registry.get_enemy_auras())
	var ice = _slow(2, 0.5)
	var nova = _slow(1, -0.4)
	var freeze = load("res://System/combat/buff_definition.gd").new()
	freeze.buff_id = &"test_frost"
	freeze.group_id = &"frost_stun"
	freeze.stacking = 1
	freeze.duration = 1.0
	freeze.controls.assign([&"CanMove", &"CanCast", &"CanAttack"])
	var curse = _slow(1, -0.25)
	curse.buff_id = &"test_chrono"
	curse.group_id = &"chrono_slow"
	curse.stacking = 0
	curse.tags.assign([&"curse"])
	roots.append_array([ice, nova, freeze, curse])
	_check(catalog.compile_waves([], roots), str(catalog.errors))
	_battle.combat_specs = catalog
	_check(_world.register_specs(1, catalog.enemy_rows, catalog.buff_rows, catalog.modifier_rows), "specs")
	_check(_world.set_path(PackedVector3Array([Vector3.ZERO, Vector3.BACK * 80]),
		PackedVector3Array([Vector3.RIGHT, Vector3.RIGHT]), PackedFloat32Array([0,80])), "path")
	# Same Level and WaveManager registration path, with no save game or
	# campaign loader. Production SkillSystem and BuffSystem are running.
	var level: Variant = Node3D.new()
	root.add_child(level)
	level.set_script(load("res://Levels/level_1/level.gd"))
	level.set_physics_process(false)
	level.set_process(false)
	level.combat_context = _battle
	var driver = load("res://System/unit_system/enemy_simulation_manager.gd").new()
	driver.name = "EnemySimulationManager"
	driver.battle = _battle
	level.add_child(driver)
	_pool = load("res://System/unit_system/combat_proxy_pool.gd").attach_level(level, _battle)
	level.proxy_pool = _pool
	_check(_index.bind_world(_world, _pool), "spatial binding")
	buffs.buff_service.bind_handle_auras(_battle, _pool)
	_wm = Node.new()
	level.add_child(_wm)
	_wm.set_script(load("res://Waves/WaveManager.gd"))
	_wm.set_process(false)
	_wm.set_physics_process(false)
	level.wave_manager = _wm
	_wm.population_service.configure(12, 5)
	_bridge = load("res://System/combat/native_aura_bridge.gd").new(_battle, _pool)
	var ids: PackedInt64Array = _world.spawn_batch(PackedInt32Array([1,1,1,1]), 1,
		PackedFloat64Array([1,2,3,20]), PackedFloat64Array([0,0,0,0]))
	var hits := []
	var offsets := []
	var half := PackedVector2Array([Vector2(1, 1)])
	var origin: Vector3 = _world.position_at(ids[0])
	var mixed := [ids[0], ids[3], ids[1], self, ids[2]]
	_check(_world.gather_meteor(mixed, 0, origin, 0.0, half, hits, offsets, true) == 3 and
		hits == [ids[0], ids[1]] and offsets == [1, 3], "meteor inclusive hull, gaps and actor boundary")
	_check(_world.gather_meteor(mixed, 1, origin, 0.0, half, hits, offsets, false) == 1 and
		hits.is_empty(), "meteor uncommitted suffix")
	_check(_world.gather_meteor(mixed, 0, origin, 0.0, half, hits, hits, true) == -1, "reject aliased scratch")
	var stats = load("res://System/combat/native_spawn_stats.gd").new()
	_speed = registry.get_enemy_aura(&"enemy_aura_speed").duplicate(true)
	# An unregistered runtime copy must retain its compatibility lease.
	# Deep copies of the bundle can still reference the external .tres.
	_speed.aura_buff = _speed.aura_buff.duplicate(true)
	_check(catalog.buff_id(_speed.aura_buff) == 0, "unregistered definition")
	var rule = load("res://System/combat/trigger_rule_definition.gd").new()
	rule.event_name = &"on_aura_check"
	rule.rule_id = &"test_scope_rule"
	_speed.trigger_rules.append(rule)
	buffs.buff_service.buff_applied.connect(_entered)
	for i in ids.size():
		if i == 2:
			# A full enemy actor inserted between two world registrations in
			# the same cell must remain between them in the overlap snapshot.
			_actor = Node3D.new()
			level.add_child(_actor)
			_actor.set_script(load("res://Unit/enemy/enemy.gd"))
			_actor.set_process(false)
			_actor.set_physics_process(false)
			_actor.position = Vector3.BACK * 2.5
			_actor.player_owner_idx = 1
			_actor.player_group = 1
			_actor.clazz = enemy
			_actor.base_max_health = 35
			_actor.max_health = 35
			_actor.health = 35
			_actor.base_move_speed = 4
			_actor.move_speed = 4
			_index.register_unit(&"enemy", _actor)
		_check(stats.roll(enemy, 4, "再生", false, 0, 0, 2, [], _battle.rng), "roll")
		if i < 2:
			stats.aura = _speed
		_check(_wm.register_handle(ids[i], 4, stats), "wave")
		_pool.set_spawn_stats(ids[i], stats)
		_check(_index.register_handle(ids[i], i+1), "spatial handle")

	var combat_start: int = _battle.combat_rng.state
	var aura_start: int = _battle.rng.state
	_overlap(ids[0], ids[1], ids[2], ids[3])
	_inventory(ids[1], ids[2], registry)
	buffs.buff_service.buff_applied.disconnect(_entered)
	_handle_refresh_alias(ids[2], curse)
	_impact_contract(ids[2], ids[1], ice)
	_mixed_slows(ids[2], ice, nova)
	_mixed_locks(ids[2], freeze)
	_same_generation(ids[2])
	_handle_inventory(ids[1], ids[2], ids[3], registry)
	_check(_battle.combat_rng.state == combat_start and _battle.rng.state == aura_start, "RNG")
	_quiet_caps(ids[1], ids[3], registry.get_enemy_aura(&"enemy_aura_speed"), stats, enemy)
	_check(_bridge.active_count() == 0 and _ticker.active_count() == 0, "zones drained")
	_check(_bridge.attach(ids[1], _speed), "close with active aura")
	_bridge.clear()
	_ticker.advance(0.25)
	_check(_bridge.active_count() == 0 and _ticker.active_count() == 0, "shutdown drained active aura")
	_check(not _bridge.attach(ids[2], _speed), "closed bridge")
	_check(_battle._unit_bundles.is_empty() and _battle.rules._entries.is_empty(), "no stale rule scopes")
	_check(buffs.buff_service._leases.is_empty() and buffs.attribute_service._entries.is_empty(), "no script leases")
	_check(_world.active_lease_count() == 0, "no second buff owner")
	skills.reset_session()
	buffs.reset_session()
	level.free()
	skills.free()
	buffs.free()
	util.skill_system = old_skills
	util.buff_system = old_buffs
	await process_frame
	if not _failed:
		print("M4_NATIVE_AURA_OK")
	quit(1 if _failed else 0)


func _slow(op: int, value: float) -> Variant:
	var def = load("res://System/combat/buff_definition.gd").new()
	def.buff_id = &"test_slow"
	def.group_id = &"move_slow"
	def.stacking = 3
	def.duration = 3.0
	var mod = load("res://System/combat/attribute_modifier_def.gd").new()
	mod.attribute = &"move_speed"
	mod.op = op
	mod.value = value
	def.modifiers.append(mod)
	return def


class ObservationProbe:
	var traits := 0
	var owner := false
	func hit_traits_for_damage(_id: int) -> int:
		return traits
	func has_damage_owner(_id: int) -> bool:
		return owner


func _observer_mutations(unit: Variant) -> void:
	var probe := ObservationProbe.new()
	var policy: Variant = load("res://System/combat/view_observation.gd")
	var flags: Dictionary = policy.bind()
	var cb := func(): pass
	# Aliasing bypasses all write-through setters. A cached zero cannot
	# authorize even a single hit or consume the first critical roll.
	var h: int = unit.runtime.vitals_handle
	var callbacks: Array = unit.take_damage_callback_list
	callbacks.append(cb)
	var cmd: RefCounted = ClassDB.instantiate(&"TDDamageCommand")
	cmd.category = 3
	cmd.base = 1
	cmd.crit_chance = 1
	var req: RefCounted = ClassDB.instantiate(&"TDDamageSpanRequest")
	var result: RefCounted = ClassDB.instantiate(&"TDDamageSpanResult")
	var rng := RandomNumberGenerator.new()
	var before := rng.state
	var hp: float = _world.health(h)
	req.prepare(cmd, rng, [h], {})
	req.resume(0, true, 0, flags.SPAN_VIEWS)
	_check(_world.resolve_span(req, result) == 0 and result.blocked == h and rng.state == before
		and _world.health(h) == hp, "aliased callback bypassed preflight")
	callbacks.erase(cb)
	req.resume(0, true, h, flags.SPAN_VIEWS)
	var shields: Dictionary = unit.runtime.temporary_shields
	_check(_world.observe_view(req, h, unit.world_session, unit.get_instance_id(), 0, false, false),
		"fresh grant before alias mutation")
	shields[99] = 1.0
	_check(_world.resolve_span(req, result) == 0 and result.blocked == h, "shield alias")
	shields.erase(99)
	req.resume(0, true, 0, flags.SPAN_VIEWS)
	unit.health_changed.connect(cb)
	_check(_world.resolve_span(req, result) == 0 and result.blocked == h, "direct connection")
	unit.health_changed.disconnect(cb)
	unit.set_meta(&"invulnerable", true)
	_check(_world.resolve_span(req, result) == 0 and result.blocked == h, "direct immunity")
	unit.remove_meta(&"invulnerable")
	var rolls: Dictionary = unit.runtime.legacy_evasion_rolls
	rolls[99] = load("res://Scripts/utils/ProbabilityController.gd").new(0.5)
	_check(_world.resolve_span(req, result) == 0 and result.blocked == h, "evasion alias")
	rolls.erase(99)
	_check(rng.state == before and _world.health(h) == hp, "blocked views consumed RNG or HP")
	var expected := 0
	for key in ["OBS_TEMP_SHIELD", "OBS_DAMAGE_CB", "OBS_LEGACY_EVASION", "OBS_SIGNAL", "OBS_HIT_TRAITS", "OBS_RULE_OWNER", "OBS_META_IMMUNE"]:
		var bit: int = flags[key]
		_check(bit > 0 and (bit & (bit-1)) == 0 and (expected & bit) == 0, key)
		expected |= bit
		match key:
			"OBS_TEMP_SHIELD": unit.runtime.set_temporary_shield(123, 1.0)
			"OBS_DAMAGE_CB": unit._on_unit_take_damage_regist(cb)
			"OBS_LEGACY_EVASION": unit.runtime.set_evasion_roll(123, load("res://Scripts/utils/ProbabilityController.gd").new(0.5))
			"OBS_SIGNAL": unit.watch_vitals(unit.health_changed, cb)
			"OBS_HIT_TRAITS": probe.traits = 1
			"OBS_RULE_OWNER":
				probe.owner = true
				unit.track_damage_owner(true)
			"OBS_META_IMMUNE": unit.set_status_meta(&"magic_immune", true)
		if key != "OBS_HIT_TRAITS":
			_check(_world.observer_mask(unit.runtime.vitals_handle) == bit, "write " + key)
			_check(_world.gather_meteor([unit.runtime.vitals_handle], 0, Vector3.ZERO, 1000.0,
				PackedVector2Array([Vector2.ONE]), [], [], true) == 0, "meteor observed boundary " + key)
		_check(policy.mask(unit, probe, probe) == bit, "add " + key)
		match key:
			"OBS_TEMP_SHIELD": unit.runtime.remove_temporary_shield(123)
			"OBS_DAMAGE_CB": unit._on_unit_take_damage_unregist(cb)
			"OBS_LEGACY_EVASION": unit.runtime.set_evasion_roll(123, null)
			"OBS_SIGNAL": unit.watch_vitals(unit.health_changed, cb, false)
			"OBS_HIT_TRAITS": probe.traits = 0
			"OBS_RULE_OWNER":
				probe.owner = false
				unit.track_damage_owner(false)
			"OBS_META_IMMUNE": unit.set_status_meta(&"magic_immune", null)
		_check(_world.observer_mask(unit.runtime.vitals_handle) == 0, "clear " + key)
		_check(policy.mask(unit, probe, probe) == 0, "remove " + key)
	unit.watch_vitals(unit.hud_state_changed, cb)
	_check(policy.mask(unit, probe, probe) == flags.OBS_SIGNAL, "HUD signal")
	unit.watch_vitals(unit.hud_state_changed, cb, false)
	_check(policy.mask(unit, probe, probe) == 0, "remove HUD")
	unit.take_damage_callback_list = []
	_check(_world.observer_mask(h) == -1 and _world.resolve_span(req, result) == 0
		and result.blocked == h and rng.state == before, "replaced container retained permission")


func _same_generation(h: int) -> void:
	var before: Dictionary = _pool.metrics()
	var unit: Variant = _pool.acquire_tick(h, &"observed_skill")
	_observer_mutations(unit)
	var original: int = unit.get_instance_id()
	_pool._finish_picks()
	_check(_pool.existing_proxy(h) == null and _pool.metrics().parked == 1, "detached combat view")
	_check(not unit.is_inside_tree() and not unit.runtime.vitals_borrowed, "parked view has no live binding")
	var next: Variant = _pool.acquire_tick(h, &"observed_splash")
	_check(next.get_instance_id() == original and next.is_alive(), "same generation resume")
	_check(_pool.metrics().created == before.created + 1, "resume did not allocate")
	_pool._finish_picks()
	_pool._reuse_until[h] = -1
	_pool._process(0.0)
	_check(_pool.metrics().parked == 0 and _pool.metrics().released == before.released + 1, "expired parked view")


func _mixed_locks(h: int, freeze: Variant) -> void:
	var service = _battle.resolve_buff_service()
	var target = _pool.borrow(h)
	var first = service.acquire(freeze, self, target)
	_check(_world.ordered_lease_count() == 1 and _world.control_mask(h) == 224, "native frost mask")
	var locks := []
	for cap in freeze.controls:
		locks.append(service.control_service.acquire(target, cap))
	service.release(first)
	_check(_world.control_mask(h) == 224, "stagger survives native frost expiry")
	for lease in locks:
		service.control_service.release(lease)
	_check(_world.control_mask(h) == 0, "last script lock releases")
	_pool._finish_picks()


func _handle_refresh_alias(h: int, definition: Variant) -> void:
	var service = _battle.resolve_buff_service()
	var a := RefCounted.new()
	var b := RefCounted.new()
	var first = service.try_handle_status(h, definition, a, {})
	var alias = service.try_handle_status(h, definition, b, {})
	_check(first != null and alias != null, "two dormant refresh sources")
	if first == null or alias == null:
		return
	_check(_pool.existing_proxy(h) == null and _world.ordered_lease_count() == 1, "shared numeric claim")
	_check(is_equal_approx(_world.speed_at(h), 3.0), "one curse application")
	service.release(first)
	_check(is_equal_approx(_world.speed_at(h), 3.0), "promote alias without removing modifier")
	service.release(alias)
	_check(_world.speed_at(h) == 4 and _world.ordered_lease_count() == 0, "release last source")


func _impact_contract(h: int, second: int, ice: Variant) -> void:
	var svc: Variant = _battle.resolve_buff_service()
	if svc._timeline == null:
		return # Reference profile uses the script heap.
	var batch = load("res://System/combat/meteor_status_batch.gd")
	var source := RefCounted.new()
	var other := RefCounted.new()
	var lid: int = svc._next_lease_id
	var targets := [h, h, self]
	var count: int = batch.submit(svc, ice, source, targets, 0)
	_check(count == 1 and svc._leases.has(lid), "first slow stops before repeated handle")
	if count != 1 or not svc._leases.has(lid):
		return
	var entry: Dictionary = svc._leases[lid]
	var generation: int = entry.expire_gen
	_check(batch.submit(svc, ice, source, targets, 1) == 1 and entry.expire_gen == generation,
		"equal deadline leaves generation unchanged")
	_check(batch.submit(svc, ice, other, targets, 1) == 0, "second source falls back")
	svc.advance(0.25)
	_check(batch.submit(svc, ice, source, targets, 1) == 1 and entry.expire_gen == generation + 1,
		"refresh advances expiry generation")
	svc.advance(ice.duration - 0.25)
	_check(svc._leases.has(lid), "old deadline ignored")
	svc.advance(0.25)
	_check(not svc._leases.has(lid) and _world.ordered_lease_count() == 0, "single final expiry")
	_check(batch.submit(svc, ice, source, [h], 0, true) == 1, "mixed initial")
	_check(batch.submit(svc, ice, source, [h, second, h], 0, true) == 2, "renew then new, repeated handle boundary")
	_check(batch.submit(svc, ice, other, [h, second], 0, true) == 2, "two independent sources")
	_check(_world.ordered_lease_count() == 4, "four ordered claims")
	var view = _pool.borrow(h)
	_check(svc._valid_impact_view(view, h) and not svc._valid_impact_view(view, second), "view identity")
	_check(not _world.impact_view_valid(h, view.world_session + 1), "reject stale session")
	_check(batch.submit(svc, ice, other, [h], 0, true) == 0, "mixed stops at borrowed view")
	var calls := [0]
	var listener := func(_target, _id, _key): calls[0] += 1
	svc.buff_updated.connect(listener)
	var previous: int = CombatRuntime.meteor_trial
	for stage in [4, 5, 6]:
		CombatRuntime.meteor_trial = stage
		svc.acquire_impact_batch(ice, source, [view, view])
	CombatRuntime.meteor_trial = previous
	svc.buff_updated.disconnect(listener)
	_check(calls[0] == 6 and _world.ordered_lease_count() == 4, "observed renewals emit once each")
	_pool._finish_picks()
	_check(_pool.existing_proxy(h) == null, "returned view")
	svc.advance(ice.duration + 0.01)
	_check(_world.ordered_lease_count() == 0, "mixed expiry drains all claims")
	print("M4_METEOR_TIMELINE_OK")


func _mixed_slows(h: int, ice: Variant, nova: Variant) -> void:
	var service = _battle.resolve_buff_service()
	var a := RefCounted.new()
	var b := RefCounted.new()
	var target = _pool.borrow(h)
	var first = service.acquire(ice, a, target)
	var second = service.acquire(ice, b, target)
	var speed: float = _world.speed_at(h)
	_check(speed < 4 and _world.ordered_lease_count() == 2, "two independent ice claims")
	service.acquire(nova, a, target)
	_check(_world.ordered_lease_count() == 2 and _world.speed_at(h) == speed, "one strongest mixed slow")
	_pool._finish_picks()
	_check(_pool.existing_proxy(h) == null, "dormant ordered slows")
	# A script modifier can join while overlapping native slows are live.
	var attrs = _battle._get_attribute_service()
	var overlay = attrs.acquire_modifier(_pool.borrow(h), &"move_speed", CombatTypes.ModOp.MULTIPLY, 0.904, &"overlay")
	service.release(second)
	_check(is_equal_approx(_world.speed_at(h), 2.4 * 0.904), "partial expiry retains script speed modifier")
	attrs.release(overlay)
	_pool._finish_picks()
	_check(is_equal_approx(_world.speed_at(h), 2.4), "remaining percentage slow")
	service.release(first)
	_check(_world.speed_at(h) == 4 and _world.ordered_lease_count() == 0, "ordered cleanup")


func _overlap(first: int, other: int, target: int, far: int) -> void:
	_check(_bridge.attach(first, _speed), "first source")
	_check(_enters == [target, 0, other, first], "mixed enter order " + str(_enters))
	_check(_actor.move_speed == 5, "actor gain")
	_enters.clear()
	_check(not _bridge.attach(first, _speed), "duplicate")
	_check(_bridge.attach(other, _speed), "overlap")
	_check(_bridge.active_count() == 2 and _ticker.active_count() == 2, "one zone per source")
	_check(_world.speed_at(first) == 5 and _world.speed_at(target) == 5, "initial self + ally")
	_check(_world.speed_at(far) == 4, "far unit")
	var proxy: Variant = _pool.borrow(first)
	var identity: int = proxy.get_instance_id()
	var recipient: int = _pool.borrow(target).get_instance_id()
	_check(_battle.has_unit_bundle(proxy, "enemy_aura") and _battle.rules.has_listeners(&"on_aura_check", proxy, proxy), "tracked rule")
	_check(not _battle._units.has(identity) and not proxy.is_in_group(&"enemy"), "no dual registration")
	var isolated = _battle.apply_unit_bundle(load("res://System/combat/modifier_bundle.gd").new(), proxy, "other")
	_pool._finish_picks()
	proxy.logical_death.connect(_death)
	_check(_world.mark_exit(first), "mark exit")
	_index.unregister_handle(first)
	_check(_bridge.detach(first) and not _bridge.detach(first), "idempotent release")
	_check(_actor.move_speed == 4, "actor cleanup")
	_check(not _battle.has_unit_bundle(proxy, "enemy_aura") and not _battle.rules.has_listeners(&"on_aura_check", proxy, proxy), "aura rules gone")
	_check(_battle.has_unit_bundle(proxy, "other") and _battle.release_unit_bundle(identity, isolated), "independent scope retained")
	_check(_wm.finish_handle(first, &"removed"), "finish")
	_check(_death_id == identity, "same terminal proxy")
	_check(_world.retire_batch(PackedInt64Array([first])) == 1, "physical retirement")
	_check(not _bridge.attach(first, _speed), "stale source")
	_pool._process(0)
	_ticker.advance(0.25)
	_check(_pool.borrow(target).get_instance_id() == recipient, "same capped proxy")
	_check(_world.speed_at(target) == 4, "no promotion while still inside")
	_pool._finish_picks()
	_check(_bridge.detach(other), "remove remaining")
	_ticker.advance(0.25)
	_check(_bridge.attach(other, _speed), "new emitter")
	_check(_enters == [0, other, target], "mixed post-swap order " + str(_enters))
	_check(_world.speed_at(target) == 5, "genuine re-entry")
	_check(_bridge.detach(other), "final detach")
	_check(_world.speed_at(target) == 4, "speed restored")
	_ticker.advance(0.25)
	_cancel_handle = other
	_check(not _bridge.attach(other, _speed), "reentrant cancellation")
	_check(_world.speed_at(target) == 4 and _bridge.active_count() == 0, "cancelled scope removed")
	_ticker.advance(0.25)
	_actor.position = Vector3.BACK * 18
	_index.update_unit(&"enemy", _actor)
	_check(_bridge.attach(other, _speed), "start before reentrant arrival")
	_check(_actor.move_speed == 4, "actor outside")
	_actor.position = Vector3.BACK * 2.5
	_index.update_unit(&"enemy", _actor)
	_cancel_handle = other
	_ticker.advance(0.25)
	_check(_bridge.active_count() == 0 and _actor.move_speed == 4, "late arrival releasing emitter")
	_check(_world.speed_at(target) == 4, "late release restores remaining members")


func _inventory(source: int, target: int, registry: Variant) -> void:
	for bundle in registry.get_enemy_auras():
		_check(_bridge.attach(source, bundle), "attach " + str(bundle.bundle_id))
		_ticker.advance(0.25)
		var proxy = _pool.borrow(target)
		var row: Dictionary = _world.snapshot(target)
		match bundle.bundle_id:
			&"enemy_aura_health":
				_check(is_equal_approx(row.hp, 44.8) and row.hp == row.max_hp, "health ratio")
			&"enemy_aura_regen":
				_check(proxy.health_recove_rate_factor == 12 and proxy.health_regen_pct == 0.035, "regen")
			&"enemy_aura_armor":
				_check(row.armor == 18, "armor")
			&"enemy_aura_resist":
				_check(row.magic_resistance == 0.18, "resistance")
			&"enemy_aura_speed":
				_check(row.speed == 5, "speed")
		_check(_bridge.detach(source), "detach " + str(bundle.bundle_id))
		var cleared: Dictionary = _world.snapshot(target)
		_check(cleared.max_hp == 35 and is_equal_approx(cleared.hp, 35)
			and cleared.armor == 0 and cleared.magic_resistance == 0 and cleared.speed == 4, "actor base values " + str(cleared))
		_pool._finish_picks()
		_ticker.advance(0.25)


func _handle_inventory(source: int, target: int, other: int, registry: Variant) -> void:
	_pool._finish_picks()
	_pool._process(0)
	_check(_pool.existing_proxy(target) == null, "observer released recipient")
	for bundle in registry.get_enemy_auras():
		_check(_bridge.attach(source, bundle), "direct " + str(bundle.bundle_id))
		_ticker.advance(0.25)
		var row: Dictionary = _world.snapshot(target)
		_check(_pool.existing_proxy(target) == null, "no recipient adapter " + str(bundle.bundle_id))
		match bundle.bundle_id:
			&"enemy_aura_health":
				_check(is_equal_approx(row.hp, 44.8) and row.hp == row.max_hp, "direct health")
			&"enemy_aura_regen":
				_check(row.regen == 12 and row.regen_pct == 0.035, "direct regen")
			&"enemy_aura_armor":
				_check(row.armor == 18, "direct armor")
			&"enemy_aura_resist":
				_check(row.magic_resistance == 0.18, "direct resistance")
			&"enemy_aura_speed":
				_check(row.speed == 5 and _actor.move_speed == 5, "direct speed and script actor")
		_check(_bridge.detach(source), "direct detach")
		row = _world.snapshot(target)
		_check(row.max_hp == 35 and row.armor == 0 and row.magic_resistance == 0 and row.speed == 4
			and row.regen == 0 and row.regen_pct == 0, "direct restoration")
		_ticker.advance(0.25)
	_health_overlay(source, target, registry.get_enemy_aura(&"enemy_aura_health"))
	var speed = registry.get_enemy_aura(&"enemy_aura_speed")
	_check(_world.set_route_distance(other, 2.0, 0.0, 0.0), "second source")
	_observed_overlap(source, other, speed)
	_check(_bridge.attach(source, speed) and _bridge.attach(other, speed), "direct overlap")
	_check(_world.speed_at(target) == 5 and _pool.existing_proxy(target) == null, "capped without proxy")
	_check(_bridge.detach(source), "remove winner")
	_ticker.advance(0.25)
	_check(_world.speed_at(target) == 4, "do not promote while present")
	for distance in [9.125, 9.0, 9.125, 8.875]:
		_check(_world.set_route_distance(target, distance, 0.0, 0.0), "same-cell move")
		_ticker.advance(0.25)
		_check(_world.speed_at(target) == (5 if distance <= 9 else 4), "inclusive boundary " + str(distance))
	_check(_pool.existing_proxy(target) == null, "no adapter for re-entry")
	# Retiring a recipient removes its service lease before the issuer
	# observes the departure. Both cleanup paths must remain idempotent.
	_check(_world.mark_exit(target), "recipient leaves")
	_index.unregister_handle(target)
	_check(_wm.finish_handle(target, &"removed") and _world.retire(target), "recipient retired")
	_ticker.advance(0.25)
	_check(_bridge.detach(other), "dispose after stale departure")
	_ticker.advance(0.25)
	_check(_actor.move_speed == 4 and _world.speed_at(source) == 4, "other members restored")


func _health_overlay(source: int, target: int, bundle: Resource) -> void:
	# A later script modifier shares the same stat. On native aura removal
	# preserve the wounded target's ratio exactly once, like the full actor.
	_actor.health = 14
	_world.set_health(target, 14)
	_check(_bridge.attach(source, bundle), "health overlay")
	_check(_pool.existing_proxy(target) == null, "native before competing modifier")
	var view = _pool.borrow(target)
	var attrs = _battle._get_attribute_service()
	var actor_mod = attrs.acquire_modifier(_actor, &"max_health", 0, 5, &"overlay")
	var target_mod = attrs.acquire_modifier(view, &"max_health", 0, 5, &"overlay")
	_check(view.max_health == _actor.max_health and view.health == _actor.health, "overlay entry")
	var service = _battle.resolve_buff_service()
	_release_order.clear()
	attrs.attribute_changed.connect(_attribute_changed)
	service.buff_removed.connect(_removed)
	_check(_bridge.detach(source), "release health aura before overlay")
	service.buff_removed.disconnect(_removed)
	attrs.attribute_changed.disconnect(_attribute_changed)
	_check(_release_order.filter(func(e): return e[0] == target) == [
		[target, "attribute", &"max_health"], [target, "removed", &"enemy_aura_health"]], "overlay release order")
	_check(view.max_health == _actor.max_health and view.health == _actor.health,
		"overlay held " + str([view.max_health, view.health, _actor.max_health, _actor.health]))
	attrs.release(actor_mod)
	attrs.release(target_mod)
	_check(view.max_health == _actor.max_health and view.health == _actor.health, "overlay exit")
	_pool._finish_picks()
	_ticker.advance(0.25)


func _observed_overlap(source: int, other: int, speed: Resource) -> void:
	var service = _battle.resolve_buff_service()
	var order := []
	for member in _index.query_radius_members(&"enemy", _world.position_at(source), speed.aura_radius, true, [], false):
		order.append(member if member is int else 0)
	_check(order.size() == 4, "one actor and three native members")
	_check(_bridge.attach(source, speed), "observer winner")
	# Listeners may be installed after the initial native acquisition.
	service.buff_updated.connect(_capped)
	service.buff_removed.connect(_removed)
	for attempt in 3:
		_updates.clear()
		# The last attempt uses an unregistered runtime copy. It must
		# follow the compatibility path even for a projected winner.
		_check(_bridge.attach(other, speed if attempt < 2 else _speed), "observed cap " + str(attempt))
		_check(_updates == order, "cap order " + str([_updates, order]))
		_ticker.advance(0.25)
		_ticker.advance(0.25)
		_check(_updates == order, "no repeated updates inside")
		_check(_bridge.detach(other), "remove capped issuer")
		_ticker.advance(0.25)
		_check(_removals.is_empty(), "no release for cap")
	_release_order.clear()
	service.attribute_service.attribute_changed.connect(_attribute_changed)
	_check(_bridge.detach(source), "remove winner under observer")
	service.attribute_service.attribute_changed.disconnect(_attribute_changed)
	_check(_removals == order, "observer release order " + str([_removals, order]))
	var expected := []
	for id in order:
		expected.append([id, "attribute", &"move_speed"])
		expected.append([id, "removed", &"enemy_aura_speed"])
	_check(_release_order == expected, "late listener sees attributes before removal " + str(_release_order))
	service.buff_updated.disconnect(_capped)
	service.buff_removed.disconnect(_removed)
	_ticker.advance(0.25)
	_pool._finish_picks()
	_pool._process(0)


func _arm_updates(_target: Object, _buff: StringName, group: StringName) -> void:
	var service = _battle.resolve_buff_service()
	if group == &"enemy_aura_speed" and not service.buff_updated.is_connected(_capped):
		service.buff_updated.connect(_capped)


func _arm_removal(_target: Object, previous: int, following: int) -> void:
	_check(_world.snapshot(previous).max_hp == 35, "quiet release committed up to visible proxy")
	_check(is_equal_approx(_world.snapshot(following).max_hp, 44.8), "release stopped before later rows")
	var service = _battle.resolve_buff_service()
	service.buff_removed.connect(_removed)


func _late_release(source: int, bundle: Resource) -> void:
	var order: Array = _index.query_radius_members(&"enemy", _world.position_at(source), bundle.aura_radius, true, [], false)
	var pivot := 900
	var service = _battle.resolve_buff_service()
	_check(_bridge.attach(source, bundle), "late listener health winner")
	var view = _pool.borrow(order[pivot])
	_release_order.clear()
	view.hud_state_changed.connect(_arm_removal.bind(order[pivot - 1], order[pivot + 1]), CONNECT_ONE_SHOT)
	_check(_bridge.detach(source), "synchronous late observer")
	var expected := []
	for i in range(pivot, order.size()):
		expected.append([order[i] if order[i] is int else 0, "removed", &"enemy_aura_health"])
	_check(_release_order == expected, "no visibility after prefix " + str([_release_order.size(), expected.size()]))
	if service.buff_removed.is_connected(_removed):
		service.buff_removed.disconnect(_removed)
	_ticker.advance(0.25)
	_pool._finish_picks()
	_pool._process(0)


func _release_wave_with_proof(targets: PackedInt64Array) -> void:
	# Regression for fixed-clock warmup. At a nonzero departure cursor a
	# declined batch must consume zero, leaving all eight rows for replay.
	var pressure = load("res://System/combat/combat_pressure_metrics.gd")
	var service = _battle.resolve_buff_service()
	var sample := targets.slice(0, 8)
	var expected := []
	for lid in service._leases:
		var row: Dictionary = service._leases[lid]
		if row.get("handle", 0) in sample:
			expected.append(["release", lid])
	_check(expected.size() == 8, "eight projected leases")
	for h in sample:
		_check(_world.set_route_distance(h, 3, 0, 12), "proof exit")
	var proof = load("res://tests/m4_event_proof.gd").new()
	pressure.proof = proof
	_ticker.advance(0.25)
	pressure.proof = null
	_check(proof._events == expected, "all ordered releases recorded " + str(proof._events))
	for h in sample:
		_check(_world.speed_at(h) == 4, "proof removed speed layer")
		_check(_world.set_route_distance(h, 3, 0, 0), "proof return")
	_ticker.advance(0.25)
	print("M4_AURA_PROOF_RELEASE count=", proof._events.size())


func _quiet_caps(source: int, other: int, speed: Resource, stats: Variant, enemy: Resource) -> void:
	const N := 1000
	var spec := PackedInt32Array()
	var start := PackedFloat64Array()
	var lane := PackedFloat64Array()
	spec.resize(N)
	spec.fill(1)
	start.resize(N)
	start.fill(3)
	lane.resize(N)
	var targets: PackedInt64Array = _world.spawn_batch(spec, 1, start, lane)
	_check(targets.size() == N, "cap cohort")
	for i in N:
		_check(stats.roll(enemy, 4, "再生", false, 0, 0, 2, [], _battle.rng), "cap cohort stats")
		_check(_wm.register_handle(targets[i], 4, stats), "cap cohort wave")
		_pool.set_spawn_stats(targets[i], stats)
		_check(_index.register_handle(targets[i], i + 6), "cap cohort index")
	var pressure = load("res://System/combat/combat_pressure_metrics.gd")
	pressure.enabled = true
	pressure.profile_scale_work = true
	var before_apply: int = pressure.counts.get("world_aura_apply_probes", 0)
	_check(_bridge.attach(source, speed), "1k winner")
	var checks: int = pressure.counts.get("world_aura_apply_probes", 0) - before_apply
	_check(checks > 0 and checks <= 8, "bounded apply listener probes " + str(checks))
	var before: int = pressure.counts.get("world_aura_cap_probes", 0)
	var before_batch: int = pressure.counts.get("world_aura_batch_caps", 0)
	_check(_bridge.attach(other, speed), "1k capped")
	var probes: int = pressure.counts.get("world_aura_cap_probes", 0) - before
	var capped: int = pressure.counts.get("world_aura_capped", 0)
	var batched: int = pressure.counts.get("world_aura_batch_caps", 0) - before_batch
	_check(batched >= N - 2 and batched <= capped, "silent native cap span " + str(batched))
	_check(probes > 0 and probes <= 4 and capped >= N, "listener table probes " + str([probes, capped]))
	print("M4_AURA_CAP_SCAN caps=", capped, " probes=", probes)
	for h in targets:
		_check(_pool.existing_proxy(h) == null, "silent caps require no recipient proxy")
	var before_release: int = pressure.counts.get("world_aura_batch_releases", 0)
	_check(_bridge.detach(source), "remove 1k winner")
	var released: int = pressure.counts.get("world_aura_batch_releases", 0) - before_release
	_check(released >= N, "silent native release span " + str(released))
	_ticker.advance(0.25)
	for h in targets:
		_check(_world.speed_at(h) == 4, "no cap promotion while staying")
		_check(_world.set_route_distance(h, 3, 0, 12), "mass exit")
	_ticker.advance(0.25)
	for h in targets:
		_check(_world.set_route_distance(h, 3, 0, 0), "mass return")
	_ticker.advance(0.25)
	for h in targets:
		_check(_world.speed_at(h) == 5, "cap retries only after exit")
	_release_wave_with_proof(targets)
	before_release = pressure.counts.get("world_aura_batch_releases", 0)
	for h in targets:
		_check(_world.set_route_distance(h, 3, 0, 12), "mass winning emitter exit")
	_ticker.advance(0.25)
	_check(pressure.counts.get("world_aura_batch_releases", 0) - before_release == N, "full native departure")
	for h in targets:
		_check(_world.speed_at(h) == 4, "mass departure removed every layer")
		_check(_world.set_route_distance(h, 3, 0, 0), "mass return after departure")
	_ticker.advance(0.25)
	_check(_bridge.detach(other), "release re-entered winner")
	_ticker.advance(0.25)
	print("M4_AURA_BATCH caps=", batched, " releases=", released, " apply_probes=", checks)
	pressure.profile_scale_work = false
	pressure.enabled = false
	_check(_bridge.attach(source, speed), "restore first winner")

	# One newly entering unit halfway through an otherwise quiet run
	# installs a new observer. Every subsequent cap must be visible.
	var order: Array = _index.query_radius_members(&"enemy", _world.position_at(source), speed.aura_radius, true, [], false)
	var pivot := 900
	var trigger: int = order[pivot]
	_check(_world.set_route_distance(trigger, 3, 0, 12), "height exit")
	_ticker.advance(0.25)
	_check(_world.speed_at(trigger) == 4, "trigger outside")
	_check(_world.set_route_distance(trigger, 3, 0, 0), "height re-entry")
	var service = _battle.resolve_buff_service()
	service.buff_applied.connect(_arm_updates)
	_updates.clear()
	_check(_bridge.attach(other, speed), "late listener")
	var expected := []
	for i in range(pivot + 1, order.size()):
		expected.append(order[i] if order[i] is int else 0)
	_check(_updates == expected, "cap cache invalidated at callback " + str([_updates.size(), expected.size()]))
	service.buff_applied.disconnect(_arm_updates)
	if service.buff_updated.is_connected(_capped):
		service.buff_updated.disconnect(_capped)
	_check(_bridge.detach(other) and _bridge.detach(source), "cap cohort cleanup")
	_ticker.advance(0.25)
	_pool._finish_picks()
	_pool._process(0)
	_late_release(source, load("res://System/combat/content_registry.gd").get_enemy_aura(&"enemy_aura_health"))
	for h in targets:
		_check(_world.mark_exit(h), "retire cap cohort")
		_index.unregister_handle(h)
		_check(_wm.finish_handle(h, &"removed") and _world.retire(h), "cap cohort retired")
