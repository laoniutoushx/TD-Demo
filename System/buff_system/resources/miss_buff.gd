extends Buff


func _ready() -> void:
	super._ready()
	if is_instance_valid(unit) and unit.is_alive() and _prob_controller != null:
		unit.runtime.set_evasion_roll(get_instance_id(), _prob_controller)


func refresh() -> void:
	value = reference_instance.value


func _exit_tree() -> void:
	super._exit_tree()
	if is_instance_valid(unit):
		unit.runtime.set_evasion_roll(get_instance_id(), null)
