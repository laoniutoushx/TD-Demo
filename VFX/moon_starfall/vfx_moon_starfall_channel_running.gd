extends Node3D

@onready var range_ring: MeshInstance3D = $RangeRingMesh
@onready var caster_halo: MeshInstance3D = $CasterHaloMesh
@onready var star_motes: GPUParticles3D = $CasterStarMotes
@onready var channel_light: OmniLight3D = $ChannelLight

var _radius: float = 16.0
var _range_mat: ShaderMaterial = null
var _halo_mat: ShaderMaterial = null


func _ready() -> void:
	_init_mats()


func _init_mats() -> void:
	if is_instance_valid(range_ring) and _range_mat == null:
		var m: Material = range_ring.get_active_material(0)
		if m is ShaderMaterial:
			_range_mat = m.duplicate() as ShaderMaterial
			range_ring.set_surface_override_material(0, _range_mat)
	if is_instance_valid(caster_halo) and _halo_mat == null:
		var m: Material = caster_halo.get_active_material(0)
		if m is ShaderMaterial:
			_halo_mat = m.duplicate() as ShaderMaterial
			caster_halo.set_surface_override_material(0, _halo_mat)


func configure(radius: float = 16.0) -> void:
	_init_mats()
	_radius = maxf(4.0, radius)
	if is_instance_valid(range_ring):
		var d := _radius * 2.08
		range_ring.scale = Vector3(d, 1.0, d)
		range_ring.visible = true
	if is_instance_valid(caster_halo):
		caster_halo.scale = Vector3(4.2, 1.0, 4.2)
		caster_halo.visible = true
	if is_instance_valid(star_motes):
		star_motes.restart()
		star_motes.emitting = true


func set_channel_state(elapsed: float, total_duration: float = 20.0) -> void:
	_init_mats()
	var fade_in := clampf(elapsed / 0.45, 0.0, 1.0)
	var fade_out := clampf((total_duration - elapsed) / 0.85, 0.0, 1.0)
	var env := fade_in * fade_out

	if is_instance_valid(range_ring):
		range_ring.visible = env > 0.01
		var d := _radius * 2.08
		range_ring.scale = Vector3(d, 1.0, d)
	if _range_mat != null:
		_range_mat.set_shader_parameter(&"mode", 0.0)
		_range_mat.set_shader_parameter(&"opacity", env * 0.55)

	if is_instance_valid(caster_halo):
		caster_halo.visible = env > 0.01
		var hs := lerpf(4.0, 5.4, fade_in)
		caster_halo.scale = Vector3(hs, 1.0, hs)
	if _halo_mat != null:
		_halo_mat.set_shader_parameter(&"mode", 1.0)
		_halo_mat.set_shader_parameter(&"opacity", env * 0.95)

	if is_instance_valid(star_motes):
		star_motes.emitting = elapsed < total_duration - 0.65

	if is_instance_valid(channel_light):
		VFXSystem.update_effect_light(channel_light, (1.9 + 0.35 * sin(elapsed * 4.5)) * env)


func reset_effect() -> void:
	_init_mats()
	if is_instance_valid(star_motes):
		star_motes.restart()
		star_motes.emitting = true
	set_channel_state(0.0, 20.0)


func stop_and_fade() -> void:
	if is_instance_valid(star_motes):
		star_motes.emitting = false
	for m: MeshInstance3D in [range_ring, caster_halo]:
		if is_instance_valid(m):
			m.visible = false
	if is_instance_valid(channel_light):
		VFXSystem.update_effect_light(channel_light, 0.0)
