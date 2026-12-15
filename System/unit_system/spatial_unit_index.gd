class_name SpatialUnitIndex
extends RefCounted

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

## Persistent incremental 8m XZ spatial hash for live BaseUnits.
## Avoids per-frame full-tree group scans and grid rebuilds while preserving
## exact registration-order determinism on radius queries.

const CELL_SIZE := 8.0
const INV_CELL_SIZE := 0.125

class GroupIndex extends RefCounted:
	var cells: Dictionary = {}       # packed_key: int -> Array
	var unit_cell: Dictionary = {}   # unit_id -> bucket offset (high 32), cell key (low 32)
	var unit_order: Dictionary = {}  # unit_id: int -> int
	var pending_sync: Array = []     # newly registered units to re-sync on first query
	var next_order: int = 1

var _groups: Dictionary = {} # StringName -> GroupIndex
var _native_query: Variant
var native_spatial_buckets := 0
var _use_native := CombatRuntime.has(&"native-spatial")
const ANY_TEAM := -2147483649
const TARGET_ANY := 0
const TARGET_NORMAL := 1
const TARGET_MAGIC := 2
var _world: RefCounted
var _proxy_pool: Node
var _handle_order := {}
var _handle_sim := {}


func bind_world(world: RefCounted, proxy_pool: Node) -> bool:
	if not is_instance_valid(world) or not is_instance_valid(proxy_pool) or not world.has_method(&"query_spatial"):
		return false
	if world != _world or proxy_pool != _proxy_pool:
		_unbind_world()
		_world = world
		_proxy_pool = proxy_pool
		_ensure_native_query()
		var group: GroupIndex = _groups.get(&"enemy")
		if group != null:
			for key in group.cells:
				for actor in group.cells[key]:
					if is_instance_valid(actor):
						_world.sync_spatial_actor(actor.get_instance_id(), key)
						if actor is Enemy:
							refresh_pose_binding(actor)
			group.cells.clear()
	return true


func _unbind_world() -> void:
	if is_instance_valid(_world):
		var group: GroupIndex = _groups.get(&"enemy")
		if group != null:
			# Materialize the script index only when leaving a native session.
			var buckets: Dictionary = _world.actor_cells(Vector3.ZERO, INF)
			group.unit_cell.clear()
			for key in buckets:
				for actor in buckets[key]:
					_place(group, key, actor, actor.get_instance_id())
		_world.clear_spatial()
	_handle_order.clear()
	_handle_sim.clear()
	_world = null
	_proxy_pool = null


func has_handles() -> bool:
	return not _handle_order.is_empty() and is_instance_valid(_proxy_pool) and not _proxy_pool.is_queued_for_deletion()


## A mixed emitter keeps using its roster through temporary zero-handle
## periods, including the scan that releases its final handle lease.
func has_mixed_world() -> bool:
	return _world != null and _native_query != null and is_instance_valid(_proxy_pool) and not _proxy_pool.is_queued_for_deletion()


func begin_mixed_zone(roster: Object, center: Vector3, radius: float, members: Array, source_handle := 0, spec := 0) -> int:
	if not has_mixed_world():
		members.clear()
		return 0
	if source_handle != 0:
		return _world.reconcile_mixed_aura(source_handle, spec, radius, roster,
			_actor_radius(&"enemy", center, radius, true, []), members)
	var epoch: int = roster.begin_mixed_scan()
	query_radius_members(&"enemy", center, radius, true, members, false)
	return epoch


## One new member per callback boundary. Existing members (including
## full stacks) need no script proxy. A nested scan invalidates the cursor.
func next_mixed_entry(roster: Object, epoch: int, members: Array, cursor: int, low: float, high: float,
		quiet_spec := 0) -> int:
	if _world == null or _native_query == null:
		return -1
	return _native_query.next_mixed_entry(_world, roster, epoch, members, cursor, low, high, quiet_spec)


