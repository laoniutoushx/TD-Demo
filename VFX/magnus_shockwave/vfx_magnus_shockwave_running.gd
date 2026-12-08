extends Node3D

const CRESCENT_SHADER := preload("res://VFX/magnus_shockwave/vfx_magnus_crescent.gdshader")

static var _shared_crescent_mesh: ArrayMesh = null

@onready var charge_core: MeshInstance3D = $ChargeCoreFlare
@onready var crescent_node: MeshInstance3D = $CrescentWave
@onready var ground_trail: MeshInstance3D = $GroundTrailMesh
@onready var wave_sparks: GPUParticles3D = $WaveSparks
@onready var wave_dust: GPUParticles3D = $WaveDust
@onready var wave_light: OmniLight3D = $WaveLight

var _max_distance: float = 18.0
var _wave_width: float = 3.8
var _core_mat: ShaderMaterial = null
var _crescent_mat: ShaderMaterial = null
var _trail_mat: ShaderMaterial = null


static func _get_crescent_mesh() -> ArrayMesh:
	if _shared_crescent_mesh != null:
		return _shared_crescent_mesh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var segs := 24
	var rows := 6
	# Build a dramatic 3D forward-curved horizontal crescent tusk blade + vertical crest fin!
	for r in range(rows):
		var v0 := float(r) / float(rows)
		var v1 := float(r + 1) / float(rows)
		for i in range(segs):
			var u0 := float(i) / float(segs)
			var u1 := float(i + 1) / float(segs)
			var p00 := _crescent_pt(u0, v0)
			var p10 := _crescent_pt(u1, v0)
			var p11 := _crescent_pt(u1, v1)
			var p01 := _crescent_pt(u0, v1)
			st.set_uv(Vector2(u0, v0)); st.add_vertex(p00)
			st.set_uv(Vector2(u1, v0)); st.add_vertex(p10)
			st.set_uv(Vector2(u1, v1)); st.add_vertex(p11)
			st.set_uv(Vector2(u0, v0)); st.add_vertex(p00)
			st.set_uv(Vector2(u1, v1)); st.add_vertex(p11)
			st.set_uv(Vector2(u0, v1)); st.add_vertex(p01)
	# Vertical central energy fin curving up from ground
	var f_segs := 14
	for i in range(f_segs):
		var u0 := float(i) / float(f_segs)
		var u1 := float(i + 1) / float(f_segs)
		var h0 := sin(u0 * PI) * 2.15 + 0.18
		var h1 := sin(u1 * PI) * 2.15 + 0.18
		var z_front0 := (1.0 - pow(u0 * 2.0 - 1.0, 2.0)) * 2.15
		var z_front1 := (1.0 - pow(u1 * 2.0 - 1.0, 2.0)) * 2.15
		var x0 := (u0 - 0.5) * 5.6
		var x1 := (u1 - 0.5) * 5.6
		var a := Vector3(x0, h0, z_front0)
		var b := Vector3(x1, h1, z_front1)
		var c := Vector3(x1, 0.14, z_front1 - 3.2)
		var d := Vector3(x0, 0.14, z_front0 - 3.2)
		st.set_uv(Vector2(u0, 0.0)); st.add_vertex(a)
		st.set_uv(Vector2(u1, 0.0)); st.add_vertex(b)
		st.set_uv(Vector2(u1, 1.0)); st.add_vertex(c)
		st.set_uv(Vector2(u0, 0.0)); st.add_vertex(a)
		st.set_uv(Vector2(u1, 1.0)); st.add_vertex(c)
		st.set_uv(Vector2(u0, 1.0)); st.add_vertex(d)
	# Twin swept-back aerodynamic flank cyclone ribbons (侧翼气旋与卷尘)
	for side_sign in [-1.0, 1.0]:
		var s_segs := 10
		for i in range(s_segs):
			var v0 := float(i) / float(s_segs)
			var v1 := float(i + 1) / float(s_segs)
			var x0: float = side_sign * lerpf(2.9, 1.85, v0)
			var x1: float = side_sign * lerpf(2.9, 1.85, v1)
			var z0 := lerpf(0.2, -5.8, v0)
			var z1 := lerpf(0.2, -5.8, v1)
			var h0 := lerpf(0.25, 1.55, sin(v0 * PI))
			var h1 := lerpf(0.25, 1.55, sin(v1 * PI))
			var p00 := Vector3(x0, 0.16, z0)
			var p10 := Vector3(x1, 0.16, z1)
			var p11 := Vector3(x1 * 0.92, h1, z1)
			var p01 := Vector3(x0 * 0.92, h0, z0)
			st.set_uv(Vector2(0.18, v0)); st.add_vertex(p00)
			st.set_uv(Vector2(0.18, v1)); st.add_vertex(p10)
			st.set_uv(Vector2(0.82, v1)); st.add_vertex(p11)
			st.set_uv(Vector2(0.18, v0)); st.add_vertex(p00)
			st.set_uv(Vector2(0.82, v1)); st.add_vertex(p11)
			st.set_uv(Vector2(0.82, v0)); st.add_vertex(p01)
	_shared_crescent_mesh = st.commit()
	return _shared_crescent_mesh


