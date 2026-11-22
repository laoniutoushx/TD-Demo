extends Buff

const ModifyUnitPool = preload("res://System/combat/effects/modify_unit_pool_effect.gd")

var _effect := ModifyUnitPool.new()
var _service: BuffService
var _lease: CombatTypes.Lease


func _ready() -> void:
	super._ready()
	_service = SystemUtil.buff_system.buff_service
	_sync_effect()
	var definition := BuffDefinition.new()
	definition.buff_id = &"legacy_recovery"
	definition.lifetime_mode = CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
	definition.stacking = CombatTypes.StackingPolicy.INDEPENDENT
	definition.period = 1.0
	if reference_instance is Skill and reference_instance.internal_time > 0.0:
		definition.period = reference_instance.internal_time
	definition.periodic_effects.append(_effect)
	_lease = _service.acquire(definition, self, unit)
	unit.logical_death.connect(_on_unit_logic_death, CONNECT_ONE_SHOT)


func refresh() -> void:
	super.refresh()
	_sync_effect()


func _sync_effect() -> void:
	_effect.mana_pool = prop != "health_recove_rate_factor"
	_effect.percent_of_current = value_unit == BuffResource.VALUE_UNIT.PERCENT
	_effect.amount = value * _value_dir


func _exit_tree() -> void:
	super._exit_tree()
	if _service != null and _lease != null:
		_service.release(_lease)


func _on_unit_logic_death(_dead_unit: BaseUnit) -> void:
	queue_free()
