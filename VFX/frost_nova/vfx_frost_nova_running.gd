extends Node3D

const CRYSTAL_SHADER := preload("res://VFX/frost_nova/vfx_frost_crystal.gdshader")
const FLARE_SHADER := preload("res://VFX/lightning_arc/vfx_lightning_flare.gdshader")

static var _shared_spike_mesh: ArrayMesh = null

@onready var caster_orb: MeshInstance3D = $CasterIceOrb
@onready var caster_rune: MeshInstance3D = $CasterFrostRune
@onready var target_marker: MeshInstance3D = $TargetFrostMarker
@onready var nova_wave: MeshInstance3D = $NovaWaveMesh
@onready var nova_flash: MeshInstance3D = $NovaCenterFlash
@onready var center_spikes: Node3D = $CenterIceSpikes
@onready var ring_spikes: Node3D = $RingIceSpikes
@onready var snowflakes: GPUParticles3D = $Snowflakes
@onready var ice_shards: GPUParticles3D = $IceShards
@onready var frost_mist: GPUParticles3D = $FrostMist
@onready var frost_light: OmniLight3D = $FrostLight

var _caster_local: Vector3 = Vector3(-6.0, 0.0, 0.0)
var _max_radius: float = 7.5
var _clock: float = 0.0
var _active: bool = false
var _detonated: bool = false

var _orb_mat: ShaderMaterial = null
var _caster_rune_mat: ShaderMaterial = null
var _target_marker_mat: ShaderMaterial = null
var _wave_mat: ShaderMaterial = null
var _flash_mat: ShaderMaterial = null
var _crystal_mat: ShaderMaterial = null
var _center_mm: MultiMeshInstance3D = null
var _ring_mm: MultiMeshInstance3D = null
var _ring_dirs: Array[Vector3] = []
var _ring_transform_buffer := PackedFloat32Array()
var _last_ring_radius: float = -1.0


static func _get_faceted_spike_mesh() -> ArrayMesh:
	if _shared_spike_mesh != null:
		return _shared_spike_mesh
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var sides := 6
	var r_base := 0.26
	var r_mid := 0.22
	var y_mid := 0.45
	var y_tip := 1.0
	var tip := Vector3(0.0, y_tip, 0.0)
	for i in range(sides):
		var a0 := (float(i) / float(sides)) * TAU
		var a1 := (float(i + 1) / float(sides)) * TAU
		var b0 := Vector3(cos(a0) * r_base, 0.0, sin(a0) * r_base)
		var b1 := Vector3(cos(a1) * r_base, 0.0, sin(a1) * r_base)
		var m0 := Vector3(cos(a0 + 0.12) * r_mid, y_mid, sin(a0 + 0.12) * r_mid)
		var m1 := Vector3(cos(a1 + 0.12) * r_mid, y_mid, sin(a1 + 0.12) * r_mid)
		# Lower facet
		st.add_vertex(b0)
		st.add_vertex(b1)
		st.add_vertex(m1)
		st.add_vertex(b0)
		st.add_vertex(m1)
		st.add_vertex(m0)
		# Upper pyramid tip
		st.add_vertex(m0)
		st.add_vertex(m1)
		st.add_vertex(tip)
	st.generate_normals()
	_shared_spike_mesh = st.commit()
	return _shared_spike_mesh


func _ready() -> void:
	_init_all()


func _init_all() -> void:
	if _crystal_mat == null:
		_crystal_mat = ShaderMaterial.new()
		_crystal_mat.shader = CRYSTAL_SHADER

	if is_instance_valid(caster_orb) and _orb_mat == null:
		var m: Material = caster_orb.get_active_material(0)
		if m is ShaderMaterial:
			_orb_mat = m.duplicate() as ShaderMaterial
			caster_orb.set_surface_override_material(0, _orb_mat)
	if is_instance_valid(caster_rune) and _caster_rune_mat == null:
		var m: Material = caster_rune.get_active_material(0)
		if m is ShaderMaterial:
			_caster_rune_mat = m.duplicate() as ShaderMaterial
			caster_rune.set_surface_override_material(0, _caster_rune_mat)
	if is_instance_valid(target_marker) and _target_marker_mat == null:
		var m: Material = target_marker.get_active_material(0)
		if m is ShaderMaterial:
			_target_marker_mat = m.duplicate() as ShaderMaterial
			target_marker.set_surface_override_material(0, _target_marker_mat)
	if is_instance_valid(nova_wave) and _wave_mat == null:
		var m: Material = nova_wave.get_active_material(0)
		if m is ShaderMaterial:
			_wave_mat = m.duplicate() as ShaderMaterial
			nova_wave.set_surface_override_material(0, _wave_mat)
	if is_instance_valid(nova_flash) and _flash_mat == null:
		var m: Material = nova_flash.get_active_material(0)
		if m is ShaderMaterial:
			_flash_mat = m.duplicate() as ShaderMaterial
			nova_flash.set_surface_override_material(0, _flash_mat)

	if is_instance_valid(center_spikes) and _center_mm == null:
		_build_spike_clusters()


