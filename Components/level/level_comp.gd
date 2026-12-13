class_name LevelComp extends Node3D

## 兼容旧场景节点的薄代理：等级与经验已统一由 UnitRuntime 驱动

signal level_up_event(level_up_unit: BaseUnit, level: int)
signal level_changed(new_level: int)

var reference: Variant
var _fallback_level: int = 1

@export var relife: int = 1

@export var level: int:
	get:
		if is_instance_valid(reference) and reference.get(&"runtime") != null:
			return maxi(1, int(reference.runtime.unit_level))
		return _fallback_level
	set(value):
		var max_lv: int = int(reference.runtime.max_level) if (is_instance_valid(reference) and reference.get(&"runtime") != null) else maxi(1, int(max_level))
		var next_level := clampi(value, 1, maxi(1, max_lv))
		if is_instance_valid(reference) and reference.get(&"runtime") != null:
			if reference.runtime.unit_level == next_level:
				return
			reference.runtime.unit_level = next_level
		else:
			if _fallback_level == next_level:
				return
			_fallback_level = next_level
		level_changed.emit(next_level)

@export var exp: float:
	get:
		if is_instance_valid(reference) and reference.get(&"runtime") != null:
			return float(reference.runtime.unit_exp)
		return 0.0
	set(_value):
		pass

@export var max_level: float = 25


func _ready() -> void:
	reference = owner


func level_up() -> void:
	if not is_instance_valid(reference) or reference.get(&"runtime") == null:
		return
	if reference.get(&"can_level_up") == false or not reference.runtime.can_level_up:
		return
	var gained: int = reference.runtime.force_level_up(1)
	if gained <= 0:
		return
	var attr_svc: AttributeService = null
	if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.buff_system):
		attr_svc = SystemUtil.buff_system.attribute_service
	if attr_svc != null:
		reference.runtime.sync_attribute_leases(reference, attr_svc)
	else:
		reference.runtime.sync_base_four_stats_to_unit(reference)
	var new_lv: int = int(reference.runtime.unit_level)
	level_changed.emit(new_lv)
	level_up_event.emit(reference, new_lv)
	if reference.has_signal(&"level_up"):
		reference.level_up.emit(reference, new_lv)
	if reference.has_signal(&"level_changed"):
		reference.level_changed.emit(reference, new_lv)
	if reference.has_method(&"notify_hud_state_changed"):
		reference.call(&"notify_hud_state_changed")
	elif reference.has_signal(&"hud_state_changed"):
		reference.hud_state_changed.emit(reference)
	if is_instance_valid(SignalBus):
		SignalBus.unit_level_up.emit(reference.get_instance_id(), reference, new_lv)
