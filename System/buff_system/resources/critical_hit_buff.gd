extends Buff


func _ready() -> void:
	super._ready()
	if is_instance_valid(unit) and unit.is_alive() and _prob_controller != null:
		unit.runtime.legacy_critical_rolls[get_instance_id()] = _prob_controller
		unit.runtime.legacy_critical_multipliers[get_instance_id()] = value


func refresh() -> void:
	super.refresh()
	if reference_instance:
		value = reference_instance.value_ext.get("critical_multiplier")
	if is_instance_valid(unit):
		unit.runtime.legacy_critical_multipliers[get_instance_id()] = value


func _exit_tree() -> void:
	super._exit_tree()
	if is_instance_valid(unit):
		unit.runtime.legacy_critical_rolls.erase(get_instance_id())
		unit.runtime.legacy_critical_multipliers.erase(get_instance_id())
