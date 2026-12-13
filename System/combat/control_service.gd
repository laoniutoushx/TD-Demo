class_name ControlService
extends RefCounted

signal control_changed(target: Object, capability: StringName, allowed: bool)

var _next_id: int = 1
var _entries: Dictionary = {}     # lease_id -> {target_id, capability, generation}
var _target_caps: Dictionary = {} # target_id -> {capability -> {lease_id -> true}}
var _targets: Dictionary = {}     # target_id -> WeakRef

const KNOWN_CAPABILITIES: Array[StringName] = [
	&"CanTakeDamage", &"CanTakePhysicalDamage", &"CanTakeMagicDamage",
	&"CanBeTargeted", &"CanBeTargetedByMagic", &"CanMove", &"CanCast", &"CanAttack",
]

static var direct_movement := "--direct-movement-control" in OS.get_cmdline_user_args()
const MOVE_CAPABILITY := 5 # CanMove in KNOWN_CAPABILITIES
const FLAT_LEASE_BASE := 1 << 60
const INLINE_MOVE_BASE := 1 << 61
var _inline_move := "--inline-move-lease" in OS.get_cmdline_user_args()

class UnitControls extends RefCounted:
	var counts := PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0])
	var slots: Array[int] = []
	var move_generation := 0
	var target_id: int
	var target_ref: WeakRef
	var movement_transition: Callable
	var mask_update: Callable
	var state_changed: Callable

var _flat_control := "--flat-unit-control" in OS.get_cmdline_user_args() or "--timed-control-store" in OS.get_cmdline_user_args()
var _registered_units: Dictionary = {}
var _flat_targets: Array[UnitControls] = []
var _flat_capabilities := PackedByteArray()
var _flat_generations := PackedInt64Array()
var _flat_offsets := PackedInt32Array()
var _flat_free: Array[int] = []
var _next_flat_generation := 1

func register_unit_target(target: Object, mask_update: Callable, state_changed: Callable, movement_transition := Callable()) -> void:
	if not _flat_control:
		return
	var target_id := target.get_instance_id()
	if _registered_units.has(target_id) or _target_caps.has(target_id):
		return
	var controls := UnitControls.new()
	controls.target_id = target_id
	controls.target_ref = weakref(target)
	controls.movement_transition = movement_transition
	controls.mask_update = mask_update
	controls.state_changed = state_changed
	_registered_units[target_id] = controls
	if target is Node:
		var cleanup := clear_target.bind(target_id)
		if not target.tree_exiting.is_connected(cleanup):
			target.tree_exiting.connect(cleanup, CONNECT_ONE_SHOT)

var _packed_entries := "--packed-control-leases" in OS.get_cmdline_user_args()
var _entry_target_ids := PackedInt64Array()
var _entry_capabilities: Array[StringName] = []
var _free_entry_slots: Array[int] = []


## One known capability uses its array index. Promote on mixed capabilities
## so iteration during clear preserves original notification order.
func _capability_map(tid: int) -> Dictionary:
	var entry: Variant = _target_caps.get(tid)
	if entry is Dictionary:
		return entry
	var caps := {}
	if entry is int:
		caps[KNOWN_CAPABILITIES[entry]] = entry
	_target_caps[tid] = caps
	return caps


func acquire(target: Object, capability: StringName) -> CombatTypes.Lease:
	if not is_instance_valid(target) or capability == &"":
		return CombatTypes.Lease.invalid(&"control")

	var target_id: int = target.get_instance_id()
	var controls: UnitControls = _registered_units.get(target_id)
	var cap_slot := KNOWN_CAPABILITIES.find(capability) if controls != null else -1
	if cap_slot >= 0:
		return _acquire_flat(target, controls, cap_slot)
	var was_allowed := is_allowed(target, capability)

	var lease_id: int = _next_id
	_next_id += 1
	# Control lease IDs increase across clears and are never reused.
	var lease := CombatTypes.Lease.create(lease_id, 1, &"control")
	if _packed_entries:
		var slot: int
		if _free_entry_slots.is_empty():
			slot = _entry_target_ids.size()
			_entry_target_ids.append(target_id)
			_entry_capabilities.append(capability)
		else:
			slot = _free_entry_slots.pop_back()
			_entry_target_ids[slot] = target_id
			_entry_capabilities[slot] = capability
		_entries[lease_id] = slot
	else:
		_entries[lease_id] = {"target_id": target_id, "capability": capability}
	var caps := _capability_map(target_id)
	if not caps.has(capability):
		caps[capability] = {}
	caps[capability][lease_id] = true
	_targets[target_id] = weakref(target)

	if was_allowed:
		_notify_target(target, capability, false)
	return lease


