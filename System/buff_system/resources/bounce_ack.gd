extends Buff

var _vfx
var _bounce_lease: CombatTypes.Lease = null


func _ready() -> void:
	super._ready()
	refresh()


func refresh() -> void:
	_release_bounce_lease()
	if unit and unit.is_alive() and reference_instance:
		var delta := float(reference_instance.value) - float(unit.base_bounce_times)
		if SystemUtil.buff_system != null:
			_bounce_lease = SystemUtil.buff_system.attribute_service.acquire_modifier(
				unit, &"bounce_times", CombatTypes.ModOp.FLAT_ADD, delta
			)
		else:
			unit.bounce_times = int(reference_instance.value)


func _release_bounce_lease() -> void:
	if _bounce_lease != null and _bounce_lease.is_valid() and SystemUtil.buff_system != null:
		SystemUtil.buff_system.attribute_service.release(_bounce_lease)
	_bounce_lease = null


func _exit_tree() -> void:
	super._exit_tree()
	_release_bounce_lease()


func _on_unit_logic_death(_unit: BaseUnit) -> void:
	_release_bounce_lease()
	queue_free()
