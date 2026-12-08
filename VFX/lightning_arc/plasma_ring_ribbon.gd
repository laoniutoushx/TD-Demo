class_name PlasmaRingRibbon
extends Node3D

const ARC_SHADER := preload("res://VFX/lightning_arc/vfx_lightning_nextgen.gdshader")

var _mesh_node: MeshInstance3D
var _mesh: ArrayMesh
static var _mat: ShaderMaterial
var _rng := RandomNumberGenerator.new()
var _seed_base: int = 1337
var _last_tick: int = -1

var _verts := PackedVector3Array()
var _normals := PackedVector3Array()
var _uvs := PackedVector2Array()
var _uv2s := PackedVector2Array()
var _colors := PackedColorArray()
var _indices := PackedInt32Array()


func _ready() -> void:
	_ensure_nodes()


func _ensure_nodes() -> void:
	if _mesh == null:
		_mesh = ArrayMesh.new()
	if _mat == null:
		_mat = ShaderMaterial.new()
		_mat.shader = ARC_SHADER
	if _mesh_node == null:
		_mesh_node = get_node_or_null("ArcMesh") as MeshInstance3D
		if _mesh_node == null:
			_mesh_node = MeshInstance3D.new()
			_mesh_node.name = "ArcMesh"
			add_child(_mesh_node)
		_mesh_node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_mesh_node.mesh = _mesh
		_mesh_node.material_override = _mat
		_mesh_node.set_instance_shader_parameter(&"core_color", Color(3.6, 5.2, 7.8, 1.0))
		_mesh_node.set_instance_shader_parameter(&"glow_color", Color(0.32, 0.72, 3.8, 1.0))
		_mesh_node.set_instance_shader_parameter(&"emission_energy", 3.4)
		_mesh_node.set_instance_shader_parameter(&"bolt_width", 0.36)
		_mesh_node.set_instance_shader_parameter(&"leader_progress", 1.3)
		_mesh_node.set_instance_shader_parameter(&"uv_scroll_speed", 9.0)


func reset_seed() -> void:
	_seed_base = (_seed_base * 1664525 + 1013904223) & 0x7fffffff
	if _seed_base == 0:
		_seed_base = 17
	_last_tick = -1


func update_state(
	phase_mode: int,
	radius: float,
	phase_t: float,
	clock: float,
	force_rebuild: bool = false
) -> void:
	_ensure_nodes()
	var tick := int(floor(clock * 24.0))
	var should_rebuild := force_rebuild or tick != _last_tick
	_last_tick = tick

	# Palette matching S:/kiss-image-1795360905387.png (Calibrated for Forward+ ACES Bloom: razor-sharp, zero white-blob blowout)
	var base_width := 0.14
	var energy := 1.35
	var intensity := 1.0
	var core_c := Color(1.9, 2.5, 3.4, 1.0)
	var glow_c := Color(0.24, 0.62, 2.45, 1.0)

	match phase_mode:
		0: # Charge: crisp converging body/ground arcs
			base_width = lerpf(0.08, 0.13, phase_t)
			energy = lerpf(1.05, 1.45, phase_t)
			intensity = clampf(0.45 + phase_t * 0.65, 0.0, 1.1)
		1: # Expand: thin -> thick surging blue-white-violet jagged ring
			base_width = lerpf(0.11, 0.22, phase_t)
			energy = lerpf(1.25, 1.65, phase_t)
			intensity = lerpf(0.85, 1.15, phase_t)
			glow_c = Color(0.24, 0.62, 2.55, 1.0).lerp(Color(0.46, 0.36, 2.65, 1.0), phase_t * 0.6)
		2: # Apex Peak: thickest crisp braided arcs + dense violet-blue forks
			base_width = 0.28
			energy = 1.95
			intensity = 1.25
			core_c = Color(2.2, 2.8, 3.8, 1.0)
			glow_c = Color(0.50, 0.34, 2.85, 1.0)
		3: # Contract & Fragment: shifts strongly toward electric violet and fades cleanly
			base_width = lerpf(0.22, 0.09, phase_t)
			energy = lerpf(1.65, 0.85, phase_t)
			intensity = clampf(1.05 * (1.0 - smoothstep(0.48, 1.0, phase_t)), 0.0, 1.1)
			core_c = Color(1.6, 2.1, 3.2, 1.0).lerp(Color(1.2, 0.75, 2.8, 1.0), phase_t)
			glow_c = Color(0.52, 0.30, 2.6, 1.0).lerp(Color(0.72, 0.22, 2.4, 1.0), phase_t)

	_mesh_node.set_instance_shader_parameter(&"core_color", core_c)
	_mesh_node.set_instance_shader_parameter(&"glow_color", glow_c)
	_mesh_node.set_instance_shader_parameter(&"emission_energy", energy)
	_mesh_node.set_instance_shader_parameter(&"bolt_width", base_width)
	_mesh_node.set_instance_shader_parameter(&"intensity", intensity)
	_mesh_node.set_instance_shader_parameter(&"clock", clock)
	_mesh_node.set_instance_shader_parameter(&"arc_length", maxf(6.0, radius * TAU))

	if should_rebuild:
		_rebuild_geometry(phase_mode, radius, phase_t, tick)