class MovementLocks extends RefCounted:
	var ids := PackedInt64Array()
	var generations := PackedInt64Array()


func acquire_registered(target: Object, locks: MovementLocks, row: int, capability: int) -> void:
	var controls: UnitControls = _registered_units[target.get_instance_id()]
	_acquire_flat(target, controls, capability, locks, row)


func acquire_movement(target: Object, locks: MovementLocks, row: int) -> void:
	var controls: UnitControls = _registered_units.get(target.get_instance_id())
	if controls != null:
		_acquire_flat(target, controls, MOVE_CAPABILITY, locks, row)
	else:
		var lease := acquire(target, &"CanMove")
		locks.ids[row] = lease.id
		locks.generations[row] = lease.generation


func release_movement(id: int, generation: int) -> void:
	if id >= INLINE_MOVE_BASE:
		_release_inline(id - INLINE_MOVE_BASE, generation)
	elif id >= FLAT_LEASE_BASE:
		_release_slot(id - FLAT_LEASE_BASE, generation)
	else:
		release(CombatTypes.Lease.create(id, generation, &"control"))


func _acquire_flat(target: Object, controls: UnitControls, capability: int,
		locks: MovementLocks = null, row := -1) -> CombatTypes.Lease:
	# The first registered movement lock lives on the existing target row.
	# Additional owners use normal flat leases and the same capability count.
	if (_inline_move and locks != null and capability == MOVE_CAPABILITY
			and controls.move_generation == 0 and controls.target_id > 0 and controls.target_id < FLAT_LEASE_BASE):
		controls.move_generation = _next_flat_generation
		_next_flat_generation += 1
		locks.ids[row] = INLINE_MOVE_BASE + controls.target_id
		locks.generations[row] = controls.move_generation
		controls.counts[capability] += 1
		if controls.counts[capability] == 1:
			_activate_capability(target, controls, capability)
		return null
	var slot: int
	if _flat_free.is_empty():
		slot = _flat_targets.size()
		_flat_targets.append(null)
		_flat_capabilities.append(0)
		_flat_generations.append(0)
		_flat_offsets.append(0)
	else:
		slot = _flat_free.pop_back()
	var generation := _next_flat_generation
	_next_flat_generation += 1
	_flat_targets[slot] = controls
	_flat_capabilities[slot] = capability
	_flat_generations[slot] = generation
	_flat_offsets[slot] = controls.slots.size()
	controls.slots.append(slot)
	controls.counts[capability] += 1
	var lease: CombatTypes.Lease
	if locks == null:
		lease = CombatTypes.Lease.create(FLAT_LEASE_BASE + slot, generation, &"control")
	else:
		# Save generation before notification, which may clear and recycle the slot.
		locks.ids[row] = FLAT_LEASE_BASE + slot
		locks.generations[row] = generation
	if controls.counts[capability] == 1:
		_activate_capability(target, controls, capability)
	return lease


# The caller has proved no other owner or external callbacks are present.
# Use the normal inline ID range so overlaps, clear and promotion stay valid.
func acquire_cohort_move(controls: UnitControls, locks: MovementLocks, row: int) -> void:
	var tid := controls.target_id
	controls.move_generation = _next_flat_generation
	_next_flat_generation += 1
	locks.ids[row] = INLINE_MOVE_BASE + tid
	locks.generations[row] = controls.move_generation
	controls.counts[MOVE_CAPABILITY] = 1
	_target_caps[tid] = MOVE_CAPABILITY
	_targets[tid] = controls.target_ref
	controls.movement_transition.call(false)


