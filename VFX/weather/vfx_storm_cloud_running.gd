extends Node3D

const LIGHTNING_ARC_SCRIPT := preload("res://VFX/lightning_arc/LightningArcVFX.gd")

static var _shared_cloud_noise: NoiseTexture3D = null

@onready var volume_box: MeshInstance3D = $CloudVolumeBox
@onready var outer_wisps: GPUParticles3D = $OuterCloudWisps
@onready var charge_sparks: GPUParticles3D = $AmbientChargeSparks
@onready var rain_particles: GPUParticles3D = $StormRain
@onready var flash_light: OmniLight3D = $FlashLight

var _vol_mat: ShaderMaterial = null
var _internal_arc_a: LightningArcVFX = null
var _internal_arc_b: LightningArcVFX = null
var _clock: float = 0.0
var _formation: float = 1.0
var _flash_energy: float = 0.0
var _flash_pos: Vector3 = Vector3(0.0, -0.35, 0.0)
var _ambient_charge: float = 0.72
var _arc_timer: float = 0.0
var _dissipating: bool = false
var _dissipate_elapsed: float = 0.0
var _dissipate_duration: float = 1.1
var _flash_tween: Tween


static func _get_cloud_noise_3d() -> NoiseTexture3D:
	if _shared_cloud_noise != null:
		return _shared_cloud_noise
	var fnl := FastNoiseLite.new()
	fnl.noise_type = FastNoiseLite.TYPE_PERLIN
	fnl.frequency = 0.092
	fnl.fractal_type = FastNoiseLite.FRACTAL_FBM
	fnl.fractal_octaves = 4
	fnl.fractal_gain = 0.56
	fnl.seed = 4207
	var tex := NoiseTexture3D.new()
	tex.width = 48
	tex.height = 48
	tex.depth = 48
	tex.seamless = true
	tex.noise = fnl
	_shared_cloud_noise = tex
	return tex


func _ready() -> void:
	_init_volume_and_arcs()
	reset_effect()


func _init_volume_and_arcs() -> void:
	if is_instance_valid(volume_box) and _vol_mat == null:
		var m: Material = volume_box.get_active_material(0)
		if m is ShaderMaterial:
			_vol_mat = m.duplicate() as ShaderMaterial
			_vol_mat.set_shader_parameter(&"density_noise", _get_cloud_noise_3d())
			volume_box.set_surface_override_material(0, _vol_mat)

	if _internal_arc_a == null:
		_internal_arc_a = _create_internal_arc("InternalArcA")
	if _internal_arc_b == null:
		_internal_arc_b = _create_internal_arc("InternalArcB")


func _create_internal_arc(arc_name: String) -> LightningArcVFX:
	var existing := get_node_or_null(arc_name) as LightningArcVFX
	if existing != null:
		return existing
	var arc: LightningArcVFX = LIGHTNING_ARC_SCRIPT.new()
	arc.name = arc_name
	arc.core_color = Color(1.9, 2.5, 3.6, 1.0)
	arc.glow_color = Color(0.24, 0.62, 2.35, 1.0)
	arc.branch_color = Color(0.36, 0.72, 2.4, 1.0)
	arc.emission_energy = 1.35
	arc.bolt_width = 0.11
	arc.jitter_amplitude = 0.46
	arc.branch_count = 4
	arc.max_branch_depth = 1
	arc.hold_duration = 0.08
	arc.fade_duration = 0.24
	arc.restrike_count = 1
	arc.dynamic_light = false
	arc.arc_lift = 0.0
	add_child(arc)
	return arc


func _process(delta: float) -> void:
	_clock += delta
	if _dissipating:
		_dissipate_elapsed += delta
		var dt := clampf(_dissipate_elapsed / maxf(0.1, _dissipate_duration), 0.0, 1.0)
		_formation = clampf(1.0 - smoothstep(0.0, 1.0, dt), 0.0, 1.0)
		_ambient_charge = lerpf(0.55, 0.0, dt)
		var sc := lerpf(1.0, 0.58, dt)
		scale = Vector3(sc, sc * 0.85, sc)
		if dt >= 1.0 and is_inside_tree():
			if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.vfx_system) and has_meta(&"vfx_key"):
				SystemUtil.vfx_system.recycle_vfx(self)
			else:
				queue_free()
			return

	if _flash_energy > 0.005:
		_flash_energy = maxf(0.0, _flash_energy - delta * 18.0)

	# Periodic internal sheet lightning arcs dancing inside the dark storm belly
	if not _dissipating and _formation > 0.35:
		_arc_timer -= delta
		if _arc_timer <= 0.0:
			_arc_timer = randf_range(0.28, 0.55)
			_trigger_internal_arc(_internal_arc_a if randi() % 2 == 0 else _internal_arc_b)

	_sync_volume_uniforms()


func _trigger_internal_arc(arc: LightningArcVFX) -> void:
	if not is_instance_valid(arc):
		return
	var p0 := Vector3(randf_range(-2.6, 2.6), randf_range(-0.85, 0.35), randf_range(-2.2, 2.2))
	var p1 := Vector3(randf_range(-2.6, 2.6), randf_range(-0.85, 0.35), randf_range(-2.2, 2.2))
	if p0.distance_to(p1) < 1.8:
		p1 = -p0
	arc.set_preview_endpoints(p0, p1)
	arc.continuous_mode = false
	arc.play()