static func _crescent_pt(u: float, v: float) -> Vector3:
	# u in 0..1 across width, v in 0..1 from leading sharp arc back to trailing tail
	var s := u * 2.0 - 1.0 # -1..1
	var half_w := 3.2 * lerpf(1.0, 0.68, v)
	var x := s * half_w
	var bow := (1.0 - s * s) * 2.25
	var z := bow - v * 4.4
	var y := 0.28 + (1.0 - s * s) * 1.15 * (1.0 - v * 0.65)
	return Vector3(x, y, z)


func _ready() -> void:
	_init_all()


func _init_all() -> void:
	if is_instance_valid(charge_core) and _core_mat == null:
		var m: Material = charge_core.get_active_material(0)
		if m is ShaderMaterial:
			_core_mat = m.duplicate() as ShaderMaterial
			charge_core.set_surface_override_material(0, _core_mat)
	if is_instance_valid(crescent_node) and _crescent_mat == null:
		_crescent_mat = ShaderMaterial.new()
		_crescent_mat.shader = CRESCENT_SHADER
		crescent_node.mesh = _get_crescent_mesh()
		crescent_node.material_override = _crescent_mat
	if is_instance_valid(ground_trail) and _trail_mat == null:
		var m: Material = ground_trail.get_active_material(0)
		if m is ShaderMaterial:
			_trail_mat = m.duplicate() as ShaderMaterial
			ground_trail.set_surface_override_material(0, _trail_mat)


func configure(origin_world: Vector3, dir_xz: Vector3, max_dist: float = 18.0, width: float = 3.8) -> void:
	_init_all()
	global_position = origin_world
	var fwd := Vector3(dir_xz.x, 0.0, dir_xz.z)
	if fwd.length_squared() < 0.0001:
		fwd = Vector3.FORWARD
	else:
		fwd = fwd.normalized()
	# Orient local +Z along travel direction
	var yaw := atan2(fwd.x, fwd.z)
	rotation = Vector3(0.0, yaw, 0.0)
	_max_distance = maxf(6.0, max_dist)
	_wave_width = maxf(2.0, width)
	if is_instance_valid(ground_trail):
		var gw := _wave_width * 1.25
		ground_trail.scale = Vector3(gw, 1.0, _max_distance)
		ground_trail.position = Vector3(0.0, 0.16, _max_distance * 0.5)
		if _trail_mat != null:
			_trail_mat.set_shader_parameter(&"trail_aspect", _max_distance / maxf(1.0, gw))


