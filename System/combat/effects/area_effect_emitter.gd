class_name AreaEffectEmitter
extends EffectDefinition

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

	static var _fused_aura := "--fused-aura" in OS.get_cmdline_user_args()
	var _aura_buckets := []
	static var _native_overlap := "--native-overlap" in OS.get_cmdline_user_args()
	static var _native_capped := "--native-capped-aura" in OS.get_cmdline_user_args()
	var _last_capped := false
	static var _skip_capped := "--capped-aura" in OS.get_cmdline_user_args()
	static var _shared_aura := "--shared-aura-source" in OS.get_cmdline_user_args()
	var _source: BuffService.PreparedSource
	var _def: AreaEffectEmitter
	var _ctx: ExecutionContext
	var _hit_ids: Dictionary = {}
	var _timed_buffed_ids: Dictionary = {}
	var _active_leases: Dictionary = {} # target_id -> CombatTypes.Lease (WHILE_SOURCE_PRESENT)
	var _present_targets: Dictionary = {} # target_id -> WeakRef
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
		var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
		var started := metrics.begin() if metrics.profile_phase2 or metrics.profile_scale_work else -1
		_reconcile_spatial_overlaps()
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

		var native: Variant
		if _native_overlap and groups_to_query == ENEMY_GROUPS and spatial_idx is SpatialUnitIndex:
			native = spatial_idx._native_query
			if native != null and not native.has_method(&"overlap_prefix"):
				native = null
		for grp in groups_to_query:
			if (_fused_aura and native != null and _def.unordered_overlap_query
					and not _present_targets.is_empty() and native.has_method(&"collect_aura")):
				if spatial_idx.collect_aura(center, r, y_min, y_max, _present_targets, _current_ids, _query_buf, _aura_buckets):
					if AreaMetrics.profile_scale_work:
						AreaMetrics.count("aura_unchanged")
					return
			elif _def.unordered_overlap_query:
				spatial_idx.query_radius_unordered(grp, center, r, true, _query_buf)
			else:
				spatial_idx.query_radius(grp, center, r, true, _query_buf)
			var cursor := 0
			var can_group: bool = _native_capped and native != null and native.has_method(&"capped_prefix")
			var streak := 0
			while cursor < _query_buf.size():
				if can_group and streak >= 2 and _query_buf.size() - cursor >= 6:
					cursor = _quiet_prefix(native, cursor, y_min, y_max)
					streak = 0
					if cursor >= _query_buf.size():
						break
				if native != null and not _present_targets.is_empty():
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
				_current_ids[tid] = unit
				if not _present_targets.has(tid):
					_present_targets[tid] = weakref(unit)
					var started := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
					_last_capped = false
					notify_body_entered(unit)
					streak = streak + 1 if _last_capped else 0
					if started >= 0:
						AreaMetrics.end("area_enter", started)
						AreaMetrics.count("area_entries")

		var exit_started := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
		var leaving: Array = native.departures(_present_targets, _current_ids) if native != null else _present_targets.keys()
		for tid in leaving:
			if not _current_ids.has(tid):
				if exit_started >= 0:
					AreaMetrics.count("area_exits")
				var wr: WeakRef = _present_targets[tid] as WeakRef
				var target: Object = wr.get_ref() if wr != null else null
				_present_targets.erase(tid)
				if is_instance_valid(target):
					notify_body_exited(target)
				elif _active_leases.has(tid):
					var buff_svc := _get_buff_service()
					if buff_svc != null:
						buff_svc.release(_active_leases[tid])
					_active_leases.erase(tid)
		if exit_started >= 0:
			AreaMetrics.end("area_leave", exit_started)

	# Only the built-in passive aura and the two known no-op UI cases are eligible.
	# Recheck listeners and the selected unit after every script boundary.
	func _quiet_prefix(native: Object, cursor: int, low: float, high: float) -> int:
		var selector := _def.targets
		var buff := _def.on_enter_buff
		if (disposed or _def.on_enter_damage_once or selector == null or selector.get_script() != TargetSelector
				or selector.team != CombatTypes.TeamFilter.ALLY or selector.exclude_source
				or not selector.require_alive or not selector.required_tags.is_empty()
				or buff == null or _source == null or _source.validated_definition != buff
				or buff.stacking != CombatTypes.StackingPolicy.STACK or buff.max_stacks != 1
				or buff.lifetime_mode != CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
				or not buff.cues.is_empty() or &"buff" not in buff.tags
				or &"debuff" in buff.tags or &"curse" in buff.tags):
			return cursor
		var svc := _get_buff_service()
		if (svc == null or svc.get_script() != BuffService or svc._expiry_display_depth != 0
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
		var span: Vector2i = native.capped_prefix(_query_buf, cursor, low, high, _present_targets, _current_ids, {
			"members": index.refs, "groups": svc._groups, "leases": svc._leases, "targets": svc._targets,
			"selected": selected, "handles": handles, "active": _active_leases,
			"traits": svc._hit_traits, "burns": svc._burn_cache, "definition": buff, "script": Enemy,
			"team": int(_ctx.source_snapshot.get("team", 0)), "stack": buff.stacking,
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

	func notify_body_entered(target: Object) -> void:
		if disposed or not is_instance_valid(target):
			return
		var tid := target.get_instance_id()
		if _def.targets != null:
			var src_team := int(_ctx.source_snapshot.get("team", 0))
			var src_id := int(_ctx.source_snapshot.get("source_id", 0))
			if not _def.targets.matches(src_team, src_id, target):
				return

		if _def.on_enter_damage_once and not _hit_ids.has(tid):
			_hit_ids[tid] = true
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
			if _def.on_enter_buff.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
				if not _timed_buffed_ids.has(tid):
					_timed_buffed_ids[tid] = true
					buff_svc.acquire(_def.on_enter_buff, self, target, _ctx.source_snapshot)
			elif not _active_leases.has(tid):
				if (_shared_aura or _skip_capped) and _source == null:
					_source = buff_svc.prepare_source(self)
				if _skip_capped and buff_svc.notify_full_stack(_def.on_enter_buff, _source, target, tid):
					_last_capped = true
					return
				var lease := buff_svc.acquire(_def.on_enter_buff, self, target, _ctx.source_snapshot, _source)
				if lease.is_valid():
					_active_leases[tid] = lease

	func notify_body_exited(target: Object) -> void:
		if not is_instance_valid(target):
			return
		var tid := target.get_instance_id()
		if _active_leases.has(tid):
			var buff_svc := _get_buff_service()
			if buff_svc != null:
				buff_svc.release(_active_leases[tid])
			_active_leases.erase(tid)

	func dispose() -> void:
		if disposed:
			return
		var started := AreaMetrics.begin() if AreaMetrics.profile_scale_work else -1
		super.dispose()
		var buff_svc := _get_buff_service()
		if buff_svc != null:
			for lease in _active_leases.values():
				buff_svc.release(lease)
		_active_leases.clear()
		_present_targets.clear()
		_timed_buffed_ids.clear()
		_hit_ids.clear()
		if started >= 0:
			AreaMetrics.end("area_dispose", started)
