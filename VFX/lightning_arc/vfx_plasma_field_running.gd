extends Node3D

@onready var caster_core: MeshInstance3D = $CasterCoreFlare
@onready var rune_mesh: MeshInstance3D = $RuneChargeMesh
@onready var arc_ring: Node3D = $PlasmaArcRing
@onready var membrane_mesh: MeshInstance3D = $RingMembraneMesh
@onready var afterglow_mesh: MeshInstance3D = $ApexAfterglowMesh
@onready var sparks: GPUParticles3D = $ElectricSparks
@onready var ion_mist: GPUParticles3D = $IonTrailMist
@onready var plasma_light: OmniLight3D = $PlasmaLight

var _current_radius: float = 1.0
var _active: bool = false
var _apex_locked: bool = false
var _afterglow_fade: float = 0.0
var _clock: float = 0.0

var _core_mat: ShaderMaterial = null
var _rune_mat: ShaderMaterial = null
var _membrane_mat: ShaderMaterial = null
var _afterglow_mat: ShaderMaterial = null


func _ready() -> void:
	_init_mats()


func _init_mats() -> void:
	if is_instance_valid(caster_core) and _core_mat == null:
		var m: Material = caster_core.get_active_material(0)
		if m is ShaderMaterial:
			_core_mat = m.duplicate() as ShaderMaterial
			caster_core.set_surface_override_material(0, _core_mat)
	if is_instance_valid(rune_mesh) and _rune_mat == null:
		var m: Material = rune_mesh.get_active_material(0)
		if m is ShaderMaterial:
			_rune_mat = m.duplicate() as ShaderMaterial
			rune_mesh.set_surface_override_material(0, _rune_mat)
	if is_instance_valid(membrane_mesh) and _membrane_mat == null:
		var m: Material = membrane_mesh.get_active_material(0)
		if m is ShaderMaterial:
			_membrane_mat = m.duplicate() as ShaderMaterial
			membrane_mesh.set_surface_override_material(0, _membrane_mat)
	if is_instance_valid(afterglow_mesh) and _afterglow_mat == null:
		var m: Material = afterglow_mesh.get_active_material(0)
		if m is ShaderMaterial:
			_afterglow_mat = m.duplicate() as ShaderMaterial
			afterglow_mesh.set_surface_override_material(0, _afterglow_mat)


func _process(delta: float) -> void:
	_clock += delta
	if _afterglow_fade > 0.0:
		_afterglow_fade = maxf(0.0, _afterglow_fade - delta * 1.35)
		if _afterglow_mat != null:
			_afterglow_mat.set_shader_parameter(&"opacity", _afterglow_fade * 0.62)
			_afterglow_mat.set_shader_parameter(&"dissolve", clampf(1.0 - _afterglow_fade, 0.0, 0.94))
			_afterglow_mat.set_shader_parameter(&"violet_shift", 0.9)
		if is_instance_valid(afterglow_mesh) and _afterglow_fade <= 0.01:
			afterglow_mesh.visible = false

	if not _active or not is_instance_valid(plasma_light):
		return
	var flicker := 0.86 + 0.14 * sin(_clock * 52.0) * cos(_clock * 31.0)
	plasma_light.light_energy = (2.8 + _current_radius * 0.22) * flicker
	plasma_light.omni_range = clampf(_current_radius * 1.45 + 4.5, 6.0, 24.0)


func set_ring_radius(radius: float) -> void:
	_current_radius = maxf(0.25, radius)
	if is_instance_valid(membrane_mesh):
		var s := _current_radius * 2.36
		membrane_mesh.scale = Vector3(s, 1.0, s)
	if is_instance_valid(sparks) and sparks.process_material is ParticleProcessMaterial:
		var mat := sparks.process_material as ParticleProcessMaterial
		mat.emission_ring_radius = _current_radius
		mat.emission_ring_inner_radius = maxf(0.1, _current_radius - 0.65)
	if is_instance_valid(ion_mist) and ion_mist.process_material is ParticleProcessMaterial:
		var m_mat := ion_mist.process_material as ParticleProcessMaterial
		m_mat.emission_ring_radius = _current_radius
		m_mat.emission_ring_inner_radius = maxf(0.1, _current_radius - 1.1)


