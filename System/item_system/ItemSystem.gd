class_name ItemSystem extends Node3D


const TerrainSampler = preload("res://render_v10/terrain.gd")

var _chest: PackedScene = preload("res://System/item_system/resources/treasure_chest.tscn")

func _ready() -> void:
	SystemUtil.item_system = self
	# 在系统启动时，初始化所有 item template resource，将起保存在 container 当中
	CommonUtil.load_resources_to_container_from_directory("res://System/item_system/resources/", ItemManager.container())


func _sample_ground_y(pos: Vector3) -> float:
	if pos.y != 0.0:
		return pos.y
	return TerrainSampler.sample_ground_height(pos.x, pos.z)


func _compute_ejection_position(chest_pos: Vector3, blocker_center: Vector3, clearance_radius: float, seed_idx: int = 0) -> Vector3:
	var offset := chest_pos - blocker_center
	offset.y = 0.0
	if offset.length_squared() < 0.04:
		var angle := float(seed_idx) * 1.15 + 0.65
		offset = Vector3(cos(angle), 0.0, sin(angle))
	var target := blocker_center + offset.normalized() * clearance_radius
	target.y = _sample_ground_y(target)
	return target


## 当建造防御塔压住地面宝箱时，将范围内的宝箱自动挤出至建筑占地外缘
func eject_chests_from_footprint(center: Vector3, clearance_radius: float = 2.8, tree: SceneTree = null) -> void:
	var active_tree := tree if tree != null else get_tree()
	if active_tree == null:
		return
	var chests := active_tree.get_nodes_in_group("treasure_chests")
	var inner_radius_sq := (clearance_radius * 0.85) * (clearance_radius * 0.85)
	var idx := 0
	for node in chests:
		if not is_instance_valid(node) or node.is_queued_for_deletion():
			continue
		if not (node is Node3D):
			continue
		var chest := node as Node3D
		var delta := chest.global_position - center
		delta.y = 0.0
		if delta.length_squared() < inner_radius_sq:
			var target := _compute_ejection_position(chest.global_position, center, clearance_radius, idx)
			if chest.has_method("eject_to"):
				chest.call("eject_to", target)
			else:
				chest.global_position = target
			idx += 1


## 掉落装备时若落在已有防御塔占地内部，自动偏移到建筑外缘避免模型掩埋
func resolve_drop_position(origin: Vector3, tree: SceneTree = null) -> Vector3:
	var active_tree := tree if tree != null else get_tree()
	if active_tree == null:
		return origin
	var resolved := origin
	var idx := 0
	for node in active_tree.get_nodes_in_group("selectable_units"):
		if not is_instance_valid(node) or not (node is Turret) or not (node is Node3D):
			continue
		var turret := node as Turret
		if not turret.is_alive() or not turret.is_inside_tree():
			continue
		var turret_pos: Vector3 = (node as Node3D).global_position
		var delta: Vector3 = resolved - turret_pos
		delta.y = 0.0
		if delta.length_squared() < 2.2 * 2.2:
			resolved = _compute_ejection_position(resolved, turret_pos, 2.75, idx)
			idx += 1
	return resolved


# drop_item 
func drop_item(unit: BaseUnit) -> void:
	var drop_item_metas = unit.drop_item_metas
	if drop_item_metas and drop_item_metas.size() > 0:
		
		for drop_item_key in drop_item_metas.keys():
			var drop_item: DropItem = drop_item_metas[drop_item_key]
			if SOS.main.prob.chance_fast(drop_item.chance):
				# 创建装备模型
				var chest_model: Node3D = drop_item.scene.instantiate()
				chest_model.steup(drop_item)
				SOS.main.item_system.add_child(chest_model)
				chest_model.global_position = resolve_drop_position(unit.global_position, get_tree())


# generate chest
func generate_chest(item: Item, position: Vector3) -> TreasureChest:
	var chest: TreasureChest = item.chest
	
	# add to item system
	if chest.get_parent(): chest.reparent(self)
	else: add_child(chest)
	chest.process_mode = Node.PROCESS_MODE_INHERIT
	chest.show()

	chest.global_position = position
	
	return chest



func remove_item_from_inventory(reference: Item):

	# 从背包中删除 item
	if reference != null and reference.unit != null:
		var unit: BaseUnit = reference.unit
		if unit.item_map.has(reference.code):
			remove_effects(reference, unit)
			unit.item_map.erase(reference.code)
			SignalBus.unit_item_removed.emit(unit, reference)

			# res 中也清除
			# unit.item_metas.erase(reference.item_res)

			reference.queue_free()
			print("Item %s removed from inventory." % reference.code)
		else:
			printerr("ERROR: Item %s not found in inventory." % reference.code)
	else:
		printerr("ERROR: Invalid item reference.")





	
# 实例化 技能
func initialize_items(source_unit: BaseUnit, item_metas: Array[ItemResource]) -> Dictionary:
	var item_map: Dictionary = {}
	for idx in range(item_metas.size()):
		var item: Item = _initialize_item(source_unit, item_metas[idx], idx)

		if item != null:
			_apply_bundle_effects(item, source_unit)

			item.unit = source_unit
			item_map[item.code] = item

			# add to unit tree
			item.name = item.code
			source_unit.add_child(item)
			if is_instance_valid(item.item_script_instance):
				item.add_child(item.item_script_instance)

	return item_map


const MAX_ITEM_SLOTS: int = 3


func can_grant_item(source: BaseUnit, item_res: ItemResource) -> bool:
	if not is_instance_valid(source) or item_res == null:
		return false
	if source.item_map.size() >= MAX_ITEM_SLOTS:
		return false
	if item_res.code != null and item_res.code != "" and source.item_map.has(item_res.code):
		return false
	return true