func _sync_volume_uniforms() -> void:
	if _vol_mat == null:
		return
	_vol_mat.set_shader_parameter(&"effect_time", _clock)
	_vol_mat.set_shader_parameter(&"formation", _formation)
	_vol_mat.set_shader_parameter(&"internal_flash_pos", _flash_pos)
	_vol_mat.set_shader_parameter(&"internal_flash_energy", _flash_energy)
	_vol_mat.set_shader_parameter(&"ambient_charge", _ambient_charge)


func set_stage_state(stage: int, stage_t: float) -> void:
	_init_volume_and_arcs()
	# stage 1: Summon gather (0->1), stage 2-3: Mature & churning, stage 4: Dissipate
	if stage == 1:
		_dissipating = false
		_formation = clampf(smoothstep(0.0, 1.0, stage_t), 0.12, 1.0)
		var sc := lerpf(0.45, 1.0, smoothstep(0.0, 1.0, stage_t))
		scale = Vector3(sc, sc, sc)
		_ambient_charge = lerpf(0.45, 1.05, stage_t)
	elif stage == 2 or stage == 3:
		_dissipating = false
		_formation = 1.0
		scale = Vector3.ONE
		_ambient_charge = 0.85
	elif stage == 4:
		_formation = clampf(1.0 - smoothstep(0.0, 1.0, stage_t), 0.0, 1.0)
		var sc := lerpf(1.0, 0.56, stage_t)
		scale = Vector3(sc, sc * 0.85, sc)
		_ambient_charge = lerpf(0.55, 0.0, stage_t)
	_sync_volume_uniforms()


func pulse_flash(local_origin: Vector3 = Vector3(0.0, -0.45, 0.0), strength: float = 1.0) -> void:
	_init_volume_and_arcs()
	_flash_pos = local_origin
	_flash_energy = 3.1 * strength
	_sync_volume_uniforms()
	_trigger_internal_arc(_internal_arc_a)
	_trigger_internal_arc(_internal_arc_b)
	if is_instance_valid(flash_light) and is_inside_tree():
		flash_light.position = local_origin + Vector3(0.0, -0.35, 0.0)
		VFXSystem.update_effect_light(flash_light, 7.5 * strength)
		if flash_light.visible:
			_stop_flash_tween()
			_flash_tween = create_tween()
			_flash_tween.tween_property(flash_light, "light_energy", 2.0 * strength, 0.05)
			_flash_tween.tween_property(flash_light, "light_energy", 5.8 * strength, 0.04)
			_flash_tween.tween_property(flash_light, "light_energy", 0.25, 0.24)


func _stop_flash_tween() -> void:
	if _flash_tween != null:
		_flash_tween.kill()
		_flash_tween = null


func reset_for_pool() -> void:
	_stop_flash_tween()


func reset_effect() -> void:
	_stop_flash_tween()
	_init_volume_and_arcs()
	_dissipating = false
	_dissipate_elapsed = 0.0
	_clock = 0.0
	_formation = 0.15
	_flash_energy = 0.85
	_flash_pos = Vector3(0.0, -0.5, 0.0)
	_ambient_charge = 0.42
	_arc_timer = 0.15
	scale = Vector3(0.45, 0.45, 0.45)
	for p: GPUParticles3D in [outer_wisps, charge_sparks, rain_particles]:
		if is_instance_valid(p):
			p.restart()
			p.emitting = true
	if is_instance_valid(flash_light):
		VFXSystem.update_effect_light(flash_light, 2.0)
	_sync_volume_uniforms()


func begin_dissipate(duration: float = 1.1) -> void:
	if _dissipating:
		return
	_dissipating = true
	_dissipate_elapsed = 0.0
	_dissipate_duration = maxf(0.25, duration)
	for p: GPUParticles3D in [outer_wisps, rain_particles]:
		if is_instance_valid(p):
			p.emitting = false
	if is_instance_valid(flash_light) and flash_light.visible and is_inside_tree():
		_stop_flash_tween()
		_flash_tween = create_tween()
		_flash_tween.tween_property(flash_light, "light_energy", 0.0, _dissipate_duration * 0.6)
		_flash_tween.tween_callback(VFXSystem.update_effect_light.bind(flash_light, 0.0))


func stop_and_fade() -> void:
	begin_dissipate(1.0)


func seek_preview(elapsed: float, total_duration: float = 10.0) -> void:
	_init_volume_and_arcs()
	_clock = elapsed
	if elapsed < 0.45:
		set_stage_state(1, clampf(elapsed / 0.45, 0.0, 1.0))
		_flash_energy = 1.05
		_ambient_charge = 0.38
		_trigger_internal_arc(_internal_arc_a)
	elif elapsed < total_duration - 1.1:
		set_stage_state(3, 0.5)
		_flash_energy = 1.65
		_ambient_charge = 0.42
		_trigger_internal_arc(_internal_arc_a)
		_trigger_internal_arc(_internal_arc_b)
	else:
		var dt := clampf((elapsed - (total_duration - 1.1)) / 1.1, 0.0, 1.0)
		set_stage_state(4, dt)
		_flash_energy = lerpf(0.75, 0.0, dt)
	_sync_volume_uniforms()
