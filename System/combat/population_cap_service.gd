class_name PopulationCapService
extends RefCounted

signal population_changed(current: int, max_pop: int)
signal grace_warning_updated(remaining: float, active: bool)
signal population_cap_exceeded()

var max_population: int = 50
var grace_seconds: float = 5.0
var current_population: int = 0
var grace_elapsed: float = 0.0
var _weights: Dictionary = {}  # unit_id -> int
var _exceeded_emitted: bool = false


## Native handles and Node ObjectIDs occupy independent positive namespaces.
## Reserve negative keys inside population and wave ledgers so even equal
## numeric IDs cannot overwrite each other's weight during a mixed wave.
static func handle_key(handle: int) -> int:
	return -handle


func register_handle(handle: int, weight: int) -> bool:
	if handle <= 0 or _weights.has(handle_key(handle)):
		return false
	register_unit(handle_key(handle), weight)
	return true


func configure(p_max_pop: int, p_grace_sec: float) -> void:
	max_population = maxi(1, p_max_pop)
	grace_seconds = maxf(0.0, p_grace_sec)


func register_unit(unit_id: int, weight: int = 1) -> void:
	var w := maxi(1, weight)
	if _weights.has(unit_id):
		current_population -= int(_weights[unit_id])
	_weights[unit_id] = w
	current_population += w
	population_changed.emit(current_population, max_population)


func unregister_unit(unit_id: int) -> void:
	if not _weights.has(unit_id):
		return
	current_population = maxi(0, current_population - int(_weights[unit_id]))
	_weights.erase(unit_id)
	if current_population < max_population and grace_elapsed > 0.0:
		reset_grace()
	population_changed.emit(current_population, max_population)


func reset_grace() -> void:
	grace_elapsed = 0.0
	_exceeded_emitted = false
	grace_warning_updated.emit(grace_seconds, false)


func tick(dt: float, grace_delta: float = 0.0) -> bool:
	if current_population >= max_population:
		var effective_grace := maxf(0.0, grace_seconds + grace_delta)
		grace_elapsed += maxf(0.0, dt)
		var rem := maxf(0.0, effective_grace - grace_elapsed)
		grace_warning_updated.emit(rem, true)
		if grace_elapsed >= effective_grace:
			if not _exceeded_emitted:
				_exceeded_emitted = true
				population_cap_exceeded.emit()
			return true
	else:
		if grace_elapsed > 0.0:
			reset_grace()
	return false


func clear() -> void:
	_weights.clear()
	current_population = 0
	reset_grace()
	population_changed.emit(0, max_population)
