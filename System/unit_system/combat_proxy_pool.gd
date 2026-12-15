extends Node

## One pool per active level, only for ordinary enemies owned by TDCombatWorld.
## Wrappers are shared across simultaneous leases, never rebound to a new life.
## factory(handle, spec_id) returns a fresh, unparented Node3D with a BaseUnit
## adapter. It must not register a combat actor, own HP, or tick simulation.
## release(unit, handle) detaches any borrowed presentation before queue_free.
const GROUP := &"combat_proxy_pools"
const PICK := &"_picker"
const FOCUS := &"_focus"
const TERMINAL := &"_terminal"
const UnitReference = preload("res://System/combat/unit_reference.gd")

var _world: Variant
var _factory: Callable
var _release: Callable
var _bounds: Array[AABB] = []
var _scales := PackedVector3Array()
var _height_range: Vector2
var _margin: float
var enemy_group: int
var _units := {} # generation-bearing handle -> BaseUnit
var _handles := {} # transient Node instance ID -> handle
var _owners := {} # handle -> set of lease scopes
var _created := 0
var _acquire_reasons := {}
var _reuse_until := {}
var _parked := {}
var _immune_text_ms := {}
var _same_life_reuses := 0
const VIEW_GRACE_TICKS := 15
var _released := 0
var _peak_active := 0
var _peak_nodes := 0
var _sample_ids := {}
var _pending_vat: Array[BaseUnit] = []
var _released_vat := 0
var _observed_vat := 0
var _weak_vat := 0
var _vat_observers := {}
var _physical_tick := -1
var _physical_timer: SceneTreeTimer
var _constructing := {}
var _pending_release := false
var _bars: Node
var _hover := 0
var _selected := PackedInt64Array()
var meteor_half := PackedVector2Array()
var _catalog: Variant
var _roster: Node
var _session := 0
var _anchors := PackedFloat32Array()
var _levels := {}
var _traits := {}
var _minion_definitions := {}
var _aura_names := {}
var _buffs: BuffService
var _commands: Callable
var _adapter: Script
var _route_path: BakedPathData


## Call once after register_wave_specs. No enemy scene is instantiated here.
static func attach_level(level: Node, context: Variant, y_limits := Vector2(-64, 64), bars: Node = null) -> Variant:
	if not is_instance_valid(level) or not is_instance_valid(context) or context.world == null or context.combat_specs == null:
		return null
	var catalog: Variant = context.combat_specs
	var bounds: Array[AABB] = []
	var scales := PackedVector3Array()
	var anchors := PackedFloat32Array()
	var models := {}
	for i in int(catalog.enemy_rows.size() / catalog.ENEMY_STRIDE):
		var spec: EnemyResource = catalog.enemy_resource(i + 1)
		if spec == null:
			return null
		if not models.has(spec.model_path):
			models[spec.model_path] = _scene_geometry(spec.model_path)
		var geometry: Dictionary = models[spec.model_path]
		var box: AABB = geometry.bounds
		scales.append(geometry.scale)
		bounds.append(box)
		var scale_y := spec.aabb_height_scale if spec.aabb_height_scale > 0 else 1.0
		anchors.append(maxf(box.size.y * scale_y, box.end.y) + 0.30)
	if bounds.is_empty():
		return null
	var pool: Variant = load("res://System/unit_system/combat_proxy_pool.gd").new()
	pool.name = "CombatProxyPool"
	pool._roster = level.get_node_or_null("EnemySimulationManager")
	if pool._roster == null or pool._roster.battle != context:
		pool.free()
		return null
	pool._catalog = catalog
	if preload("res://System/combat/combat_runtime.gd").meteor_trial:
		for i in bounds.size():
			var half_size := bounds[i].grow(catalog.enemy_resource(i + 1).aabb_scale).size * 0.5
			pool.meteor_half.append(Vector2(half_size.x, half_size.z))
	pool._buffs = context.resolve_buff_service()
	pool._session = context.session_id
	pool._anchors = anchors
	pool._scales = scales
	pool._adapter = load("res://System/unit_system/combat_enemy_proxy.gd")
	if not pool.configure(context.world, pool._create_adapter, pool._detach_adapter, bounds, y_limits, 1):
		pool.free()
		return null
	level.add_child(pool)
	if is_instance_valid(bars):
		pool.bind_health_bars(bars, anchors)
	else:
		pool._find_health_bars.call_deferred()
	return pool


