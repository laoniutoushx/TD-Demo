class_name VFXInstance extends Node3D

@export var duration: float = 1.0
@export var auto_recycle: bool = true
@export var camera_trauma: float = 0.0
@export var trauma_max_distance: float = 40.0
@export var impact_light_energy: float = 0.0
@export var impact_light_color: Color = Color(1.0, 0.9, 0.7, 1.0)
@export var ground_decal_scene: PackedScene = null

var _elapsed: float = 0.0
var _is_playing: bool = false
var _light: OmniLight3D = null
var _light_tween: Tween
var _gpu_particles: Array[GPUParticles3D] = []
var _cpu_particles: Array[CPUParticles3D] = []
var _ap: AnimationPlayer = null

func _ready() -> void:
	for child in find_children("*", "GPUParticles3D", true, false):
		if child is GPUParticles3D:
			_gpu_particles.append(child as GPUParticles3D)
	for child in find_children("*", "CPUParticles3D", true, false):
		if child is CPUParticles3D:
			_cpu_particles.append(child as CPUParticles3D)
	_ap = CommonUtil.get_first_node_by_node_type(self, "AnimationPlayer") as AnimationPlayer
	if impact_light_energy > 0.0:
		_light = OmniLight3D.new()
		_light.light_color = impact_light_color
		_light.light_energy = impact_light_energy
		_light.omni_range = 6.0
		_light.visible = false
		add_child(_light)

func play(target_pos: Vector3 = Vector3.ZERO) -> void:
	_play_at(target_pos, null)


func play_strike(system: VFXSystem) -> void:
	_play_at(Vector3.ZERO, system)


func _play_at(target_pos: Vector3, stream: VFXSystem) -> void:
	if not is_inside_tree() or is_queued_for_deletion():
		return
	_is_playing = true
	_elapsed = 0.0
	visible = true
	set_process(true)

	if target_pos != Vector3.ZERO:
		global_position = target_pos

	# 1. 触发相机冲击震屏
	if camera_trauma > 0.0:
		var rts = preload("res://Scripts/controller/RTSController.gd")
		if rts:
			rts.add_trauma(camera_trauma, global_position, trauma_max_distance)

	# 2. 激发粒子与动画
	for p in _gpu_particles:
		if is_instance_valid(p):
			if stream != null and stream.stream_strike_burst(p):
				continue
			if p.has_meta(&"_streamed_strike"):
				p.remove_meta(&"_streamed_strike")
				p.visible = true
			p.restart()
			p.emitting = true
	for p in _cpu_particles:
		if is_instance_valid(p):
			p.restart()
			p.emitting = true

	if is_instance_valid(_ap):
		if _ap.has_animation(Constants.ANIM_RUN):
			_ap.play(Constants.ANIM_RUN)
		elif _ap.has_animation("burning"):
			_ap.play("burning")

	# 3. 动态光照脉冲
	if is_instance_valid(_light) and impact_light_energy > 0.0 and is_instance_valid(SystemUtil.vfx_system):
		if _light_tween != null and _light_tween.is_valid():
			_light_tween.kill()
		if SystemUtil.vfx_system.request_light_slot(_light, impact_light_energy):
			_light_tween = create_tween()
			_light_tween.tween_property(_light, "light_energy", 0.0, minf(0.25, duration))
			_light_tween.tween_callback(_deactivate_light)

	# 4. 投射地面贴花 (如有配置)
	if ground_decal_scene and get_parent():
		var decal = ground_decal_scene.instantiate()
		get_parent().add_child(decal)
		if decal.is_inside_tree():
			decal.global_position = global_position
		else:
			decal.queue_free()

func _process(delta: float) -> void:
	if not _is_playing:
		return
	_elapsed += delta
	if auto_recycle and _elapsed >= duration:
		stop()

func _deactivate_light() -> void:
	if _light_tween != null and _light_tween.is_valid():
		_light_tween.kill()
	_light_tween = null
	if is_instance_valid(_light):
		if is_instance_valid(SystemUtil.vfx_system):
			SystemUtil.vfx_system.release_light_slot(_light)
		else:
			_light.visible = false


func _exit_tree() -> void:
	_deactivate_light()


func stop() -> void:
	_is_playing = false
	set_process(false)
	_deactivate_light()
	if is_instance_valid(SystemUtil.vfx_system):
		SystemUtil.vfx_system.recycle_vfx(self)
	else:
		queue_free()

func reset_for_pool() -> void:
	_is_playing = false
	_elapsed = 0.0
	set_process(false)
	visible = false
	_deactivate_light()