func set_stage_state(elapsed: float) -> void:
	_init_all()
	var s1 := 0.35
	var s2 := 0.60
	var s3 := 1.30
	var total := 1.80

	if elapsed < s1:
		# Stage 1 (0.0 - 0.35s): Compressed swirling blue-violet core in front of caster
		var t := clampf(elapsed / s1, 0.0, 1.0)
		if is_instance_valid(charge_core):
			charge_core.visible = true
			charge_core.position = Vector3(0.0, 1.25, 1.4)
			charge_core.scale = Vector3.ONE * lerpf(0.65, 2.25, t)
		if _core_mat != null:
			_core_mat.set_shader_parameter(&"intensity", lerpf(0.55, 1.45, t))
			_core_mat.set_shader_parameter(&"clock", elapsed)
		if is_instance_valid(crescent_node):
			crescent_node.visible = false
		if is_instance_valid(ground_trail):
			ground_trail.visible = true
		if _trail_mat != null:
			_trail_mat.set_shader_parameter(&"head_z", t * 0.16)
			_trail_mat.set_shader_parameter(&"fade_out", 0.0)
			_trail_mat.set_shader_parameter(&"opacity", 0.55 * t)
		if is_instance_valid(wave_sparks):
			wave_sparks.emitting = false
		if is_instance_valid(wave_dust):
			wave_dust.emitting = true
			wave_dust.position = Vector3(0.0, 0.35, 1.5)
		if is_instance_valid(wave_light):
			wave_light.position = Vector3(0.0, 1.6, 1.4)
			VFXSystem.update_effect_light(wave_light, lerpf(1.5, 3.8, t))
		return

	if is_instance_valid(charge_core):
		charge_core.visible = false
	if is_instance_valid(ground_trail):
		ground_trail.visible = true

	if elapsed < s3:
		# Stage 2 (0.35 - 0.60s) & Stage 3 (0.60 - 1.30s): Crescent wavefront surges forward carving ground trail
		var travel_t := clampf((elapsed - s1) / (s3 - s1), 0.0, 1.0)
		var z_pos := lerpf(1.6, _max_distance, travel_t)
		var launch_t := clampf((elapsed - s1) / (s2 - s1), 0.0, 1.0)
		if is_instance_valid(crescent_node):
			crescent_node.visible = true
			crescent_node.position = Vector3(0.0, 0.0, z_pos)
			var w_sc := lerpf(0.55, _wave_width / 3.4, launch_t)
			var h_sc := lerpf(0.65, 1.25, launch_t)
			crescent_node.scale = Vector3(w_sc, h_sc, lerpf(0.75, 1.25, launch_t))
		if _crescent_mat != null:
			_crescent_mat.set_shader_parameter(&"opacity", 0.96)
		if _trail_mat != null:
			_trail_mat.set_shader_parameter(&"head_z", clampf(z_pos / _max_distance, 0.0, 1.0))
			_trail_mat.set_shader_parameter(&"fade_out", 0.0)
			_trail_mat.set_shader_parameter(&"opacity", 0.92)
		if is_instance_valid(wave_sparks):
			wave_sparks.position = Vector3(0.0, 0.65, z_pos)
			wave_sparks.emitting = true
		if is_instance_valid(wave_dust):
			wave_dust.position = Vector3(0.0, 0.35, z_pos - 0.6)
			wave_dust.emitting = true
		if is_instance_valid(wave_light):
			wave_light.position = Vector3(0.0, 1.8, z_pos)
			VFXSystem.update_effect_light(wave_light, 4.6)
	else:
		# Stage 4 (1.30 - 1.80s): Wavefront dissolves, glowing violet-blue ground crack scar fades
		var t := clampf((elapsed - s3) / maxf(0.1, total - s3), 0.0, 1.0)
		if is_instance_valid(crescent_node):
			crescent_node.visible = t < 0.45
			crescent_node.position = Vector3(0.0, 0.0, _max_distance + t * 2.0)
		if _crescent_mat != null:
			_crescent_mat.set_shader_parameter(&"opacity", clampf(1.0 - t * 2.4, 0.0, 1.0))
		if _trail_mat != null:
			_trail_mat.set_shader_parameter(&"head_z", 1.0)
			_trail_mat.set_shader_parameter(&"fade_out", t * 0.85)
			_trail_mat.set_shader_parameter(&"opacity", clampf(0.92 * (1.0 - t * 0.85), 0.0, 1.0))
		if is_instance_valid(wave_sparks):
			wave_sparks.emitting = false
		if is_instance_valid(wave_dust):
			wave_dust.emitting = false
		if is_instance_valid(wave_light):
			VFXSystem.update_effect_light(wave_light, lerpf(3.2, 0.0, t))


func seek_preview(elapsed: float) -> void:
	set_stage_state(elapsed)


func reset_effect() -> void:
	_init_all()
	set_stage_state(0.0)


func stop_and_fade() -> void:
	for p: GPUParticles3D in [wave_sparks, wave_dust]:
		if is_instance_valid(p):
			p.emitting = false
	for m: MeshInstance3D in [charge_core, crescent_node, ground_trail]:
		if is_instance_valid(m):
			m.visible = false
	if is_instance_valid(wave_light):
		VFXSystem.update_effect_light(wave_light, 0.0)
