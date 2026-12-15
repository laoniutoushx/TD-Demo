class_name AreaEffectEmitter
extends EffectDefinition

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const WorldPose = preload("res://System/unit_system/world_pose.gd")

@export var radius: float = 4.0
@export var height: float = 10.0
@export var shape_y_offset: float = 4.21184
@export var collision_mask: int = 2
@export var on_enter_damage_once: bool = true
@export var on_enter_buff: BuffDefinition
@export var reconcile_interval: float = 0.0
@export var unordered_overlap_query := false

static var _area_pool: Array[int] = []
static var _pool_generation := 0


static func clear_pool() -> void:
	_pool_generation += 1
	for id in _area_pool:
		var a := instance_from_id(id) as Area3D
		if is_instance_valid(a):
			a.free()
	_area_pool.clear()


static func acquire_pooled_area(p_radius: float, p_height: float, p_y_offset: float, p_mask: int) -> Area3D:
	var area: Area3D = null
	while not _area_pool.is_empty():
		var cand := instance_from_id(_area_pool.pop_back()) as Area3D
		if is_instance_valid(cand) and not cand.is_queued_for_deletion():
			cand.remove_meta(&"area_pool_returning")
			area = cand
			break
	if area == null:
		area = Area3D.new()
		var col := CollisionShape3D.new()
		col.name = &"CollisionShape3D"
		col.shape = CylinderShape3D.new()
		area.add_child(col)
	area.collision_layer = 0
	area.collision_mask = p_mask
	var shape_node: CollisionShape3D = area.get_node(^"CollisionShape3D")
	var cyl: CylinderShape3D = shape_node.shape as CylinderShape3D
	cyl.radius = p_radius
	cyl.height = p_height
	shape_node.position.y = p_y_offset
	return area


static func release_pooled_area(area: Area3D) -> void:
	if not is_instance_valid(area) or area.is_queued_for_deletion() or area.has_meta(&"area_pool_returning"):
		return
	area.set_meta(&"area_pool_returning", true)
	area.set_deferred(&"monitoring", false)
	_return_to_pool.call_deferred(area, _pool_generation)


static func _return_to_pool(area: Variant, generation: int) -> void:
	if not is_instance_valid(area) or not (area is Area3D) or (area as Area3D).is_queued_for_deletion():
		return
	var a3 := area as Area3D
	if generation != _pool_generation:
		a3.queue_free()
		return
	if a3.get_parent() != null:
		a3.get_parent().remove_child(a3)
	_area_pool.append(a3.get_instance_id())


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _AreaEmitterRuntime.new(self)