static func _scene_geometry(model: PackedScene) -> Dictionary:
	# Build only a temporary skeleton of plain transforms and mesh references
	# once per model. Use the actor's exact material filters and corner math
	# without executing scene scripts, gameplay RNG or animation controllers.
	var root := Node3D.new()
	if model != null:
		_read_geometry(model.get_state(), root)
	var bounds := CommonUtil.get_node_hierarchy_local_aabb(root)
	var scale := root.scale
	root.free()
	return {"bounds": bounds, "scale": scale}


static func _read_geometry(scene: SceneState, root: Node3D) -> void:
	var nodes := {".": root}
	for i in scene.get_node_count():
		var path := String(scene.get_node_path(i))
		var current := root
		if i > 0:
			var parent: Node3D = nodes.get(path.get_base_dir(), root)
			current = MeshInstance3D.new() if scene.get_node_type(i) == &"MeshInstance3D" else Node3D.new()
			current.name = scene.get_node_name(i)
			parent.add_child(current)
			nodes[path] = current
		var nested: PackedScene = scene.get_node_instance(i)
		if nested != null:
			_read_geometry(nested.get_state(), current)
		for group in scene.get_node_groups(i):
			current.add_to_group(group)
		for p in scene.get_node_property_count(i):
			var key := scene.get_node_property_name(i, p)
			if key in [&"transform", &"visible"] or (current is MeshInstance3D
					and key in [&"mesh", &"material_override", &"surface_material_override/0"]):
				current.set(key, scene.get_node_property_value(i, p))


func _find_health_bars() -> void:
	if not is_inside_tree():
		return
	for bars in get_tree().get_nodes_in_group(&"screen_health_bars"):
		if get_parent().is_ancestor_of(bars):
			bind_health_bars(bars, _anchors)
			return


func bind_route(path: BakedPathData) -> void:
	_route_path = path


func _create_adapter(handle: int, spec_id: int, retiring_uid := "") -> Node3D:
	var resource: EnemyResource = _minion_definitions.get(handle)
	if resource == null:
		resource = _catalog.enemy_resource(spec_id)
	if resource == null or resource.is_boss or not is_instance_valid(_roster):
		return null
	var uid: String = _roster.handle_uid(handle)
	# Population callbacks run after roster removal, while this exact
	# generation is still valid in the World. Only a terminal caller can
	# supply the identity captured immediately before unregistering it.
	if uid.is_empty() and not retiring_uid.is_empty() and not _world.alive(handle):
		uid = retiring_uid
	if uid.is_empty():
		return null
	var adapter: Variant = Node3D.new()
	adapter.scale = _scales[spec_id - 1]
	adapter.set_script(_adapter)
	adapter.bind(_world, _session, handle, uid, resource, _bounds[spec_id - 1], _dispatch, _route_path)
	adapter._cached_bctx_ref = weakref(_roster.battle)
	adapter.set_meta(&"_combat_context_ref", adapter._cached_bctx_ref)
	if _traits.has(handle):
		adapter.apply_spawn_stats(_traits[handle], _aura_names.get(handle, []))
	if _minion_definitions.has(handle):
		# WaveManager path children have origin_wave metadata, while the
		# spawner-only field wave_index retains its default -1.
		adapter.wave_index = -1
		if resource.clz_name == &"splitter_child":
			adapter.set_meta(&"is_split_child", true)
	return adapter


func _detach_adapter(unit: BaseUnit, handle: int) -> void:
	if is_instance_valid(_world):
		_world.set_view(handle, false)
	unit.unbind()


