extends Node3D

const BEAM_SHADER := preload("res://VFX/starfall/vfx_starfall_beam.gdshader")
const FLARE_SHADER := preload("res://VFX/lightning_arc/vfx_lightning_flare.gdshader")

@onready var caster_moon: MeshInstance3D = $CasterMoonCircle
@onready var target_ring: MeshInstance3D = $TargetZoneRing
@onready var impact_shock: MeshInstance3D = $ImpactShockRing
@onready var sky_nebula: MeshInstance3D = $SkyNebulaVortex
@onready var stars_root: Node3D = $SkyStarsRoot
@onready var beams_root: Node3D = $MeteorBeamsRoot
@onready var stardust: GPUParticles3D = $StardustParticles
@onready var star_light: OmniLight3D = $StarLight

var _caster_local: Vector3 = Vector3(-8.0, 0.0, 0.0)
var _radius: float = 9.5
var _nebula_height: float = 13.5
var _meteor_specs: Array[Dictionary] = [] # [{start: Vector3, end: Vector3, launch_t: float, land_t: float, is_main: bool}]

var _caster_moon_mat: ShaderMaterial = null
var _target_ring_mat: ShaderMaterial = null
var _impact_shock_mat: ShaderMaterial = null
var _nebula_mat: ShaderMaterial = null
var _beam_mat: ShaderMaterial = null
var _star_mat: ShaderMaterial = null
var _star_nodes: Array[MeshInstance3D] = []
var _meteor_meshes: Array[MeshInstance3D] = []
var _guide_mesh: MeshInstance3D = null


func _ready() -> void:
	_init_all()


func _init_all() -> void:
	if is_instance_valid(caster_moon) and _caster_moon_mat == null:
		var m: Material = caster_moon.get_active_material(0)
		if m is ShaderMaterial:
			_caster_moon_mat = m.duplicate() as ShaderMaterial
			caster_moon.set_surface_override_material(0, _caster_moon_mat)
	if is_instance_valid(target_ring) and _target_ring_mat == null:
		var m: Material = target_ring.get_active_material(0)
		if m is ShaderMaterial:
			_target_ring_mat = m.duplicate() as ShaderMaterial
			target_ring.set_surface_override_material(0, _target_ring_mat)
	if is_instance_valid(impact_shock) and _impact_shock_mat == null:
		var m: Material = impact_shock.get_active_material(0)
		if m is ShaderMaterial:
			_impact_shock_mat = m.duplicate() as ShaderMaterial
			impact_shock.set_surface_override_material(0, _impact_shock_mat)
	if is_instance_valid(sky_nebula) and _nebula_mat == null:
		var m: Material = sky_nebula.get_active_material(0)
		if m is ShaderMaterial:
			_nebula_mat = m.duplicate() as ShaderMaterial
			sky_nebula.set_surface_override_material(0, _nebula_mat)
	if _beam_mat == null:
		_beam_mat = ShaderMaterial.new()
		_beam_mat.shader = BEAM_SHADER
	if _star_mat == null:
		_star_mat = ShaderMaterial.new()
		_star_mat.shader = FLARE_SHADER
		_star_mat.set_shader_parameter(&"core_color", Color(2.1, 2.3, 2.9, 1.0))
		_star_mat.set_shader_parameter(&"glow_color", Color(0.55, 0.65, 2.4, 1.0))
		_star_mat.set_shader_parameter(&"emission_energy", 1.35)


func configure(caster_world: Vector3, target_world: Vector3, radius: float = 9.5, meteor_targets_local: Array = []) -> void:
	_init_all()
	global_position = target_world
	_caster_local = caster_world - target_world
	_radius = maxf(4.0, radius)
	_build_meteors(meteor_targets_local)


