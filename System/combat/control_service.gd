class_name ControlService
extends RefCounted

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

signal control_changed(target: Object, capability: StringName, allowed: bool)

var _next_id: int = 1
var _entries: Dictionary = {}     # lease_id -> {target_id, capability, generation}
var _target_caps: Dictionary = {} # target_id -> {capability -> {lease_id -> true}}
var _targets: Dictionary = {}     # target_id -> WeakRef

const KNOWN_CAPABILITIES: Array[StringName] = [
	&"CanTakeDamage", &"CanTakePhysicalDamage", &"CanTakeMagicDamage",
	&"CanBeTargeted", &"CanBeTargetedByMagic", &"CanMove", &"CanCast", &"CanAttack",
]

static var direct_movement := CombatRuntime.has(&"direct-movement-control")
const MOVE_CAPABILITY := 5 # CanMove in KNOWN_CAPABILITIES
const FLAT_LEASE_BASE := 1 << 60
const INLINE_MOVE_BASE := 1 << 61
var _inline_move := "--inline-move-lease" in OS.get_cmdline_user_args()

class UnitControls extends RefCounted:
	var counts := PackedInt32Array([0, 0, 0, 0, 0, 0, 0, 0])
	var slots: Array[int] = []
	var used := 0
	var move_generation := 0
	var target_id: int
	var target_ref: WeakRef
	var movement_transition: Callable
	var mask_update: Callable
	var state_changed: Callable

var _flat_control := CombatRuntime.has(&"flat-unit-control") or CombatRuntime.has(&"timed-control-store")
var _registered_units: Dictionary = {}
var _flat_targets: Array[UnitControls] = []
var _flat_capabilities := PackedByteArray()
var _flat_generations := PackedInt64Array()
var _flat_offsets := PackedInt32Array()
var _flat_free: Array[int] = []
var _next_flat_generation := 1
var _free_top := 0
var _pool_enabled := CombatRuntime.has(&"unit-pool")
var _bank: Array[UnitControls] = []
var _bank_top := 0
var control_pool_growths := 0
var peak_unit_locks := 0
var peak_flat_locks := 0
var peak_control_rows := 0


func _reserve_rows(size: int) -> void:
	var old := _bank.size()
	_bank.resize(size)
	for i in range(old, size):
		var row := UnitControls.new()
		row.slots.resize(16)
		_bank[_bank_top] = row
		_bank_top += 1
	var first := _flat_targets.size()
	var limit := size * 4
	_flat_targets.resize(limit)
	_flat_capabilities.resize(limit)
	_flat_generations.resize(limit)
	_flat_offsets.resize(limit)
	_flat_free.resize(limit)
	for i in range(limit - 1, first - 1, -1):
		_flat_free[_free_top] = i
		_free_top += 1


func _take_controls() -> UnitControls:
	if not _pool_enabled:
		return UnitControls.new()
	if _bank_top == 0:
		if not _bank.is_empty():
			control_pool_growths += 1
		_reserve_rows(maxi(2048, _bank.size() * 2))
	_bank_top -= 1
	peak_control_rows = maxi(peak_control_rows, _bank.size() - _bank_top)
	var row := _bank[_bank_top]
	_bank[_bank_top] = null
	return row


func _return_controls(row: UnitControls) -> void:
	row.used = 0
	if not _pool_enabled:
		return
	row.counts.fill(0)
	row.move_generation = 0
	row.target_id = 0
	row.target_ref = null
	row.movement_transition = Callable()
	row.mask_update = Callable()
	row.state_changed = Callable()
	_bank[_bank_top] = row
	_bank_top += 1



func register_unit_target(target: Object, mask_update: Callable, state_changed: Callable, movement_transition := Callable()) -> void:
	if not _flat_control:
		return
	var target_id := target.get_instance_id()
	if _registered_units.has(target_id) or _target_caps.has(target_id):
		return
	var controls := _take_controls()
	controls.target_id = target_id
	controls.target_ref = preload("res://System/combat/unit_reference.gd").of(target)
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
	# Script locks have their own counted mask. A native frost lock may
	# already deny this capability, but it can expire before this lease.
	var was_allowed := is_allowed(target, capability)
	if not was_allowed and world_controls.has(target_id):
		var caps_before := _capability_map(target_id)
		was_allowed = not caps_before.has(capability)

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
	_targets[target_id] = preload("res://System/combat/unit_reference.gd").of(target)

	if was_allowed:
		_notify_target(target, capability, false)
	return lease


