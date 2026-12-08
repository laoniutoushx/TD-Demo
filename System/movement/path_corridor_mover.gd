class_name PathCorridorMover
extends RefCounted

## Single-responsibility path-corridor movement & steering component.
## Advances distance along a shared BakedPathData with O(1) cursor lookup,
## lateral lane offset, look-ahead yaw smoothing, and real XZ speed sampling.
## Emits signals so domain units react without coupling to path math.

signal path_progress_reached_end(ratio: float)
signal locomotion_updated(actual_speed: float, desired_speed: float, is_moving: bool, can_move: bool)

const BakedPathDataScript = preload("res://System/movement/baked_path_data.gd")

const DEFAULT_TURN_SPEED := 9.0
const DEFAULT_LOOK_AHEAD := 1.6
const DEFAULT_FINISH_RATIO := 0.98

var _body: Node3D = null
var _baked_path: BakedPathDataScript = null
var _seg_cursor: int = 0

var progress: float = 0.0
var lane_offset: float = 0.0
var v_offset: float = 0.0
var use_model_front: bool = true
var look_ahead_distance: float = DEFAULT_LOOK_AHEAD
var turn_speed: float = DEFAULT_TURN_SPEED
var finish_ratio: float = DEFAULT_FINISH_RATIO

var _finish_emitted: bool = false
var _prev_world_pos: Vector3 = Vector3.ZERO
var _has_motion_sample: bool = false
var _smoothed_speed: float = 0.0
var _move_direction: Vector3 = Vector3.FORWARD
var _sampled_pos: Vector3 = Vector3.ZERO
var _sampled_steer: Vector3 = Vector3.FORWARD
var _cached_scale: Vector3 = Vector3.ONE
var _cached_yaw: float = 0.0
var _last_emitted_speed: float = -1.0
var _last_emitted_desired: float = -1.0
var _last_emitted_moving: bool = false
var _last_emitted_can_move: bool = true
var _is_enemy_body: bool = false
var _last_spatial_cx: int = -999999
var _last_spatial_cz: int = -999999
var _spatial_index_ref: WeakRef = null


func bind_body(body: Node3D) -> void:
	_body = body
	_last_spatial_cx = -999999
	_last_spatial_cz = -999999
	_is_enemy_body = is_instance_valid(body) and body.is_in_group(&"enemy")
	if is_instance_valid(body):
		var s := body.scale
		_cached_scale = Vector3(
			s.x if absf(s.x) > 0.0001 else 1.0,
			s.y if absf(s.y) > 0.0001 else 1.0,
			s.z if absf(s.z) > 0.0001 else 1.0
		)
		_cached_yaw = body.rotation.y
	reset_motion_sample()


func set_baked_path(baked_path: BakedPathDataScript, p_lane_offset: float = 0.0, snap_to_progress: bool = true) -> void:
	_baked_path = baked_path
	lane_offset = p_lane_offset
	_seg_cursor = 0
	if snap_to_progress:
		snap_to_distance(progress)


func get_baked_path() -> BakedPathDataScript:
	return _baked_path


func get_total_length() -> float:
	return _baked_path.total_length if _baked_path != null else 0.0


func get_progress_ratio() -> float:
	if _baked_path == null or _baked_path.total_length <= 0.001:
		return 0.0
	return clampf(progress / _baked_path.total_length, 0.0, 1.0)


func set_progress_distance(dist: float) -> void:
	progress = maxf(0.0, dist)
	snap_to_distance(progress)


func set_progress_ratio(ratio: float) -> void:
	if _baked_path != null and _baked_path.total_length > 0.001:
		progress = clampf(ratio, 0.0, 1.0) * _baked_path.total_length
		snap_to_distance(progress)


func get_move_direction() -> Vector3:
	return _move_direction


func reset_motion_sample() -> void:
	_has_motion_sample = false
	if is_instance_valid(_body) and _body.is_inside_tree():
		_prev_world_pos = _body.global_position


func reset_for_idle(desired_speed: float, can_move: bool) -> void:
	_smoothed_speed = 0.0
	_has_motion_sample = false
	_emit_locomotion_if_changed(0.0, desired_speed, false, can_move)


func snap_to_distance(dist: float) -> void:
	if _baked_path == null or not _baked_path.is_valid_path() or not is_instance_valid(_body):
		return
	_seg_cursor = _baked_path.sample_pose_into(dist, _seg_cursor, lane_offset, look_ahead_distance, self)
	var pos: Vector3 = _sampled_pos
	pos.y += v_offset
	var steer_dir: Vector3 = _sampled_steer
	_move_direction = steer_dir
	_cached_yaw = _direction_to_yaw(steer_dir)
	if _body.is_inside_tree():
		_body.global_transform = Transform3D(Basis.from_euler(Vector3(0.0, _cached_yaw, 0.0)).scaled(_cached_scale), pos)
		_sync_spatial_cell_if_changed(pos)
	else:
		_body.position = pos
		_body.rotation.y = _cached_yaw
	_prev_world_pos = pos
	_has_motion_sample = _body.is_inside_tree()