func _enter_adapter(unit: BaseUnit, handle: int) -> void:
	_world.set_view(handle, true)
	unit.player_group = enemy_group
	unit.player_owner_idx = enemy_group
	unit.set_meta(&"_world_proxy", handle)
	if _buffs != null:
		unit._buff_attachment = _buffs
		_buffs.attach_proxy(unit, handle)
	add_child(unit)
	if _buffs != null and _world.has_method(&"bind_observers"):
		var policy: Variant = load("res://System/combat/view_observation.gd")
		if not policy.bind().is_empty():
			_world.bind_observers(handle, unit.get_instance_id(), policy.mask(unit, _buffs, _roster.battle.rules),
				_buffs.count_distinct_curse_groups(unit) >= 2, _buffs.has_active_group(unit, &"five_deity_burn"))
			if unit.get(&"world_session") == _session and unit.runtime.vitals == _world and unit.runtime.vitals_handle == handle:
				_world.bind_view_inputs(handle, _session, unit.get_instance_id(), unit.take_damage_callback_list,
					unit.runtime.temporary_shields, unit.runtime.legacy_evasion_rolls)
	if unit.is_in_group(&"selectable_units"):
		unit.remove_from_group(&"selectable_units")


func set_command_handler(handler: Callable) -> void:
	_commands = handler


func _dispatch(operation: StringName, handle: int, payload: Variant) -> bool:
	if not _living(handle) or not _commands.is_valid():
		return false
	return _commands.call(operation, handle, payload)


func set_level(handle: int, value: int) -> void:
	if not _living(handle):
		return
	_levels[handle] = maxi(1, value)
	if is_instance_valid(_bars):
		_bars.set_world_level(handle, _levels[handle])
	if _catalog != null and _units.has(handle):
		_units[handle].refresh_from_world(_levels[handle])


func set_spawn_stats(handle: int, stats: Variant, minion: EnemyResource = null, origin_wave := -1) -> void:
	if not _living(handle):
		return
	if minion != null:
		# Siblings share one generated definition. Never write its live
		# parent-derived stats into the stable catalogue template.
		_minion_definitions[handle] = minion
	# Copy the reusable roll result. IDs stay exclusively in the roster.
	_traits[handle] = PackedFloat64Array([origin_wave if minion != null else _levels.get(handle, 1),
		stats.strength, stats.agility, stats.spirit, stats.constitution,
		stats.base_speed, stats.base_armor, stats.base_magic_resistance,
		stats.base_health_regen_pct, stats.fields[8], stats.evasion_chance,
		stats.money_reward, stats.wood_reward, stats.score_reward, int(stats.wave_jammer),
		stats.fields[0], stats.fields[2], stats.fields[3], stats.fields[4], stats.fields[7]])
	if stats.aura != null:
		var buff: BuffDefinition = stats.aura.aura_buff
		_aura_names[handle] = [stats.aura.bundle_id, buff.title if buff != null else ""]
	if _units.has(handle):
		_units[handle].apply_spawn_stats(_traits[handle], _aura_names.get(handle, []))


func configure(world: Variant, factory: Callable, release: Callable, local_bounds: Array[AABB],
		y_limits: Vector2, group: int) -> bool:
	if _world != null or not is_instance_valid(world) or not factory.is_valid() or local_bounds.is_empty():
		return false
	if not y_limits.is_finite() or y_limits.x > y_limits.y:
		return false
	for method in [&"is_node_free", &"position_at", &"spec_id", &"query_radius"]:
		if not world.has_method(method):
			return false
	# The broad phase encloses all headings. The narrow phase and skill
	# resolver both need the actor's original local hull, never this radius.
	var heights := y_limits
	var margin := 0.0
	for i in local_bounds.size():
		var box := local_bounds[i]
		if not box.is_finite() or not box.has_volume():
			return false
		if not _scales.is_empty():
			box = CommonUtil.transform_aabb(Transform3D(Basis.from_scale(_scales[i]), Vector3.ZERO), box)
		heights.x = minf(heights.x, y_limits.x + box.position.y)
		heights.y = maxf(heights.y, y_limits.y + box.end.y)
		margin = maxf(margin, box.position.abs().max(box.end.abs()).length())
	_world = world
	_factory = factory
	_release = release
	_bounds = local_bounds.duplicate()
	_height_range = heights
	_margin = margin
	enemy_group = group
	set_process(false)
	add_to_group(GROUP)
	return true


static func for_camera(camera: Camera3D) -> Variant:
	var tree := camera.get_tree()
	if tree == null or not tree.has_group(GROUP):
		return null
	var active: Node = SOS.main.level_controller._cur_scene if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) else null
	for pool in tree.get_nodes_in_group(GROUP):
		if pool.is_queued_for_deletion() or pool.get_viewport() != camera.get_viewport():
			continue
		if is_instance_valid(active):
			if active.is_ancestor_of(pool):
				return pool
		elif pool.get_parent().is_ancestor_of(camera):
			return pool
	return null