func _build_meteors(targets_local: Array) -> void:
	_meteor_specs.clear()
	for n in _star_nodes:
		if is_instance_valid(n): n.queue_free()
	_star_nodes.clear()
	for n in _meteor_meshes:
		if is_instance_valid(n): n.queue_free()
	_meteor_meshes.clear()
	if is_instance_valid(_guide_mesh):
		_guide_mesh.queue_free()
		_guide_mesh = null

	var rng := RandomNumberGenerator.new()
	rng.seed = 774411

	# Build 7 meteor trajectories (index 0 is the massive primary center star!)
	var ends: Array[Vector3] = [Vector3.ZERO]
	for tp_raw in targets_local:
		if tp_raw is Vector3:
			var tp: Vector3 = tp_raw
			if ends.size() < 7 and tp.length() > 0.6:
				ends.append(Vector3(tp.x, 0.0, tp.z))
	while ends.size() < 7:
		var ang := (float(ends.size()) / 6.0) * TAU + rng.randf_range(-0.25, 0.25)
		var dist := rng.randf_range(_radius * 0.35, _radius * 0.85)
		ends.append(Vector3(cos(ang) * dist, 0.0, sin(ang) * dist))

	var quad := QuadMesh.new()
	quad.size = Vector2(1.4, 1.4)

	for i in range(ends.size()):
		var is_main := (i == 0)
		var end_p := ends[i]
		var start_p := Vector3(
			end_p.x * 0.45 + rng.randf_range(-2.2, 2.2),
			_nebula_height + rng.randf_range(-1.2, 1.2),
			end_p.z * 0.45 + rng.randf_range(-2.2, 2.2)
		)
		var launch_t := 1.60 if is_main else (1.52 + float(i) * 0.14)
		var land_t := launch_t + (0.44 if is_main else 0.40)
		_meteor_specs.append({
			"start": start_p,
			"end": end_p,
			"launch_t": launch_t,
			"land_t": land_t,
			"is_main": is_main,
		})

		# Glowing 4-point celestial star orb
		var star := MeshInstance3D.new()
		star.mesh = quad
		star.material_override = _star_mat
		star.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		star.position = start_p
		star.visible = false
		stars_root.add_child(star)
		_star_nodes.append(star)

		# Crossed ribbon comet tail mesh (built along local -Y from 0..tail_len)
		var beam := MeshInstance3D.new()
		beam.mesh = _make_beam_mesh(0.55 if is_main else 0.32, 7.5 if is_main else 5.2)
		beam.material_override = _beam_mat
		beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		beam.visible = false
		beams_root.add_child(beam)
		_meteor_meshes.append(beam)

	# Build Stage 2 constellation guiding lines mesh
	_guide_mesh = MeshInstance3D.new()
	_guide_mesh.mesh = _make_constellation_mesh()
	_guide_mesh.material_override = _beam_mat
	_guide_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_guide_mesh.visible = false
	beams_root.add_child(_guide_mesh)