func step(delta: float, desired_speed: float, is_moving: bool, can_move: bool, speed_multiplier: float = 1.0) -> void:
	if not is_moving or not can_move:
		_smoothed_speed = 0.0
		_has_motion_sample = false
		_emit_locomotion_if_changed(0.0, desired_speed if can_move else 0.0, false, can_move)
		return

	if not is_instance_valid(_body) or not _body.is_inside_tree():
		return

	if not _has_motion_sample:
		_prev_world_pos = _body.global_position
		_has_motion_sample = true

	var step_speed: float = maxf(0.0, desired_speed) * maxf(0.0, speed_multiplier)
	progress += delta * step_speed

	if _baked_path != null and _baked_path.is_valid_path():
		_seg_cursor = _baked_path.sample_pose_into(progress, _seg_cursor, lane_offset, look_ahead_distance, self)
		var target_pos: Vector3 = _sampled_pos
		target_pos.y += v_offset
		var steer_dir: Vector3 = _sampled_steer
		_move_direction = steer_dir
		var target_yaw: float = _direction_to_yaw(steer_dir)
		var eff_turn: float = turn_speed if turn_speed > 0.0 else DEFAULT_TURN_SPEED
		_cached_yaw = lerp_angle(_cached_yaw, target_yaw, clampf(delta * eff_turn, 0.0, 1.0))
		_body.global_transform = Transform3D(Basis.from_euler(Vector3(0.0, _cached_yaw, 0.0)).scaled(_cached_scale), target_pos)
		_sync_spatial_cell_if_changed(target_pos)

		if not _finish_emitted and get_progress_ratio() >= finish_ratio:
			_finish_emitted = true
			path_progress_reached_end.emit(get_progress_ratio())

	var actual_spd: float = _sample_horizontal_speed(delta, step_speed)
	_emit_locomotion_if_changed(actual_spd, desired_speed, true, true)


func _emit_locomotion_if_changed(actual_speed: float, desired_speed: float, is_moving: bool, can_move: bool) -> void:
	if (
		is_moving != _last_emitted_moving
		or can_move != _last_emitted_can_move
		or absf(actual_speed - _last_emitted_speed) > 0.15
		or absf(desired_speed - _last_emitted_desired) > 0.15
	):
		_last_emitted_speed = actual_speed
		_last_emitted_desired = desired_speed
		_last_emitted_moving = is_moving
		_last_emitted_can_move = can_move
		locomotion_updated.emit(actual_speed, desired_speed, is_moving, can_move)


func _sample_horizontal_speed(delta: float, reference_speed: float) -> float:
	if delta <= 0.0 or not is_instance_valid(_body):
		return 0.0
	var cur_pos: Vector3 = _body.global_position
	var horiz_dist: float = Vector2(cur_pos.x - _prev_world_pos.x, cur_pos.z - _prev_world_pos.z).length()
	_prev_world_pos = cur_pos
	var raw_speed: float = horiz_dist / delta
	var teleport_limit: float = maxf(reference_speed, 10.0) * 4.0
	if raw_speed > teleport_limit:
		raw_speed = reference_speed
	if _smoothed_speed <= 0.001 and raw_speed > 0.001:
		_smoothed_speed = raw_speed
	else:
		_smoothed_speed = lerpf(_smoothed_speed, raw_speed, clampf(delta * 20.0, 0.0, 1.0))
	return _smoothed_speed


func _direction_to_yaw(dir: Vector3) -> float:
	if use_model_front:
		return atan2(dir.x, dir.z)
	return atan2(-dir.x, -dir.z)


func _sync_spatial_cell_if_changed(pos: Vector3) -> void:
	if not _is_enemy_body:
		return
	var cx := floori(pos.x * 0.125)
	var cz := floori(pos.z * 0.125)
	if cx == _last_spatial_cx and cz == _last_spatial_cz:
		return
	var idx: Variant = _spatial_index_ref.get_ref() if _spatial_index_ref != null else null
	if idx == null:
		if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
			idx = SystemUtil.skill_system.spatial_index
			_spatial_index_ref = weakref(idx)
		else:
			return
	_last_spatial_cx = cx
	_last_spatial_cz = cz
	idx.update_unit(&"enemy", (_body as Variant) as BaseUnit)