func set_phase_state(phase_mode: int, radius: float, max_radius: float, phase_t: float, force_rebuild: bool = false) -> void:
	_init_mats()
	# phase_mode: 0 = Charge, 1 = Expand, 2 = Apex Peak, 3 = Contract & Dissolve
	if is_instance_valid(arc_ring):
		arc_ring.visible = true
		arc_ring.update_state(phase_mode, radius, phase_t, _clock, force_rebuild)

	# Caster core flare (brightest during Charge, fades quickly as Expand launches)
	if is_instance_valid(caster_core):
		if phase_mode == 0:
			caster_core.visible = true
			var cs := lerpf(0.75, 2.15, phase_t)
			caster_core.scale = Vector3.ONE * cs
			if _core_mat != null:
				_core_mat.set_shader_parameter(&"intensity", lerpf(0.55, 1.65, phase_t))
				_core_mat.set_shader_parameter(&"clock", _clock)
		elif phase_mode == 1 and phase_t < 0.35:
			caster_core.visible = true
			var fade := 1.0 - phase_t / 0.35
			caster_core.scale = Vector3.ONE * lerpf(2.15, 0.9, 1.0 - fade)
			if _core_mat != null:
				_core_mat.set_shader_parameter(&"intensity", 1.45 * fade)
				_core_mat.set_shader_parameter(&"clock", _clock)
		else:
			caster_core.visible = false

	# Stage 1 Ground Rune Circle
	if phase_mode == 0:
		if is_instance_valid(rune_mesh):
			rune_mesh.visible = true
			var rs := lerpf(4.2, 5.8, phase_t)
			rune_mesh.scale = Vector3(rs, 1.0, rs)
		if _rune_mat != null:
			_rune_mat.set_shader_parameter(&"progress", phase_t)
			_rune_mat.set_shader_parameter(&"opacity", clampf(0.35 + phase_t * 0.9, 0.0, 1.0))
		if is_instance_valid(membrane_mesh):
			membrane_mesh.visible = false
		if is_instance_valid(sparks):
			sparks.emitting = false
		if is_instance_valid(ion_mist):
			ion_mist.emitting = false
		return

	if is_instance_valid(rune_mesh):
		if phase_mode == 1 and phase_t < 0.32:
			rune_mesh.visible = true
			if _rune_mat != null:
				_rune_mat.set_shader_parameter(&"opacity", 1.0 - phase_t / 0.32)
		else:
			rune_mesh.visible = false

	set_ring_radius(radius)
	if is_instance_valid(membrane_mesh):
		membrane_mesh.visible = true
	if is_instance_valid(sparks):
		sparks.emitting = phase_mode in [1, 2] or (phase_mode == 3 and phase_t < 0.42)
		if sparks.process_material is ParticleProcessMaterial:
			var smat := sparks.process_material as ParticleProcessMaterial
			smat.initial_velocity_max = 8.5 if phase_mode == 2 else 5.2

	var apex_boost := 0.0
	var width := 0.042
	var trail := 0.65
	var violet := 0.15
	var dissolve := 0.0
	var op := 1.0

	if phase_mode == 1:
		width = lerpf(0.026, 0.058, phase_t)
		apex_boost = lerpf(0.0, 0.72, phase_t * phase_t)
		trail = lerpf(0.55, 0.85, phase_t)
		violet = lerpf(0.08, 0.35, phase_t)
		if is_instance_valid(ion_mist):
			ion_mist.emitting = phase_t > 0.45
	elif phase_mode == 2:
		width = 0.048
		apex_boost = 0.52
		trail = 0.85
		violet = 0.52
		if not _apex_locked:
			_apex_locked = true
			_lock_apex_afterglow(max_radius)
		if is_instance_valid(ion_mist):
			ion_mist.emitting = true
	elif phase_mode == 3:
		width = lerpf(0.056, 0.022, phase_t)
		apex_boost = lerpf(0.85, 0.0, phase_t)
		trail = lerpf(0.75, 0.18, phase_t)
		violet = lerpf(0.55, 1.0, phase_t)
		dissolve = smoothstep(0.22, 0.95, phase_t) * 0.94
		op = clampf(1.0 - smoothstep(0.58, 1.0, phase_t), 0.0, 1.0)
		if is_instance_valid(ion_mist):
			ion_mist.emitting = phase_t < 0.65

	if _membrane_mat != null:
		_membrane_mat.set_shader_parameter(&"ring_width", width)
		_membrane_mat.set_shader_parameter(&"apex_boost", apex_boost)
		_membrane_mat.set_shader_parameter(&"trail_strength", trail)
		_membrane_mat.set_shader_parameter(&"violet_shift", violet)
		_membrane_mat.set_shader_parameter(&"dissolve", dissolve)
		_membrane_mat.set_shader_parameter(&"opacity", op)


