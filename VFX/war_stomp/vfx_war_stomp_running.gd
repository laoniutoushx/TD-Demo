extends Node3D

@onready var ground_mesh: MeshInstance3D = $StompGroundMesh
@onready var rock_debris: GPUParticles3D = $RockDebris
@onready var dust_cloud: GPUParticles3D = $DustCloud
@onready var golden_sparks: GPUParticles3D = $GoldenSparks
@onready var stomp_light: OmniLight3D = $StompLight

var _max_radius: float = 9.5
var _stomped: bool = false
var _ground_mat: ShaderMaterial = null


func _ready() -> void:
	_init_mat()


func _init_mat() -> void:
	if is_instance_valid(ground_mesh) and _ground_mat == null:
		var m: Material = ground_mesh.get_active_material(0)
		if m is ShaderMaterial:
			_ground_mat = m.duplicate() as ShaderMaterial
			ground_mesh.set_surface_override_material(0, _ground_mat)


func configure(max_radius: float = 9.5) -> void:
	_init_mat()
	_max_radius = maxf(3.0, max_radius)


func set_stage_state(elapsed: float) -> void:
	_init_mat()
	var s1 := 0.35
	var s2 := 0.55
	var s3 := 1.00
	var total := 1.60

	if elapsed < s1:
		# Stage 1 (0.0 - 0.35s): Gathering golden energy swirl beneath hooves
		var t := clampf(elapsed / s1, 0.0, 1.0)
		if is_instance_valid(ground_mesh):
			ground_mesh.visible = true
			var gs := lerpf(4.2, 3.0, t)
			ground_mesh.scale = Vector3(gs, 1.0, gs)
		if _ground_mat != null:
			_ground_mat.set_shader_parameter(&"stage_mode", 0.0)
			_ground_mat.set_shader_parameter(&"wave_progress", t)
			_ground_mat.set_shader_parameter(&"crack_cool", 0.0)
			_ground_mat.set_shader_parameter(&"opacity", clampf(t * 1.8, 0.25, 0.92))
		if is_instance_valid(stomp_light):
			stomp_light.light_energy = lerpf(0.8, 2.8, t)
		return

	if not _stomped:
		_stomped = true
		for p: GPUParticles3D in [rock_debris, dust_cloud, golden_sparks]:
			if is_instance_valid(p):
				p.restart()
				p.emitting = true

	var full_s := _max_radius * 2.15
	if is_instance_valid(ground_mesh):
		ground_mesh.visible = true
		ground_mesh.scale = Vector3(full_s, 1.0, full_s)

	if elapsed < s3:
		# Stage 2 (0.35 - 0.55s) & Stage 3 (0.55 - 1.00s): Heavy stomp shockwave + molten earth fissures
		var t := clampf((elapsed - s1) / (s3 - s1), 0.0, 1.0)
		if _ground_mat != null:
			_ground_mat.set_shader_parameter(&"stage_mode", 1.0)
			_ground_mat.set_shader_parameter(&"wave_progress", t)
			_ground_mat.set_shader_parameter(&"crack_cool", clampf((elapsed - s2) / (s3 - s2) * 0.25, 0.0, 0.25))
			_ground_mat.set_shader_parameter(&"opacity", 0.96)
		if is_instance_valid(stomp_light):
			stomp_light.light_energy = lerpf(8.5, 3.2, t)
	else:
		# Stage 4 (1.00 - 1.60s): Aftershock fades, cracks cool and vanish
		var t := clampf((elapsed - s3) / maxf(0.1, total - s3), 0.0, 1.0)
		if _ground_mat != null:
			_ground_mat.set_shader_parameter(&"stage_mode", 1.0)
			_ground_mat.set_shader_parameter(&"wave_progress", 1.0)
			_ground_mat.set_shader_parameter(&"crack_cool", lerpf(0.25, 1.0, t))
			_ground_mat.set_shader_parameter(&"opacity", clampf(0.90 * (1.0 - t), 0.0, 1.0))
		if is_instance_valid(stomp_light):
			stomp_light.light_energy = lerpf(2.8, 0.0, t)


func seek_preview(elapsed: float) -> void:
	_stomped = false
	set_stage_state(elapsed)


func reset_effect() -> void:
	_init_mat()
	_stomped = false
	for p: GPUParticles3D in [rock_debris, dust_cloud, golden_sparks]:
		if is_instance_valid(p):
			p.emitting = false
	set_stage_state(0.0)


func stop_and_fade() -> void:
	for p: GPUParticles3D in [rock_debris, dust_cloud, golden_sparks]:
		if is_instance_valid(p):
			p.emitting = false
	if is_instance_valid(ground_mesh):
		ground_mesh.visible = false
	if is_instance_valid(stomp_light):
		stomp_light.light_energy = 0.0