func _living(handle: int) -> bool:
	return handle != 0 and is_instance_valid(_world) and _world.is_node_free(handle)


func query(camera: Camera3D, rect: Rect2) -> PackedInt64Array:
	# Bound the cursor/selection frustum only over the map's vertical slab.
	# Keep the narrow phase identical to selectable_units, including 6 px
	# growth for small models. Horizontal cameras use the full visible range.
	var region := rect.grow(6.0)
	var low := Vector2(INF, INF)
	var high := -low
	for pixel in [region.position, region.end, Vector2(region.position.x, region.end.y), Vector2(region.end.x, region.position.y)]:
		var ray := camera.project_ray_normal(pixel)
		var origin := camera.project_ray_origin(pixel)
		if absf(ray.y) < 0.0001 or (origin.y + ray.y * camera.far - _height_range.y) * (origin.y - _height_range.x) >= 0:
			return _world.query_radius(camera.global_position, camera.far + _margin, true)
		for y in [_height_range.x, _height_range.y]:
			var p: Vector3 = origin + ray * ((y - origin.y) / ray.y)
			var flat := Vector2(p.x, p.z)
			low = low.min(flat)
			high = high.max(flat)
	var center := (low + high) * 0.5
	return _world.query_radius(Vector3(center.x, 0, center.y), low.distance_to(center) + _margin * 2.0, true)


func damage_height(handle: int) -> float:
	var index: int = _world.spec_id(handle) - 1
	if _catalog == null or index < 0 or index >= _bounds.size():
		return 2.0
	var scale: float = _catalog.enemy_resource(index + 1).aabb_height_scale
	var height := _bounds[index].size.y * (scale if scale > 0.0 else 1.0)
	return height if height > 0.0 else 2.0


func bounds_at(handle: int) -> AABB:
	if not _living(handle):
		return AABB()
	var index: int = _world.spec_id(handle) - 1
	if index < 0 or index >= _bounds.size():
		return AABB()
	var box := _bounds[index]
	if _catalog != null:
		var basis := Basis.from_euler(Vector3(0.0, _world.route_yaw(handle), 0.0)).scaled(_scales[index])
		return CommonUtil.transform_aabb(Transform3D(basis, _world.position_at(handle)), box)
	box.position += _world.position_at(handle)
	return box


## Spell collision uses the grown local hull, independent of route yaw.
## A custom proxy factory owns its geometry, so defer that case.
func overlaps_spell(handle: int, center: Vector3, radius: float) -> bool:
	if not _living(handle):
		return false
	if _catalog == null or _units.has(handle):
		return true
	var i: int = _world.spec_id(handle) - 1
	var growth: float = _catalog.enemy_resource(i + 1).aabb_scale
	var half_size := _bounds[i].grow(growth).size * 0.5
	var delta: Vector3 = (_world.position_at(handle) - center).abs()
	var edge := Vector2(maxf(delta.x - half_size.x, 0.0), maxf(delta.z - half_size.z, 0.0))
	return edge.length_squared() <= radius * radius


func _track_adapter(handle: int, unit: BaseUnit, reason: StringName = &"terminal", reused := false) -> void:
	if reused:
		_same_life_reuses += 1
	else:
		_acquire_reasons[reason] = int(_acquire_reasons.get(reason, 0)) + 1
		_created += 1
	_units[handle] = unit
	_handles[unit.get_instance_id()] = handle
	_owners[handle] = {}
	_peak_active = maxi(_peak_active, _units.size())
	_peak_nodes = maxi(_peak_nodes, get_child_count())
	set_process(true)


