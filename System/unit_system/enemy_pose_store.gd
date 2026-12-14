class_name EnemyPoseStore
extends RefCounted

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

## Stable handles survive simulation swap-removal. The actor remains authoritative
## in shadow mode, including direct transform writes outside the mover.
var native: Variant
var direct := false
var _native_columns := false
var _position_column := false
var transforms: Array[Transform3D] = []
var velocities := PackedVector3Array()
var distances := PackedFloat64Array()
var cells: Array[Vector2i] = []
var generations := PackedInt64Array()
var _free := PackedInt32Array()
var _free_count := 0
var _owners := PackedInt64Array()


func _init() -> void:
	if ClassDB.class_exists(&"TDEnemyPoses"):
		native = ClassDB.instantiate(&"TDEnemyPoses")
		_position_column = native.has_method(&"position_at")
		_native_columns = native.has_method(&"write_pose")
		direct = native.has_method(&"direction") and CombatRuntime.has(&"pose-authority")


# Called once before any actor is exposed. Preserve the dynamic path for
# non-campaign users and overflow. Reused slots never shrink the free list.
func reserve(capacity: int) -> void:
	if capacity <= 0 or not transforms.is_empty():
		return
	transforms.resize(capacity)
	velocities.resize(capacity)
	distances.resize(capacity)
	cells.resize(capacity)
	generations.resize(capacity)
	generations.fill(1)
	_owners.resize(capacity)
	_free.resize(capacity)
	_free_count = capacity
	for index in capacity:
		_free[index] = capacity - index - 1
	if native != null:
		native.publish(capacity - 1, 0, Transform3D.IDENTITY)


func attach(actor: Node3D, progress: float) -> int:
	var slot := transforms.size()
	if _free_count == 0:
		_free.append(0)
		transforms.append(Transform3D.IDENTITY)
		velocities.append(Vector3.ZERO)
		distances.append(0.0)
		cells.append(Vector2i.ZERO)
		generations.append(1)
		_owners.append(0)
	else:
		_free_count -= 1
		slot = _free[_free_count]
	_owners[slot] = actor.get_instance_id()
	publish(slot, actor.global_transform, progress, 0.0)
	return slot


func publish(slot: int, pose: Transform3D, progress: float, delta: float) -> void:
	var p := pose.origin
	velocities[slot] = (p - transforms[slot].origin) / delta if delta > 0.0 else Vector3.ZERO
	transforms[slot] = pose
	distances[slot] = progress
	cells[slot] = Vector2i(floori(p.x / 8.0), floori(p.z / 8.0))
	if _native_columns:
		native.write_pose(slot, generations[slot], pose, progress, delta)
	elif native != null:
		native.publish(slot, generations[slot], pose)


func release(slot: int, generation: int) -> void:
	if slot < 0 or slot >= generations.size() or generations[slot] != generation or not _owners[slot]:
		return
	_owners[slot] = 0
	generations[slot] += 1
	_free[_free_count] = slot
	_free_count += 1
	if native != null:
		native.publish(slot, 0, Transform3D.IDENTITY)


func get_velocity(slot: int) -> Vector3:
	return native.velocity_at(slot) if direct and _native_columns else velocities[slot]


func get_progress(slot: int) -> float:
	return native.distance_at(slot) if direct and _native_columns else distances[slot]


func get_world_transform(slot: int) -> Transform3D:
	return native.pose(slot) if direct else transforms[slot]


func get_world_position(slot: int) -> Vector3:
	return native.position_at(slot) if direct and _position_column else get_world_transform(slot).origin


func sync_actor_pose(actor: Node3D, slot: int) -> void:
	if _owners[slot] == actor.get_instance_id():
		actor.global_transform = get_world_transform(slot)


func teleport(actor: Node3D, slot: int, pose: Transform3D, progress: float) -> void:
	if _owners[slot] == actor.get_instance_id():
		publish(slot, pose, progress, 0.0)
		sync_actor_pose(actor, slot)
