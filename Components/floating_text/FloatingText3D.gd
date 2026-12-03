extends Node3D

signal recycled(instance: Node3D)

var _animation_tween: Tween
var _flash_tween: Tween

@export_group("基本设置")
@export var float_speed: float = 4.2
@export var gravity: float = 8.0
@export var lifetime: float = 0.95
@export var horizontal_variance: float = 0.45
@export var horizontal_force: float = 1.1
@export var max_merge_duration: float = 1.15

@export_group("缩放与打击感")
@export var initial_scale: float = 0.35
@export var max_scale: float = 1.32
@export var final_scale: float = 1.0
@export var scale_up_time: float = 0.07
@export var scale_down_time: float = 0.14
@export var wobble_strength: float = 0.16
@export var wobble_speed: float = 6.0

@export_group("暴击效果增强")
@export var crit_float_speed_multiplier: float = 1.28
@export var crit_max_scale: float = 1.75
@export var spell_crit_max_scale: float = 1.85
@export var crit_wobble_strength: float = 0.28
@export var crit_scale_up_time: float = 0.07
@export var crit_horizontal_force: float = 1.45
@export var crit_flash_count: int = 2

var velocity: Vector3 = Vector3.ZERO
var time_passed: float = 0.0
var random_direction: Vector3 = Vector3.ZERO
var is_critical: bool = false
var is_spell_crit: bool = false
var bucket_key: String = ""
var accumulated_value: float = 0.0
var hit_count: int = 1
var channel: StringName = &"phys_normal"
var _base_color: Color = Color(1.0, 0.99, 0.96, 1.0)
var _base_outline: Color = Color(0.04, 0.04, 0.07, 0.95)
var _prefix: String = ""
var _suffix: String = ""
var _peak_scale: float = 1.32
var _stable_scale: float = 1.0
var _merge_elapsed: float = 0.0
var _is_damage_mode: bool = false

@onready var label: Label3D = $Label3D


func setup(text: String, color: Color = Color.WHITE, damage_type: int = DamageCtx.DamageType.NORMAL, direction: Vector2 = Vector2.ZERO) -> void:
	reset_for_pool()
	set_physics_process(true)
	visible = true
	_is_damage_mode = false
	_prefix = ""
	_suffix = ""
	_base_outline = Color(0.04, 0.04, 0.07, 0.95)
	_apply_type_flags(damage_type)
	_base_color = color
	if damage_type == DamageCtx.DamageType.CRITICAL and color == Color.WHITE:
		_base_color = Color(1.0, 0.30, 0.18, 1.0)
	elif damage_type == DamageCtx.DamageType.SPELL_CRITICAL:
		_base_color = Color(0.88, 0.34, 1.0, 1.0)
		_base_outline = Color(0.18, 0.03, 0.26, 0.96)
	_apply_label_visual(text)
	_launch_motion(direction)
	_play_lifecycle_tween(lifetime)


func setup_damage_bucket(
	p_bucket_key: String,
	p_channel: StringName,
	amount: float,
	damage_type: int,
	_damage_category: int,
	fan_offset: Vector3 = Vector3.ZERO
) -> void:
	reset_for_pool()
	set_physics_process(true)
	visible = true
	_is_damage_mode = true
	bucket_key = p_bucket_key
	channel = p_channel
	accumulated_value = amount
	hit_count = 1
	_merge_elapsed = 0.0
	_apply_type_flags(damage_type)
	_configure_channel_palette(p_channel)
	_apply_label_visual(_format_damage_text())
	var dir := Vector2(fan_offset.x, fan_offset.z)
	_launch_motion(dir)
	global_position += fan_offset
	_play_lifecycle_tween(_effective_lifetime())


func accumulate_hit(delta_amount: float, new_world_pos: Vector3 = Vector3.INF) -> void:
	if not _is_damage_mode or delta_amount <= 0.0:
		return
	accumulated_value += delta_amount
	hit_count += 1
	if new_world_pos != Vector3.INF:
		global_position.x = lerpf(global_position.x, new_world_pos.x, 0.35)
		global_position.z = lerpf(global_position.z, new_world_pos.z, 0.35)
	velocity.y = maxf(velocity.y, 2.1)
	_apply_label_visual(_format_damage_text())
	_trigger_repunch_and_flash()
	var remaining_cap := maxf(0.28, max_merge_duration - _merge_elapsed)
	var next_life := minf(_effective_lifetime(), remaining_cap)
	_play_lifecycle_tween(next_life, true)


func _apply_type_flags(damage_type: int) -> void:
	is_spell_crit = damage_type == DamageCtx.DamageType.SPELL_CRITICAL
	is_critical = damage_type == DamageCtx.DamageType.CRITICAL or is_spell_crit
	_peak_scale = spell_crit_max_scale if is_spell_crit else (crit_max_scale if is_critical else max_scale)
	_stable_scale = 1.18 if is_critical else final_scale