func register_handle(handle: int, sim_order: int) -> bool:
	if _world == null or _handle_order.has(handle) or not is_instance_valid(_proxy_pool):
		return false
	var g := _get_group(&"enemy")
	if not _world.register_spatial(handle, g.next_order, sim_order):
		return false
	_handle_order[handle] = g.next_order
	_handle_sim[handle] = sim_order
	g.next_order += 1
	return true


func unregister_handle(handle: int) -> bool:
	if not _handle_order.erase(handle):
		return false
	_handle_sim.erase(handle)
	_world.unregister_spatial(handle)
	return true


## Negative heights are supported. Exclude a team only when the original
## query also did so. Mode zero preserves order, 1/2 rank FIRST/NEAREST.
func query_enemy_handles(center: Vector3, radius: float, planar := false, low := -INF, high := INF,
		excluded_team := ANY_TEAM, eligibility := TARGET_ANY, mode := 0, limit := 0) -> PackedInt64Array:
	if not has_handles():
		return PackedInt64Array()
	return _world.query_spatial(center, radius, planar, low, high, excluded_team, eligibility, mode, limit)


func damage_height(handle: int) -> float:
	return _proxy_pool.damage_height(handle)


func spell_candidate(handle: int, center: Vector3, radius: float) -> BaseUnit:
	if not has_mixed_world() or not _proxy_pool.overlaps_spell(handle, center, radius):
		return null
	return resolve_member(handle, &"spell_hull")


func handle_bounds(handle: int) -> AABB:
	return _proxy_pool.bounds_at(handle) if _handle_order.has(handle) and has_handles() else AABB()


func resolve_member(member: Variant, reason: StringName = &"spatial") -> BaseUnit:
	if not member is int:
		return member as BaseUnit if is_instance_valid(member) else null
	if not has_handles() or not _handle_order.has(member):
		return null
	# Long-lived consumers retain the chosen facade through UnitReference.
	# Unclaimed query results are borrowed only through this dispatch.
	var unit: BaseUnit = _proxy_pool.acquire_tick(member, reason)
	if is_instance_valid(unit):
		unit.set_meta(&"_sim_order", _handle_sim[member])
	return unit


## Inspect an existing facade without acquiring one for a visual that
## might be rejected by the VFX pool.
func existing_proxy(handle: int) -> BaseUnit:
	return _proxy_pool.existing_proxy(handle) if has_handles() and _handle_order.has(handle) else null


func handle_position(handle: int) -> Vector3:
	return _world.position_at(handle) if _world != null else Vector3.ZERO


func _ahead_of_actor(handle: int, actor: BaseUnit, center: Vector3, mode: int, tower: Variant) -> bool:
	if mode == 0:
		var group: GroupIndex = _groups[&"enemy"]
		return _handle_order[handle] < group.unit_order[actor.get_instance_id()]
	var score: float
	if mode == 1:
		score = _world.remaining_path_distance(handle)
	else:
		var offset: Vector3 = _world.position_at(handle) - center
		score = Vector2(offset.x, offset.z).length_squared()
	var other: float = tower._target_score(actor, mode == 1)
	if score != other:
		return score < other
	return _handle_sim[handle] < int(actor.get_meta(&"_sim_order", actor.get_instance_id()))


