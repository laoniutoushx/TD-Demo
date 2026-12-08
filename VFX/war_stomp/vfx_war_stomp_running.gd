extends Node3D

static var _shared_rock_mesh: ArrayMesh = null

@onready var ground_mesh: MeshInstance3D = $StompGroundMesh
@onready var rock_debris: GPUParticles3D = $RockDebris
@onready var dust_cloud: GPUParticles3D = $DustCloud
@onready var golden_sparks: GPUParticles3D = $GoldenSparks
@onready var stomp_light: OmniLight3D = $StompLight

var _max_radius: float = 9.5
var _stomped: bool = false
var _ground_mat: ShaderMaterial = null


static func _get_jagged_rock_mesh() -> ArrayMesh:
	if _shared_rock_mesh != null:
		return _shared_rock_mesh
	# Faceted irregular angular 3D rock boulder (12-vertex deformed icosahedron, zero cube look!)
	var t := (1.0 + sqrt(5.0)) * 0.5
	var base_verts: Array[Vector3] = [
		Vector3(-1, t, 0), Vector3(1, t, 0), Vector3(-1, -t, 0), Vector3(1, -t, 0),
		Vector3(0, -1, t), Vector3(0, 1, t), Vector3(0, -1, -t), Vector3(0, 1, -t),
		Vector3(t, 0, -1), Vector3(t, 0, 1), Vector3(-t, 0, -1), Vector3(-t, 0, 1),
	]
	var rng := RandomNumberGenerator.new()
	rng.seed = 40499
	var verts: Array[Vector3] = []
	for v in base_verts:
		var n := v.normalized()
		var scale_v := Vector3(rng.randf_range(0.32, 0.54), rng.randf_range(0.24, 0.44), rng.randf_range(0.30, 0.52))
		verts.append(Vector3(n.x * scale_v.x, n.y * scale_v.y, n.z * scale_v.z))
	var faces: Array[Array] = [
		[0, 11, 5], [0, 5, 1], [0, 1, 7], [0, 7, 10], [0, 10, 11],
		[1, 5, 9], [5, 11, 4], [11, 10, 2], [10, 7, 6], [7, 1, 8],
		[3, 9, 4], [3, 4, 2], [3, 2, 6], [3, 6, 8], [3, 8, 9],
		[4, 9, 5], [2, 4, 11], [6, 2, 10], [8, 6, 7], [9, 8, 1],
	]
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for f in faces:
		var a := verts[f[0]]
		var b := verts[f[1]]
		var c := verts[f[2]]
		var fn := (b - a).cross(c - a).normalized()
		st.set_normal(fn); st.add_vertex(a)
		st.set_normal(fn); st.add_vertex(b)
		st.set_normal(fn); st.add_vertex(c)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = Color(0.26, 0.21, 0.16, 1.0)
	mat.roughness = 0.94
	mat.specular_mode = BaseMaterial3D.SPECULAR_SCHLICK_GGX
	_shared_rock_mesh = st.commit()
	_shared_rock_mesh.surface_set_material(0, mat)
	return _shared_rock_mesh


func _ready() -> void:
	_init_mat()


func _init_mat() -> void:
	if is_instance_valid(ground_mesh) and _ground_mat == null:
		var m: Material = ground_mesh.get_active_material(0)
		if m is ShaderMaterial:
			_ground_mat = m.duplicate() as ShaderMaterial
			ground_mesh.set_surface_override_material(0, _ground_mat)
	if is_instance_valid(rock_debris) and rock_debris.draw_pass_1 != _get_jagged_rock_mesh():
		rock_debris.draw_pass_1 = _get_jagged_rock_mesh()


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
			VFXSystem.update_effect_light(stomp_light, lerpf(0.8, 2.8, t))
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
			VFXSystem.update_effect_light(stomp_light, lerpf(8.5, 3.2, t))
	else:
		# Stage 4 (1.00 - 1.60s): Aftershock fades, cracks cool and vanish
		var t := clampf((elapsed - s3) / maxf(0.1, total - s3), 0.0, 1.0)
		if _ground_mat != null:
			_ground_mat.set_shader_parameter(&"stage_mode", 1.0)
			_ground_mat.set_shader_parameter(&"wave_progress", 1.0)
			_ground_mat.set_shader_parameter(&"crack_cool", lerpf(0.25, 1.0, t))
			_ground_mat.set_shader_parameter(&"opacity", clampf(0.90 * (1.0 - t), 0.0, 1.0))
		if is_instance_valid(stomp_light):
			VFXSystem.update_effect_light(stomp_light, lerpf(2.8, 0.0, t))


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
		VFXSystem.update_effect_light(stomp_light, 0.0)
