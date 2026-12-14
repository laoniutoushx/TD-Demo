class_name SpawnZoneEffect
extends EffectDefinition

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

const WorldPose = preload("res://System/unit_system/world_pose.gd")

@export var duration: float = 3.0
@export var radius: float = 2.5
@export var period: float = 0.5
@export var on_enter_buff: BuffDefinition = null
@export var periodic_effects: Array[EffectDefinition] = []
@export var target_selector: TargetSelector = null
@export var ownership: CombatTypes.OwnershipMode = CombatTypes.OwnershipMode.WORLD
@export var max_active_per_owner: int = 0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _SpawnZoneRuntime.new(self)


class _SpawnZoneRuntime extends EffectRuntime:
	var _def: SpawnZoneEffect

	func _init(p_def: SpawnZoneEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if not is_instance_valid(sys_util):
			return
		var skill_sys: Variant = sys_util.get(&"skill_system")
		var ticker: CombatTicker = skill_sys.get(&"combat_ticker") as CombatTicker if is_instance_valid(skill_sys) else null
		if ticker == null:
			return
		var center: Vector3 = ctx.target_pos
		var target := ctx.get_target()
		if is_instance_valid(target) and target is Node3D and (target as Node3D).is_inside_tree():
			center = WorldPose.position_of(target)
		var zone := _ActiveZone.new(_def, ctx.get_source(), center, ctx.source_snapshot, ctx)
		ticker.register_zone(zone, _def.max_active_per_owner)


# A captured command stops on the first observable hit. Its template
# belongs to that hit and must never be reused after a synchronous trigger.
class _ZonePulse:
	var ctx: Variant

	func prepare(_skill: Variant, _source: Object, target: Object, _value: float, _element: int) -> void:
		ctx.target = target


class _ActiveZone extends EffectRuntime:
	var zone_key: String
	var _def: SpawnZoneEffect
	var _source_ref: WeakRef
	var _center: Vector3
	var _snapshot: Dictionary
	var _origin_ctx: ExecutionContext
	var _elapsed: float = 0.0
	var _period_accum: float = 0.0
	var _finished: bool = false
	var _occupants: Dictionary = {}  # unit_id -> CombatTypes.Lease
	var _active_sustained: Array[Dictionary] = []
	var _membership: Variant
	var _index: SpatialUnitIndex

	func _init(p_def: SpawnZoneEffect, p_source: Object, p_center: Vector3, p_snapshot: Dictionary, p_ctx: ExecutionContext = null) -> void:
		_def = p_def
		zone_key = "%d:%d" % [p_def.get_instance_id(), p_source.get_instance_id() if is_instance_valid(p_source) else int(p_snapshot.get("source_id", 0))]
		_source_ref = weakref(p_source) if is_instance_valid(p_source) else null
		_center = p_center
		_snapshot = p_snapshot.duplicate()
		if p_ctx != null:
			_origin_ctx = p_ctx.derive_for_target(null, p_center, false)
		else:
			_origin_ctx = ExecutionContext.create_for_cast(0, 0, p_source, null, p_center)
			_origin_ctx.source_snapshot = _snapshot.duplicate()

	func is_finished() -> bool:
		return _finished

	func advance(delta: float) -> void:
		if _finished or delta <= 0.0:
			return
		if _def.ownership == CombatTypes.OwnershipMode.SOURCE_BOUND:
			var src: Object = _source_ref.get_ref() if _source_ref != null else null
			var src_alive: bool = is_instance_valid(src) and (not src.has_method(&"is_alive") or bool(src.call(&"is_alive")))
			if not src_alive:
				cancel(&"source_lost")
				return
		var active_delta := minf(delta, maxf(0.0, _def.duration - _elapsed))
		_elapsed += active_delta
		var inside_nodes: Array
		if _membership != null or (_occupants.is_empty() and _bind_membership()):
			# Keep the ordered snapshot through periodic effects. A stay
			# between pulses requires no Node, pose refresh or lease lookup.
			inside_nodes = _index.query_radius_members(&"enemy", _center, _def.radius, true)
			_sync_members(inside_nodes)
		else:
			inside_nodes = _collect_inside_nodes()
			_sync_occupants(inside_nodes)
		if _def.period > 0.0:
			_period_accum += active_delta
			while _period_accum >= _def.period:
				_period_accum -= _def.period
				if CpuDetail.active: CpuDetail.push("zone_periodic")
				_tick_periodic_effects(inside_nodes)
				if CpuDetail.active: CpuDetail.pop()
		for i in range(_active_sustained.size() - 1, -1, -1):
			var s_entry: Dictionary = _active_sustained[i]
			var rt: EffectRuntime = s_entry.get("runtime") as EffectRuntime
			if rt == null or rt.disposed:
				_active_sustained.remove_at(i)
				continue
			s_entry["elapsed"] = float(s_entry.get("elapsed", 0.0)) + active_delta
			if CpuDetail.active: CpuDetail.effect(rt, "effect:")
			rt.advance(active_delta)
			if CpuDetail.active: CpuDetail.pop()
			if rt.disposed or float(s_entry["elapsed"]) >= float(s_entry.get("max_duration", 10.0)):
				rt.dispose()
				_active_sustained.remove_at(i)
		if _elapsed >= _def.duration:
			_finished = true
			_release_all_occupants()
			_dispose_sustained()

	func cancel(_reason: StringName = &"cancelled") -> void:
		_finished = true
		_release_all_occupants()
		_dispose_sustained()

	func _dispose_sustained() -> void:
		for s_entry in _active_sustained:
			var rt: EffectRuntime = s_entry.get("runtime") as EffectRuntime
			if rt != null and not rt.disposed:
				rt.dispose()
		_active_sustained.clear()

	func _resolve_buff_service() -> BuffService:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return null
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(sys_util) and is_instance_valid(sys_util.get(&"buff_system")):
			return sys_util.get(&"buff_system").get(&"buff_service") as BuffService
		return null

	func _release_all_occupants() -> void:
		if _occupants.is_empty():
			return
		var should_release: bool = _def.on_enter_buff != null and _def.on_enter_buff.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
		if should_release:
			var buff_svc := _resolve_buff_service()
			if buff_svc != null:
				for lease in _occupants.values():
					if lease is CombatTypes.Lease and (lease as CombatTypes.Lease).is_valid():
						buff_svc.release(lease as CombatTypes.Lease)
		_occupants.clear()

	func _bind_membership() -> bool:
		if _def.target_selector != null or _def.radius < 0.0:
			return false
		var tree := Engine.get_main_loop() as SceneTree
		var util := tree.root.get_node_or_null(^"SystemUtil") if tree != null else null
		var skills: Variant = util.get(&"skill_system") if is_instance_valid(util) else null
		if not skills is SkillSystem or not skills.spatial_index is SpatialUnitIndex:
			return false
		_index = skills.spatial_index
		if not _index.has_mixed_world():
			return false
		_membership = ClassDB.instantiate(&"TDAuraRoster")
		return _membership != null

	func _sync_members(members: Array) -> void:
		if _def.on_enter_buff == null:
			return
		var epoch: int = _membership.begin_mixed_scan()
		var cursor := 0
		var service: BuffService
		var admitted := []
		while cursor < members.size() and not _finished:
			var pos := -1
			if members[cursor] is int:
				if service == null:
					service = _resolve_buff_service()
				if service != null:
					var caster: Object = _source_ref.get_ref() if _source_ref != null else null
					var end := service.enter_zone_run(_membership, epoch, members, cursor, _def.on_enter_buff,
							caster, _snapshot, _occupants, admitted)
					if end > cursor:
						cursor = end
						if admitted.is_empty() or admitted[-1] != 0:
							continue
						# A rejected refresh has already touched the roster.
						pos = end - 1
			if pos < 0:
				pos = _index.next_mixed_entry(_membership, epoch, members, cursor, -INF, INF)
				if pos < 0 or pos >= members.size():
					break
				cursor = pos + 1
			if members[pos] is int and service != null:
				var owner: Object = _source_ref.get_ref() if _source_ref != null else null
				var direct := service.try_handle_status(members[pos], _def.on_enter_buff, owner, _snapshot)
				if direct != null:
					_occupants[-members[pos]] = direct
					continue
			var node := _index.resolve_member(members[pos], &"zone_entry")
			if not is_instance_valid(node) or not node.is_alive():
				continue
			var uid := preload("res://System/combat/unit_reference.gd").hit_key(node)
			if service == null:
				service = _resolve_buff_service()
			var lease: CombatTypes.Lease
			if service != null:
				var src: Object = _source_ref.get_ref() if _source_ref != null else null
				lease = service.acquire(_def.on_enter_buff, src if is_instance_valid(src) else null, node, _snapshot)
			if _finished:
				if lease != null and _def.on_enter_buff.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
					service.release(lease)
				return
			_occupants[uid] = lease
		var leaving: Array = _membership.finish_mixed_scan(epoch)
		for uid in leaving:
			var lease: CombatTypes.Lease = _occupants.get(uid)
			_occupants.erase(uid)
			if lease != null and lease.is_valid() and _def.on_enter_buff.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
				if service == null:
					service = _resolve_buff_service()
				if service != null:
					service.release(lease)

	func _collect_inside_nodes() -> Array:
		var src: Object = _source_ref.get_ref() if _source_ref != null else null
		var raw_candidates: Array = []
		var loop := Engine.get_main_loop()
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil") if loop is SceneTree else null
		var skill_sys: Object = sys_util.get(&"skill_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(skill_sys) and skill_sys.has_method(&"query_combat_units"):
			for node in skill_sys.call(&"query_combat_units", &"enemy", _center, _def.radius, true):
				if is_instance_valid(node) and (not node.has_method(&"is_alive") or node.call(&"is_alive")):
					raw_candidates.append(node)
		elif loop is SceneTree:
			var radius_sq := _def.radius * _def.radius
			for node in (loop as SceneTree).get_nodes_in_group("enemy"):
				if not is_instance_valid(node) or not (node is Node3D):
					continue
				if node.has_method(&"is_alive") and not node.call(&"is_alive"):
					continue
				var pos: Vector3 = WorldPose.position_of(node)
				if Vector2(pos.x - _center.x, pos.z - _center.z).length_squared() <= radius_sq:
					raw_candidates.append(node)
		return _def.target_selector.select(src, raw_candidates) if _def.target_selector != null else raw_candidates

	func _sync_occupants(inside_nodes: Array) -> void:
		var buff_svc := _resolve_buff_service()
		var inside_ids: Dictionary = {}
		for node in inside_nodes:
			var uid := preload("res://System/combat/unit_reference.gd").hit_key(node)
			inside_ids[uid] = true
			if not _occupants.has(uid):
				var lease: CombatTypes.Lease = null
				if _def.on_enter_buff != null and buff_svc != null:
					var src_obj: Object = _source_ref.get_ref() if _source_ref != null else null
					lease = buff_svc.acquire(_def.on_enter_buff, src_obj if is_instance_valid(src_obj) else null, node, _snapshot)
				_occupants[uid] = lease
		var should_release_on_exit: bool = _def.on_enter_buff != null and _def.on_enter_buff.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
		for uid in _occupants.keys():
			if not inside_ids.has(uid):
				var old_lease: Variant = _occupants[uid]
				if should_release_on_exit and buff_svc != null and old_lease is CombatTypes.Lease and (old_lease as CombatTypes.Lease).is_valid():
					buff_svc.release(old_lease as CombatTypes.Lease)
				_occupants.erase(uid)

	func _tick_periodic_effects(inside_nodes: Array) -> void:
		if _def.periodic_effects.is_empty():
			return
		var pulse: _ZonePulse
		var observed: Variant
		var template_runtime: Variant
		if (_membership != null and _def.periodic_effects.size() == 1 and _def.periodic_effects[0] != null
				and _def.periodic_effects[0].get_script() == preload("res://System/combat/effects/damage_effect.gd")):
			pulse = _ZonePulse.new()
			observed = load("res://System/combat/observed_skill_batch.gd").new()
			template_runtime = _def.periodic_effects[0].create_runtime(_origin_ctx.derive_for_target(null, _center, true))
		var cursor := 0
		while cursor < inside_nodes.size():
			var member: Variant = inside_nodes[cursor]
			if pulse != null and member is int:
				pulse.ctx = template_runtime.periodic_template()
				if pulse.ctx != null:
					var consumed: int = observed.captured(pulse.ctx, inside_nodes, cursor, pulse, null, 0.0)
					if consumed > 0:
						cursor += consumed
						continue
				else:
					pulse = null
			cursor += 1
			var node: Variant = _index.resolve_member(member, &"zone_periodic") if member is int else member
			if not is_instance_valid(node):
				continue
			for eff in _def.periodic_effects:
				if eff is EffectDefinition:
					var sub_ctx := _origin_ctx.derive_for_target(node, _center, true)
					var rt := (eff as EffectDefinition).create_runtime(sub_ctx)
					if rt != null:
						if CpuDetail.active: CpuDetail.effect(rt, "start:")
						rt.start(sub_ctx)
						if CpuDetail.active: CpuDetail.pop()
						if rt.is_sustained():
							var max_dur: float = float(eff.get(&"duration")) if eff.get(&"duration") != null and float(eff.get(&"duration")) > 0.0 else 10.0
							_active_sustained.append({"runtime": rt, "elapsed": 0.0, "max_duration": max_dur})
						else:
							rt.dispose()
