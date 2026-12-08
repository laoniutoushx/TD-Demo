class_name IceStormAreaVFX extends Node3D

@onready var blizzard_snow: GPUParticles3D = $BlizzardSnow
@onready var ground_mist: GPUParticles3D = $GroundColdMist
@onready var wind_dust: GPUParticles3D = $WindIceDust

var _fading: bool = false

func set_storm_radius(radius: float) -> void:
	var r := maxf(radius, 2.5)
	if is_instance_valid(blizzard_snow) and blizzard_snow.process_material is ParticleProcessMaterial:
		var mat := blizzard_snow.process_material as ParticleProcessMaterial
		mat.emission_box_extents = Vector3(r, 1.5, r)
	if is_instance_valid(ground_mist) and ground_mist.process_material is ParticleProcessMaterial:
		var mat := ground_mist.process_material as ParticleProcessMaterial
		mat.emission_box_extents = Vector3(r * 0.95, 0.25, r * 0.95)
	if is_instance_valid(wind_dust) and wind_dust.process_material is ParticleProcessMaterial:
		var mat := wind_dust.process_material as ParticleProcessMaterial
		mat.emission_box_extents = Vector3(r, 3.5, r)

func reset_effect() -> void:
	_fading = false
	for p in [blizzard_snow, ground_mist, wind_dust]:
		if is_instance_valid(p):
			p.restart()
			p.emitting = true

func stop_and_fade() -> void:
	if _fading:
		return
	_fading = true
	for p in [blizzard_snow, ground_mist, wind_dust]:
		if is_instance_valid(p):
			p.emitting = false
	if is_inside_tree():
		var vfx_system := SystemUtil.vfx_system
		var generation := vfx_system.vfx_generation(self) if is_instance_valid(vfx_system) else -1
		var timer := get_tree().create_timer(2.4)
		await timer.timeout
		if is_inside_tree() and (generation < 0 or (is_instance_valid(vfx_system) and vfx_system.vfx_generation(self) == generation)):
			queue_free()