func _build_spike_clusters() -> void:
	var mesh := _get_faceted_spike_mesh()
	var rng := RandomNumberGenerator.new()
	rng.seed = 918273

	# 1. Central glacial crystal prison cluster (18 spires in 1 MultiMeshInstance3D)
	var c_mm := MultiMesh.new()
	c_mm.transform_format = MultiMesh.TRANSFORM_3D
	c_mm.mesh = mesh
	c_mm.instance_count = 18
	for i in range(18):
		var ang := (float(i) / 18.0) * TAU + rng.randf_range(-0.15, 0.15)
		var is_tall := (i % 2 == 0)
		var dist := rng.randf_range(1.15, 2.35) if is_tall else rng.randf_range(0.65, 1.55)
		var pos := Vector3(cos(ang) * dist, 0.0, sin(ang) * dist)
		var tilt := rng.randf_range(0.24, 0.58) if is_tall else rng.randf_range(0.42, 0.78)
		var w := rng.randf_range(1.25, 2.05) if is_tall else rng.randf_range(0.85, 1.45)
		var h := rng.randf_range(3.0, 4.9) if is_tall else rng.randf_range(1.7, 2.9)
		var b := Basis(Vector3.UP, -ang) * Basis(Vector3.FORWARD, -tilt)
		b = b.scaled(Vector3(w, h, w))
		c_mm.set_instance_transform(i, Transform3D(b, pos))
	_center_mm = MultiMeshInstance3D.new()
	_center_mm.multimesh = c_mm
	_center_mm.material_override = _crystal_mat
	_center_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	center_spikes.add_child(_center_mm)

	# 2. Perimeter glacial outcrops (30 shards in 1 MultiMeshInstance3D)
	_ring_dirs.clear()
	_ring_transform_buffer.clear()
	var r_mm := MultiMesh.new()
	r_mm.transform_format = MultiMesh.TRANSFORM_3D
	r_mm.mesh = mesh
	r_mm.instance_count = 30
	for c in range(10):
		var base_ang := (float(c) / 10.0) * TAU + rng.randf_range(-0.14, 0.14)
		for sub in range(3):
			var ang := base_ang + (float(sub) - 1.0) * rng.randf_range(0.08, 0.14)
			var r_jitter := rng.randf_range(0.86, 1.04)
			var dir := Vector3(cos(ang), 0.0, sin(ang)) * r_jitter
			var is_main := (sub == 1)
			var tilt := rng.randf_range(0.22, 0.48) if is_main else rng.randf_range(0.45, 0.78)
			var w := rng.randf_range(1.05, 1.65) if is_main else rng.randf_range(0.55, 1.05)
			var h := rng.randf_range(2.2, 3.6) if is_main else rng.randf_range(1.0, 2.0)
			var b := Basis(Vector3.UP, -ang) * Basis(Vector3.FORWARD, -tilt)
			b = b.scaled(Vector3(w, h, w))
			_ring_dirs.append(dir)
			_ring_transform_buffer.append_array(PackedFloat32Array([
				b.x.x, b.y.x, b.z.x, dir.x,
				b.x.y, b.y.y, b.z.y, dir.y,
				b.x.z, b.y.z, b.z.z, dir.z,
			]))
	r_mm.buffer = _ring_transform_buffer
	_ring_mm = MultiMeshInstance3D.new()
	_ring_mm.multimesh = r_mm
	_ring_mm.material_override = _crystal_mat
	_ring_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ring_spikes.add_child(_ring_mm)
	_last_ring_radius = -1.0


func _position_ring_spikes(radius: float, height_mult: float) -> void:
	if not is_instance_valid(ring_spikes):
		return
	ring_spikes.scale = Vector3(1.0, maxf(0.01, height_mult), 1.0)
	if _ring_mm == null or _ring_mm.multimesh == null or is_equal_approx(radius, _last_ring_radius):
		return
	_last_ring_radius = radius
	var mm := _ring_mm.multimesh
	# Each 3D transform is three rows of four floats. Only X/Z translation changes.
	for i in range(_ring_dirs.size()):
		var offset := i * 12
		var direction := _ring_dirs[i]
		_ring_transform_buffer[offset + 3] = direction.x * radius
		_ring_transform_buffer[offset + 11] = direction.z * radius
	mm.buffer = _ring_transform_buffer


