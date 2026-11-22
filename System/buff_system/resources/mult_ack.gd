extends Buff

var _vfx
var _mult_lease: CombatTypes.Lease = null


func _ready() -> void:
	super._ready()
	refresh()


func refresh() -> void:
	_release_mult_lease()
	if unit and unit.is_alive() and reference_instance:
		var delta := float(reference_instance.value) - float(unit.base_attack_num)
		if SystemUtil.buff_system != null:
			_mult_lease = SystemUtil.buff_system.attribute_service.acquire_modifier(
				unit, &"attack_num", CombatTypes.ModOp.FLAT_ADD, delta
			)
		else:
			unit.attack_num = int(reference_instance.value)


func _release_mult_lease() -> void:
	if _mult_lease != null and _mult_lease.is_valid() and SystemUtil.buff_system != null:
		SystemUtil.buff_system.attribute_service.release(_mult_lease)
	_mult_lease = null


func _exit_tree() -> void:
	super._exit_tree()
	_release_mult_lease()


func _on_unit_logic_death(_unit: BaseUnit) -> void:
	_release_mult_lease()
	queue_free()
