class_name RTSPicker extends RefCounted

const ProxyPool = preload("res://System/unit_system/combat_proxy_pool.gd")

## 拾取结果上下文结构
class PickResult extends RefCounted:
	enum TargetType { NONE, GROUND, ENEMY, FRIEND, ITEM }
	var target_type: TargetType = TargetType.NONE
	var unit: BaseUnit = null
	var item: Node = null          # e.g. TreasureChest
	var ground_position: Vector3 = Vector3.ZERO
	var hit_distance: float = INF

## 1. 检查节点是否可作为选择/交互目标
static func is_selectable(node: Variant) -> bool:
	if not is_instance_valid(node) or not (node is Node): return false
	if not node.is_inside_tree() or not node.is_visible_in_tree() or node.is_queued_for_deletion(): return false
	if node is BaseUnit:
		return node.is_alive()
	if node is TreasureChest:
		return true
	if node.is_in_group("warehouse_towers") or node.is_in_group("challenge_gates"):
		return true
	return false

## 2. 获取单位当前世界空间精确 3D 选框包围盒（AABB）
static func get_unit_world_aabb(node: Node) -> AABB:
	if not is_instance_valid(node) or not node.is_inside_tree():
		return AABB()
	if node.has_method("get_selection_aabb"):
		var aabb: AABB = node.get_selection_aabb()
		if aabb.size.length_squared() > 0.001:
			return aabb
	# 兜底：根据节点层级视觉网格或高度
	var h: float = node.get("_height") if "_height" in node else 2.0
	if h <= 0.0: h = 2.0
	var g_pos: Vector3 = node.get_world_position() if node is BaseUnit else (node.global_position if "global_position" in node else Vector3.ZERO)
	return AABB(g_pos + Vector3(-1.0, 0.0, -1.0), Vector3(2.0, h, 2.0))

static func _aabb_to_screen_rect(camera: Camera3D, aabb: AABB) -> Rect2:
	if aabb.size.length_squared() < 0.001:
		return Rect2()
	var pos := aabb.position
	var end := pos + aabb.size
	var corners := [
		pos,
		Vector3(end.x, pos.y, pos.z),
		Vector3(pos.x, end.y, pos.z),
		Vector3(pos.x, pos.y, end.z),
		end,
		Vector3(end.x, end.y, pos.z),
		Vector3(end.x, pos.y, end.z),
		Vector3(pos.x, end.y, end.z),
	]
	var all_behind := true
	var min_screen := Vector2(INF, INF)
	var max_screen := Vector2(-INF, -INF)
	for c in corners:
		if not camera.is_position_behind(c):
			all_behind = false
			var p := camera.unproject_position(c)
			min_screen.x = minf(min_screen.x, p.x)
			min_screen.y = minf(min_screen.y, p.y)
			max_screen.x = maxf(max_screen.x, p.x)
			max_screen.y = maxf(max_screen.y, p.y)
	if all_behind or min_screen.x == INF:
		return Rect2()
	var rect := Rect2(min_screen, max_screen - min_screen)
	if rect.size.x < 12.0:
		rect = rect.grow_individual(6.0, 0.0, 6.0, 0.0)
	if rect.size.y < 12.0:
		rect = rect.grow_individual(0.0, 6.0, 0.0, 6.0)
	return rect


## 3. 计算单位在当前摄像机视野中的 2D 屏幕外包矩形（Rect2）
static func get_unit_screen_rect(camera: Camera3D, node: Node) -> Rect2:
	if not is_instance_valid(camera) or not is_instance_valid(node) or not node.is_inside_tree():
		return Rect2()
	return _aabb_to_screen_rect(camera, get_unit_world_aabb(node))

static func _score_candidate(target: Variant, aabb: AABB, order: int, origin: Vector3, ray: Vector3,
		hits: Array[Dictionary], sticky: Array[Dictionary]) -> void:
	var hit_pos = aabb.intersects_ray(origin, ray)
	if hit_pos == null:
		sticky.append({"node": target, "aabb": aabb, "id": order})
		return
	var hit_dist := origin.distance_to(hit_pos as Vector3)
	var center_dist := ((aabb.get_center() - origin).cross(ray)).length()
	hits.append({"node": target, "score": hit_dist + center_dist * 1.5, "dist": hit_dist, "id": order})


static func _resolve_hit(target: Variant, pool: Variant, filter: Callable) -> Variant:
	if not target is int:
		return target
	if not is_instance_valid(pool):
		return null
	var unit: BaseUnit = pool.borrow(target)
	if not is_selectable(unit) or (filter.is_valid() and not filter.call(unit)):
		return null
	return unit