func _activate_capability(target: Object, controls: UnitControls, capability: int) -> void:
	var name := KNOWN_CAPABILITIES[capability]
	if not _target_caps.has(controls.target_id):
		_target_caps[controls.target_id] = capability
	else:
		_capability_map(controls.target_id)[name] = capability
	_targets[controls.target_id] = controls.target_ref
	if (direct_movement and capability == MOVE_CAPABILITY and controls.movement_transition.is_valid()
			and not control_changed.has_connections()):
		controls.movement_transition.call(false)
	else:
		_notify_target(target, name, false)


func _release_inline(target_id: int, generation: int) -> void:
	var controls: UnitControls = _registered_units.get(target_id)
	if controls == null or generation <= 0 or controls.move_generation != generation:
		return
	controls.move_generation = 0
	_release_capability(controls, MOVE_CAPABILITY)


func _release_flat(lease: CombatTypes.Lease) -> void:
	var slot := lease.id - FLAT_LEASE_BASE
	var generation := lease.generation
	lease.invalidate()
	_release_slot(slot, generation)


func _release_slot(slot: int, generation: int) -> void:
	if generation <= 0 or slot >= _flat_targets.size() or _flat_generations[slot] != generation:
		return
	var controls := _flat_targets[slot]
	var capability := _flat_capabilities[slot]
	var offset := _flat_offsets[slot]
	var last_slot: int = controls.slots.pop_back()
	if last_slot != slot:
		controls.slots[offset] = last_slot
		_flat_offsets[last_slot] = offset
	_free_flat_slot(slot)
	_release_capability(controls, capability)


func _release_capability(controls: UnitControls, capability: int) -> void:
	controls.counts[capability] -= 1
	if controls.counts[capability] != 0:
		return
	var name := KNOWN_CAPABILITIES[capability]
	var caps: Variant = _target_caps[controls.target_id]
	if caps is Dictionary:
		caps.erase(name)
	if caps is int or caps.is_empty():
		_target_caps.erase(controls.target_id)
	var target: Object = controls.target_ref.get_ref()
	if is_instance_valid(target):
		if (direct_movement and capability == MOVE_CAPABILITY and controls.movement_transition.is_valid()
				and not control_changed.has_connections()):
			controls.movement_transition.call(true)
		else:
			_notify_target(target, name, true)


func _free_flat_slot(slot: int) -> void:
	_flat_targets[slot] = null
	_flat_generations[slot] = 0
	_flat_free.append(slot)


func release(lease: CombatTypes.Lease) -> void:
	if lease == null or not lease.is_valid():
		return
	if lease.id >= INLINE_MOVE_BASE:
		var tid := lease.id - INLINE_MOVE_BASE
		var generation := lease.generation
		lease.invalidate()
		_release_inline(tid, generation)
		return
	if lease.id >= FLAT_LEASE_BASE:
		_release_flat(lease)
		return
	var entry: Variant = _entries.get(lease.id)
	if entry == null or lease.generation != 1:
		lease.invalidate()
		return

	var target_id: int
	var capability: StringName
	if _packed_entries:
		var slot: int = entry
		target_id = _entry_target_ids[slot]
		capability = _entry_capabilities[slot]
		_free_entry_slots.append(slot)
	else:
		target_id = int(entry["target_id"])
		capability = entry["capability"]
	_entries.erase(lease.id)
	lease.invalidate()

	var target_caps: Variant = _target_caps.get(target_id)
	var now_allowed := true
	if target_caps != null:
		var capability_leases: Variant = target_caps.get(capability)
		if capability_leases != null:
			capability_leases.erase(lease.id)
			now_allowed = capability_leases.is_empty()
		if now_allowed:
			target_caps.erase(capability)
		if target_caps.is_empty():
			_target_caps.erase(target_id)

	var target: Object = _get_target(target_id)
	if is_instance_valid(target):
		if now_allowed:
			_notify_target(target, capability, true)
	else:
		_targets.erase(target_id)


