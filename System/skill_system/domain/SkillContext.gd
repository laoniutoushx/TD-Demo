class_name SkillContext

var _skill_ref: WeakRef
var skill: Skill:
	get:
		return _skill_ref.get_ref() as Skill if _skill_ref != null else null
	set(value):
		_skill_ref = weakref(value) if is_instance_valid(value) else null
var _target_ref: WeakRef
var target: BaseUnit:
	get:
		return _target_ref.get_ref() as BaseUnit if _target_ref != null else null
	set(value):
		_target_ref = preload("res://System/combat/unit_reference.gd").retain(value) if is_instance_valid(value) else null
var _source_ref: WeakRef
var source: BaseUnit:
	get:
		return _source_ref.get_ref() as BaseUnit if _source_ref != null else null
	set(value):
		_source_ref = weakref(value) if is_instance_valid(value) else null
var target_position: Vector3

# 技能范围定义回调
var skill_scope_delegate: Callable


# building about
# var building_origin_pos: Vector3
var _building_ref: WeakRef
var building: BaseUnit:
	get:
		return _building_ref.get_ref() as BaseUnit if _building_ref != null else null
	set(value):
		_building_ref = weakref(value) if is_instance_valid(value) else null
var building_factory: Callable
var callback: Callable
var cost_paid := false
var paid_mana: float = 0.0
var paid_charge := false
var paid_wood: int = 0
var paid_money: int = 0
var release_id := 0
var is_multicast_echo: bool = false
var multicast_index: int = 0

func snapshot() -> SkillContext:
	var copy := SkillContext.new(skill, target, source, target_position)
	copy.building = building
	copy.callback = callback
	copy.skill_scope_delegate = skill_scope_delegate
	copy.cost_paid = cost_paid
	copy.paid_mana = paid_mana
	copy.paid_charge = paid_charge
	copy.paid_wood = paid_wood
	copy.paid_money = paid_money
	copy.release_id = release_id
	copy.is_multicast_echo = is_multicast_echo
	copy.multicast_index = multicast_index
	return copy


func _init(skill: Skill, target: BaseUnit, source: BaseUnit, position: Vector3) -> void:
	# @export var target_type: SkillMetaResource.SKILL_RELEASE_TYPE	# 0: 地面, 1: 目标, 2: 无目标

	self.source = source
	self.skill = skill
	self.target_position = position
	self.target = target
