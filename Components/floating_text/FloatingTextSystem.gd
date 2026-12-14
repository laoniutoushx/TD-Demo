class_name FloatingTextSystem
extends Node3D

@export var floating_text_scene: PackedScene
@export var pool_size := 10
@export var max_pool_size := 32
var available_texts: Array[Node3D] = []

const MAX_NEW_DAMAGE_TEXTS_PER_TICK := 8
const NORMAL_MERGE_WINDOW_MS := 380
const CRIT_MERGE_WINDOW_MS := 220
const MAX_BUCKET_LIFETIME_MS := 1150
const FAN_OFFSETS: Array[Vector3] = [
	Vector3(0.0, 0.0, 0.0),
	Vector3(-0.42, 0.14, 0.15),
	Vector3(0.42, 0.14, -0.15),
	Vector3(-0.28, 0.30, -0.22),
	Vector3(0.28, 0.30, 0.22),
]

var _active_buckets: Dictionary = {} # bucket_key -> { "node": Node3D, "created_ms": int, "last_ms": int }
# Fan positions survive recycling. Only live buckets can merge another
# hit when the allocation budget is exhausted. Count all damage channels.
const CHANNEL_BITS := {&"phys_normal": 1, &"magic_normal": 2, &"pure": 4, &"phys_crit": 8, &"spell_crit": 16}
var _bucket_channels: Dictionary = {}
var _target_fan_slots: Dictionary = {} # target_id -> int
# Revisit a bounded number of historic fan offsets per frame during long waves.
var _fan_ids: Array[int] = []
var _fan_cursor := 0
var _active_instances: Array[Node3D] = []
var _spawn_budget_phys_frame: int = -1
var _spawn_budget_proc_frame: int = -1
var _spawn_budget_used: int = 0


func _ready() -> void:
	SystemUtil.floating_text_system = self
	set_process(false)
	for i in mini(pool_size, max_pool_size):
		available_texts.append(_create_instance())


func _process(delta: float) -> void:
	for i in mini(_fan_ids.size(), 16):
		if _fan_cursor >= _fan_ids.size():
			_fan_cursor = 0
		var id := _fan_ids[_fan_cursor]
		if is_instance_id_valid(id):
			_fan_cursor += 1
		else:
			_target_fan_slots.erase(id)
			_fan_ids[_fan_cursor] = _fan_ids.back()
			_fan_ids.pop_back()
	if _active_instances.is_empty():
		set_process(false)
		return
	for i in range(_active_instances.size() - 1, -1, -1):
		var inst := _active_instances[i]
		if not is_instance_valid(inst) or not inst.step_analytic(delta):
			_active_instances.remove_at(i)
	if _active_instances.is_empty():
		set_process(false)


func _create_instance() -> Node3D:
	var instance = floating_text_scene.instantiate()
	instance.recycled.connect(_recycle_instance)
	add_child(instance)
	return instance


func spawn(position: Vector3, text: String, color: Color = Color.WHITE, damage_type: DamageCtx.DamageType = DamageCtx.DamageType.NORMAL) -> void:
	if available_texts.is_empty() and get_child_count() >= max_pool_size:
		return
	var instance: Node3D = available_texts.pop_back() if not available_texts.is_empty() else _create_instance()
	instance.global_position = position + Vector3(0, 1.5, 0)
	instance.setup(text, color, damage_type)
	if not _active_instances.has(instance):
		_active_instances.append(instance)
	set_process(true)


func _drop_bucket(key: String, entry: Dictionary) -> void:
	_active_buckets.erase(key)
	var id: int = entry.target_id
	var left: int = _bucket_channels[id] & ~int(entry.channel_bit)
	if left == 0:
		_bucket_channels.erase(id)
		# Native fan offsets belong to the active buckets for this generation.
		# They never enter the ObjectID sweep.
		if id < 0:
			_target_fan_slots.erase(id)
	else:
		_bucket_channels[id] = left


func normal_damage_saturated(target_id: int) -> bool:
	return not _bucket_channels.has(target_id) and normal_budget_full()


func normal_budget_full() -> bool:
	return (
		(available_texts.is_empty() and get_child_count() >= max_pool_size)
		or (_spawn_budget_used >= MAX_NEW_DAMAGE_TEXTS_PER_TICK
			and Engine.get_physics_frames() == _spawn_budget_phys_frame
			and Engine.get_process_frames() == _spawn_budget_proc_frame))


func spawn_damage(
	target: Node,
	position: Vector3,
	amount: float,
	damage_type: DamageCtx.DamageType = DamageCtx.DamageType.NORMAL,
	damage_category: DamageCtx.DamageCategory = DamageCtx.DamageCategory.AUTO
) -> Node3D:
	var target_id := preload("res://System/combat/unit_reference.gd").hit_key(target) if is_instance_valid(target) else 0
	return spawn_damage_key(target_id, position, amount, damage_type, damage_category)