static func _take_ranked_hits(entries: Array[Dictionary], pool: Variant, filter: Callable,
		results: Array, first_only: bool, prefer_action_for: int) -> bool:
	for entry in entries:
		var target: Variant = _resolve_hit(entry.node, pool, filter)
		if target == null:
			continue
		if not first_only:
			results.append(target)
		elif results.is_empty():
			results.append(target)
			# With a turret selected, keep the front friendly unit as a
			# fallback while searching the same ranked hits for a chest/enemy.
			if prefer_action_for < 0 or not target is BaseUnit or target.player_group != prefer_action_for:
				return true
		elif target is TreasureChest or (target is BaseUnit and target.player_group != prefer_action_for):
			results[0] = target
			return true
	return false


## 4. 枚举光标下所有候选目标（3D AABB 射线命中 + 屏幕空间磁吸容差）
## 解决物体/模型重叠时，外框较大的单位遮挡内部或近中心单位/宝箱的问题
static func pick_all_units(camera: Camera3D, screen_pos: Vector2, filter: Callable = Callable(), tolerance_px: float = 20.0) -> Array:
	return _pick(camera, screen_pos, filter, tolerance_px, false)


static func _pick(camera: Camera3D, screen_pos: Vector2, filter: Callable, tolerance_px: float,
		first_only: bool, prefer_action_for := -1) -> Array:
	var results: Array = []
	if not is_instance_valid(camera): return results
	var ray_origin := camera.project_ray_origin(screen_pos)
	var ray_dir := camera.project_ray_normal(screen_pos)

	var tree = camera.get_tree()
	if tree == null: return results
	var candidates = tree.get_nodes_in_group("selectable_units")

	# 第一阶段：单次遍历筛选可拾取目标与 AABB，并做 3D 射线求交
	var aabb_hits: Array[Dictionary] = []
	var sticky_candidates: Array[Dictionary] = []
	var has_filter := filter.is_valid()
	for node in candidates:
		if not is_selectable(node): continue
		if has_filter and not filter.call(node): continue

		_score_candidate(node, get_unit_world_aabb(node), node.get_instance_id(), ray_origin, ray_dir, aabb_hits, sticky_candidates)

	# Keep generation handles through both broad and narrow phases. A single
	# click on a crowd only borrows the first acceptable target. Equal native
	# hits follow world birth order, independent of recycled slot indices.
	var pool: Variant = ProxyPool.for_camera(camera)
	if pool != null:
		var region := Rect2(screen_pos, Vector2.ZERO).grow(maxf(0, tolerance_px))
		var order := 0x4000000000000000
		for handle in pool.query(camera, region):
			var box: AABB = pool.bounds_at(handle)
			if box.has_volume():
				_score_candidate(handle, box, order, ray_origin, ray_dir, aabb_hits, sticky_candidates)
			order += 1

	if not aabb_hits.is_empty():
		aabb_hits.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if not is_equal_approx(a.score, b.score):
				return a.score < b.score
			if not is_equal_approx(a.dist, b.dist):
				return a.dist < b.dist
			return int(a.id) < int(b.id)
		)
		if _take_ranked_hits(aabb_hits, pool, filter, results, first_only, prefer_action_for):
			return results

	# 第二阶段：屏幕空间磁吸容差（复用已缓存 AABB 与筛选结果）
	var sticky_hits: Array[Dictionary] = []
	for item in sticky_candidates:
		var s_rect := _aabb_to_screen_rect(camera, item["aabb"] as AABB)
		if s_rect.size == Vector2.ZERO: continue

		if s_rect.grow(tolerance_px).has_point(screen_pos):
			var center := s_rect.get_center()
			var dist_sq := center.distance_squared_to(screen_pos)
			if dist_sq < tolerance_px * tolerance_px or s_rect.has_point(screen_pos):
				sticky_hits.append({
					"node": item["node"],
					"dist_sq": dist_sq,
					"id": item["id"]
				})

	if not sticky_hits.is_empty():
		sticky_hits.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			if not is_equal_approx(a.dist_sq, b.dist_sq):
				return a.dist_sq < b.dist_sq
			return int(a.id) < int(b.id)
		)
		_take_ranked_hits(sticky_hits, pool, filter, results, first_only, prefer_action_for)

	return results

## 4b. 单选拾取（返回优先级最高的目标）
static func pick_unit(camera: Camera3D, screen_pos: Vector2, filter: Callable = Callable(), tolerance_px: float = 20.0) -> Variant:
	var hits := _pick(camera, screen_pos, filter, tolerance_px, true)
	return hits[0] if not hits.is_empty() else null


static func pick_turret_hover(camera: Camera3D, screen_pos: Vector2, player_group: int) -> Node:
	var hits := _pick(camera, screen_pos, Callable(), 20.0, true, player_group)
	return hits[0] if not hits.is_empty() else null


