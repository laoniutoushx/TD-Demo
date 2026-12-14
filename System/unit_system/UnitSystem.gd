class_name UnitSystem extends Node3D

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")



const FactoryMetrics = preload("res://System/combat/combat_pressure_metrics.gd")
# The public actor is an identity boundary for WeakRef, ObjectID and
# deferred signals. Rent only the private model from a session-local bank.
var _unit_banks: Dictionary = {}
var _sim_order_seq: int = 0
var _enemy_fields: Array[StringName] = []
var _cache_layout := CombatRuntime.has(&"cache-enemy-layout")


func _ready() -> void:
	SystemUtil.unit_system = self


func reset_session() -> void:
	_unit_banks.clear()
	_enemy_fields.clear()
	_sim_order_seq = 0


func next_sim_order() -> int:
	_sim_order_seq += 1
	return _sim_order_seq


# 创建单位
func create_unit(unit_res: Resource, player_idx: int) -> BaseUnit:

	# print(unit_res.clz_code)
	# print(unit_res.get_class())

	return _unit_create(unit_res, player_idx)


# 实例化单位（内部）
func _unit_create(unit_resource: BaseUnitResource, player_idx) -> BaseUnit:
	var started := FactoryMetrics.begin() if FactoryMetrics.profile_scale_work else -1
	var unit_instance: BaseUnit
	if not _unit_banks.is_empty() and unit_resource.get_script() == EnemyResource and not unit_resource.is_boss and unit_resource.population_weight < 2:
		var bank: Variant = _unit_banks.get(unit_resource.model_path)
		if is_instance_valid(bank) and bank.is_inside_tree() and not bank.is_queued_for_deletion():
			unit_instance = bank.rent_unit()
	if unit_instance == null:
		unit_instance = unit_resource.model_path.instantiate()
	if started >= 0:
		FactoryMetrics.end("spawn_instantiate", started)
		started = FactoryMetrics.begin()
	unit_instance.clazz = unit_resource
	if _cache_layout and unit_resource.get_script() == EnemyResource:
		# Cache only static field names. A setter can change a later field, so
		# preserve source order, null checks and per-instance reads.
		if _enemy_fields.is_empty():
			for prop in unit_resource.get_property_list():
				if prop.usage & PROPERTY_USAGE_SCRIPT_VARIABLE:
					_enemy_fields.append(prop.name)
		for field in _enemy_fields:
			if unit_instance.get(field) != null:
				var value: Variant = unit_resource.get(field)
				if value != null:
					unit_instance.set(field, value)
	else:
		unit_instance = CommonUtil.bean_properties_copy(unit_resource, unit_instance)
	if started >= 0:
		FactoryMetrics.end("spawn_properties", started)
	unit_instance.set_meta(&"_factory_initialized", true)
	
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
	unit_instance.set_meta(&"_sim_order", next_sim_order())
	
	return unit_instance


# 获取范围内所有单位
func get_units_in_range(source_unit: BaseUnit, range: float, unit_type: BaseUnit.ARMOR_TYPE_ENUM) -> Array[BaseUnit]:
	var units: Array[BaseUnit] = []
	if unit_type != BaseUnit.ARMOR_TYPE_ENUM.ENEMY or not is_instance_valid(source_unit):
		return units
	for unit in SystemUtil.skill_system.query_combat_units(&"enemy", source_unit.global_position, range):
		if unit.is_targetable() and SOS.main.player_controller.player_group_idx != unit.player_group:
			units.append(unit)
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
