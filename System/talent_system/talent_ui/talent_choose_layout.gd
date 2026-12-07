extends Control

var committing := false


func can_cancel_ui() -> bool:
	return not committing


func reset_cards() -> void:
	committing = false
	for bar in find_children("*", "Control", true, false):
		if bar.has_method(&"reset_card_state"):
			bar.call(&"reset_card_state")


func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and not visible:
		reset_cards()