## A detached death facade can outlive its mapping until presentation ends.
## Track both live mappings and actual scene children during the sample.
func metrics(reset_peaks := false) -> Dictionary:
	if reset_peaks:
		_peak_active = _units.size()
		_peak_nodes = get_child_count()
		_sample_ids = _handles.duplicate()
	else:
		_peak_nodes = maxi(_peak_nodes, get_child_count())
	var scripted := 0
	var retained := 0
	var owners := {}
	var retained_owners := {}
	for h in _units:
		var unit: BaseUnit = _units[h]
		if not is_instance_valid(unit):
			continue
		var id := unit.get_instance_id()
		var same: bool = not reset_peaks and _sample_ids.get(id) == h
		if same:
			retained += 1
		var reasons := {}
		if _buffs != null:
			_buffs.proxy_hold_reasons(id, reasons)
		if not unit.buff_map.is_empty():
			reasons["legacy_buff"] = true
		var no_buff: bool = unit.buff_map.is_empty() and (_buffs == null or not _buffs.has_script_state(id))
		if UnitReference.is_retained(unit):
			reasons["combat_reference"] = true
		if not no_buff or reasons.has("combat_reference"):
			scripted += 1
		else:
			reasons["no_script_state"] = true
		if no_buff:
			reasons["no_buff"] = true
		if _owners[h].is_empty():
			reasons["no_scope"] = true
			if reasons.has("no_script_state"):
				reasons["unowned"] = true
		for scope in _owners[h]:
			var key := String(scope)
			if key.begins_with("area_"):
				key = "area"
			reasons["scope/" + key] = true
		for tag in reasons:
			owners[tag] = owners.get(tag, 0) + 1
			if same:
				retained_owners[tag] = retained_owners.get(tag, 0) + 1
	var pending := {"vat": 0, "grace": 0, "queued": 0, "unknown": 0, "other": 0}
	var other_children := {}
	for child in get_children():
		if _handles.has(child.get_instance_id()):
			continue
		if not child.has_meta(&"_world_proxy"):
			# Some legacy effects parent world-space visuals beside a
			# target. They count toward scene nodes, never borrowed views.
			var scene: String = child.scene_file_path if not child.scene_file_path.is_empty() else child.get_class()
			other_children[scene] = other_children.get(scene, 0) + 1
			pending.other += 1
		elif child.is_queued_for_deletion():
			pending.queued += 1
		elif child.has_meta(&"_world_vat_retire"):
			pending.vat += 1
		elif child.has_meta(&"_world_physical_grace"):
			pending.grace += 1
		else:
			pending.unknown += 1
	return {"created": _created, "acquire_reasons": _acquire_reasons.duplicate(),
		"same_life_reuses": _same_life_reuses, "parked": _parked.size(), "released": _released, "active": _units.size(),
		"nodes": get_child_count(), "held_by_script": scripted,
		"pending": pending, "released_vat": _released_vat, "observed_vat": _observed_vat,
		"weak_vat": _weak_vat, "vat_observers": _vat_observers.duplicate(), "other_children": other_children,
		"owners": owners, "retained": retained, "retained_owners": retained_owners,
		"orphan_control_targets": _buffs.orphan_control_targets() if _buffs != null else 0,
		"peak_active": _peak_active, "peak_nodes": _peak_nodes}


func acquire(handle: int, scope: StringName, reason: StringName = &"") -> BaseUnit:
	if scope == &"" or _constructing.has(handle) or not _living(handle) or not is_inside_tree() or is_queued_for_deletion():
		return null
	var unit: BaseUnit = _units.get(handle)
	if unit == null:
		if not _factory.is_valid():
			return null
		_constructing[handle] = true
		var adapter: Variant = _resume(handle)
		var reused := is_instance_valid(adapter)
		if not reused:
			adapter = _factory.call(handle, _world.spec_id(handle))
		if is_instance_valid(adapter) and adapter is Node and adapter.get_parent() == null:
			if adapter is BaseUnit and adapter is Node3D and _living(handle):
				unit = adapter
				_enter_adapter(unit, handle)
			else:
				adapter.queue_free()
		_constructing.erase(handle)
		if not is_instance_valid(unit):
			return null
		_track_adapter(handle, unit, reason if reason != &"" else scope, reused)
	if not _living(handle) or unit.is_queued_for_deletion() or not unit.is_inside_tree():
		retire(handle)
		return null
	# Only explicit combat reads can extend the same birth-stamped facade.
	# Public picks and arbitrary script scopes keep their original lifetime.
	if _catalog != null and scope == PICK and reason in [
			&"observed_skill", &"observed_splash", &"projectile_splash", &"skill_fallback",
			&"zone_periodic", &"plasma_field", &"tornado_fox_i", &"magnus_shockwave",
			&"radius", &"all_units", &"fan_cleave", &"zone_entry", &"expiry", &"critical_splash", &"critical_skill"]:
		_reuse_until[handle] = Engine.get_physics_frames() + VIEW_GRACE_TICKS
	_owners[handle][scope] = true
	(unit as Variant).global_position = _world.position_at(handle)
	if _catalog != null:
		unit.refresh_from_world(_levels.get(handle, 1))
	return unit


