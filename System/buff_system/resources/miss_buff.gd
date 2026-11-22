extends Buff


func _ready() -> void:
	super._ready()
	if is_instance_valid(unit) and unit.is_alive() and _prob_controller != null:
		unit.runtime.legacy_evasion_rolls[get_instance_id()] = _prob_controller


func refresh() -> void:
	value = reference_instance.value


func _exit_tree() -> void:
	super._exit_tree()
	if is_instance_valid(unit):
		unit.runtime.legacy_evasion_rolls.erase(get_instance_id())