## Merge the native top N with eligible legacy actors. No proxy is created
## for candidates discarded by radius, team, immunity, score or tie-break.
func turret_targets(tower: Variant, mode: int, magic: bool, limit: int, scratch: Array) -> Array[BaseUnit]:
	var center: Vector3 = tower.global_position
	var radius: float = tower.attack_range
	var native := query_enemy_handles(center, radius, true, -INF, INF, tower.player_group,
		TARGET_MAGIC if magic else TARGET_NORMAL, 3 if mode == 0 else mode, limit)
	var actors: Array[BaseUnit] = []
	if mode == 0:
		_ordered_actors(&"enemy", center, maxf(radius, .1), true, scratch)
	else:
		_actor_radius(&"enemy", center, maxf(radius, .1), true, scratch)
	if mode != 0 and limit == 1:
		var best: BaseUnit = tower._best_candidate(scratch, mode == 1)
		if best != null:
			actors.append(best)
	else:
		for actor in scratch:
			if tower.can_fire_at(actor):
				actors.append(actor)
		if mode != 0 and actors.size() > 1:
			actors.sort_custom(func(a: BaseUnit, b: BaseUnit) -> bool:
				var left: float = tower._target_score(a, mode == 1)
				var right: float = tower._target_score(b, mode == 1)
				if left != right:
					return left < right
				return int(a.get_meta(&"_sim_order", a.get_instance_id())) < int(b.get_meta(&"_sim_order", b.get_instance_id()))
			)
	var result: Array[BaseUnit] = []
	var a := 0
	var h := 0
	while (a < actors.size() or h < native.size()) and (limit <= 0 or result.size() < limit):
		if h < native.size() and (a == actors.size() or _ahead_of_actor(native[h], actors[a], center, mode, tower)):
			var unit := resolve_member(native[h], &"targeting")
			h += 1
			if unit != null:
				result.append(unit)
		else:
			result.append(actors[a])
			a += 1
	return result


## The planar spell selectors use registration order for equal distances,
## even if simulation order differs. A previous target can exclude at most
## one native row. Omnislash may reuse it if there are no alternatives.
func nearest_planar_enemy(center: Vector3, radius: float, team: int = ANY_TEAM,
		previous: Object = null, allow_repeat := false) -> BaseUnit:
	var skip := is_instance_valid(previous)
	var handles := query_enemy_handles(center, radius, true, -INF, INF, team, TARGET_ANY, 5, 2 if skip else 1)
	var best: Variant
	var fallback: BaseUnit
	var distance := INF
	var order := 0
	for h in handles:
		if skip and _proxy_pool.existing_proxy(h) == previous:
			fallback = previous as BaseUnit
			continue
		var pos: Vector3 = _world.position_at(h)
		distance = Vector2(pos.x - center.x, pos.z - center.z).length_squared()
		order = _handle_order[h]
		best = h
		break
	for actor in _actor_radius(&"enemy", center, radius, true, []):
		if actor.player_group == team or not actor.is_alive():
			continue
		var pos: Vector3 = actor.get_world_position()
		var d := Vector2(pos.x - center.x, pos.z - center.z).length_squared()
		if d > radius * radius:
			continue
		if skip and actor == previous:
			fallback = actor
			continue
		var rank: int = _groups[&"enemy"].unit_order[actor.get_instance_id()]
		if d < distance or (d == distance and rank < order):
			best = actor
			distance = d
			order = rank
	return fallback if best == null and allow_repeat else resolve_member(best, &"nearest")


## A shuffle must consume the exact same RNG draws over the full candidate
## list. Return mixed entries so only the winners need an Enemy facade.
func planar_enemy_members(center: Vector3, radius: float, team: int,
		targetable := false, exclude: Object = null) -> Array:
	var handles := query_enemy_handles(center, radius, true, -INF, INF, team,
		TARGET_NORMAL if targetable else TARGET_ANY, 3)
	if is_instance_valid(exclude) and exclude.has_meta(&"_world_proxy"):
		var at := handles.find(int(exclude.get_meta(&"_world_proxy")))
		if at != -1:
			handles.remove_at(at)
	var actors := _ordered_actors(&"enemy", center, radius, true, [])
	var write := 0
	for actor in actors:
		if actor == exclude or actor.player_group == team or not actor.is_alive() or (targetable and not actor.is_targetable()):
			continue
		var pos: Vector3 = actor.get_world_position()
		if Vector2(pos.x - center.x, pos.z - center.z).length_squared() <= radius * radius:
			actors[write] = actor
			write += 1
	actors.resize(write)
	if actors.is_empty():
		return Array(handles)
	return actors if handles.is_empty() else _merge_ordered_members(handles, actors, [])