class _AreaEmitterRuntime extends EffectRuntime:
	const AreaMetrics = preload("res://System/combat/combat_pressure_metrics.gd")
	const ENEMY_GROUPS := [&"enemy"]
	const ALLY_GROUPS := [&"ally"]
	const COMBAT_GROUPS := [&"enemy", &"ally"]

	static var _direct_aura := CombatRuntime.has(&"direct-aura")
	static var _indexed_members := CombatRuntime.has(&"aura-roster")
	var _roster: Object
	var _mixed_roster: Variant
	var _owned_zone := false
	var _zone_index: Variant
	var _zone_actors := []
	var _zone_scan := 0
	var _slow_roster: Variant
	var _admitted: Array = []
	var _scanning_mixed := false
	var _rescan_mixed := false
	var _mixed_proxy_ids: Dictionary[int, int] = {} # handle -> pinned Node ID
	static var _initial_aura := CombatRuntime.has(&"initial-aura")
	static var _fused_aura := CombatRuntime.has(&"fused-aura")
	var _aura_buckets := []
	static var _native_overlap := CombatRuntime.has(&"native-overlap")
	static var _native_capped := CombatRuntime.has(&"native-capped-aura")
	var _last_capped := false
	static var _skip_capped := CombatRuntime.has(&"capped-aura")
	static var _shared_aura := CombatRuntime.has(&"shared-aura-source")
	var _source: BuffService.PreparedSource
	var _def: AreaEffectEmitter
	var _ctx: ExecutionContext
	var _hit_ids: Dictionary = {}
	var _timed_buffed_ids: Dictionary = {}
	# One insertion order for both release paths. Positive Node IDs own a
	# CombatTypes.Lease, negative generation handles own a native lease ID.
	var _active_leases: Dictionary = {}
	var _present_targets: Dictionary = {} # target_id -> WeakRef
	var _proxy_handles: Dictionary[int, int] = {}
	var _proxy_pool: Node
	var _proxy_scope: StringName
	var _skill_sys_ref: WeakRef = null
	var _buff_service_ref: WeakRef = null
	var _query_buf: Array = []
	var _current_ids: Dictionary = {}
	var _reconcile_remaining := 0.0

	func _init(p_def: AreaEffectEmitter) -> void:
		_def = p_def

	func _get_skill_system() -> Object:
		var cached: Variant = _skill_sys_ref.get_ref() if _skill_sys_ref != null else null
		if is_instance_valid(cached):
			return cached as Object
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(sys_util):
				var ss: Variant = sys_util.get(&"skill_system")
				if is_instance_valid(ss):
					_skill_sys_ref = weakref(ss)
					return ss as Object
		return null

	func start(ctx: ExecutionContext) -> void:
		_ctx = ctx
		if _def.reconcile_interval > 0.0:
			var phase := posmod(floori(ctx.origin_pos.x * 2.0) + floori(ctx.origin_pos.z * 2.0) * 3, 8)
			_reconcile_remaining = _def.reconcile_interval * (float(phase + 1) / 8.0)
		_sync_spatial_overlaps()

	func advance(delta: float) -> void:
		if disposed:
			return
		if _def.reconcile_interval > 0.0:
			_reconcile_remaining -= delta
			if _reconcile_remaining > 0.0:
				return
			_reconcile_remaining = _def.reconcile_interval
		_sync_spatial_overlaps()

	func _sync_spatial_overlaps() -> void:
		if _scanning_mixed:
			# A synchronous observer may request another scan of this same
			# emitter before acquire returns its lease. Commit that lease
			# first. Other emitters and disposal still run synchronously.
			_rescan_mixed = true
			return
		var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
		var started := metrics.begin() if metrics.profile_phase2 or metrics.profile_scale_work else -1
		if CpuDetail.active: CpuDetail.push("overlap")
		_reconcile_spatial_overlaps()
		while _rescan_mixed and not disposed:
			_rescan_mixed = false
			_reconcile_spatial_overlaps()
		if CpuDetail.active: CpuDetail.pop()
		metrics.end("area_overlap_reconcile", started)

	func _reconcile_spatial_overlaps() -> void:
		if disposed or _ctx == null:
			return
		var ss := _get_skill_system()
		if ss == null:
			return
		var spatial_idx: Variant = ss.get(&"spatial_index")
		if spatial_idx == null:
			return
		if CombatRuntime.cpu_closure and _ctx.params.has(&"aura_world"):
			var world: Variant = _ctx.params.aura_world
			if not world.alive(_ctx.params.aura_owner):
				return
			_ctx.params[&"position"] = world.position_at(_ctx.params.aura_owner)
		var center: Vector3 = _ctx.params.get(&"position", _ctx.origin_pos)
		var scale_val := maxf(0.01, float(_ctx.params.get(&"growth_scale", 1.0)))
		var r := _def.radius * scale_val
		var half_h := _def.height * scale_val * 0.5
		var y_center := center.y + _def.shape_y_offset * scale_val
		var y_min := y_center - half_h
		var y_max := y_center + half_h

		_current_ids.clear()
		var mask := _def.collision_mask & 3
		var groups_to_query := COMBAT_GROUPS
		if mask == 2 or _def.collision_mask == 0:
			groups_to_query = ENEMY_GROUPS
		elif mask == 1:
			groups_to_query = ALLY_GROUPS

		if (_slow_roster == null and groups_to_query == ENEMY_GROUPS and spatial_idx is SpatialUnitIndex
				and spatial_idx.has_mixed_world()
				and _def.on_enter_buff != null and _def.on_enter_buff.group_id == &"move_slow"
				and _def.on_enter_buff.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT):
			_slow_roster = ClassDB.instantiate(&"TDAuraRoster")
		if _slow_roster != null:
			_scanning_mixed = true
			if CpuDetail.active: CpuDetail.push("slow")
			_scan_slow(spatial_idx, center, r, y_min, y_max)
			if CpuDetail.active: CpuDetail.pop()
			_scanning_mixed = false
			return
		if not _owned_zone and _mixed_roster == null and groups_to_query == ENEMY_GROUPS and _can_use_mixed(spatial_idx):
			_owned_zone = _ctx.params.get(&"aura_owner", 0) != 0 and spatial_idx._native_query.has_method(&"advance_aura")
			if not _owned_zone:
				_mixed_roster = ClassDB.instantiate(&"TDAuraRoster")
		if _owned_zone:
			_scanning_mixed = true
			if CpuDetail.active: CpuDetail.push("owned")
			_advance_owned_zone(spatial_idx, center, r, y_min, y_max)
			if CpuDetail.active: CpuDetail.pop()
			_scanning_mixed = false
			return
		if _mixed_roster != null:
			_scanning_mixed = true
			if CpuDetail.active: CpuDetail.push("mixed")
			_scan_mixed(spatial_idx, center, r, y_min, y_max)
			if CpuDetail.active: CpuDetail.pop()
			_scanning_mixed = false
			return

		var native: Variant
		if CpuDetail.active: CpuDetail.push("legacy")
		if _native_overlap and groups_to_query == ENEMY_GROUPS and spatial_idx is SpatialUnitIndex:
			native = spatial_idx._native_query
			if native != null and not native.has_method(&"overlap_prefix"):
				native = null
		# With no previous members there can be no departures. The present
		# table alone de-duplicates entrants, including callback boundaries.
		if (_indexed_members and _roster == null and native != null and _def.unordered_overlap_query
				and _present_targets.is_empty() and ClassDB.class_exists(&"TDAuraRoster")):
			_roster = ClassDB.instantiate(&"TDAuraRoster")
		var previous: int = _roster.begin_scan() if _roster != null else _present_targets.size()
		if _roster != null and AreaMetrics.profile_scale_work:
			AreaMetrics.count("roster_scans")
		var initial := _initial_aura and native != null and previous == 0 and _def.unordered_overlap_query
		for grp in groups_to_query:
			if (_fused_aura and native != null and _def.unordered_overlap_query
					and previous > 0 and native.has_method(&"collect_aura")):
				if spatial_idx.collect_aura(center, r, y_min, y_max, _present_targets, _current_ids, _query_buf, _aura_buckets, _roster):
					if AreaMetrics.profile_scale_work:
						AreaMetrics.count("aura_unchanged")
					if CpuDetail.active: CpuDetail.pop()
					return
			elif _def.unordered_overlap_query:
				spatial_idx.query_radius_unordered(grp, center, r, true, _query_buf)
			else:
				spatial_idx.query_radius(grp, center, r, true, _query_buf)
			var cursor := 0
			var can_group: bool = _native_capped and native != null and native.has_method(&"capped_prefix")
			var streak := 2 if _fused_aura else 0
			while cursor < _query_buf.size():
				if can_group and streak >= 2 and _query_buf.size() - cursor >= 6:
					cursor = _quiet_prefix(native, cursor, y_min, y_max, initial)
					streak = 0
					if cursor >= _query_buf.size():
						break
				if not initial and native != null and (_roster != null or not _present_targets.is_empty()):
					if _roster != null:
						cursor = native.overlap_prefix(_query_buf, cursor, y_min, y_max, _present_targets, _current_ids, _roster)
					else:
						cursor = native.overlap_prefix(_query_buf, cursor, y_min, y_max, _present_targets, _current_ids)
					if cursor >= _query_buf.size():
						break
				var unit: Variant = _query_buf[cursor]
				cursor += 1
				if not is_instance_valid(unit):
					continue
				var pos: Vector3 = WorldPose.position_of(unit)
				if pos.y < y_min or pos.y > y_max:
					continue
				var tid: int = unit.get_instance_id()
				if not initial and _roster == null:
					_current_ids[tid] = unit
				var entering: bool = _roster.touch(tid) if _roster != null else not _present_targets.has(tid)
				if entering:
					if _roster == null:
						_present_targets[tid] = preload("res://System/combat/unit_reference.gd").of(unit)
					var started := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
					_last_capped = false
					notify_body_entered(unit)
					streak = streak + 1 if _last_capped else 0
					if started >= 0:
						AreaMetrics.end("area_enter", started)
						AreaMetrics.count("area_entries")

		if initial:
			if AreaMetrics.profile_scale_work:
				AreaMetrics.count("initial_aura_scans")
			if CpuDetail.active: CpuDetail.pop()
			return
		var exit_started := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
		var leaving: Array
		if _roster != null:
			leaving = _roster.finish_scan()
		else:
			leaving = native.departures(_present_targets, _current_ids) if native != null else _present_targets.keys()
		for tid in leaving:
			if not _current_ids.has(tid):
				if exit_started >= 0:
					AreaMetrics.count("area_exits")
				var target: Object
				if _roster != null:
					if not _active_leases.has(tid):
						_release_proxy(tid)
						continue
					target = instance_from_id(tid)
				else:
					var wr: WeakRef = _present_targets.get(tid) as WeakRef
					target = wr.get_ref() if wr != null else null
					_present_targets.erase(tid)
				if is_instance_valid(target):
					notify_body_exited(target)
				else:
					if _active_leases.has(tid):
						var buff_svc := _get_buff_service()
						if buff_svc != null:
							buff_svc.release(_active_leases[tid])
						_active_leases.erase(tid)
					_release_proxy(tid)
		if exit_started >= 0:
			AreaMetrics.end("area_leave", exit_started)
		if CpuDetail.active: CpuDetail.pop()

	func _can_use_mixed(index: Variant) -> bool:
		if (_roster != null or not _present_targets.is_empty() or _def.on_enter_damage_once
				or not _def.unordered_overlap_query or not index is SpatialUnitIndex
				or not index.has_mixed_world() or int(_ctx.source_snapshot.get("team", 0)) != 1):
			return false
		var selector := _def.targets
		if (selector == null or selector.get_script() != TargetSelector
				or selector.team != CombatTypes.TeamFilter.ALLY or selector.exclude_source
				or not selector.require_alive or not selector.required_tags.is_empty() or selector.max_targets != 0):
			return false
		var buff := _def.on_enter_buff
		if (buff == null or buff.get_script() != BuffDefinition
				or buff.stacking != CombatTypes.StackingPolicy.STACK or buff.max_stacks != 1
				or buff.lifetime_mode != CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
				or &"enemy_aura" not in buff.tags or buff.group_id not in [&"enemy_aura_speed",
					&"enemy_aura_health", &"enemy_aura_regen", &"enemy_aura_armor", &"enemy_aura_resist"]):
			return false
		var service := _get_buff_service()
		return service != null and service.get_script() == BuffService

	# Ordered moving zones retain the generation, not the temporary
	# adapter. Only an entry can deal the authored one-shot damage.
	func _scan_slow(index: SpatialUnitIndex, center: Vector3, radius: float, low: float, high: float) -> void:
		var epoch: int = _slow_roster.begin_mixed_scan()
		index.query_radius_members(&"enemy", center, radius, true, _query_buf, not _def.unordered_overlap_query)
		var cursor := 0
		while cursor < _query_buf.size() and not disposed:
			var pos := index.next_mixed_entry(_slow_roster, epoch, _query_buf, cursor, low, high)
			if pos < 0 or pos >= _query_buf.size():
				break
			cursor = pos + 1
			var member: Variant = _query_buf[pos]
			if member is int and int(_ctx.source_snapshot.get("team", 0)) == 0:
				var selector := _def.targets
				if selector == null or (selector.get_script() == TargetSelector and selector.required_tags.is_empty()
						and selector.team in [CombatTypes.TeamFilter.ANY, CombatTypes.TeamFilter.ENEMY]):
					if _enter_handle_slow(index, member):
						continue
			var target := index.resolve_member(member, &"area_effect_emitter")
			if is_instance_valid(target):
				if member is int:
					_mixed_proxy_ids[member] = target.get_instance_id()
				notify_body_entered(target)
		for id in _slow_roster.finish_mixed_scan(epoch):
			if disposed:
				break
			if id < 0:
				_release_presence(_mixed_proxy_ids.get(-id, 0))
				_mixed_proxy_ids.erase(-id)
			else:
				_release_presence(id)


	# A synchronous hit can kill the target or end the zone. Mark the hit
	# before dispatch so a subsequent node-based status never repeats damage.
	func _enter_handle_slow(index: SpatialUnitIndex, h: int) -> bool:
		if index.existing_proxy(h) != null or not index._world.alive(h):
			return false
		var service := _get_buff_service()
		if service == null or service.get_script() != BuffService:
			return false
		if _def.on_enter_damage_once and not _hit_ids.has(-h):
			var source := _ctx.get_source()
			if not source is BaseUnit or source.player_group != 0:
				return false
			var damage := DamageCtx.new(source, null, float(_ctx.source_snapshot.get("base_damage", 0.0)))
			damage.is_secondary = true
			_ctx.apply_lineage_to_damage(damage)
			var batch: Variant = load("res://System/combat/observed_skill_batch.gd").new()
			_hit_ids[-h] = true
			if not batch.effect_hits(damage, [h], 0):
				_hit_ids.erase(-h)
				return false
			if disposed or not index._world.alive(h):
				return true
		var lease := service.try_handle_status(h, _def.on_enter_buff, self, _ctx.source_snapshot)
		if lease == null:
			return false
		_active_leases[-h] = lease
		_mixed_proxy_ids[h] = -h
		return true


	# CombatZones owns membership and the cursor. Only projected additions,
	# departures and rows with script-side observers cross the boundary.
	func _advance_owned_zone(index: Variant, center: Vector3, radius: float, low: float, high: float) -> void:
		if not index.has_mixed_world() or _get_buff_service() == null:
			return
		var outer_index: Variant = _zone_index
		_zone_index = index
		_zone_scan = 0
		if CpuDetail.active: CpuDetail.push("native_aura")
		var actors: Array = index._actor_radius(&"enemy", center, radius, true, _zone_actors if outer_index == null else [])
		var quiet := false
		if CombatRuntime.cpu_closure:
			var svc := _get_buff_service()
			_zone_scan = svc.begin_handle_aura_scan()
			quiet = svc.can_project_zone(_zone_scan, _def.on_enter_buff, true)
			if CpuDetail.active and quiet: AreaMetrics.count("aura_initial_quiet")
		var counts: Vector3i = index._native_query.advance_aura(index._world, _ctx.params.aura_owner,
			_ctx.params.aura_spec, radius, low, high, actors,
			_timed_enter if CpuDetail.aura else _zone_enter, _zone_flush, _zone_leave, quiet)
		if CpuDetail.active: CpuDetail.pop()
		actors.clear()
		_zone_index = outer_index
		_zone_scan = 0
		if CpuDetail.active and counts.x >= 0:
			AreaMetrics.count_work(&"aura_silent_caps", counts.z)
		if AreaMetrics.profile_scale_work and counts.x >= 0:
			AreaMetrics.count("owned_zone_scans")
			AreaMetrics.count_work(&"area_entries", counts.x)
			AreaMetrics.count_work(&"area_exits", counts.y)
			AreaMetrics.count_work(&"world_aura_capped", counts.z)
			AreaMetrics.count_work(&"world_aura_batch_caps", counts.z)


	func _timed_enter(member: Variant) -> int:
		if CpuDetail.aura: CpuDetail.push("zone_enter")
		var decision := _zone_enter(member)
		if CpuDetail.aura: CpuDetail.pop()
		return decision

	func _zone_enter(member: Variant) -> int:
		if CpuDetail.active: AreaMetrics.count("aura_handle_boundary" if member is int else "aura_actor_boundary")
		if disposed:
			return -1
		if member is int:
			var svc: Variant = _get_buff_service()
			if not _zone_scan:
				_zone_scan = svc.begin_handle_aura_scan()
			var lid: int = svc.enter_handle_aura(member, _def.on_enter_buff, self,
				_ctx.source_snapshot, _zone_scan, _ctx.params.aura_owner)
			if disposed:
				if lid > 0:
					svc.release_handle_aura(lid)
				return -1
			if lid >= 0:
				if lid:
					_active_leases[-member] = lid
				return int(svc.can_project_zone(_zone_scan, _def.on_enter_buff))
			var unit: BaseUnit = _zone_index.resolve_member(member, &"area_effect_emitter")
			if is_instance_valid(unit):
				_mixed_proxy_ids[member] = unit.get_instance_id()
				notify_body_entered(unit)
		elif is_instance_valid(member):
			notify_body_entered(member)
		_zone_scan = 0
		if disposed:
			return -1
		if CombatRuntime.cpu_closure:
			var service := _get_buff_service()
			if service == null:
				return -1
			_zone_scan = service.begin_handle_aura_scan()
			return int(service.can_project_zone(_zone_scan, _def.on_enter_buff, true))
		return 0


	func _zone_flush(handles: Array) -> bool:
		if CpuDetail.aura: CpuDetail.push("projection")
		var svc: Variant = _get_buff_service()
		svc.project_zone(handles, _active_leases, _ctx.params.aura_spec, _def.on_enter_buff, self)
		if CpuDetail.aura: CpuDetail.pop()
		return not disposed


	func _zone_leave(leaving: Array) -> bool:
		if CpuDetail.aura: CpuDetail.push("leave")
		_release_mixed_entries(leaving, _get_buff_service())
		if CpuDetail.aura: CpuDetail.pop()
		return not disposed


	func _scan_mixed(index: Variant, center: Vector3, radius: float, low: float, high: float) -> void:
		var svc: Variant = _get_buff_service()
		if svc == null:
			return
		var epoch: int = index.begin_mixed_zone(_mixed_roster, center, radius, _query_buf,
			_ctx.params.get(&"aura_owner", 0), _ctx.params.get(&"aura_spec", 0))
		if epoch <= 0:
			return
		var scan := 0
		var quiet_spec := 0
		var cursor := 0
		var entries := 0
		var touched := false
		while cursor < _query_buf.size():
			var span_started := AreaMetrics.begin() if quiet_spec and AreaMetrics.profile_scale_work else -1
			var i: int = cursor if touched else index.next_mixed_entry(
				_mixed_roster, epoch, _query_buf, cursor, low, high, quiet_spec)
			touched = false
			if span_started >= 0:
				AreaMetrics.end("area_enter", span_started)
			quiet_spec = 0
			if i < 0:
				return
			if i >= _query_buf.size():
				break
			cursor = i + 1
			var member: Variant = _query_buf[i]
			var started := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
			if member is int:
				if scan == 0:
					scan = svc.begin_handle_aura_scan()
				var lid: int = svc.enter_handle_aura(member, _def.on_enter_buff, self, _ctx.source_snapshot, scan, _ctx.params.get(&"aura_owner", 0))
				if lid > 0:
					if disposed:
						svc.release_handle_aura(lid)
					else:
						_active_leases[-member] = lid
				elif lid == 0:
					quiet_spec = svc.quiet_cap_spec(scan)
				elif lid < 0 and not disposed:
					scan = 0
					# External observers, proxies and incompatible statuses
					# follow the ordinary script path at the same position.
					var unit: BaseUnit = index.resolve_member(member, &"area_effect_emitter")
					if is_instance_valid(unit):
						_mixed_proxy_ids[member] = unit.get_instance_id()
						notify_body_entered(unit)
				if lid >= 0 and not disposed and cursor < _query_buf.size() and _query_buf[cursor] is int:
					cursor = svc.submit_mixed_buff_batch(scan, _ctx.params.get(&"aura_owner", 0),
						_ctx.params.get(&"aura_spec", 0), epoch, _query_buf, cursor, low, high,
						_admitted, _active_leases, _def.on_enter_buff, self)
					touched = not _admitted.is_empty() and _admitted.back() is int and _admitted.back() < 0
					var added := _admitted.size() - int(touched)
					entries += added
					if added and AreaMetrics.profile_scale_work:
						AreaMetrics.count_work(&"area_entries", added)
				# A capped member remains present without a lease. Only a
				# real exit and re-entry may retry after its winner dies.
			elif is_instance_valid(member):
				scan = 0
				notify_body_entered(member)
			entries += 1
			if started >= 0:
				AreaMetrics.end("area_enter", started)
				AreaMetrics.count("area_entries")
			if disposed:
				return
		var exit_started := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
		var leaving: Array = _mixed_roster.finish_mixed_scan(epoch)
		_release_mixed_entries(leaving, svc)
		if disposed:
			return
		if exit_started >= 0:
			var silent: Vector2i = _mixed_roster.mixed_silent_counts(epoch)
			if silent.x:
				AreaMetrics.count_work(&"world_aura_batch_caps", silent.x)
				AreaMetrics.count_work(&"world_aura_capped", silent.x)
				AreaMetrics.count_work(&"area_entries", silent.x)
			AreaMetrics.count_work(&"area_exits", leaving.size() + silent.y)
			if entries == 0 and leaving.is_empty() and silent == Vector2i.ZERO:
				AreaMetrics.count("aura_unchanged")
			AreaMetrics.end("area_leave", exit_started)


	func _release_mixed_entries(leaving: Array, svc: Variant) -> void:
		var cursor := 0
		while cursor < leaving.size():
			var key: int = leaving[cursor]
			if key < 0 and _active_leases.has(key):
				var consumed: int = svc.release_quiet_handle_auras(leaving, cursor, _active_leases)
				if consumed:
					cursor += consumed
					continue
			cursor += 1
			if key < 0 and _mixed_proxy_ids.has(-key):
				var handle := -key
				key = _mixed_proxy_ids[handle]
				_mixed_proxy_ids.erase(handle)
			_release_presence(key)
			if disposed:
				return

	# Only the built-in passive aura and the two known no-op UI cases are eligible.
	# Recheck listeners and the selected unit after every script boundary.
	func _quiet_prefix(native: Object, cursor: int, low: float, high: float, initial := false) -> int:
		var selector := _def.targets
		var buff := _def.on_enter_buff
		if (disposed or _def.on_enter_damage_once or selector == null or selector.get_script() != TargetSelector
				or selector.team != CombatTypes.TeamFilter.ALLY or selector.exclude_source
				or not selector.require_alive or not selector.required_tags.is_empty()
				or buff == null
				or buff.stacking != CombatTypes.StackingPolicy.STACK or buff.max_stacks != 1
				or buff.lifetime_mode != CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
				or not buff.cues.is_empty() or &"buff" not in buff.tags
				or &"debuff" in buff.tags or &"curse" in buff.tags):
			return cursor
		var svc := _get_buff_service()
		if svc == null or svc.get_script() != BuffService or svc._expiry_display_depth != 0:
			return cursor
		if _source == null and _fused_aura:
			var known: WeakRef = svc._validated_assets.get(buff.get_instance_id())
			if known == null or known.get_ref() != buff:
				return cursor
			_source = svc.prepare_source(self)
			_source.validated_definition = buff
			_source.validation_owner_id = svc.get_instance_id()
			_source.validation_epoch = svc._asset_validation_epoch
		if (_source == null or _source.validated_definition != buff
				or _source.validation_owner_id != svc.get_instance_id()
				or _source.validation_epoch != svc._asset_validation_epoch):
			return cursor
		var key := buff.group_id if buff.group_id != &"" else buff.buff_id
		var index: BuffService.AuraMembers = svc._aura_members.get(key)
		if index == null or index.definition != buff:
			return cursor
		var selected := {}
		var handles := {}
		var has_system := false
		for connection in svc.buff_updated.get_connections():
			var cb: Callable = connection.callable
			var listener := cb.get_object()
			if (connection.flags != 0 or not is_instance_valid(listener)
					or cb != Callable(listener, &"_on_service_buff_updated")):
				return cursor
			if listener.get_script() == BuffSystem:
				if has_system or listener.buff_service != svc:
					return cursor
				handles = listener._service_cue_handles
				has_system = true
			elif listener.get_script() == ActionBar.BuffBarComponent:
				if not is_instance_valid(listener._action_bar):
					return cursor
				var chosen: Object = listener._action_bar.active_unit
				if is_instance_valid(chosen):
					selected[chosen.get_instance_id()] = true
			else:
				return cursor
		var start := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
		var team := int(_ctx.source_snapshot.get("team", 0))
		var eligible := PackedByteArray()
		for i in range(cursor, _query_buf.size()):
			var unit := _query_buf[i] as Enemy
			eligible.append(int(is_instance_valid(unit) and unit.get_script() == Enemy and unit._is_logic_alive
				and unit.player_owner_idx == team and unit.immune_tags.is_empty()))
		var span: Vector2i = native.capped_prefix(_query_buf, cursor, low, high, _present_targets, _current_ids, {
			"members": index.refs, "groups": svc._groups, "leases": svc._leases, "targets": svc._targets,
			"roster": _roster, "initial": initial, "selected": selected, "handles": handles, "active": _active_leases,
			"traits": svc._hit_traits, "burns": svc._burn_cache, "definition": buff, "script": Enemy,
			"eligible": eligible,
			"key": key,
		})
		if BuffService._track_hit_traits_revision:
			svc.hit_traits_revision += span.y
		if start >= 0:
			AreaMetrics.end("area_enter", start)
			AreaMetrics.count_work(&"area_entries", span.y)
			AreaMetrics.count_work(&"capped_stacks", span.y)
			AreaMetrics.count_work(&"capped_shortcuts", span.y)
			AreaMetrics.count_work(&"native_capped_entries", span.y)
		return span.x


	func _get_buff_service() -> BuffService:
		if _buff_service_ref != null:
			var cached := _buff_service_ref.get_ref() as BuffService
			if cached != null:
				return cached
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(sys_util):
				var bs: Variant = sys_util.get(&"buff_system")
				if is_instance_valid(bs):
					var service := bs.get(&"buff_service") as BuffService
					if service != null:
						_buff_service_ref = weakref(service)
					return service
		return null

	# A capped stack still counts as present. Keep the same lightweight
	# identity until exit even if the winning aura is removed first.
	func _retain_proxy(target: Node, tid: int) -> void:
		if _proxy_handles.has(tid):
			return
		if _proxy_scope == &"":
			_proxy_scope = StringName("area_%d" % get_instance_id())
			_proxy_pool = target.get_parent()
		var handle := int(target.get_meta(&"_world_proxy"))
		if is_instance_valid(_proxy_pool) and _proxy_pool.acquire(handle, _proxy_scope) == target:
			_proxy_handles[tid] = handle

	func _release_proxy(tid: int) -> void:
		if _proxy_handles.has(tid):
			var handle := _proxy_handles[tid]
			_proxy_handles.erase(tid)
			if is_instance_valid(_proxy_pool):
				_proxy_pool.release(handle, _proxy_scope)

	func notify_body_entered(target: Object) -> void:
		if disposed or not is_instance_valid(target):
			return
		var tid := target.get_instance_id()
		if _def.targets != null:
			var src_team := int(_ctx.source_snapshot.get("team", 0))
			var src_id := int(_ctx.source_snapshot.get("source_id", 0))
			if not _def.targets.matches(src_team, src_id, target):
				return
		if (_slow_roster == null and target.has_meta(&"_world_proxy") and target is Node and _def.on_enter_buff != null
				and _def.on_enter_buff.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT):
			_retain_proxy(target, tid)

		# Presence leases use the pinned Node. A one-shot survives both
		# exit and release of that Node, so key it by the actual lifetime.
		var timed := _def.on_enter_buff != null and _def.on_enter_buff.lifetime_mode == CombatTypes.LifetimeMode.TIMED
		var key := preload("res://System/combat/unit_reference.gd").hit_key(target) if _def.on_enter_damage_once or timed else tid
		if _def.on_enter_damage_once and not _hit_ids.has(key):
			_hit_ids[key] = true
			if target.has_method(&"apply_snapshot_damage"):
				target.call(&"apply_snapshot_damage", float(_ctx.source_snapshot.get("base_damage", 0.0)))
			elif target.has_method(&"take_damage"):
				var dmg := float(_ctx.source_snapshot.get("base_damage", 0.0))
				var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
				var dmg_ctx: Variant = dmg_ctx_cls.new(_ctx.get_source(), target, dmg)
				dmg_ctx.is_secondary = true
				_ctx.apply_lineage_to_damage(dmg_ctx)
				target.call(&"take_damage", dmg_ctx)

		var buff_svc := _get_buff_service()
		if _def.on_enter_buff != null and buff_svc != null:
			if timed:
				if not _timed_buffed_ids.has(key):
					_timed_buffed_ids[key] = true
					buff_svc.acquire(_def.on_enter_buff, self, target, _ctx.source_snapshot)
			elif not _active_leases.has(tid):
				if (_shared_aura or _skip_capped) and _source == null:
					_source = buff_svc.prepare_source(self)
				if _skip_capped and buff_svc.notify_full_stack(_def.on_enter_buff, _source, target, tid):
					_last_capped = true
					return
				var lease: CombatTypes.Lease
				if (_direct_aura and _source != null and buff_svc.get_script() == BuffService
						and target.get_script() == Enemy):
					lease = buff_svc.enter_passive_aura(_def.on_enter_buff, self, target, tid, _ctx.source_snapshot, _source)
				if lease == null:
					lease = buff_svc.acquire(_def.on_enter_buff, self, target, _ctx.source_snapshot, _source)
				if lease.is_valid():
					# A synchronous buff_applied listener can remove the
					# emitter while acquire() still owns the new lease.
					if disposed:
						buff_svc.release(lease)
					else:
						_active_leases[tid] = lease

	func notify_body_exited(target: Object) -> void:
		if not is_instance_valid(target):
			return
		_release_presence(target.get_instance_id())

	func _release_presence(tid: int) -> void:
		if _active_leases.has(tid):
			var lease: Variant = _active_leases[tid]
			_active_leases.erase(tid)
			var buff_svc: Variant = _get_buff_service()
			if buff_svc != null:
				if lease is int:
					buff_svc.release_handle_aura(lease)
				else:
					buff_svc.release(lease)
		if tid > 0:
			_release_proxy(tid)

	func dispose() -> void:
		if disposed:
			return
		var started := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
		super.dispose()
		var buff_svc: Variant = _get_buff_service()
		if buff_svc != null and (_owned_zone or _mixed_roster != null):
			var keys := _active_leases.keys()
			var cursor := 0
			while cursor < keys.size():
				var key: int = keys[cursor]
				# A release listener may synchronously evict a later target.
				if not _active_leases.has(key):
					cursor += 1
					continue
				if key < 0:
					var consumed: int = buff_svc.release_quiet_handle_auras(keys, cursor, _active_leases)
					if consumed:
						cursor += consumed
						continue
					buff_svc.release_handle_aura(_active_leases[key])
				else:
					buff_svc.release(_active_leases[key])
				cursor += 1
		elif buff_svc != null:
			for lease in _active_leases.values():
				if lease is int:
					buff_svc.release_handle_aura(lease)
				else:
					buff_svc.release(lease)
		_active_leases.clear()
		_mixed_proxy_ids.clear()
		if _mixed_roster != null:
			_mixed_roster.clear()
		if is_instance_valid(_proxy_pool):
			for tid in _proxy_handles:
				_proxy_pool.release(_proxy_handles[tid], _proxy_scope)
		_proxy_handles.clear()
		_proxy_pool = null
		_present_targets.clear()
		if _roster != null:
			_roster.clear()
		_timed_buffed_ids.clear()
		_hit_ids.clear()
		if started >= 0:
			AreaMetrics.end("area_dispose", started)