func is_allowed(target: Object, capability: StringName) -> bool:
	if not is_instance_valid(target):
		return false
	var target_id: int = target.get_instance_id()
	var caps: Variant = _target_caps.get(target_id)
	if caps is int:
		return KNOWN_CAPABILITIES[caps] != capability
	return caps == null or not caps.has(capability)


func clear_target(target_id: int) -> void:
	var controls: UnitControls = _registered_units.get(target_id)
	if controls != null:
		for slot in controls.slots:
			_free_flat_slot(slot)
		controls.slots.clear()
		controls.counts.fill(0)
		_registered_units.erase(target_id)
	if not _target_caps.has(target_id):
		_targets.erase(target_id)
		return
	var changed_caps: Array[StringName] = []
	for cap in _capability_map(target_id).keys():
		var entries: Variant = _target_caps[target_id][cap]
		if entries is Dictionary:
			for lid in entries:
				_drop_entry(lid)
		changed_caps.append(cap)
	_target_caps.erase(target_id)
	var target: Object = _get_target(target_id)
	_targets.erase(target_id)
	if is_instance_valid(target):
		for cap in changed_caps:
			if is_allowed(target, cap):
				_notify_target(target, cap, true)


func _drop_entry(id: int) -> void:
	if _packed_entries:
		_free_entry_slots.append(int(_entries[id]))
	_entries.erase(id)


func clear_all() -> void:
	var notifications: Array[Dictionary] = []
	for tid in _target_caps.keys():
		var t: Object = _get_target(int(tid))
		if is_instance_valid(t):
			notifications.append({"target": t, "caps": _capability_map(tid).keys()})
	_entries.clear()
	_registered_units.clear()
	_flat_targets.clear()
	_flat_capabilities.clear()
	_flat_generations.clear()
	_flat_offsets.clear()
	_flat_free.clear()
	_entry_target_ids.clear()
	_entry_capabilities.clear()
	_free_entry_slots.clear()
	_target_caps.clear()
	_targets.clear()
	for item in notifications:
		var t: Object = item["target"]
		for cap in item["caps"]:
			if is_allowed(t, cap):
				_notify_target(t, cap, true)


func _notify_target(target: Object, capability: StringName, allowed: bool) -> void:
	if _flat_control:
		var controls: UnitControls = _registered_units.get(target.get_instance_id())
		if controls != null:
			# Only the built-in movement consumer opts into the fused transition.
			if capability == &"CanMove" and controls.movement_transition.is_valid() and not control_changed.has_connections():
				controls.movement_transition.call(allowed)
				return
			controls.mask_update.call(capability, allowed)
			if control_changed.has_connections():
				control_changed.emit(target, capability, allowed)
			if controls.state_changed.is_valid() and is_allowed(target, capability) == allowed:
				controls.state_changed.call(capability, allowed)
			return
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	if metrics.profile_phase2 and metrics.expiry_depth > 0:
		_notify_target_profiled(target, capability, allowed)
		return
	if target.has_method(&"update_control_block_mask"):
		target.call(&"update_control_block_mask", capability, allowed)
	control_changed.emit(target, capability, allowed)
	if is_instance_valid(target) and target.has_method(&"_on_control_state_changed"):
		target.call(&"_on_control_state_changed", capability, allowed)


func _notify_target_profiled(target: Object, capability: StringName, allowed: bool) -> void:
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := metrics.expiry_begin()
	if target.has_method(&"update_control_block_mask"):
		target.call(&"update_control_block_mask", capability, allowed)
	metrics.expiry_end(&"control_mask_write", started)
	started = metrics.expiry_begin()
	control_changed.emit(target, capability, allowed)
	metrics.expiry_end(&"control_changed_signal", started)
	started = metrics.expiry_begin()
	if is_instance_valid(target) and target.has_method(&"_on_control_state_changed"):
		target.call(&"_on_control_state_changed", capability, allowed)
	metrics.expiry_end(&"control_target_callback", started)


func _get_target(target_id: int) -> Object:
	if not _targets.has(target_id):
		return null
	var wr: WeakRef = _targets[target_id]
	return wr.get_ref() if wr != null else null