## Each previously hit unit can disqualify at most one row. Ask for that
## many extra candidates, then merge with actors using registration ties.
func nearest_unhit_enemy(center: Vector3, radius: float, team: int, visited: Array) -> BaseUnit:
	var candidates := query_enemy_handles(center, radius, false, -INF, INF, team, TARGET_NORMAL, 4, visited.size() + 1)
	var best: Variant = null
	var distance := INF
	var order := 0
	for h in candidates:
		var previous: BaseUnit = _proxy_pool.existing_proxy(h)
		if previous != null and visited.has(previous):
			continue
		best = h
		distance = center.distance_squared_to(_world.position_at(h))
		order = _handle_order[h]
		break
	for actor in _actor_radius(&"enemy", center, radius, false, []):
		if actor.player_group == team or not actor.is_targetable() or visited.has(actor):
			continue
		var d := center.distance_squared_to(actor.get_world_position())
		var rank: int = _groups[&"enemy"].unit_order[actor.get_instance_id()]
		if d < distance or (d == distance and rank < order):
			best = actor
			distance = d
			order = rank
	return resolve_member(best, &"unhit")


## Projectile bounces use registration order, not nearest distance.
func first_bounce_enemy(center: Vector3, radius: float, team: int, previous_id: int, visited: Dictionary) -> BaseUnit:
	var first := 0
	for h in query_enemy_handles(center, radius, false, -INF, INF, team, TARGET_NORMAL):
		if visited.has(-h):
			continue
		var previous: BaseUnit = _proxy_pool.existing_proxy(h)
		if previous != null and (previous.get_instance_id() == previous_id or visited.has(previous.get_instance_id())):
			continue
		if center.distance_to(_world.position_at(h)) <= radius:
			first = h
			break
	for actor in _ordered_actors(&"enemy", center, radius, false, []):
		if first and _ahead_of_actor(first, actor, center, 0, null):
			break
		if actor.player_group == team or not actor.is_targetable() or actor.get_instance_id() == previous_id or visited.has(actor.get_instance_id()):
			continue
		if center.distance_to(actor.get_world_position()) <= radius:
			return actor
	return resolve_member(first, &"bounce") if first else null


func first_skill_enemy(center: Vector3, radius: float, team: int, skill: Variant) -> BaseUnit:
	# Match BaseUnit.is_targetable_by_skill, including AUTO and immunity piercing.
	var meta: Variant = skill.get(&"skill_meta_res")
	var pierces := bool(skill.get(&"pierces_magic_immune")) if skill.get(&"pierces_magic_immune") != null else false
	var category := int(skill.get(&"damage_category")) if skill.get(&"damage_category") != null else 0
	if meta != null:
		if meta.get(&"pierces_magic_immune") != null:
			pierces = pierces or bool(meta.pierces_magic_immune)
		if category == 0 and meta.get(&"damage_category") != null:
			category = int(meta.damage_category)
	var gate := TARGET_NORMAL if pierces or category == 1 or category == 3 else TARGET_MAGIC
	var found := query_enemy_handles(center, radius, false, -INF, INF, team, gate, 0, 1)
	for actor in _ordered_actors(&"enemy", center, radius, false, []):
		if not found.is_empty() and _ahead_of_actor(found[0], actor, center, 0, null):
			break
		if actor is Enemy and actor.player_group != team and actor.is_targetable_by_skill(skill):
			return actor
	return resolve_member(found[0], &"skill_target") if not found.is_empty() else null


func _ensure_native_query() -> void:
	if _native_query == null and ClassDB.class_exists(&"TDSpatialQuery"):
		_native_query = ClassDB.instantiate(&"TDSpatialQuery")
		if _native_query.has_method(&"reserve_bindings"):
			_native_query.reserve_bindings(2048)