func _set_frost_light_energy(energy: float) -> void:
	if not is_instance_valid(frost_light):
		return
	if energy <= 0.005:
		if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.vfx_system):
			SystemUtil.vfx_system.release_light_slot(frost_light)
		else:
			frost_light.light_energy = 0.0
			frost_light.visible = false
	elif is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.vfx_system):
		SystemUtil.vfx_system.request_light_slot(frost_light, energy)
	else:
		frost_light.visible = true
		frost_light.light_energy = energy


func configure(caster_world: Vector3, target_world: Vector3, max_radius: float = 7.5) -> void:
	_init_all()
	global_position = target_world
	_caster_local = caster_world - target_world
	_max_radius = maxf(3.0, max_radius)


func set_stage_state(elapsed: float) -> void:
	_init_all()
	_clock = elapsed
	var s1_end := 0.60
	var s2_end := 0.90
	var s3_end := 1.60
	var total := 3.00

	var wave_scale := _max_radius * 2.25
	if is_instance_valid(nova_wave):
		nova_wave.scale = Vector3(wave_scale, 1.0, wave_scale)

	# Stage 1 (0.0 - 0.6s): Ice orb + Frost Rune at caster + target circle + cold mist
	if elapsed < s1_end:
		var t := clampf(elapsed / s1_end, 0.0, 1.0)
		if is_instance_valid(caster_orb):
			caster_orb.visible = true
			caster_orb.position = _caster_local + Vector3(0.0, 2.05, 0.0)
			caster_orb.scale = Vector3.ONE * lerpf(0.75, 2.35, t)
		if _orb_mat != null:
			_orb_mat.set_shader_parameter(&"intensity", lerpf(0.45, 1.45, t))
			_orb_mat.set_shader_parameter(&"clock", elapsed)
		if is_instance_valid(caster_rune):
			caster_rune.visible = true
			caster_rune.position = _caster_local + Vector3(0.0, 0.14, 0.0)
			var rs := lerpf(3.2, 4.6, t)
			caster_rune.scale = Vector3(rs, 1.0, rs)
		if _caster_rune_mat != null:
			_caster_rune_mat.set_shader_parameter(&"progress", t)
			_caster_rune_mat.set_shader_parameter(&"opacity", clampf(t * 1.8, 0.2, 1.0))
		if is_instance_valid(target_marker):
			target_marker.visible = true
			target_marker.scale = Vector3(3.4, 1.0, 3.4)
		if _target_marker_mat != null:
			_target_marker_mat.set_shader_parameter(&"progress", t)
			_target_marker_mat.set_shader_parameter(&"opacity", clampf(t * 1.6, 0.25, 0.92))
		if is_instance_valid(nova_wave):
			nova_wave.visible = false
		if is_instance_valid(nova_flash):
			nova_flash.visible = false
		if is_instance_valid(center_spikes):
			center_spikes.visible = false
		if is_instance_valid(ring_spikes):
			ring_spikes.visible = false
		if is_instance_valid(frost_mist):
			frost_mist.emitting = true
		if is_instance_valid(frost_light):
			frost_light.position = _caster_local + Vector3(0.0, 1.9, 0.0)
			_set_frost_light_energy(lerpf(1.2, 3.8, t))
		return

	# Hide Stage 1 caster gather elements after detonation
	if is_instance_valid(caster_orb):
		caster_orb.visible = false
	if is_instance_valid(caster_rune):
		caster_rune.visible = false
	if is_instance_valid(target_marker):
		target_marker.visible = false

	if not _detonated:
		_detonated = true
		for p: GPUParticles3D in [snowflakes, ice_shards]:
			if is_instance_valid(p):
				p.restart()
				p.emitting = true

	if is_instance_valid(nova_wave):
		nova_wave.visible = true
	if is_instance_valid(center_spikes):
		center_spikes.visible = true
	if is_instance_valid(ring_spikes):
		ring_spikes.visible = true

	if elapsed < s2_end:
		# Stage 2 (0.6 - 0.9s): Explosive detonation, center flash, radial ice spikes shoot out
		var t := clampf((elapsed - s1_end) / (s2_end - s1_end), 0.0, 1.0)
		var pop := 1.0 - pow(1.0 - t, 3.0)
		center_spikes.scale = Vector3(pop, pop * 1.15, pop)
		var ring_r := lerpf(1.4, _max_radius * 0.68, pop)
		_position_ring_spikes(ring_r, pop * 0.92)
		if _crystal_mat != null:
			_crystal_mat.set_shader_parameter(&"glow_intensity", lerpf(1.35, 0.95, t))
			_crystal_mat.set_shader_parameter(&"opacity", 0.94)
		if _wave_mat != null:
			_wave_mat.set_shader_parameter(&"wave_progress", lerpf(0.08, 0.62, t))
			_wave_mat.set_shader_parameter(&"frost_persist", 0.0)
			_wave_mat.set_shader_parameter(&"opacity", 0.95)
		if is_instance_valid(nova_flash):
			nova_flash.visible = true
			nova_flash.scale = Vector3.ONE * lerpf(3.4, 1.6, t)
			if _flash_mat != null:
				_flash_mat.set_shader_parameter(&"intensity", lerpf(1.1, 0.25, t))
				_flash_mat.set_shader_parameter(&"clock", elapsed)
		if is_instance_valid(frost_light):
			frost_light.position = Vector3(0.0, 2.0, 0.0)
			_set_frost_light_energy(lerpf(8.5, 4.5, t))
	elif elapsed < s3_end:
		# Stage 3 (0.9 - 1.6s): Peak frost ring + full ice spikes + snowfall
		var t := clampf((elapsed - s2_end) / (s3_end - s2_end), 0.0, 1.0)
		center_spikes.scale = Vector3(1.0, 1.1, 1.0)
		var ring_r := lerpf(_max_radius * 0.68, _max_radius * 0.92, clampf(t * 2.2, 0.0, 1.0))
		_position_ring_spikes(ring_r, lerpf(0.92, 1.08, t))
		if _crystal_mat != null:
			_crystal_mat.set_shader_parameter(&"glow_intensity", lerpf(0.95, 0.65, t))
			_crystal_mat.set_shader_parameter(&"opacity", 0.92)
		if _wave_mat != null:
			_wave_mat.set_shader_parameter(&"wave_progress", lerpf(0.62, 1.0, clampf(t * 1.8, 0.0, 1.0)))
			_wave_mat.set_shader_parameter(&"frost_persist", lerpf(0.0, 0.45, t))
			_wave_mat.set_shader_parameter(&"opacity", lerpf(0.95, 0.78, t))
		if is_instance_valid(nova_flash):
			nova_flash.visible = false
		if is_instance_valid(frost_light):
			frost_light.position = Vector3(0.0, 2.0, 0.0)
			_set_frost_light_energy(lerpf(4.2, 2.2, t))
	else:
		# Stage 4 (1.6 - 3.0s): Crystals melt & shrink, lingering frost mist & ground frost fade
		var t := clampf((elapsed - s3_end) / maxf(0.1, total - s3_end), 0.0, 1.0)
		var melt := clampf(1.0 - smoothstep(0.0, 0.85, t), 0.0, 1.0)
		center_spikes.scale = Vector3(lerpf(1.0, 0.45, t), maxf(0.01, melt * 1.05), lerpf(1.0, 0.45, t))
		_position_ring_spikes(_max_radius * 0.92, maxf(0.01, melt * 0.95))
		if melt <= 0.02:
			center_spikes.visible = false
			ring_spikes.visible = false
		if _crystal_mat != null:
			_crystal_mat.set_shader_parameter(&"glow_intensity", 0.45 * melt)
			_crystal_mat.set_shader_parameter(&"opacity", 0.85 * melt)
		if _wave_mat != null:
			_wave_mat.set_shader_parameter(&"wave_progress", 1.0)
			_wave_mat.set_shader_parameter(&"frost_persist", 0.85)
			_wave_mat.set_shader_parameter(&"opacity", clampf(0.62 * (1.0 - t), 0.0, 1.0))
		if is_instance_valid(snowflakes):
			snowflakes.emitting = false
		if is_instance_valid(frost_mist):
			frost_mist.emitting = t < 0.45
		if is_instance_valid(frost_light):
			_set_frost_light_energy(lerpf(2.0, 0.0, t))


func seek_preview(elapsed: float) -> void:
	_detonated = false
	set_stage_state(elapsed)


func reset_effect() -> void:
	_init_all()
	_clock = 0.0
	_active = true
	_detonated = false
	for p: GPUParticles3D in [snowflakes, ice_shards, frost_mist]:
		if is_instance_valid(p):
			p.emitting = false
	set_stage_state(0.0)


func stop_and_fade() -> void:
	_active = false
	for p: GPUParticles3D in [snowflakes, ice_shards, frost_mist]:
		if is_instance_valid(p):
			p.emitting = false
	for n: Node3D in [caster_orb, caster_rune, target_marker, nova_wave, nova_flash, center_spikes, ring_spikes]:
		if is_instance_valid(n):
			n.visible = false
	if is_instance_valid(frost_light):
		_set_frost_light_energy(0.0)