## A picker result is borrowed through this input dispatch. Player selection
## and hover promote it synchronously. Legacy consumers retaining a target
## after dispatch must acquire their own scope and release it on completion.
func borrow(handle: int, reason: StringName = &"pick") -> BaseUnit:
	var unit := acquire(handle, PICK, reason)
	if unit != null and not _pending_release:
		_pending_release = true
		_finish_picks.call_deferred()
	return unit


func acquire_tick(handle: int, reason: StringName = &"pick") -> BaseUnit:
	return borrow(handle, reason)


# A parked facade owns no scene membership, service hooks or borrowed
# World columns. Never hand it to a different identity or slot generation.
func _discard_parked(handle: int) -> void:
	var unit: Variant = _parked.get(handle)
	if _parked.erase(handle):
		_reuse_until.erase(handle)
		_released += 1
		if is_instance_valid(unit):
			unit.queue_free()


func _resume(handle: int) -> Variant:
	if not _parked.has(handle):
		return null
	var unit: Variant = _parked[handle]
	if not _warm(handle) or not is_instance_valid(unit) or unit.is_queued_for_deletion() or not unit.resume_view(
			_world, _session, handle, _dispatch, _route_path):
		_discard_parked(handle)
		return null
	_parked.erase(handle)
	return unit


func _release_idle(handle: int) -> void:
	var unit: Variant = _units[handle]
	if (_warm(handle) and _living(handle) and is_instance_valid(unit) and not unit.is_queued_for_deletion()
			and unit.get_child_count() == 0 and unit.get_parent() == self
			and not unit.health_changed.has_connections() and not unit.hud_state_changed.has_connections()
			and _terminal_observer(unit, _owners[handle]).is_empty()):
		var safe := true
		for connection in unit.tree_exiting.get_connections():
			if connection.callable.get_object() != _buffs:
				safe = false
				break
		if safe:
			_units.erase(handle)
			_handles.erase(unit.get_instance_id())
			_owners.erase(handle)
			_detach_adapter(unit, handle)
			remove_child(unit)
			if _living(handle) and not _units.has(handle):
				_parked[handle] = unit
			else:
				unit.queue_free()
				_released += 1
			return
	_drop_adapter(handle)


func _warm(handle: int) -> bool:
	return _reuse_until.has(handle) and Engine.get_physics_frames() < _reuse_until[handle]


func admit_immune_text(handle: int) -> bool:
	var now := Time.get_ticks_msec()
	if now - int(_immune_text_ms.get(handle, 0)) < 450:
		return false
	_immune_text_ms[handle] = now
	return true


func can_finish_direct(handle: int) -> bool:
	return _commands.is_valid() and not _units.has(handle) and _living(handle)


func finish_direct(handle: int) -> bool:
	return _dispatch(&"do_logical_death", handle, &"killed")


func _finish_picks() -> void:
	_pending_release = false
	release_scope(PICK)


func handle_of(unit: Node) -> int:
	if not is_instance_valid(unit):
		return 0
	var handle: int = _handles.get(unit.get_instance_id(), 0)
	return handle if _living(handle) else 0


## Snapshot an existing facade without creating or refreshing one on death.
func existing_proxy(handle: int) -> BaseUnit:
	return _units.get(handle)


func _terminal_observer(unit: BaseUnit, scopes: Dictionary) -> String:
	# Snapshot only scopes and one-shot observers that disappear during
	# dispatch. Transient cast contexts are inspected after the stack unwinds.
	if not unit.buff_map.is_empty():
		return "legacy_buff"
	for scope in scopes:
		if scope != PICK and scope != TERMINAL and scope != &"_enemy_aura_source" and not String(scope).begins_with("area_"):
			return "scope/" + String(scope)
	# Check one-shot observers before dispatch. The normal BuffService
	# hooks only need the target for synchronous logical cleanup.
	for connection in unit.logical_death.get_connections():
		if connection.callable.get_object() != _buffs:
			return "death/" + String(connection.callable.get_method())
	return ""