func _rebuild_geometry(phase_mode: int, radius: float, phase_t: float, tick: int) -> void:
	_verts.clear()
	_normals.clear()
	_uvs.clear()
	_uv2s.clear()
	_colors.clear()
	_indices.clear()

	_rng.seed = hash(_seed_base + tick * 7919)

	if phase_mode == 0:
		_emit_charge_arcs(phase_t)
	else:
		_emit_ring_arcs(phase_mode, radius, phase_t)

	if _verts.is_empty():
		_mesh.clear_surfaces()
		return

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _verts
	arrays[Mesh.ARRAY_NORMAL] = _normals
	arrays[Mesh.ARRAY_TEX_UV] = _uvs
	arrays[Mesh.ARRAY_TEX_UV2] = _uv2s
	arrays[Mesh.ARRAY_COLOR] = _colors
	arrays[Mesh.ARRAY_INDEX] = _indices
	_mesh.clear_surfaces()
	_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)


func _emit_charge_arcs(phase_t: float) -> void:
	# 1. Ground converging arcs drawn into caster feet along rune circle
	var ground_count := 6
	var outer_r := lerpf(3.4, 2.2, phase_t)
	for i in range(ground_count):
		var ang := (float(i) / float(ground_count)) * TAU + _rng.randf_range(-0.35, 0.35)
		var p_start := Vector3(cos(ang) * outer_r, 0.14, sin(ang) * outer_r)
		var p_end := Vector3(cos(ang) * 0.35, lerpf(0.4, 1.35, phase_t), sin(ang) * 0.35)
		var pts := _make_jagged_strand(p_start, p_end, 7, 0.24)
		_append_ribbon(pts, 0.72, Color(0.85, 0.92, 1.0, 0.92), true)

	# 2. Body-wrapping energy gathering arcs around caster torso core
	for j in range(3):
		var a0 := _rng.randf() * TAU
		var a1 := a0 + _rng.randf_range(1.4, 2.6)
		var y0 := _rng.randf_range(0.35, 1.1)
		var y1 := _rng.randf_range(1.2, 2.1)
		var pts: Array[Vector3] = []
		var segs := 8
		for s in range(segs + 1):
			var st := float(s) / float(segs)
			var a := lerpf(a0, a1, st)
			var rr := lerpf(0.95, 0.45, phase_t) + _rng.randf_range(-0.14, 0.14)
			var yy := lerpf(y0, y1, st) + _rng.randf_range(-0.12, 0.12)
			pts.append(Vector3(cos(a) * rr, yy, sin(a) * rr))
		_append_ribbon(pts, 0.65, Color(0.75, 0.85, 1.0, 0.95), true)