## 5. 框选重叠拾取（2D 屏幕包围盒重叠相交，支持友好过滤偏好，过滤宝箱）
static func pick_units_in_rect(camera: Camera3D, screen_rect: Rect2, filter: Callable = Callable(), prefer_friendly := true, player_group := 0) -> Array[BaseUnit]:
	var results: Array[BaseUnit] = []
	if not is_instance_valid(camera): return results
	var rect_norm := screen_rect.abs()
	if rect_norm.size.x < 1.0 and rect_norm.size.y < 1.0:
		return results
		
	var tree = camera.get_tree()
	if tree == null: return results
	var candidates = tree.get_nodes_in_group("selectable_units")
	
	var matched_units: Array[BaseUnit] = []
	var has_friendly := false
	
	for node in candidates:
		if not is_selectable(node): continue
		# 规则要求：框选过滤宝箱，仅框选战斗单位
		if node is TreasureChest or not (node is BaseUnit): continue
		if filter.is_valid() and not filter.call(node): continue
		
		var s_rect := get_unit_screen_rect(camera, node)
		if s_rect.size == Vector2.ZERO: continue
		
		# 只要屏幕矩形重叠相交，即视为被框选中
		if rect_norm.intersects(s_rect):
			matched_units.append(node as BaseUnit)
			if (node as BaseUnit).player_group == player_group:
				has_friendly = true

	var pool: Variant = ProxyPool.for_camera(camera)
	if pool != null and not (prefer_friendly and has_friendly and pool.enemy_group != player_group):
		for handle in pool.query(camera, rect_norm):
			var screen := _aabb_to_screen_rect(camera, pool.bounds_at(handle))
			if not screen.has_area() or not rect_norm.intersects(screen):
				continue
			var unit: BaseUnit = _resolve_hit(handle, pool, filter)
			if unit != null:
				matched_units.append(unit)
				if unit.player_group == player_group:
					has_friendly = true

	# 规则要求：启用过滤偏好
	# 若框选中包含我方友军单位，则只保留我方友军；若无我方友军，则保留选中的敌军
	if prefer_friendly and has_friendly:
		for u in matched_units:
			if u.player_group == player_group:
				results.append(u)
	else:
		results = matched_units
		
	return results

## 6. 地表碰撞点拾取（供移动、建造及 AOE 选点使用）
static func pick_ground(camera: Camera3D, screen_pos: Vector2, ground_layer_mask: int = 524288) -> Variant:
	if not is_instance_valid(camera): return null
	var origin := camera.project_ray_origin(screen_pos)
	var dir := camera.project_ray_normal(screen_pos)
	
	# 优先通过物理射线探测地表 GridMap (Layer 20: 524288)
	var query := PhysicsRayQueryParameters3D.create(origin, origin + dir * 1000.0, ground_layer_mask)
	query.collide_with_areas = false
	query.collide_with_bodies = true
	var hit := camera.get_world_3d().direct_space_state.intersect_ray(query)
	if not hit.is_empty():
		return hit.position
		
	# 平地几何相交兜底
	var ground = Plane(Vector3.UP, 0.0).intersects_ray(origin, dir)
	if ground != null:
		return ground
	return Vector3.ZERO

## 7. 全局上下文拾取（悬停、光标反馈、智能右键）
static func pick_context(camera: Camera3D, screen_pos: Vector2, player_group: int = 0, ignore_friendly: bool = false) -> PickResult:
	var result := PickResult.new()
	if not is_instance_valid(camera): return result
	
	var picked = pick_unit(
		camera,
		screen_pos,
		func(node: Variant) -> bool:
			if ignore_friendly and node is BaseUnit and (node as BaseUnit).player_group == player_group:
				return false
			return true
	)
	if picked != null:
		if picked is TreasureChest:
			result.item = picked
			result.target_type = PickResult.TargetType.ITEM
			result.ground_position = picked.global_position
			return result
		elif picked is BaseUnit:
			result.unit = picked
			result.target_type = PickResult.TargetType.FRIEND if picked.player_group == player_group else PickResult.TargetType.ENEMY
			result.ground_position = picked.get_world_position()
			return result
			
	var ground = pick_ground(camera, screen_pos)
	if ground != null:
		result.ground_position = ground
		result.target_type = PickResult.TargetType.GROUND
		
	return result

## 8. 右键指令专用上下文拾取（自动穿透己方防御塔等阻挡物，直取装备宝箱或敌军）
static func pick_action_context(camera: Camera3D, screen_pos: Vector2, player_group: int = 0) -> PickResult:
	return pick_context(camera, screen_pos, player_group, true)