func _observed_vat_exit(reason: String) -> void:
	_observed_vat += 1
	_vat_observers[reason] = _vat_observers.get(reason, 0) + 1


## Native lethal hits clear ALIVE before synchronous callbacks. The row is
## still valid during this window. Only allocate a facade on explicit demand
## (e.g. a late legacy subscriber). Never resurrect a retired generation.
func terminal_proxy(handle: int, required := false, retiring_uid := "") -> BaseUnit:
	if _catalog == null or not is_instance_valid(_world) or not _world.valid(handle) or not is_inside_tree():
		return null
	if _world.is_node_free(handle):
		# Live readers must not retain a terminal scope.
		return existing_proxy(handle)
	var unit: Variant = _units.get(handle)
	if not is_instance_valid(unit) and required:
		_discard_parked(handle)
		unit = _create_adapter(handle, _world.spec_id(handle), retiring_uid)
		if not is_instance_valid(unit):
			return null
		_enter_adapter(unit, handle)
		_track_adapter(handle, unit)
	if is_instance_valid(unit):
		# Snapshot exactly once. Detaching an aura between two terminal
		# observers can restore local HP limits and speed before CanMove
		# unlocks. Re-reading the frozen row would buff split children.
		if _owners[handle].has(TERMINAL):
			return unit
		var observer := "external" if required else _terminal_observer(unit, _owners[handle])
		if not observer.is_empty():
			unit.set_meta(&"_world_observed_terminal", observer)
		_owners[handle][TERMINAL] = true
		unit.global_position = _world.position_at(handle)
		unit.refresh_from_world(_levels.get(handle, 1), true)
		return unit
	return null


func _held_by_script(unit: BaseUnit) -> bool:
	if not is_instance_valid(unit):
		return false
	if not unit.buff_map.is_empty() or UnitReference.is_retained(unit):
		return true
	if _buffs == null:
		return false
	return _buffs.has_script_state(unit.get_instance_id())


func release(handle: int, scope: StringName) -> void:
	if not _owners.has(handle):
		return
	var scopes: Dictionary = _owners[handle]
	if scopes.erase(scope) and scopes.is_empty() and not _held_by_script(_units[handle]):
		_release_idle(handle)


func release_scope(scope: StringName) -> void:
	for handle in _owners.keys():
		release(handle, scope)


func bind_health_bars(bars: Node, spec_heights: PackedFloat32Array) -> void:
	_bars = bars
	if is_instance_valid(_bars):
		_bars.set_world_anchors(spec_heights)
		for handle in _levels:
			_bars.set_world_level(handle, _levels[handle])
		_publish_focus()


func _publish_focus() -> void:
	if is_instance_valid(_bars):
		_bars.set_world_focus(_hover, _selected)


func set_focus(hovered: Node, selected_ids: Dictionary) -> void:
	_hover = handle_of(hovered)
	_selected.clear()
	for id in selected_ids:
		var handle: int = _handles.get(id, 0)
		if _living(handle):
			_selected.append(handle)
	# Retain the new set before releasing any previous focus. In particular,
	# hover -> selection must never tear down and recreate the adapter.
	var keep := {}
	for handle in _selected:
		keep[handle] = true
	if _hover:
		keep[_hover] = true
	for handle in _owners.keys():
		var scopes: Dictionary = _owners.get(handle, {})
		if keep.has(handle):
			scopes[FOCUS] = true
		else:
			release(handle, FOCUS)
	_publish_focus()


## Call synchronously at logical retirement. The frame check below also
## guards accidental stale references and teardown outside the battle loop.
func retire(handle: int, buffs_retired := false) -> void:
	if _buffs != null and not buffs_retired:
		_buffs.retire_handle(handle)
	_immune_text_ms.erase(handle)
	_levels.erase(handle)
	_minion_definitions.erase(handle)
	_traits.erase(handle)
	_aura_names.erase(handle)
	_drop_adapter(handle)