func refresh_pose_binding(enemy: Enemy) -> void:
	if not _use_native and _world == null:
		return
	var mover := enemy._mover
	if not mover.pose_authority:
		if _native_query != null:
			_native_query.unbind_row(enemy.get_instance_id())
		return
	_ensure_native_query()
	if _native_query == null:
		return
	var slot := mover.pose_slot
	_native_query.bind_row(enemy.get_instance_id(), mover.pose_store.native, slot, mover.pose_store.generations[slot])


func _pack(cx: int, cz: int) -> int:
	return ((cx + 32768) & 0xFFFF) | (((cz + 32768) & 0xFFFF) << 16)


func _cell_coords(pos: Vector3) -> Vector2i:
	return Vector2i(floori(pos.x * INV_CELL_SIZE), floori(pos.z * INV_CELL_SIZE))


func _get_group(group: StringName) -> GroupIndex:
	var g: GroupIndex = _groups.get(group)
	if g == null:
		g = GroupIndex.new()
		_groups[group] = g
	return g


func has_group(group: StringName) -> bool:
	return _groups.has(group)


func is_empty(group: StringName) -> bool:
	if group == &"enemy" and has_handles():
		return false
	if not _groups.has(group):
		return true
	var g: GroupIndex = _groups[group]
	return g.unit_cell.is_empty()


func get_all_units(group: StringName, out_units: Array = []) -> Array:
	if group == &"enemy" and has_handles():
		var members := []
		_world.spatial_buckets(Vector3.ZERO, INF, true, _all_actors(group, []), true, members)
		return _resolve_members(members, out_units, &"all_units")
	return _all_actors(group, out_units)


func _all_actors(group: StringName, out_units: Array) -> Array:
	out_units.clear()
	if not _groups.has(group):
		return out_units
	var g: GroupIndex = _groups[group]
	var cells: Dictionary = _world.actor_cells(Vector3.ZERO, INF) if group == &"enemy" and _world != null else g.cells
	for key in cells:
		var bucket: Array = cells[key]
		for raw in bucket:
			if is_instance_valid(raw):
				var u := raw as BaseUnit
				if u != null and not u.is_queued_for_deletion() and u.is_inside_tree():
					out_units.append(u)
	return out_units


const CELL_MASK := 0xffffffff


# Keep registration order separate from the mutable offset. Removal uses
# the same tail swap as a linear search, even for a densely occupied cell.
static func _place(g: GroupIndex, key: int, unit: BaseUnit, uid: int) -> void:
	var bucket: Variant = g.cells.get(key)
	if bucket == null:
		bucket = []
		g.cells[key] = bucket
	g.unit_cell[uid] = (bucket.size() << 32) | key
	bucket.append(unit)


static func _detach(g: GroupIndex, location: int) -> void:
	var key := location & CELL_MASK
	var bucket: Array = g.cells[key]
	var offset := location >> 32
	var last := bucket.size() - 1
	if offset != last:
		var swapped: Variant = bucket[last]
		bucket[offset] = swapped
		if is_instance_valid(swapped):
			g.unit_cell[swapped.get_instance_id()] = location
	bucket.pop_back()
	if last == 0:
		g.cells.erase(key)


func register_unit(group: StringName, unit: BaseUnit) -> void:
	if not is_instance_valid(unit) or not unit.is_inside_tree() or unit.is_queued_for_deletion() or unit.has_meta(&"_world_proxy"):
		return
	var g := _get_group(group)
	var uid := unit.get_instance_id()
	if g.unit_cell.has(uid):
		update_unit(group, unit)
		return
	var position_value: Variant = unit.get_world_position() if unit is Enemy else unit.get(&"global_position")
	if not position_value is Vector3:
		return
	var pos: Vector3 = position_value
	var key := _pack(floori(pos.x * INV_CELL_SIZE), floori(pos.z * INV_CELL_SIZE))
	if _world != null and group == &"enemy":
		g.unit_cell[uid] = key
		_world.sync_spatial_actor(uid, key)
	else:
		_place(g, key, unit, uid)
	g.unit_order[uid] = g.next_order
	g.next_order += 1
	g.pending_sync.append(unit)
	if group == &"enemy" and unit is Enemy:
		refresh_pose_binding(unit)