## Ordinary actors keep their ObjectID. Native consumers pass -handle, so
## renting another script view of the same generation merges into one fan.
func spawn_damage_key(
	target_id: int,
	position: Vector3,
	amount: float,
	damage_type: DamageCtx.DamageType = DamageCtx.DamageType.NORMAL,
	damage_category: DamageCtx.DamageCategory = DamageCtx.DamageCategory.AUTO
) -> Node3D:
	if amount <= 0.0:
		return null
	# A target without a fan slot cannot own a mergeable bucket. Existing
	# targets still try to merge even after both spawn limits are reached.
	if not _target_fan_slots.has(target_id):
		if available_texts.is_empty() and get_child_count() >= max_pool_size:
			return null
		if (_spawn_budget_used >= MAX_NEW_DAMAGE_TEXTS_PER_TICK
				and damage_type != DamageCtx.DamageType.CRITICAL and damage_type != DamageCtx.DamageType.SPELL_CRITICAL
				and Engine.get_physics_frames() == _spawn_budget_phys_frame
				and Engine.get_process_frames() == _spawn_budget_proc_frame):
			return null
	var channel := _resolve_channel(damage_type, damage_category)
	var bkey := "%d:%s" % [target_id, String(channel)]
	var now_ms := Time.get_ticks_msec()
	var is_crit_ch := channel == &"phys_crit" or channel == &"spell_crit"
	var window_ms := CRIT_MERGE_WINDOW_MS if is_crit_ch else NORMAL_MERGE_WINDOW_MS

	if target_id != 0 and _active_buckets.has(bkey):
		var entry: Dictionary = _active_buckets[bkey]
		var inst: Variant = entry.get("node")
		var within_window := (now_ms - int(entry.get("last_ms", 0))) <= window_ms
		var within_cap := (now_ms - int(entry.get("created_ms", 0))) <= MAX_BUCKET_LIFETIME_MS
		if is_instance_valid(inst) and (inst as Node3D).visible and within_window and within_cap:
			inst.accumulate_hit(amount, position + Vector3(0.0, 1.5, 0.0))
			entry["last_ms"] = now_ms
			return inst as Node3D
		_drop_bucket(bkey, entry)

	if available_texts.is_empty() and get_child_count() >= max_pool_size:
		return null
	var cur_phys := Engine.get_physics_frames()
	var cur_proc := Engine.get_process_frames()
	if cur_phys != _spawn_budget_phys_frame or cur_proc != _spawn_budget_proc_frame:
		_spawn_budget_phys_frame = cur_phys
		_spawn_budget_proc_frame = cur_proc
		_spawn_budget_used = 0
	if not is_crit_ch:
		if _spawn_budget_used >= MAX_NEW_DAMAGE_TEXTS_PER_TICK:
			return null
		_spawn_budget_used += 1
	if target_id > 0 and not _target_fan_slots.has(target_id):
		_fan_ids.append(target_id)
	var slot_idx: int = int(_target_fan_slots.get(target_id, 0))
	_target_fan_slots[target_id] = (slot_idx + 1) % FAN_OFFSETS.size()
	var fan_off: Vector3 = FAN_OFFSETS[slot_idx]

	var instance: Node3D = available_texts.pop_back() if not available_texts.is_empty() else _create_instance()
	instance.global_position = position + Vector3(0.0, 1.5, 0.0)
	instance.setup_damage_bucket(bkey, channel, amount, damage_type, damage_category, fan_off)
	if not _active_instances.has(instance):
		_active_instances.append(instance)
	set_process(true)
	if target_id != 0:
		var bit: int = CHANNEL_BITS[channel]
		_bucket_channels[target_id] = int(_bucket_channels.get(target_id, 0)) | bit
		_active_buckets[bkey] = {
			"target_id": target_id,
			"channel_bit": bit,
			"node": instance,
			"created_ms": now_ms,
			"last_ms": now_ms,
		}
	return instance


func _resolve_channel(damage_type: DamageCtx.DamageType, damage_category: DamageCtx.DamageCategory) -> StringName:
	if damage_type == DamageCtx.DamageType.SPELL_CRITICAL:
		return &"spell_crit"
	if damage_type == DamageCtx.DamageType.CRITICAL:
		return &"phys_crit"
	if damage_category == DamageCtx.DamageCategory.PURE:
		return &"pure"
	if damage_category == DamageCtx.DamageCategory.MAGICAL:
		return &"magic_normal"
	return &"phys_normal"


func _recycle_instance(instance: Node3D) -> void:
	if is_instance_valid(instance) and "bucket_key" in instance:
		var bkey: String = str(instance.get("bucket_key"))
		if not bkey.is_empty() and _active_buckets.has(bkey):
			var entry: Dictionary = _active_buckets[bkey]
			if entry.get("node") == instance:
				_drop_bucket(bkey, entry)
	if available_texts.size() >= max_pool_size:
		instance.queue_free()
	elif not available_texts.has(instance):
		available_texts.append(instance)


func reset_session() -> void:
	_active_buckets.clear()
	_bucket_channels.clear()
	_target_fan_slots.clear()
	_fan_ids.clear()
	_fan_cursor = 0
	_active_instances.clear()
	_spawn_budget_phys_frame = -1
	_spawn_budget_proc_frame = -1
	_spawn_budget_used = 0
	set_process(false)
	available_texts.clear()
	for instance in get_children():
		instance.reset_for_pool()
		_recycle_instance(instance)
