extends Control

@onready var msg: Label = %Msg

var local_position: Vector2
var _remaining := 0.0
var _shake: Tween

# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	for control in find_children("*", "Control", true, false): control.mouse_filter = Control.MOUSE_FILTER_IGNORE
	local_position = msg.position
	set_process(false)


func _process(delta: float) -> void:
	_remaining -= delta
	if _remaining <= 0.0:
		msg.text = ""
		set_process(false)


func set_message(message: String) -> void:
	msg.text = message
	_remaining = 2.0
	set_process(true)
	shake()


func shake() -> void:
	if _shake != null and _shake.is_valid():
		_shake.kill()
	_shake = create_tween()
	# Preserve the original number of RNG draws on repeated notifications.
	for i in 5:
		var offset := Vector2(randf_range(-2, 2), randf_range(-2, 2))
		_shake.tween_property(msg, "position", local_position + offset, 0.05).set_trans(Tween.TRANS_BOUNCE)
		_shake.tween_property(msg, "position", local_position, 0.05).set_trans(Tween.TRANS_BOUNCE)