func _drop_adapter(handle: int) -> void:
	_discard_parked(handle)
	_reuse_until.erase(handle)
	if not _owners.erase(handle):
		return
	var unit: Variant = _units[handle]
	_units.erase(handle)
	_released += 1
	if _hover == handle or _selected.has(handle):
		if _hover == handle:
			_hover = 0
		var i := _selected.find(handle)
		if i >= 0:
			_selected.remove_at(i)
		_publish_focus()
	if is_instance_valid(unit):
		_handles.erase(unit.get_instance_id())
		var killed: bool = _catalog != null and not unit._is_logic_alive and unit.exit_reason == "killed"
		if _release.is_valid():
			_release.call(unit, handle)
		if is_instance_valid(unit):
			if killed and is_inside_tree() and not is_queued_for_deletion():
				unit.hide()
				if unit.has_meta(&"_world_vat_retire"):
					if unit.has_meta(&"_world_observed_terminal"):
						_observed_vat_exit(String(unit.get_meta(&"_world_observed_terminal")))
					else:
						if _pending_vat.is_empty():
							_finish_vat_callbacks.call_deferred()
						_pending_vat.append(unit)
				else:
					# No animation. Preserve the actor's physics deadline while
					# sharing a single timer for all deaths on the same tick.
					if _physical_tick != Engine.get_physics_frames():
						_physical_tick = Engine.get_physics_frames()
						_physical_timer = get_tree().create_timer(0.25, true, true)
					unit.set_meta(&"_world_physical_grace", true)
					_physical_timer.timeout.connect(unit.queue_free, CONNECT_ONE_SHOT)
			else:
				unit.queue_free()
	else:
		_handles.erase(_handles.find_key(handle))
	set_process(not _units.is_empty() or not _parked.is_empty())


func _finish_vat_callbacks() -> void:
	# Resolve post-hit events and any synchronous chains first. The VAT owns
	# an independent pose snapshot. Only a reader of the old script identity
	# needs the Node through the end of the clip plus its physical grace.
	for unit in _pending_vat:
		if not is_instance_valid(unit) or unit.is_queued_for_deletion() or not unit.has_meta(&"_world_vat_retire"):
			continue
		if UnitReference.is_retained(unit):
			_observed_vat_exit("combat_reference")
			continue
		if unit.get_child_count():
			var child := unit.get_child(0)
			_observed_vat_exit("child/" + (child.scene_file_path if not child.scene_file_path.is_empty() else child.get_class()))
			continue
		var observer := ""
		for connection in unit.tree_exiting.get_connections():
			if connection.callable.get_object() != _buffs:
				observer = "exit/" + String(connection.callable.get_method())
				break
		if not observer.is_empty():
			_observed_vat_exit(observer)
			continue
		# Count the actor cache and this local. The fatal blood-decal
		# snapshot holds the same WeakRef and is private only when nobody
		# else retained the DamageCtx. Never mutate a shared hit context.
		var cached: WeakRef = unit._combat_weak
		if cached != null:
			var readers := cached.get_reference_count()
			if readers > 2:
				var fatal: DamageCtx = unit._last_fatal_damage_ctx
				if readers > 3 or fatal == null or fatal.get_reference_count() > 2 or fatal._target_ref != cached:
					_weak_vat += 1
					continue
		_released_vat += 1
		unit.queue_free()
	_pending_vat.clear()


func _process(_delta: float) -> void:
	for handle in _parked.keys():
		if not _warm(handle) or not _living(handle):
			_discard_parked(handle)
	if _units.is_empty() and _parked.is_empty():
		set_process(false)
	for handle in _units.keys():
		var unit: Variant = _units.get(handle)
		if not is_instance_valid(unit) or unit.is_queued_for_deletion() or not unit.is_inside_tree() or not _living(handle):
			retire(handle)
		elif _owners[handle].is_empty() and not _held_by_script(unit):
			_release_idle(handle)
		else:
			unit.global_position = _world.position_at(handle)
			if _catalog != null:
				unit.refresh_from_world(_levels.get(handle, 1))


func _exit_tree() -> void:
	if is_in_group(GROUP):
		remove_from_group(GROUP)
	_world = null
	for handle in _parked.keys():
		_discard_parked(handle)
	for handle in _units.keys():
		retire(handle)
	_bars = null
	_catalog = null
	_buffs = null
	_roster = null
	_immune_text_ms.clear()
	_levels.clear()
	_minion_definitions.clear()
	_traits.clear()
	_aura_names.clear()
	_commands = Callable()
	_factory = Callable()
	_release = Callable()