func _make_beam_mesh(half_w: float, length: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for axis_i in range(2):
		var right := Vector3(half_w, 0.0, 0.0) if axis_i == 0 else Vector3(0.0, 0.0, half_w)
		var a := -right
		var b := right
		var c := right + Vector3(0.0, length, 0.0)
		var d := -right + Vector3(0.0, length, 0.0)
		st.set_uv(Vector2(0.0, 0.0)); st.add_vertex(a)
		st.set_uv(Vector2(1.0, 0.0)); st.add_vertex(b)
		st.set_uv(Vector2(1.0, 1.0)); st.add_vertex(c)
		st.set_uv(Vector2(0.0, 0.0)); st.add_vertex(a)
		st.set_uv(Vector2(1.0, 1.0)); st.add_vertex(c)
		st.set_uv(Vector2(0.0, 1.0)); st.add_vertex(d)
	return st.commit()


func _make_constellation_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	for i in range(_meteor_specs.size()):
		var p0: Vector3 = _meteor_specs[i]["start"]
		var p1: Vector3 = _meteor_specs[i]["end"] + Vector3(0.0, 0.25, 0.0)
		var dir := (p1 - p0).normalized()
		var side := dir.cross(Vector3.RIGHT)
		if side.length_squared() < 0.01:
			side = dir.cross(Vector3.FORWARD)
		side = side.normalized() * 0.06
		st.set_uv(Vector2(0.0, 0.1)); st.add_vertex(p0 - side)
		st.set_uv(Vector2(1.0, 0.1)); st.add_vertex(p0 + side)
		st.set_uv(Vector2(1.0, 0.9)); st.add_vertex(p1 + side)
		st.set_uv(Vector2(0.0, 0.1)); st.add_vertex(p0 - side)
		st.set_uv(Vector2(1.0, 0.9)); st.add_vertex(p1 + side)
		st.set_uv(Vector2(0.0, 0.9)); st.add_vertex(p1 - side)
	return st.commit()


func set_stage_state(elapsed: float) -> void:
	_init_all()
	var s1 := 0.90
	var s2 := 1.60
	var s3 := 2.90
	var total := 4.40

	# Caster Moon Magic Circle (bright in Stages 1-2, fades in Stage 3-4)
	if is_instance_valid(caster_moon):
		caster_moon.position = _caster_local + Vector3(0.0, 0.15, 0.0)
		caster_moon.scale = Vector3(5.2, 1.0, 5.2)
		caster_moon.visible = elapsed < 3.4
	if _caster_moon_mat != null:
		var cm_op := clampf(elapsed / 0.35, 0.0, 1.0) if elapsed < s2 else clampf(1.0 - (elapsed - s2) / 1.8, 0.0, 1.0)
		_caster_moon_mat.set_shader_parameter(&"mode", 0.0)
		_caster_moon_mat.set_shader_parameter(&"opacity", cm_op * 0.95)

	# Overhead Spiral Galaxy Nebula Vortex
	if is_instance_valid(sky_nebula):
		sky_nebula.position = Vector3(0.0, _nebula_height, 0.0)
		var neb_sc := lerpf(3.0, 13.5, clampf(elapsed / s1, 0.0, 1.0)) if elapsed < s3 else lerpf(13.5, 6.0, clampf((elapsed - s3) / (total - s3), 0.0, 1.0))
		sky_nebula.scale = Vector3(neb_sc, 1.0, neb_sc)
		sky_nebula.visible = elapsed < total
	if _nebula_mat != null:
		var neb_op := clampf(elapsed / 0.55, 0.0, 1.0) if elapsed < s3 else clampf(1.0 - (elapsed - s3) / (total - s3), 0.0, 1.0)
		_nebula_mat.set_shader_parameter(&"opacity", neb_op * 0.95)
		_nebula_mat.set_shader_parameter(&"intensity", 1.25 if (elapsed >= s2 and elapsed <= s3) else 0.95)

	# Stage 2 Target Zone Ring & Constellation Guide Lines
	var show_lock := elapsed >= s1 * 0.65 and elapsed <= s3 + 0.3
	if is_instance_valid(target_ring):
		target_ring.visible = show_lock
		var ts := _radius * 2.1
		target_ring.scale = Vector3(ts, 1.0, ts)
	if _target_ring_mat != null:
		var tr_op := clampf((elapsed - s1 * 0.65) / 0.35, 0.0, 1.0) if elapsed < s2 else clampf(1.0 - (elapsed - s2) / 1.4, 0.0, 1.0)
		_target_ring_mat.set_shader_parameter(&"mode", 1.0)
		_target_ring_mat.set_shader_parameter(&"opacity", tr_op * 0.85)
	if is_instance_valid(_guide_mesh):
		_guide_mesh.visible = elapsed >= s1 and elapsed < s2 + 0.15

	# Individual Star Orbs & Falling Meteor Comet Tails
	for i in range(_meteor_specs.size()):
		var spec: Dictionary = _meteor_specs[i]
		var s_pos: Vector3 = spec["start"]
		var e_pos: Vector3 = spec["end"]
		var launch_t: float = float(spec["launch_t"])
		var land_t: float = float(spec["land_t"])
		var is_main: bool = bool(spec["is_main"])
		var star := _star_nodes[i]
		var beam := _meteor_meshes[i]

		if elapsed < s1 * 0.85:
			star.visible = false
			beam.visible = false
		elif elapsed < launch_t:
			# Stage 2: Star orb crystallizes & hovers in sky
			var grow := clampf((elapsed - s1 * 0.85) / 0.45, 0.0, 1.0)
			star.visible = true
			star.position = s_pos
			star.scale = Vector3.ONE * lerpf(0.2, 2.2 if is_main else 1.35, grow)
			beam.visible = false
		elif elapsed <= land_t + 0.25:
			# Stage 3: Blazing meteor plunges down with luminous comet tail!
			var mt := clampf((elapsed - launch_t) / maxf(0.1, land_t - launch_t), 0.0, 1.0)
			var cur_p := s_pos.lerp(e_pos, mt * mt)
			star.visible = mt < 1.0
			star.position = cur_p
			star.scale = Vector3.ONE * (2.6 if is_main else 1.55)
			beam.visible = true
			beam.position = cur_p
			# Align local +Y of beam tail back toward start_pos
			var tail_dir := (s_pos - e_pos).normalized()
			var up_ref := Vector3.FORWARD if absf(tail_dir.dot(Vector3.FORWARD)) < 0.95 else Vector3.RIGHT
			var x_axis := up_ref.cross(tail_dir).normalized()
			var z_axis := x_axis.cross(tail_dir).normalized()
			beam.basis = Basis(x_axis, tail_dir, z_axis)
			var tail_scale := lerpf(0.5, 1.35, mt) * (1.0 if elapsed <= land_t else clampf(1.0 - (elapsed - land_t) / 0.25, 0.0, 1.0))
			beam.scale = Vector3(1.0, maxf(0.05, tail_scale), 1.0)
		else:
			star.visible = false
			beam.visible = false

	# Stage 3-4 Impact Shockwave & Lingering Celestial Star Scar on Ground
	var main_land_t := 2.04
	if is_instance_valid(impact_shock):
		impact_shock.visible = elapsed >= main_land_t - 0.15
		var imp_s := _radius * 2.15
		impact_shock.scale = Vector3(imp_s, 1.0, imp_s)
	if _impact_shock_mat != null and elapsed >= main_land_t - 0.15:
		var ip := clampf((elapsed - (main_land_t - 0.15)) / (total - main_land_t + 0.15), 0.0, 1.0)
		_impact_shock_mat.set_shader_parameter(&"mode", 2.0)
		_impact_shock_mat.set_shader_parameter(&"progress", ip)
		_impact_shock_mat.set_shader_parameter(&"opacity", clampf(1.0 - smoothstep(0.6, 1.0, ip), 0.0, 1.0))

	if _star_mat != null:
		_star_mat.set_shader_parameter(&"clock", elapsed)
		_star_mat.set_shader_parameter(&"intensity", 1.35)

	if is_instance_valid(stardust):
		stardust.emitting = elapsed < total - 0.6

	if is_instance_valid(star_light):
		if elapsed < s2:
			star_light.position = _caster_local + Vector3(0.0, 2.2, 0.0)
			VFXSystem.update_effect_light(star_light, 2.6)
		elif elapsed < s3:
			star_light.position = Vector3(0.0, 3.0, 0.0)
			VFXSystem.update_effect_light(star_light, 6.2)
		else:
			var ft := clampf((elapsed - s3) / maxf(0.1, total - s3), 0.0, 1.0)
			VFXSystem.update_effect_light(star_light, lerpf(4.2, 0.0, ft))


func seek_preview(elapsed: float) -> void:
	set_stage_state(elapsed)


func reset_effect() -> void:
	_init_all()
	if is_instance_valid(stardust):
		stardust.restart()
		stardust.emitting = true
	set_stage_state(0.0)


func stop_and_fade() -> void:
	if is_instance_valid(stardust):
		stardust.emitting = false
	for m: MeshInstance3D in [caster_moon, target_ring, impact_shock, sky_nebula]:
		if is_instance_valid(m):
			m.visible = false
	for s in _star_nodes:
		if is_instance_valid(s): s.visible = false
	for b in _meteor_meshes:
		if is_instance_valid(b): b.visible = false
	if is_instance_valid(_guide_mesh):
		_guide_mesh.visible = false
	if is_instance_valid(star_light):
		VFXSystem.update_effect_light(star_light, 0.0)
