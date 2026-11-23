extends Node3D

const EMBLEM_SHADER := preload("res://VFX/auras/vfx_aura_emblem.gdshader")

@onready var aura_ring: MeshInstance3D = $AuraRingMesh
@onready var orbit_root: Node3D = $OrbitEmblems
@onready var particles: GPUParticles3D = $AuraParticles
@onready var aura_light: OmniLight3D = $AuraLight

var _aura_style: int = 0 # 0=Endurance, 1=Unholy, 2=Devotion
var _radius: float = 4.2
var _is_ally: bool = false
var _elapsed: float = 0.0
var _active: bool = false

var _ring_mat: ShaderMaterial = null
var _emblem_mat: ShaderMaterial = null


func _ready() -> void:
	_init_mats()


func _init_mats() -> void:
	if is_instance_valid(aura_ring) and _ring_mat == null:
		var m: Material = aura_ring.get_active_material(0)
		if m is ShaderMaterial:
			_ring_mat = m.duplicate() as ShaderMaterial
			aura_ring.set_surface_override_material(0, _ring_mat)
	if _emblem_mat == null:
		_emblem_mat = ShaderMaterial.new()
		_emblem_mat.shader = EMBLEM_SHADER


func configure(aura_style: int, radius: float = 4.2, is_ally_marker: bool = false) -> void:
	_init_mats()
	_aura_style = clampi(aura_style, 0, 2)
	_radius = maxf(1.4, radius)
	_is_ally = is_ally_marker
	_elapsed = 0.0
	_active = true

	var s := _radius * 2.15
	if is_instance_valid(aura_ring):
		aura_ring.scale = Vector3(s, 1.0, s)
		aura_ring.visible = true
	if _ring_mat != null:
		_ring_mat.set_shader_parameter(&"aura_style", _aura_style)
		_ring_mat.set_shader_parameter(&"activate_t", 0.0 if not _is_ally else 1.0)
		_ring_mat.set_shader_parameter(&"opacity", 0.85 if _is_ally else 0.96)
		_ring_mat.set_shader_parameter(&"is_ally_marker", 1.0 if _is_ally else 0.0)

	_rebuild_emblems()
	_configure_particles_and_light()


func _rebuild_emblems() -> void:
	if not is_instance_valid(orbit_root):
		return
	for c in orbit_root.get_children():
		c.queue_free()

	# Only caster aura spawns orbiting 3D emblems (Devotion: 4 Shields; Unholy: 4 Floating Skulls)
	if _is_ally or _aura_style == 0:
		orbit_root.visible = false
		return

	orbit_root.visible = true
	var emblem_type := 0 if _aura_style == 2 else 1
	_emblem_mat.set_shader_parameter(&"emblem_type", emblem_type)
	_emblem_mat.set_shader_parameter(&"opacity", 0.92)

	var quad := QuadMesh.new()
	quad.size = Vector2(1.05, 1.15) if emblem_type == 0 else Vector2(0.82, 0.92)
	var count := 4
	var orbit_r := _radius * 0.74
	for i in range(count):
		var mi := MeshInstance3D.new()
		mi.mesh = quad
		mi.material_override = _emblem_mat
		mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		var ang := (float(i) / float(count)) * TAU
		var y_h := 1.15 if emblem_type == 0 else (1.35 + (i % 2) * 0.65)
		mi.position = Vector3(cos(ang) * orbit_r, y_h, sin(ang) * orbit_r)
		orbit_root.add_child(mi)


func _configure_particles_and_light() -> void:
	if is_instance_valid(particles) and particles.process_material is ParticleProcessMaterial:
		var pm := (particles.process_material as ParticleProcessMaterial).duplicate() as ParticleProcessMaterial
		pm.emission_ring_radius = _radius * 0.82
		pm.emission_ring_inner_radius = maxf(0.15, _radius * 0.25)
		if _aura_style == 0:
			pm.initial_velocity_min = 1.6
			pm.initial_velocity_max = 3.2
			pm.gravity = Vector3(0.0, 0.8, 0.0)
		elif _aura_style == 1:
			pm.initial_velocity_min = 0.6
			pm.initial_velocity_max = 1.5
			pm.gravity = Vector3(0.0, 0.4, 0.0)
		else:
			pm.initial_velocity_min = 0.8
			pm.initial_velocity_max = 1.8
			pm.gravity = Vector3(0.0, 0.6, 0.0)
		particles.process_material = pm
		if particles.draw_pass_1 is QuadMesh:
			var qm := (particles.draw_pass_1 as QuadMesh).duplicate() as QuadMesh
			if qm.material is StandardMaterial3D:
				var sm := (qm.material as StandardMaterial3D).duplicate() as StandardMaterial3D
				if _aura_style == 0:
					sm.albedo_color = Color(0.55, 1.85, 0.45, 0.92)
				elif _aura_style == 1:
					sm.albedo_color = Color(0.32, 1.75, 0.25, 0.88)
				else:
					sm.albedo_color = Color(1.85, 1.45, 0.45, 0.95)
				qm.material = sm
			particles.draw_pass_1 = qm
		particles.amount = 14 if _is_ally else 34
		particles.restart()
		particles.emitting = true

	if is_instance_valid(aura_light):
		aura_light.visible = not _is_ally
		if _aura_style == 0:
			aura_light.light_color = Color(0.45, 1.0, 0.38, 1.0)
			aura_light.light_energy = 2.4
		elif _aura_style == 1:
			aura_light.light_color = Color(0.28, 0.95, 0.22, 1.0)
			aura_light.light_energy = 2.2
		else:
			aura_light.light_color = Color(1.0, 0.82, 0.35, 1.0)
			aura_light.light_energy = 2.8
		aura_light.omni_range = _radius * 2.1


func _process(delta: float) -> void:
	if not _active:
		return
	_elapsed += delta
	var act_t := clampf(_elapsed / 0.55, 0.0, 1.0)
	if _ring_mat != null:
		_ring_mat.set_shader_parameter(&"activate_t", 1.0 if _is_ally else act_t)

	if is_instance_valid(orbit_root) and orbit_root.visible:
		var rot_speed := 0.55 if _aura_style == 2 else -0.42
		orbit_root.rotate_y(delta * rot_speed)
		for i in range(orbit_root.get_child_count()):
			var ch := orbit_root.get_child(i) as Node3D
			if is_instance_valid(ch):
				var base_y := 1.15 if _aura_style == 2 else (1.35 + (i % 2) * 0.55)
				ch.position.y = base_y + sin(_elapsed * 2.4 + float(i) * 1.57) * 0.16


func seek_preview(t: float) -> void:
	_elapsed = t
	_active = true
	if _ring_mat != null:
		_ring_mat.set_shader_parameter(&"activate_t", clampf(t / 0.55, 0.0, 1.0))


func stop_and_fade() -> void:
	_active = false
	if is_instance_valid(particles):
		particles.emitting = false
	if is_instance_valid(aura_ring):
		aura_ring.visible = false
	if is_instance_valid(orbit_root):
		orbit_root.visible = false
	if is_instance_valid(aura_light):
		aura_light.light_energy = 0.0
