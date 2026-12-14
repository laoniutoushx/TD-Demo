class_name TimedControlStore
extends ControlService.MovementLocks

## One isolated capability lock per target. The service owns the shared expiry
## heap so ties with periodic and full leases keep their original order.
# Stable row references avoid a per-hit [crowd, actor] array and lease map.
var cohort_crowds: Array[Node] = []
var cohort_actors: Array[Node] = []
var free_count := 0
var resume_prefix: Callable
var resumed_count := 0
var by_target := {}
var by_lease := {}
var targets: Array[int] = []
var sources: Array[int] = []
var references: Array[WeakRef] = []
var definitions: Array[BuffDefinition] = []
var groups: Array[StringName] = []
var capabilities: Array[int] = []
var leases: Array[int] = []
var versions: Array[int] = []
var deadlines: Array[float] = []
var durations: Array[float] = []
var free_slots: Array[int] = []
var _next_row := 0


func reserve(additional: int) -> void:
	var capacity := _next_row + additional - free_count
	if capacity <= ids.size():
		return
	capacity = maxi(capacity, maxi(32, ids.size() * 2))
	free_slots.resize(capacity)
	cohort_crowds.resize(capacity)
	cohort_actors.resize(capacity)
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
	if free_count == 0:
		if _next_row == ids.size():
			reserve(1)
		i = _next_row
		_next_row += 1
	else:
		free_count -= 1
		i = free_slots[free_count]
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
	cohort_crowds[i] = null
	cohort_actors[i] = null
	references[i] = null
	definitions[i] = null
	ids[i] = 0
	generations[i] = 0
	free_slots[free_count] = i
	free_count += 1
