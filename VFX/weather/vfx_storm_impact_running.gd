extends Node3D

@onready var ring_mesh: MeshInstance3D = $ImpactRing
@onready var sparks: GPUParticles3D = $ImpactSparks

var _mat: ShaderMaterial = null
var _elapsed: float = 0.0
var _duration: float = 0.52
var _playing: bool = false


func _ready() -> void:
	_init_mat()


func _init_mat() -> void:
	if is_instance_valid(ring_mesh) and _mat == null:
		var m: Material = ring_mesh.get_active_material(0)
		if m is ShaderMaterial:
			_mat = m.duplicate() as ShaderMaterial
			ring_mesh.set_surface_override_material(0, _mat)


func get_total_duration() -> float:
	return _duration


func play(scale_mult: float = 1.0) -> void:
	_init_mat()
	_elapsed = 0.0
	_playing = true
	if is_instance_valid(ring_mesh):
		var s := 4.4 * scale_mult
		ring_mesh.scale = Vector3(s, 1.0, s)
		ring_mesh.visible = true
	if _mat != null:
		_mat.set_shader_parameter(&"progress", 0.0)
	if is_instance_valid(sparks):
		sparks.restart()
		sparks.emitting = true


func seek_preview(t: float, scale_mult: float = 1.0) -> void:
	_init_mat()
	_elapsed = t
	_playing = t < _duration
	if is_instance_valid(ring_mesh):
		var s := 4.4 * scale_mult
		ring_mesh.scale = Vector3(s, 1.0, s)
		ring_mesh.visible = t < _duration
	if _mat != null:
		_mat.set_shader_parameter(&"progress", clampf(t / _duration, 0.0, 1.0))


func _process(delta: float) -> void:
	if not _playing:
		return
	_elapsed += delta
	var p := clampf(_elapsed / _duration, 0.0, 1.0)
	if _mat != null:
		_mat.set_shader_parameter(&"progress", p)
	if p >= 1.0:
		_playing = false
		if is_instance_valid(ring_mesh):
			ring_mesh.visible = false