func _emit_ring_arcs(phase_mode: int, radius: float, phase_t: float) -> void:
	var segs := clampi(int(round(radius * 5.2)), 44, 96)
	var jitter_r := lerpf(0.22, 0.58, clampf(radius / 13.0, 0.0, 1.0))
	var jitter_y := lerpf(0.14, 0.44, clampf(radius / 13.0, 0.0, 1.0))
	var base_y := 0.52
	if phase_mode == 2:
		jitter_r *= 1.35
		jitter_y *= 1.35

	# In Stage 4 (Contract & Dissolve), break ring into separated glowing arc fragments
	var fragment_cut := 0.0
	if phase_mode == 3:
		fragment_cut = smoothstep(0.18, 0.92, phase_t)

	# Primary braided circular lightning ring (Ice-White / Royal Blue)
	var ring_a := _build_ring_points(radius, base_y, segs, jitter_r, jitter_y)
	_append_ring_with_gaps(ring_a, 1.0, Color(1.0, 1.0, 1.0, 1.0), fragment_cut, 0.0)

	# Secondary weaving violet-blue outer corona ring
	var ring_b := _build_ring_points(radius + 0.12, base_y + 0.18, maxi(32, segs - 12), jitter_r * 1.25, jitter_y * 1.25)
	_append_ring_with_gaps(ring_b, 0.62, Color(0.88, 0.55, 1.0, 0.92), clampf(fragment_cut * 1.15, 0.0, 0.95), 2.3)

	# Outward & tangential jagged branching forks (signature look of Stage 2 & Stage 3!)
	var fork_count := 8
	if phase_mode == 2:
		fork_count = 16
	elif phase_mode == 3:
		fork_count = int(round(lerpf(10.0, 3.0, phase_t)))

	for f in range(fork_count):
		var anchor_idx := _rng.randi_range(0, ring_a.size() - 2)
		var origin := ring_a[anchor_idx]
		var radial := Vector3(origin.x, 0.0, origin.z).normalized()
		var tangent := Vector3(-radial.z, 0.0, radial.x) * (1.0 if (f % 2 == 0) else -1.0)
		var out_sign := 1.0 if (f % 3 != 0) else -0.65 # mostly outward forks, some trailing inward
		var fork_dir := (radial * out_sign * _rng.randf_range(0.65, 1.15) + tangent * _rng.randf_range(0.35, 0.95) + Vector3(0.0, _rng.randf_range(-0.18, 0.45), 0.0)).normalized()
		var fork_len := _rng.randf_range(1.1, 2.8) * (1.25 if phase_mode == 2 else 0.9)
		var fork_end := origin + fork_dir * fork_len
		fork_end.y = maxf(0.12, fork_end.y)
		var fork_pts := _make_jagged_strand(origin, fork_end, 6, 0.28)
		var fork_tint := Color(0.82, 0.62, 1.0, 0.95) if (f % 2 == 0) else Color(0.75, 0.92, 1.0, 0.95)
		_append_ribbon(fork_pts, 0.48 if phase_mode == 2 else 0.38, fork_tint, true)

		# Level-2 micro twig on apex peak
		if phase_mode == 2 and fork_pts.size() >= 4 and _rng.randf() < 0.65:
			var twig_origin := fork_pts[2]
			var twig_dir := (fork_dir + tangent * _rng.randf_range(-0.9, 0.9) + Vector3(0.0, _rng.randf_range(-0.2, 0.35), 0.0)).normalized()
			var twig_end := twig_origin + twig_dir * (fork_len * 0.48)
			twig_end.y = maxf(0.10, twig_end.y)
			var twig_pts := _make_jagged_strand(twig_origin, twig_end, 4, 0.16)
			_append_ribbon(twig_pts, 0.26, Color(0.92, 0.58, 1.0, 0.85), true)