func unregister_unit(group: StringName, unit: BaseUnit) -> void:
	if unit == null or not _groups.has(group):
		return
	var g: GroupIndex = _groups[group]
	var uid := unit.get_instance_id()
	if not g.unit_cell.has(uid):
		return
	var location: int = g.unit_cell[uid]
	if group == &"enemy" and _native_query != null:
		_native_query.unbind_row(uid)
	if _world != null and group == &"enemy":
		_world.sync_spatial_actor(uid, -1)
	g.unit_cell.erase(uid)
	g.unit_order.erase(uid)
	if _world == null or group != &"enemy":
		_detach(g, location)


func update_unit(group: StringName, unit: BaseUnit) -> void:
	if not is_instance_valid(unit) or not unit.is_inside_tree() or unit.is_queued_for_deletion():
		unregister_unit(group, unit)
		return
	var g := _get_group(group)
	var uid := unit.get_instance_id()
	if not g.unit_cell.has(uid):
		register_unit(group, unit)
		return
	var position_value: Variant = unit.get_world_position() if unit is Enemy else unit.get(&"global_position")
	if not position_value is Vector3:
		return
	var pos: Vector3 = position_value
	var new_key := _pack(floori(pos.x * INV_CELL_SIZE), floori(pos.z * INV_CELL_SIZE))
	var location: int = g.unit_cell[uid]
	if new_key == (location & CELL_MASK):
		return
	if _world != null and group == &"enemy":
		g.unit_cell[uid] = new_key
		_world.sync_spatial_actor(uid, new_key)
	else:
		_detach(g, location)
		_place(g, new_key, unit, uid)


func query_radius(group: StringName, center: Vector3, radius: float, planar: bool = false, out_units: Array = []) -> Array:
	if group != &"enemy" or not has_handles():
		return _ordered_actors(group, center, radius, planar, out_units)
	return _resolve_members(query_radius_members(group, center, radius, planar), out_units)


func _resolve_members(members: Array, out_units: Array, reason: StringName = &"radius") -> Array:
	out_units.clear()
	for member in members:
		var unit := resolve_member(member, reason)
		if unit != null:
			out_units.append(unit)
	return out_units


## The mixed list is a snapshot of registration order. Callers can process
## its integer members in C++ and acquire only a selected unit or callback.
func query_radius_members(group: StringName, center: Vector3, radius: float, planar := false,
		out_members: Array = [], ordered := true) -> Array:
	if not ordered:
		if group != &"enemy" or not has_handles():
			return _actor_radius(group, center, radius, planar, out_members)
		out_members.clear()
		_world.spatial_buckets(center, radius, planar, _actor_radius(group, center, radius, planar, []), false, out_members)
		return out_members
	if group != &"enemy" or not has_handles():
		return _ordered_actors(group, center, radius, planar, out_members)
	var handles := query_enemy_handles(center, radius, planar)
	if handles.is_empty():
		return _ordered_actors(group, center, radius, planar, out_members)
	var actors := _ordered_actors(group, center, radius, planar, [])
	return _merge_ordered_members(handles, actors, out_members)


## The same initial eligibility as UnitSystem.get_units_in_range. A
## sustained spell snapshots this list once, preserving birth stamps.
func targetable_enemy_members(center: Vector3, radius: float, excluded_team: int) -> Array:
	var handles := query_enemy_handles(center, radius, false, -INF, INF, excluded_team, TARGET_NORMAL)
	var actors := _ordered_actors(&"enemy", center, radius, false, [])
	var write := 0
	for actor in actors:
		if actor.is_targetable() and actor.player_group != excluded_team:
			actors[write] = actor
			write += 1
	actors.resize(write)
	if actors.is_empty():
		return Array(handles)
	return actors if handles.is_empty() else _merge_ordered_members(handles, actors, [])