func grant_item(source: BaseUnit, item_res: ItemResource) -> Item:
	if not can_grant_item(source, item_res):
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			if is_instance_valid(source) and source.item_map.size() >= MAX_ITEM_SLOTS:
				SOS.main.message_bar.set_message("无法装备：背包已满")
			elif is_instance_valid(source) and item_res != null and source.item_map.has(item_res.code):
				SOS.main.message_bar.set_message("已拥有同类物品")
		return null
	var new_item: Item = _initialize_item(source, item_res, source.item_map.size())
	if new_item == null:
		return null
	if new_item.code == null or new_item.code == "":
		new_item.code = new_item.id
	var key := new_item.code
	_apply_bundle_effects(new_item, source)
	new_item.unit = source
	source.item_map[key] = new_item
	new_item.name = key
	source.add_child(new_item)
	if is_instance_valid(new_item.item_script_instance):
		new_item.add_child(new_item.item_script_instance)
	SignalBus.unit_item_added.emit(source, new_item)
	return new_item
	
 # 实例化
func _initialize_item(source_unit: BaseUnit, item_meta_res: ItemResource, idx: int = 0) -> Item:
	if item_meta_res != null:
		for level_definition in item_meta_res.item_level_config:
			if level_definition != null and not level_definition is ItemResource:
				push_error("Invalid item level resource: " + item_meta_res.resource_path)
				return null
		var item: Item = Item.new()
		item.unit = source_unit
		CommonUtil.bean_properties_copy(item_meta_res, item)
		item.item_script = item_meta_res.item_script
		item.item_res = item_meta_res
		item.sort = idx
		if item.code == null:
			printerr("ERROR: item code not define")
			
		# skill id
		item.id = UUID.v4()

		if item.item_script != null:
			item.item_script_instance = item.item_script.new()
		elif item_meta_res.modifier_bundle == null:
			printerr("ERROR: item script not define")

		# 初始化 item chest
		item.chest = _chest.instantiate()
		item.chest.drop_item = DropItem.new()
		item.chest.drop_item.item_name = item.code
		item.chest.drop_item.chance = 10000 # 100% 掉
		
		return item
	
	return null
	


func pick_up(source: BaseUnit, chest: TreasureChest) -> Item:
	if not is_instance_valid(source) or not is_instance_valid(chest) or source.item_map.size() >= 3:
		if is_instance_valid(SOS.main): SOS.main.message_bar.set_message("无法拾取：背包已满或目标失效")
		return null
	# 获取 item
	var drop_item: DropItem = chest.drop_item
	if drop_item == null:
		return null
	
	# 获取 item resource
	var item_res: ItemResource = CommonUtil.get_resource(drop_item.item_name, ItemManager.container())
	if source.item_map.has(drop_item.item_name):
		SOS.main.message_bar.set_message("已拥有同类物品")
		return null
	if item_res == null:
		printerr("ERROR: item resource not found for %s" % drop_item.item_name)
		return null
	
	# 实例化 item
	var new_item: Item = _initialize_item(source, item_res)
	if new_item == null:
		printerr("ERROR: failed to initialize item for %s" % drop_item.item_name)
		return null

	_apply_bundle_effects(new_item, source)

	new_item.unit = source

	source.item_map[new_item.code] = new_item

	# add to unit tree
	new_item.name = new_item.code
	source.add_child(new_item)
	new_item.add_child(new_item.item_script_instance)

	# 响应式通知装备栏刷新
	SignalBus.unit_item_added.emit(source, new_item)


	# 删除掉宝箱
	chest.queue_free()


	return new_item




func _apply_bundle_effects(item: Item, unit: BaseUnit) -> void:
	if not is_instance_valid(item) or item.item_res == null or item.item_res.modifier_bundle == null or not is_instance_valid(unit):
		return
	if item._bundle_scope != null:
		item._bundle_scope.release_all()
		item._bundle_scope = null
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
		var level := SOS.main.level_controller._cur_scene as Level
		if is_instance_valid(level) and level.combat_context != null:
			item._bundle_scope = level.combat_context.apply_bundle(item.item_res.modifier_bundle, unit, "item:%s" % item.id)


# Inner Class
func remove_effects(item: Item, unit: BaseUnit) -> void:
	if is_instance_valid(item) and item._bundle_scope != null:
		item._bundle_scope.release_all()
		item._bundle_scope = null
	for buff in unit.buff_map.values().duplicate():
		if is_instance_valid(buff) and buff.reference_instance == item:
			# Equipment removal must not leave aura reference counts behind.
			buff.cooldown = 0.0
			SystemUtil.buff_system.remove(buff, unit)

func transfer_all(source: BaseUnit, destination: BaseUnit) -> void:
	for item in source.item_map.values().duplicate():
		remove_effects(item, source)
		if destination.item_map.has(item.code):
			remove_item_from_inventory(destination.item_map[item.code])
		source.item_map.erase(item.code)
		SignalBus.unit_item_removed.emit(source, item)
		CommonUtil.release_detached_nodes(item.buff_map)
		item.unit = destination
		item.slot = null
		item.reparent(destination)
		destination.item_map[item.code] = item
		_apply_bundle_effects(item, destination)
		SignalBus.unit_item_added.emit(destination, item)

# control item data
class ItemManager:

	static var _item_res_container = {}    # code => ItemResource
	static var _item_domain_container = {} # id => Item


	static func put(k: String, v: Object) -> Object:
		_item_domain_container[k] = v
		return v


	static func got(k: String) -> Object:
		return _item_domain_container[k]


	# 获取容器
	static func container() -> Dictionary:
		return _item_res_container

func reset_session() -> void:
	for item in get_children():
		item.queue_free()
	ItemManager._item_domain_container.clear()
