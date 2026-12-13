class_name SpatialUnitIndex
extends RefCounted

## Persistent incremental 8m XZ spatial hash for live BaseUnits.
## Avoids per-frame full-tree group scans and grid rebuilds while preserving
## exact registration-order determinism on radius queries.

const CELL_SIZE := 8.0
const INV_CELL_SIZE := 0.125

class GroupIndex extends RefCounted:
	var cells: Dictionary = {}       # packed_key: int -> Array
	var unit_cell: Dictionary = {}   # unit_id: int -> packed_key: int
	var unit_order: Dictionary = {}  # unit_id: int -> int
	var pending_sync: Array = []     # newly registered units to re-sync on first query
	var next_order: int = 1

var _groups: Dictionary = {} # StringName -> GroupIndex
var _native_query: Variant
var native_spatial_buckets := 0
var _use_native := "--native-spatial" in OS.get_cmdline_user_args()


func refresh_pose_binding(enemy: Enemy) -> void:
	if not _use_native:
		return
	var mover := enemy._mover
	if not mover.pose_authority:
		if _native_query != null:
			_native_query.unbind_row(enemy.get_instance_id())
		return
	if _native_query == null:
		if not ClassDB.class_exists(&"TDSpatialQuery"):
			return
		_native_query = ClassDB.instantiate(&"TDSpatialQuery")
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
	if not _groups.has(group):
		return true
	var g: GroupIndex = _groups[group]
	return g.unit_cell.is_empty()


func get_all_units(group: StringName, out_units: Array = []) -> Array:
	out_units.clear()
	if not _groups.has(group):
		return out_units
	var g: GroupIndex = _groups[group]
	for bucket in g.cells.values():
		for raw in bucket:
			if is_instance_valid(raw):
				var u := raw as BaseUnit
				if u != null and not u.is_queued_for_deletion() and u.is_inside_tree():
					out_units.append(u)
	return out_units


func register_unit(group: StringName, unit: BaseUnit) -> void:
	if not is_instance_valid(unit) or not unit.is_inside_tree() or unit.is_queued_for_deletion():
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
	var bucket: Array = g.cells.get(key, [])
	if bucket.is_empty():
		g.cells[key] = bucket
	bucket.append(unit)
	g.unit_cell[uid] = key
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
	var old_key: int = int(g.unit_cell[uid])
	if group == &"enemy" and _native_query != null:
		_native_query.unbind_row(uid)
	g.unit_cell.erase(uid)
	g.unit_order.erase(uid)
	if g.cells.has(old_key):
		var bucket: Array = g.cells[old_key]
		var idx := bucket.find(unit)
		if idx >= 0:
			var last := bucket.size() - 1
			if idx != last:
				bucket[idx] = bucket[last]
			bucket.pop_back()
		if bucket.is_empty():
			g.cells.erase(old_key)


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
	var old_key: int = int(g.unit_cell[uid])
	if new_key == old_key:
		return
	if g.cells.has(old_key):
		var old_bucket: Array = g.cells[old_key]
		var idx := old_bucket.find(unit)
		if idx >= 0:
			var last := old_bucket.size() - 1
			if idx != last:
				old_bucket[idx] = old_bucket[last]
			old_bucket.pop_back()
		if old_bucket.is_empty():
			g.cells.erase(old_key)
	var new_bucket: Array = g.cells.get(new_key, [])
	if new_bucket.is_empty():
		g.cells[new_key] = new_bucket
	new_bucket.append(unit)
	g.unit_cell[uid] = new_key


func query_radius(group: StringName, center: Vector3, radius: float, planar: bool = false, out_units: Array = []) -> Array:
	query_radius_unordered(group, center, radius, planar, out_units)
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
	out_units.clear()
	if radius >= 0.0 and _groups.has(group):
		_scan_radius(group, _groups[group], center, radius, planar, out_units, false, 0)
	return out_units


const NO_QUERY_OUTPUT: Array = []


func has_any_in_radius(group: StringName, center: Vector3, radius: float, planar: bool, excluded_team: int) -> bool:
	if radius < 0.0 or not _groups.has(group):
		return false
	return _scan_radius(group, _groups[group], center, radius, planar, NO_QUERY_OUTPUT, true, excluded_team)


# Unordered enemy auras share the normal spatial traversal, including
# pending registrations and the exact order in which callbacks see entrants.
func collect_aura(center: Vector3, radius: float, low: float, high: float,
		present: Dictionary, current: Dictionary, hits: Array, buckets: Array) -> bool:
	hits.clear()
	buckets.clear()
	if radius >= 0.0 and _groups.has(&"enemy"):
		_scan_radius(&"enemy", _groups[&"enemy"], center, radius, true, buckets, false, 0, true)
	native_spatial_buckets += buckets.size()
	var unchanged: bool = _native_query.collect_aura(buckets, center, radius * radius, low, high, present, current, hits)
	buckets.clear()
	return unchanged


func _scan_radius(group: StringName, g: GroupIndex, center: Vector3, radius: float, planar: bool, out_units: Array, find_enemy: bool, excluded_team: int, buckets_only := false) -> bool:
	if not g.pending_sync.is_empty():
		var pending := g.pending_sync
		g.pending_sync = []
		for p_raw in pending:
			if is_instance_valid(p_raw):
				var p_unit := p_raw as BaseUnit
				if p_unit != null and p_unit.is_inside_tree() and not p_unit.is_queued_for_deletion():
					update_unit(group, p_unit)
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
	native_spatial_buckets = 0
	_native_query = null
	_groups.clear()