func _merge_ordered_members(handles: PackedInt64Array, actors: Array, out_members: Array) -> Array:
	var order: Dictionary = _groups[&"enemy"].unit_order
	out_members.clear()
	var i := 0
	for actor in actors:
		var key: int = order[actor.get_instance_id()]
		while i < handles.size() and _handle_order[handles[i]] < key:
			out_members.append(handles[i])
			i += 1
		out_members.append(actor)
	while i < handles.size():
		out_members.append(handles[i])
		i += 1
	return out_members


func _ordered_actors(group: StringName, center: Vector3, radius: float, planar: bool, out_units: Array) -> Array:
	_actor_radius(group, center, radius, planar, out_units)
	if out_units.size() < 2:
		return out_units
	var g: GroupIndex = _groups[group]
	var count := out_units.size()
	if count > 1:
		var order_map := g.unit_order
		if count > 16 and _native_query != null and _native_query.has_method(&"order_hits"):
			_native_query.order_hits(out_units, order_map)
		elif count <= 16:
			for i in range(1, count):
				var item: BaseUnit = out_units[i]
				var key_ord: int = int(order_map.get(item.get_instance_id(), 0))
				var j := i - 1
				while j >= 0 and int(order_map.get((out_units[j] as BaseUnit).get_instance_id(), 0)) > key_ord:
					out_units[j + 1] = out_units[j]
					j -= 1
				out_units[j + 1] = item
		else:
			out_units.sort_custom(func(a: BaseUnit, b: BaseUnit) -> bool:
				return int(order_map.get(a.get_instance_id(), 0)) < int(order_map.get(b.get_instance_id(), 0))
			)
	return out_units



func query_radius_unordered(group: StringName, center: Vector3, radius: float, planar: bool = false, out_units: Array = []) -> Array:
	if group == &"enemy" and has_handles():
		return _resolve_members(query_radius_members(group, center, radius, planar, [], false), out_units)
	return _actor_radius(group, center, radius, planar, out_units)


func _actor_radius(group: StringName, center: Vector3, radius: float, planar: bool, out_units: Array) -> Array:
	out_units.clear()
	if radius == INF:
		return _all_actors(group, out_units)
	if radius >= 0.0 and _groups.has(group):
		_scan_radius(group, _groups[group], center, radius, planar, out_units, false, 0)
	return out_units


const NO_QUERY_OUTPUT: Array = []


func has_any_in_radius(group: StringName, center: Vector3, radius: float, planar: bool, excluded_team: int) -> bool:
	if radius < 0.0 or not _groups.has(group):
		return false
	if group == &"enemy" and has_handles() and not query_enemy_handles(center, radius, planar, -INF, INF, excluded_team, TARGET_ANY, 0, 1).is_empty():
		return true
	if radius == INF:
		for unit in _all_actors(group, []):
			if unit.is_alive() and unit.player_group != excluded_team:
				return true
		return false
	return _scan_radius(group, _groups[group], center, radius, planar, NO_QUERY_OUTPUT, true, excluded_team)


# Unordered enemy auras share the normal spatial traversal, including
# pending registrations and the exact order in which callbacks see entrants.
func collect_aura(center: Vector3, radius: float, low: float, high: float,
		present: Dictionary, current: Dictionary, hits: Array, buckets: Array, roster: Object = null) -> bool:
	hits.clear()
	buckets.clear()
	if has_handles():
		# The actor-only fused collector cannot prove an unchanged mixed
		# roster. Keep the normal reconciliation and its height recheck.
		query_radius_unordered(&"enemy", center, radius, true, hits)
		return false
	if radius >= 0.0 and _groups.has(&"enemy"):
		_scan_radius(&"enemy", _groups[&"enemy"], center, radius, true, buckets, false, 0, true)
	native_spatial_buckets += buckets.size()
	var unchanged: bool
	if roster != null:
		unchanged = _native_query.collect_aura(buckets, center, radius * radius, low, high, present, current, hits, roster)
	else:
		unchanged = _native_query.collect_aura(buckets, center, radius * radius, low, high, present, current, hits)
	buckets.clear()
	return unchanged