func _configure_channel_palette(p_channel: StringName) -> void:
	match p_channel:
		&"phys_crit":
			_base_color = Color(1.0, 0.30, 0.18, 1.0)
			_base_outline = Color(0.24, 0.06, 0.02, 0.96)
			_prefix = "暴 "
			_suffix = "!"
			_peak_scale = crit_max_scale
			_stable_scale = 1.16
		&"spell_crit":
			_base_color = Color(0.88, 0.34, 1.0, 1.0)
			_base_outline = Color(0.18, 0.03, 0.28, 0.96)
			_prefix = "✦ "
			_suffix = "!"
			_peak_scale = spell_crit_max_scale
			_stable_scale = 1.22
		&"magic_normal":
			_base_color = Color(0.36, 0.88, 1.0, 1.0)
			_base_outline = Color(0.03, 0.10, 0.20, 0.96)
			_prefix = ""
			_suffix = ""
			_peak_scale = max_scale * 1.04
			_stable_scale = final_scale
		&"pure":
			_base_color = Color(1.0, 0.85, 0.24, 1.0)
			_base_outline = Color(0.16, 0.10, 0.02, 0.96)
			_prefix = "◆ "
			_suffix = ""
			_peak_scale = max_scale * 1.12
			_stable_scale = 1.06
		_:
			_base_color = Color(1.0, 0.99, 0.96, 1.0)
			_base_outline = Color(0.04, 0.04, 0.07, 0.95)
			_prefix = ""
			_suffix = ""
			_peak_scale = max_scale
			_stable_scale = final_scale


func _format_damage_text() -> String:
	var val_int := maxi(1, roundi(accumulated_value))
	var num_str: String
	if val_int >= 10000:
		num_str = "%.1fk" % (float(val_int) / 1000.0)
	else:
		num_str = str(val_int)
	var body := "%s%s%s" % [_prefix, num_str, _suffix]
	if hit_count >= 2:
		return "%s ×%d" % [body, hit_count]
	return body


func _effective_lifetime() -> float:
	var bonus := minf(0.35, float(hit_count - 1) * 0.06)
	var base_l := lifetime * (1.12 if is_critical else 1.0)
	return minf(max_merge_duration, base_l + bonus)


func _apply_label_visual(text: String) -> void:
	if is_instance_valid(label):
		label.text = text
		label.modulate = _base_color
		label.outline_modulate = _base_outline


func _launch_motion(direction: Vector2) -> void:
	random_direction = Vector3(
		randf_range(-1.0, 1.0),
		randf_range(0.4, 0.9),
		randf_range(-1.0, 1.0)
	).normalized() * horizontal_variance
	var current_horizontal_force = crit_horizontal_force if is_critical else horizontal_force
	var horizontal_dir := Vector3.ZERO
	if direction.length_squared() > 0.0001:
		horizontal_dir = Vector3(direction.x, 0.0, direction.y).normalized() * current_horizontal_force
	else:
		horizontal_dir = Vector3(
			randf_range(-1.0, 1.0),
			0.0,
			randf_range(-1.0, 1.0)
		).normalized() * current_horizontal_force
	var current_float_speed := float_speed * (crit_float_speed_multiplier if is_critical else 1.0)
	velocity = Vector3(
		random_direction.x + horizontal_dir.x,
		current_float_speed + random_direction.y,
		random_direction.z + horizontal_dir.z
	)
	scale = Vector3.ONE * initial_scale


func _trigger_repunch_and_flash() -> void:
	if _flash_tween and _flash_tween.is_valid():
		_flash_tween.kill()
	if is_instance_valid(label):
		label.modulate = Color.WHITE
		_flash_tween = create_tween()
		_flash_tween.tween_property(label, "modulate", _base_color, 0.07)
	scale = Vector3.ONE * (_peak_scale * 1.08)


func _play_lifecycle_tween(total_life: float, is_repunch: bool = false) -> void:
	if _animation_tween and _animation_tween.is_valid():
		_animation_tween.kill()
	_animation_tween = create_tween()
	var tween := _animation_tween
	var up_t := crit_scale_up_time if is_critical else scale_up_time
	if not is_repunch:
		tween.tween_property(self, "scale", Vector3.ONE * _peak_scale, up_t).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		if is_critical and is_instance_valid(label):
			for _i in range(crit_flash_count):
				tween.tween_property(label, "modulate", Color.WHITE, 0.035)
				tween.tween_property(label, "modulate", _base_color, 0.045)
	tween.tween_property(self, "scale", Vector3.ONE * _stable_scale, scale_down_time).set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN_OUT)
	var fade_t := maxf(0.18, total_life - up_t - scale_down_time)
	tween.tween_property(label, "modulate:a", 0.0, fade_t).set_delay(fade_t * 0.35)
	tween.tween_callback(_finish_animation)


func _physics_process(delta: float) -> void:
	time_passed += delta
	_merge_elapsed += delta
	velocity.y -= gravity * delta
	var current_wobble_strength = crit_wobble_strength if is_critical else wobble_strength
	var wobble = Vector3(
		sin(time_passed * wobble_speed) * current_wobble_strength,
		0.0,
		cos(time_passed * wobble_speed * 1.3) * current_wobble_strength
	) * delta
	global_translate(velocity * delta + wobble)


func _ready() -> void:
	reset_for_pool()


func reset_for_pool() -> void:
	if _animation_tween and _animation_tween.is_valid():
		_animation_tween.kill()
	_animation_tween = null
	if _flash_tween and _flash_tween.is_valid():
		_flash_tween.kill()
	_flash_tween = null
	time_passed = 0.0
	_merge_elapsed = 0.0
	velocity = Vector3.ZERO
	bucket_key = ""
	accumulated_value = 0.0
	hit_count = 1
	_is_damage_mode = false
	visible = false
	set_physics_process(false)


func _finish_animation() -> void:
	visible = false
	set_physics_process(false)
	recycled.emit(self)