func _build_ring_points(radius: float, base_y: float, segs: int, jit_r: float, jit_y: float) -> Array[Vector3]:
	var pts: Array[Vector3] = []
	pts.resize(segs + 1)
	var ph0 := _rng.randf() * TAU
	var ph1 := _rng.randf() * TAU
	for i in range(segs):
		var t := float(i) / float(segs)
		var ang := t * TAU
		var dr := (sin(ang * 5.0 + ph0) * 0.42 + cos(ang * 13.0 + ph1) * 0.28 + _rng.randf_range(-0.55, 0.55)) * jit_r
		var dy := (sin(ang * 7.0 + ph1) * 0.35 + _rng.randf_range(-0.5, 0.5)) * jit_y
		var r := maxf(0.25, radius + dr)
		pts[i] = Vector3(cos(ang) * r, maxf(0.14, base_y + dy), sin(ang) * r)
	pts[segs] = pts[0]
	return pts


func _append_ring_with_gaps(pts: Array[Vector3], width_scale: float, tint: Color, fragment_cut: float, phase_off: float) -> void:
	if fragment_cut <= 0.02:
		_append_ribbon(pts, width_scale, tint, false)
		return
	var seg_pts: Array[Vector3] = []
	var n := pts.size() - 1
	for i in range(n + 1):
		var ang := (float(i) / float(n)) * TAU
		var wave := 0.5 + 0.5 * sin(ang * 5.0 + phase_off) * cos(ang * 3.0 - phase_off * 0.7)
		if wave >= fragment_cut:
			seg_pts.append(pts[i])
		else:
			if seg_pts.size() >= 2:
				_append_ribbon(seg_pts, width_scale, tint, true)
			seg_pts.clear()
	if seg_pts.size() >= 2:
		_append_ribbon(seg_pts, width_scale, tint, true)


func _make_jagged_strand(start_p: Vector3, end_p: Vector3, segs: int, amp: float) -> Array[Vector3]:
	var pts: Array[Vector3] = []
	pts.resize(segs + 1)
	var delta := end_p - start_p
	var dist := maxf(0.01, delta.length())
	var fwd := delta / dist
	var ref_up := Vector3.UP if absf(fwd.dot(Vector3.UP)) < 0.95 else Vector3.RIGHT
	var right := fwd.cross(ref_up).normalized()
	var up := right.cross(fwd).normalized()
	for i in range(segs + 1):
		var t := float(i) / float(segs)
		var p := start_p.lerp(end_p, t)
		if i > 0 and i < segs:
			var env := sin(t * PI)
			p += right * _rng.randf_range(-amp, amp) * env + up * _rng.randf_range(-amp * 0.6, amp * 0.6) * env
		pts[i] = p
	return pts


func _append_ribbon(pts: Array[Vector3], width_scale: float, tint: Color, taper_ends: bool) -> void:
	var count := pts.size()
	if count < 2:
		return
	var base_idx := _verts.size()
	for i in range(count):
		var p := pts[i]
		var prev_p := pts[maxi(i - 1, 0)]
		var next_p := pts[mini(i + 1, count - 1)]
		var tangent := (next_p - prev_p)
		if tangent.length_squared() < 1e-6:
			tangent = Vector3.FORWARD
		else:
			tangent = tangent.normalized()
		var t := float(i) / float(count - 1)
		var w := width_scale
		var a := tint.a
		if taper_ends:
			var tip_env := sin(t * PI)
			w *= lerpf(0.22, 1.0, pow(tip_env, 0.55))
			a *= clampf(tip_env * 2.2, 0.0, 1.0)
		var c := Color(tint.r, tint.g, tint.b, a)

		_verts.append(p)
		_normals.append(tangent)
		_uvs.append(Vector2(t, 0.0))
		_uv2s.append(Vector2(-1.0, w))
		_colors.append(c)

		_verts.append(p)
		_normals.append(tangent)
		_uvs.append(Vector2(t, 1.0))
		_uv2s.append(Vector2(1.0, w))
		_colors.append(c)

		if i < count - 1:
			var r0 := base_idx + i * 2
			var r1 := r0 + 1
			var r2 := r0 + 2
			var r3 := r0 + 3
			_indices.append(r0)
			_indices.append(r2)
			_indices.append(r1)
			_indices.append(r1)
			_indices.append(r2)
			_indices.append(r3)
