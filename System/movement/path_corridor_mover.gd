class_name PathCorridorMover
extends RefCounted

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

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

static var use_sampled_position := "--reuse-mover-sample" in OS.get_cmdline_user_args() and "--legacy-mover-sample" not in OS.get_cmdline_user_args()

const PoseStore = preload("res://System/unit_system/enemy_pose_store.gd")
var pose_store: PoseStore
var pose_slot := -1
var pose_authority := false
# A scene-owned row mirrors the most recent simulation sample in a separate
# store. The Node3D remains the authority for all external readers.
var scene_sample := false
var native_revision := -1
var native_moved := false
var range_bound := false
var _held_in_range := false
var _resume_pending := false
static var advancing_ranges := 0
# The built-in animation consumer always runs before optional content listeners.
# Keep it separate so the hot path can check has_connections without arrays.
var animation_sink: Callable:
	set(value):
		if animation_sink != value and range_bound:
			restore_motion()
		animation_sink = value
static var native_holds := CombatRuntime.has(&"native-holds")


func set_crowd_hold(enemy: Object, held: bool) -> bool:
	if not native_holds or advancing_ranges != 0 or not range_bound or not pose_authority or enemy._ap != null:
		return false
	if not held and not _held_in_range:
		return false
	if not pose_store.native.has_method(&"hold_range"):
		return false
	if locomotion_updated.has_connections():
		return false
	if not pose_store.native.hold_range(pose_slot, pose_store.generations[pose_slot], held):
		return false
	_held_in_range = held
	_resume_pending = not held
	_has_motion_sample = false
	if held:
		_smoothed_speed = 0.0
		_emit_locomotion_if_changed(0.0, 0.0, false, false)
	return true


func release_scene_sample() -> void:
	if not scene_sample:
		return
	restore_motion()
	pose_store.release(pose_slot, pose_store.generations[pose_slot])
	pose_store = null
	pose_slot = -1
	scene_sample = false


func restore_motion() -> void:
	if range_bound:
		range_bound = false
		var read_speeds := _resume_pending or not _held_in_range
		_held_in_range = false
		if read_speeds:
			_resume_pending = false
			var speeds: Vector2 = pose_store.native.resumed_speed_at(pose_slot)
			if speeds.x >= 0.0:
				_last_emitted_speed = speeds.x
				_last_emitted_desired = speeds.y
				_last_emitted_moving = true
				_last_emitted_can_move = true
				_has_motion_sample = true
		progress = pose_store.native.distance_at(pose_slot)
		var state: Vector3 = pose_store.native.finish_range(pose_slot)
		_cached_yaw = state.x
		_smoothed_speed = state.y
		_seg_cursor = int(state.z)
		native_moved = true
	if native_moved:
		_prev_world_pos = pose_store.get_world_position(pose_slot)
		_move_direction = pose_store.native.direction(pose_slot)
		native_moved = false
	native_revision = -1


static var callback_revision := 0

var _body: Node3D = null
var _baked_path: BakedPathDataScript = null
var _route_world: RefCounted
var _route_handle := 0
var _seg_cursor: int = 0

var progress: float = 0.0:
	get:
		if _route_world != null:
			return _route_world.route_progress(_route_handle)
		return pose_store.native.distance_at(pose_slot) if range_bound else progress
	set(value):
		if _route_world != null:
			snap_to_distance(value)
			return
		if range_bound:
			restore_motion()
		progress = value
var lane_offset: float = 0.0:
	set(value):
		if range_bound:
			restore_motion()
		lane_offset = value
var v_offset: float = 0.0:
	set(value):
		if range_bound:
			restore_motion()
		v_offset = value
var use_model_front: bool = true:
	set(value):
		if range_bound:
			restore_motion()
		use_model_front = value
var look_ahead_distance: float = DEFAULT_LOOK_AHEAD:
	set(value):
		if range_bound:
			restore_motion()
		look_ahead_distance = value
var turn_speed: float = DEFAULT_TURN_SPEED:
	set(value):
		if range_bound:
			restore_motion()
		turn_speed = value
var finish_ratio: float = DEFAULT_FINISH_RATIO:
	set(value):
		if range_bound:
			restore_motion()
		finish_ratio = value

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


## Legacy movement effects can use an ordinary Enemy facade. The shared
## path is for closest-point queries only. TDCombatWorld owns its progress.
func bind_world_route(body: Node3D, world: RefCounted, handle: int, path: BakedPathDataScript = null) -> void:
	_body = body
	_route_world = world
	_route_handle = handle
	_baked_path = path
	if world != null:
		lane_offset = world.route_lane(handle)
		v_offset = world.route_height(handle)


func set_baked_path(baked_path: BakedPathDataScript, p_lane_offset: float = 0.0, snap_to_progress: bool = true) -> void:
	restore_motion()
	_baked_path = baked_path
	lane_offset = p_lane_offset
	_seg_cursor = 0
	if snap_to_progress:
		snap_to_distance(progress)


func get_baked_path() -> BakedPathDataScript:
	return _baked_path


func get_total_length() -> float:
	if _route_world != null:
		return _route_world.route_length()
	return _baked_path.total_length if _baked_path != null else 0.0


func get_progress_ratio() -> float:
	var total := get_total_length()
	if total <= 0.001:
		return 0.0
	return clampf(progress / total, 0.0, 1.0)


func set_progress_distance(dist: float) -> void:
	if _route_world != null:
		snap_to_distance(dist)
		return
	progress = maxf(0.0, dist)
	snap_to_distance(progress)