class MovementLocks extends RefCounted:
	# Native insert/resume mutate these shared columns in place.
	# Packed arrays returned via Object.get would copy the whole store on write.
	var ids: Array[int] = []
	var generations: Array[int] = []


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
	if _free_top == 0 and _pool_enabled:
		control_pool_growths += 1
		_reserve_rows(_bank.size() * 2)
	if _free_top == 0:
		slot = _flat_targets.size()
		_flat_targets.append(null)
		_flat_capabilities.append(0)
		_flat_generations.append(0)
		_flat_offsets.append(0)
		_flat_free.append(0)
	else:
		_free_top -= 1
		slot = _flat_free[_free_top]
	var generation := _next_flat_generation
	_next_flat_generation += 1
	_flat_targets[slot] = controls
	_flat_capabilities[slot] = capability
	_flat_generations[slot] = generation
	_flat_offsets[slot] = controls.used
	if controls.used == controls.slots.size():
		if _pool_enabled:
			control_pool_growths += 1
		controls.slots.resize(maxi(4, controls.used * 2))
	controls.slots[controls.used] = slot
	controls.used += 1
	peak_unit_locks = maxi(peak_unit_locks, controls.used)
	peak_flat_locks = maxi(peak_flat_locks, _flat_targets.size() - _free_top)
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
	install_cohort_move(controls, locks, row)
	controls.movement_transition.call(false)


# The batch caller commits the validated pose before any script observer.
func install_cohort_move(controls: UnitControls, locks: MovementLocks, row: int) -> void:
	var tid := controls.target_id
	controls.move_generation = _next_flat_generation
	_next_flat_generation += 1
	locks.ids[row] = INLINE_MOVE_BASE + tid
	locks.generations[row] = controls.move_generation
	controls.counts[MOVE_CAPABILITY] = 1
	_target_caps[tid] = MOVE_CAPABILITY
	_targets[tid] = controls.target_ref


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
	controls.used -= 1
	var last_slot: int = controls.slots[controls.used]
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
	_flat_free[_free_top] = slot
	_free_top += 1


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


# Borrowed script views mirror native controls for the lifetime of the
# view only. Their counted locks stay on the generation, not the Node.
var world_controls: Dictionary[int, int] = {}


func is_allowed(target: Object, capability: StringName) -> bool:
	if not is_instance_valid(target):
		return false
	var target_id: int = target.get_instance_id()
	if world_controls.has(target_id):
		var slot := KNOWN_CAPABILITIES.find(capability)
		if slot >= 0 and world_controls[target_id] & (1 << slot):
			return false
	var caps: Variant = _target_caps.get(target_id)
	if caps is int:
		return KNOWN_CAPABILITIES[caps] != capability
	return caps == null or not caps.has(capability)


# Enemies with no buffs never connected the buff service death hook.
# Active leases still belong to their owners and must retain notification order.
func retire_idle_target(target_id: int) -> void:
	if not _pool_enabled or _target_caps.has(target_id):
		return
	var row: UnitControls = _registered_units.get(target_id)
	if row != null and row.used == 0 and row.move_generation == 0:
		_registered_units.erase(target_id)
		_targets.erase(target_id)
		_return_controls(row)


func clear_target(target_id: int) -> void:
	var controls: UnitControls = _registered_units.get(target_id)
	if controls != null:
		for i in controls.used:
			_free_flat_slot(controls.slots[i])
		_registered_units.erase(target_id)
		_return_controls(controls)
	if not _target_caps.has(target_id):
		_targets.erase(target_id)
		return
	# Detach before callbacks. Keeping the old dictionary locally preserves
	# capability order even when a callback registers this target again.
	var caps: Variant = _target_caps[target_id]
	_target_caps.erase(target_id)
	var target: Object = _get_target(target_id)
	_targets.erase(target_id)
	if caps is int:
		if is_instance_valid(target):
			_notify_target(target, KNOWN_CAPABILITIES[caps], true)
		return
	for cap in caps:
		var entries: Variant = caps[cap]
		if entries is Dictionary:
			for lid in entries:
				_drop_entry(lid)
	for cap in caps:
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
	for id in _registered_units:
		_return_controls(_registered_units[id])
	_registered_units.clear()
	_bank.clear()
	_bank_top = 0
	_free_top = 0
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
	if not world_controls.is_empty():
		var mask: int = world_controls.get(target.get_instance_id(), 0)
		if mask:
			var bit := KNOWN_CAPABILITIES.find(capability)
			if bit >= 0 and mask & (1 << bit):
				# Only the script contribution changes. The effective state
				# stays blocked and no public transition has occurred.
				target.call(&"update_control_block_mask", capability, allowed)
				return
	if _flat_control:
		var controls: UnitControls = _registered_units.get(target.get_instance_id())
		if controls != null:
			# Only the built-in movement consumer opts into the fused transition.
			if capability == &"CanMove" and controls.movement_transition.is_valid() and not control_changed.has_connections():
				controls.movement_transition.call(allowed)
				return
			# A synchronous observer can retire and re-rent the same row.
			# Finish the old notification only against its original consumer.
			var changed := controls.state_changed
			controls.mask_update.call(capability, allowed)
			if control_changed.has_connections():
				control_changed.emit(target, capability, allowed)
			if changed.is_valid() and is_instance_valid(target) and is_allowed(target, capability) == allowed:
				changed.call(capability, allowed)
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
