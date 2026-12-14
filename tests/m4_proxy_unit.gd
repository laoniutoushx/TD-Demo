extends Enemy

## Test facade only. Never register a new combat entity for an interaction.
func _ready() -> void:
	set_process(false)
	set_physics_process(false)
	_selection_local_aabb = AABB(Vector3(-1, 0, -1), Vector3(2, 2, 2))
	add_to_group(&"selectable_units")


func show_selected_circle() -> void:
	pass


func hide_selected_circle() -> void:
	pass
