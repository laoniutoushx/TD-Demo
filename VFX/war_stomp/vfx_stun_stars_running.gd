extends Node3D

@onready var stars_pivot: Node3D = $StarsPivot

var _elapsed: float = 0.0
var _duration: float = 2.0
var _active: bool = false


func play_for(duration: float = 2.0) -> void:
	_duration = maxf(0.25, duration)
	_elapsed = 0.0
	_active = true
	visible = true


func _process(delta: float) -> void:
	if not _active:
		return
	_elapsed += delta
	if is_instance_valid(stars_pivot):
		stars_pivot.rotate_y(delta * 4.2)
	if _elapsed >= _duration:
		_active = false
		if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.vfx_system):
			SystemUtil.vfx_system.recycle_vfx(self)
		else:
			queue_free()