func set_progress_ratio(ratio: float) -> void:
	var total := get_total_length()
	if total > 0.001:
		set_progress_distance(clampf(ratio, 0.0, 1.0) * total)


func get_move_direction() -> Vector3:
	return pose_store.native.direction(pose_slot) if native_moved or range_bound else _move_direction


func reset_motion_sample(capture_position := true) -> void:
	restore_motion()
	_has_motion_sample = false
	if capture_position and not use_sampled_position and is_instance_valid(_body) and _body.is_inside_tree():
		_prev_world_pos = _body.global_position


func reset_for_idle(desired_speed: float, can_move: bool) -> void:
	restore_motion()
	_smoothed_speed = 0.0
	_has_motion_sample = false
	_emit_locomotion_if_changed(0.0, desired_speed, false, can_move)


func snap_to_distance(dist: float) -> void:
	if _route_world != null:
		if _route_world.set_route_distance(_route_handle, dist, lane_offset, v_offset) and is_instance_valid(_body):
			_prev_world_pos = _route_world.position_at(_route_handle)
			_cached_yaw = _route_world.route_yaw(_route_handle)
			_move_direction = Vector3(sin(_cached_yaw), 0, cos(_cached_yaw))
			_has_motion_sample = _body.is_inside_tree()
			var pose := Transform3D(Basis(Vector3.UP, _cached_yaw).scaled(_body.scale), _prev_world_pos)
			if _has_motion_sample:
				_body.global_transform = pose
			else:
				_body.transform = pose
		return
	restore_motion()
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
		if pose_store != null:
			pose_store.publish(pose_slot, _body.global_transform, progress, 0.0)
		_sync_spatial_cell_if_changed(pos)
	else:
		_body.position = pos
		_body.rotation.y = _cached_yaw
	_prev_world_pos = pos
	_has_motion_sample = _body.is_inside_tree()


func step(delta: float, desired_speed: float, is_moving: bool, can_move: bool, speed_multiplier: float = 1.0) -> void:
	if native_moved or range_bound:
		restore_motion()
	if not is_moving or not can_move:
		_smoothed_speed = 0.0
		_has_motion_sample = false
		_emit_locomotion_if_changed(0.0, desired_speed if can_move else 0.0, false, can_move)
		return

	if not is_instance_valid(_body) or not _body.is_inside_tree():
		return

	if not _has_motion_sample:
		_prev_world_pos = pose_store.get_world_position(pose_slot) if pose_authority else _body.global_position
		_has_motion_sample = true

	var sampled_position := Vector3.ZERO
	var step_speed: float = maxf(0.0, desired_speed) * maxf(0.0, speed_multiplier)
	progress += delta * step_speed

	if _baked_path != null and _baked_path.is_valid_path():
		_seg_cursor = _baked_path.sample_pose_into(progress, _seg_cursor, lane_offset, look_ahead_distance, self)
		var target_pos: Vector3 = _sampled_pos
		target_pos.y += v_offset
		commit_sample(delta, desired_speed, step_speed, target_pos)
		return
	elif use_sampled_position:
		sampled_position = _body.global_position

	if not use_sampled_position:
		sampled_position = _body.global_position
	var actual_spd: float = _sample_horizontal_speed(delta, step_speed, sampled_position)
	_emit_locomotion_if_changed(actual_spd, desired_speed, true, true)


func commit_sample(delta: float, desired_speed: float, step_speed: float, target_pos: Vector3) -> void:
	var sampled_position := Vector3.ZERO
	var steer_dir: Vector3 = _sampled_steer
	_move_direction = steer_dir
	var target_yaw: float = _direction_to_yaw(steer_dir)
	var eff_turn: float = turn_speed if turn_speed > 0.0 else DEFAULT_TURN_SPEED
	_cached_yaw = lerp_angle(_cached_yaw, target_yaw, clampf(delta * eff_turn, 0.0, 1.0))
	var basis := Basis.from_euler(Vector3(0.0, _cached_yaw, 0.0)).scaled(_cached_scale)
	var pose := Transform3D(basis, target_pos)
	if not pose_authority:
		_body.global_transform = pose
	if pose_store != null:
		pose_store.publish(pose_slot, pose, progress, delta)
	_sync_spatial_cell_if_changed(target_pos)
	if use_sampled_position or pose_authority:
		sampled_position = target_pos
	if not _finish_emitted and get_progress_ratio() >= finish_ratio:
		_finish_emitted = true
		if pose_authority:
			pose_store.sync_actor_pose(_body, pose_slot)
		callback_revision += 1
		path_progress_reached_end.emit(get_progress_ratio())
		if not is_instance_valid(_body) or not _body.is_inside_tree():
			return
		if use_sampled_position or pose_authority:
			sampled_position = _body.global_position
	if not use_sampled_position and not pose_authority:
		sampled_position = _body.global_position
	var actual_spd: float = _sample_horizontal_speed(delta, step_speed, sampled_position)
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
		callback_revision += 1
		if animation_sink.is_valid():
			animation_sink.call(actual_speed, desired_speed, is_moving, can_move)
		if locomotion_updated.has_connections():
			locomotion_updated.emit(actual_speed, desired_speed, is_moving, can_move)


func _sample_horizontal_speed(delta: float, reference_speed: float, cur_pos: Vector3) -> float:
	if delta <= 0.0:
		return 0.0
	var offset := Vector2(cur_pos.x - _prev_world_pos.x, cur_pos.z - _prev_world_pos.z)
	var horiz_dist := offset.length()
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