func _scan_radius(group: StringName, g: GroupIndex, center: Vector3, radius: float, planar: bool, out_units: Array, find_enemy: bool, excluded_team: int, buckets_only := false) -> bool:
	if not g.pending_sync.is_empty():
		var pending := g.pending_sync
		g.pending_sync = []
		for p_raw in pending:
			if is_instance_valid(p_raw):
				var p_unit := p_raw as BaseUnit
				# A queued initial sync must never resurrect a retired membership.
				if p_unit != null and g.unit_cell.has(p_unit.get_instance_id()) and p_unit.is_inside_tree() and not p_unit.is_queued_for_deletion():
					update_unit(group, p_unit)
	if _world != null and group == &"enemy":
		if g.unit_cell.is_empty():
			return false
		var snapshot: Dictionary = _world.actor_cells(center, radius)
		for key in snapshot:
			if buckets_only:
				out_units.append(snapshot[key])
			elif _collect_cell(group, snapshot[key], center, radius * radius, planar, out_units, find_enemy, excluded_team):
				return true
		return false
	if g.cells.is_empty():
		return false

	var min_cx := floori((center.x - radius) * INV_CELL_SIZE)
	var max_cx := floori((center.x + radius) * INV_CELL_SIZE)
	var min_cz := floori((center.z - radius) * INV_CELL_SIZE)
	var max_cz := floori((center.z + radius) * INV_CELL_SIZE)
	var r2 := radius * radius
	var covered := (max_cx - min_cx + 1) * (max_cz - min_cz + 1)

	if covered > g.cells.size():
		for key_v in g.cells:
			var key: int = int(key_v)
			var cx: int = (key & 0xFFFF) - 32768
			var cz: int = ((key >> 16) & 0xFFFF) - 32768
			if cx < min_cx or cx > max_cx or cz < min_cz or cz > max_cz:
				continue
			if buckets_only:
				out_units.append(g.cells[key])
			elif _collect_cell(group, g.cells[key], center, r2, planar, out_units, find_enemy, excluded_team):
				return true
	else:
		for cx in range(min_cx, max_cx + 1):
			for cz in range(min_cz, max_cz + 1):
				var key := _pack(cx, cz)
				if g.cells.has(key):
					if buckets_only:
						out_units.append(g.cells[key])
					elif _collect_cell(group, g.cells[key], center, r2, planar, out_units, find_enemy, excluded_team):
						return true

	return false


func _collect_cell(group: StringName, bucket: Array, center: Vector3, r2: float, planar: bool, out_units: Array, find_enemy: bool, excluded_team: int) -> bool:
	if not find_enemy and group == &"enemy" and _native_query != null:
		native_spatial_buckets += 1
		_native_query.collect(bucket, center, r2, planar, out_units)
		return false
	for i in range(bucket.size() - 1, -1, -1):
		var raw: Variant = bucket[i]
		if not is_instance_valid(raw):
			var last := bucket.size() - 1
			if i != last:
				bucket[i] = bucket[last]
			bucket.pop_back()
			continue
		var position_node := raw as Node3D
		if position_node == null or position_node.is_queued_for_deletion() or not position_node.is_inside_tree():
			continue
		var pos: Vector3 = raw.get_world_position() if raw is Enemy else position_node.global_position
		var dx := pos.x - center.x
		var dz := pos.z - center.z
		var d2 := dx * dx + dz * dz
		if not planar:
			var dy := pos.y - center.y
			d2 += dy * dy
		if not (d2 <= r2):
			continue
		if not find_enemy:
			out_units.append(raw)
		else:
			# Only the existence query needs combat fields. Buckets contain registered BaseUnits.
			var unit := raw as BaseUnit
			if unit != null and unit.is_alive() and unit.player_group != excluded_team:
				return true
	return false


func clear() -> void:
	_unbind_world()
	native_spatial_buckets = 0
	_native_query = null
	_groups.clear()
