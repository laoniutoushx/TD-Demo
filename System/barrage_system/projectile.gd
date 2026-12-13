extends Node3D

signal finished()
signal resolved(position: Vector3, arrived: bool)

var _source_ref: WeakRef
var _target_ref: WeakRef
var source: Node3D:
	get:
		return _source_ref.get_ref() as Node3D if _source_ref != null else null
	set(value):
		_source_ref = weakref(value) if is_instance_valid(value) else null
var independent := false
var target: Node3D:
	get:
		return _target_ref.get_ref() as Node3D if _target_ref != null else null
	set(value):
		_target_ref = weakref(value) if is_instance_valid(value) else null
var fire_pos: Vector3
var lerp_pos := 0.0
@export var arc_factor := 4.0
@export var max_lifetime := 15.0
var speed: float
var damage: float
var _elapsed := 0.0
var _arrived := false
var _cancelled := false


func cancel_flight() -> void:
	_cancelled = true
	queue_free()


func _ready() -> void:
	global_position = fire_pos


func _physics_process(delta: float) -> void:
	step_flight(delta)


func step_flight(delta: float) -> void:
	_elapsed += delta
	if (not independent and not is_instance_valid(source)) or not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_inside_tree() or target.is_logic_dead() or speed <= 0.0 or _elapsed >= max_lifetime:
		queue_free()
		return
	var target_pos: Vector3 = target.get_world_position() if (target as Variant) is BaseUnit else target.global_position
	target_pos.y = target._height * 0.5
	var distance := fire_pos.distance_to(target_pos)
	lerp_pos = clampf(lerp_pos + delta * speed / maxf(distance, 0.001), 0.0, 1.0)
	var straight_pos := fire_pos.lerp(target_pos, lerp_pos)
	var next_pos := straight_pos + Vector3.UP * arc_factor * lerp_pos * (1.0 - lerp_pos)
	var delta_vec := target_pos - next_pos
	if delta_vec.length_squared() > 0.0025:
		var dir := delta_vec.normalized()
		var up := Vector3.UP if absf(dir.dot(Vector3.UP)) < 0.99 else Vector3.FORWARD
		global_transform = Transform3D(Basis.looking_at(dir, up).scaled(scale), next_pos)
	else:
		global_position = next_pos
	if lerp_pos >= 1.0 or delta_vec.length_squared() < 1.0:
		_arrived = true
		finished.emit()
		queue_free()


func _exit_tree() -> void:
	resolved.emit(global_position, _arrived and not _cancelled)