func seek_preview(elapsed: float, max_radius: float = 13.0) -> void:
	_init_mats()
	_active = true
	_clock = elapsed
	var chg := 0.35
	var exp_d := 0.45
	var apex_d := 0.20
	var con_d := 0.55
	if elapsed < chg:
		_apex_locked = false
		_afterglow_fade = 0.0
		if is_instance_valid(afterglow_mesh):
			afterglow_mesh.visible = false
		set_phase_state(0, 0.6, max_radius, clampf(elapsed / chg, 0.0, 1.0), true)
	elif elapsed < chg + exp_d:
		var t := clampf((elapsed - chg) / exp_d, 0.0, 1.0)
		set_phase_state(1, lerpf(0.6, max_radius, t), max_radius, t, true)
	elif elapsed < chg + exp_d + apex_d:
		var t := clampf((elapsed - chg - exp_d) / apex_d, 0.0, 1.0)
		set_phase_state(2, max_radius, max_radius, t, true)
	else:
		if not _apex_locked:
			_apex_locked = true
			_lock_apex_afterglow(max_radius)
		var t := clampf((elapsed - chg - exp_d - apex_d) / con_d, 0.0, 1.0)
		_afterglow_fade = clampf(1.0 - t * 1.15, 0.0, 1.0)
		if _afterglow_mat != null:
			_afterglow_mat.set_shader_parameter(&"opacity", _afterglow_fade * 0.62)
			_afterglow_mat.set_shader_parameter(&"dissolve", clampf(1.0 - _afterglow_fade, 0.0, 0.94))
		set_phase_state(3, lerpf(max_radius, 0.6, t), max_radius, t, true)


func _lock_apex_afterglow(max_radius: float) -> void:
	_afterglow_fade = 1.0
	if is_instance_valid(afterglow_mesh):
		var s := max_radius * 2.36
		afterglow_mesh.scale = Vector3(s, 1.0, s)
		afterglow_mesh.visible = true
	if _afterglow_mat != null:
		_afterglow_mat.set_shader_parameter(&"ring_width", 0.052)
		_afterglow_mat.set_shader_parameter(&"apex_boost", 0.35)
		_afterglow_mat.set_shader_parameter(&"trail_strength", 0.45)
		_afterglow_mat.set_shader_parameter(&"violet_shift", 0.85)
		_afterglow_mat.set_shader_parameter(&"dissolve", 0.14)
		_afterglow_mat.set_shader_parameter(&"opacity", 0.62)


func reset_effect() -> void:
	_init_mats()
	_active = true
	_apex_locked = false
	_afterglow_fade = 0.0
	_clock = 0.0
	if is_instance_valid(arc_ring):
		arc_ring.reset_seed()
	if is_instance_valid(afterglow_mesh):
		afterglow_mesh.visible = false
	if is_instance_valid(plasma_light):
		plasma_light.visible = true
		plasma_light.light_energy = 3.2
	set_phase_state(0, 0.6, 13.0, 0.0, true)


func stop_and_fade() -> void:
	_active = false
	for p: GPUParticles3D in [sparks, ion_mist]:
		if is_instance_valid(p):
			p.emitting = false
	for m: MeshInstance3D in [caster_core, rune_mesh, membrane_mesh, afterglow_mesh]:
		if is_instance_valid(m):
			m.visible = false
	if is_instance_valid(arc_ring):
		arc_ring.visible = false
	if is_instance_valid(plasma_light):
		plasma_light.light_energy = 0.0
		plasma_light.visible = false
