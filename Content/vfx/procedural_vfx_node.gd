extends Node3D

@export var auto_free_seconds: float = 0.0
@export var spin_speed: float = 0.0
@export var pulse_speed: float = 0.0
@export var pulse_amp: float = 0.08
@export var rise_speed: float = 0.0

var _elapsed: float = 0.0
var _base_scale: Vector3 = Vector3.ONE


func _ready() -> void:
	_base_scale = scale


func _process(delta: float) -> void:
	_elapsed += delta
	if spin_speed != 0.0:
		rotation.y += spin_speed * delta
	if rise_speed != 0.0:
		position.y += rise_speed * delta
	if pulse_speed > 0.0:
		var s := 1.0 + sin(_elapsed * pulse_speed) * pulse_amp
		scale = _base_scale * Vector3(s, s, s)
	if auto_free_seconds > 0.0 and _elapsed >= auto_free_seconds:
		queue_free()
