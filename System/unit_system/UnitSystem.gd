class_name UnitSystem extends Node3D



func _ready() -> void:
	SystemUtil.unit_system = self


# 创建单位
func create_unit(unit_res: Resource, player_idx: int) -> BaseUnit:

	# print(unit_res.clz_code)
	# print(unit_res.get_class())

	return _unit_create(unit_res, player_idx)


# 实例化单位（内部）
func _unit_create(unit_resource: BaseUnitResource, player_idx) -> BaseUnit:
	var unit_instance: BaseUnit = unit_resource.model_path.instantiate()
	unit_instance.clazz = unit_resource
	unit_instance = CommonUtil.bean_properties_copy(unit_resource, unit_instance)
	
	if unit_resource is EnemyResource:
		unit_instance.use_layered_defense = unit_resource.use_layered_defense
		unit_instance.armor_shell_remaining = unit_resource.armor_shell
		unit_instance.shield_remaining = unit_resource.shield
	elif unit_resource is TurretResource:
		unit_instance.base_shell_damage_mult = unit_resource.shell_damage_multiplier
		unit_instance.shell_damage_mult = unit_resource.shell_damage_multiplier
	unit_instance.synergy_tags = unit_resource.synergy_tags.duplicate()
	unit_instance.skill_metas = unit_resource.skill_metas.duplicate()
	if unit_resource.get(&"item_metas") is Array and unit_instance.get(&"item_metas") is Array:
		unit_instance.item_metas = unit_resource.item_metas.duplicate()

	# player
	unit_instance.player_group = player_idx
	unit_instance.player_owner_idx = player_idx
	
	return unit_instance


# 获取范围内所有单位
func get_units_in_range(source_unit: BaseUnit, range: float, unit_type: BaseUnit.ARMOR_TYPE_ENUM) -> Array[BaseUnit]:
	var position: Vector3 = source_unit.global_position
 
	var units_within_range: Array = []
	var units: Array[BaseUnit] = []

	for unit in SOS.main.get_tree().get_nodes_in_group("enemy"):
		# print(unit.global_position.distance_to(target_position))
		if unit is BaseUnit and unit.is_targetable() and unit.global_position.distance_to(source_unit.global_position) <= range:
			units_within_range.append(unit)


	# print("chain chain chain")
	if unit_type == BaseUnit.ARMOR_TYPE_ENUM.ENEMY:
		for unit in units_within_range:
			# if unit and unit.owner and unit.owner is BaseUnit and SOS.main.player_controller.player_group_idx != unit.owner.player_group:
			if unit and SOS.main.player_controller.player_group_idx != unit.player_group:
				units.append(unit)
				# print(unit.owner.clz_code)

	# print("chain chain chain")
	return units



# 获取单位组件信息
func get_component_from_unit(unit: BaseUnit, component_type: BaseUnitResource.COMPONENT_SYSTEM) -> Node:
	if component_type == BaseUnitResource.COMPONENT_SYSTEM.LEVEL:
		return CommonUtil.get_first_node_by_node_name(unit, "LevelComp")

	return null
	


# 是否是玩家单位
func is_player_unit(unit: BaseUnit) -> bool:
	if unit and unit.player_group == SOS.main.player_controller.player_group_idx:
		return true
	return false
