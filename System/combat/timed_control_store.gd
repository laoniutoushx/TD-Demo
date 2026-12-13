class_name TimedControlStore
extends ControlService.MovementLocks

## One isolated capability lock per target. The service owns the shared expiry
## heap so ties with periodic and full leases keep their original order.
var cohorts := {}
var resume_prefix: Callable
var resumed_count := 0
var by_target := {}
var by_lease := {}
var targets := PackedInt64Array()
var sources := PackedInt64Array()
var references: Array[WeakRef] = []
var definitions: Array[BuffDefinition] = []
var groups: Array[StringName] = []
var capabilities := PackedInt32Array()
var leases := PackedInt64Array()
var versions := PackedInt64Array()
var deadlines := PackedFloat64Array()
var durations := PackedFloat64Array()
var free_slots: Array[int] = []
var _next_row := 0


func reserve(additional: int) -> void:
	var capacity := _next_row + additional - free_slots.size()
	if capacity <= ids.size():
		return
	capacity = maxi(capacity, maxi(32, ids.size() * 2))
	ids.resize(capacity)
	generations.resize(capacity)
	targets.resize(capacity)
	sources.resize(capacity)
	references.resize(capacity)
	definitions.resize(capacity)
	groups.resize(capacity)
	capabilities.resize(capacity)
	leases.resize(capacity)
	versions.resize(capacity)
	deadlines.resize(capacity)
	durations.resize(capacity)


func insert(target: int, source: int, reference: WeakRef, definition: BuffDefinition,
		group: StringName, lid: int, version: int, duration: float, now: float, capability := -1) -> int:
	var i: int
	if free_slots.is_empty():
		if _next_row == ids.size():
			reserve(1)
		i = _next_row
		_next_row += 1
	else:
		i = free_slots.pop_back()
	targets[i] = target
	sources[i] = source
	references[i] = reference
	definitions[i] = definition
	groups[i] = group
	capabilities[i] = capability if capability >= 0 else ControlService.KNOWN_CAPABILITIES.find(definition.controls[0])
	leases[i] = lid
	versions[i] = version
	durations[i] = duration
	deadlines[i] = now + maxf(duration, 0.0)
	by_target[target] = i
	by_lease[lid] = i
	return i


func erase(i: int) -> void:
	by_target.erase(targets[i])
	by_lease.erase(leases[i])
	if not cohorts.is_empty():
		cohorts.erase(leases[i])
	references[i] = null
	definitions[i] = null
	ids[i] = 0
	generations[i] = 0
	free_slots.append(i)
