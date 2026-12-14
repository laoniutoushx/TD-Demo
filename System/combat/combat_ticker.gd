class_name CombatTicker
extends RefCounted

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

var _runners: Array[AbilityRunner] = []
var _zones: Array[RefCounted] = []
var _next_cast_id: int = 1


func spawn_runner(
	plan: CombatCompiler.CompiledAbility,
	session_id: int,
	source: Object,
	target: Object = null,
	target_pos: Vector3 = Vector3.ZERO,
	presentation_port: Object = null,
	buff_service: BuffService = null,
	control_service: ControlService = null,
	session_validator: Callable = Callable(),
	initial_snapshot: Dictionary = {},
	on_completed: Callable = Callable(),
	commit_cost_fn: Callable = Callable()
) -> AbilityRunner:
	var cast_id: int = _next_cast_id
	_next_cast_id += 1
	var ctx := ExecutionContext.create_for_cast(session_id, cast_id, source, target, target_pos)
	ctx.source_snapshot.merge(initial_snapshot, true)
	var runner := AbilityRunner.new(plan, ctx, presentation_port, buff_service, control_service)
	if session_validator.is_valid():
		runner.set_session_validator(session_validator)
	if commit_cost_fn.is_valid():
		runner.set_commit_cost_callback(commit_cost_fn)
	if on_completed.is_valid():
		runner.completed.connect(on_completed, CONNECT_ONE_SHOT)
	_runners.append(runner)
	runner.start()
	if runner.is_finished():
		_runners.erase(runner)
	return runner


func register_zone(zone: RefCounted, max_active: int) -> void:
	if max_active > 0:
		var matches := 0
		for existing in _zones:
			if existing.zone_key == zone.zone_key and not existing.is_finished():
				matches += 1
		for index in _zones.size():
			if matches < max_active:
				break
			var existing := _zones[index]
			if existing.zone_key == zone.zone_key and not existing.is_finished():
				existing.cancel(&"replaced")
				matches -= 1
	_zones.append(zone)


func advance(delta: float) -> void:
	for index in range(_zones.size() - 1, -1, -1):
		var zone := _zones[index]
		if CpuDetail.active: CpuDetail.effect(zone, "zone:")
		zone.advance(delta)
		if CpuDetail.active: CpuDetail.pop()
		if zone.is_finished():
			_zones.remove_at(index)
	for i in range(_runners.size() - 1, -1, -1):
		var r: AbilityRunner = _runners[i]
		if r.is_finished():
			_runners.remove_at(i)
			continue
		if CpuDetail.active: CpuDetail.push("runner")
		r.advance(delta)
		if CpuDetail.active: CpuDetail.pop()
		if r.is_finished():
			_runners.remove_at(i)


func cancel_all(reason: StringName = &"world_exit") -> void:
	for i in range(_runners.size() - 1, -1, -1):
		_runners[i].cancel(reason)
	_runners.clear()
	for zone in _zones:
		zone.cancel(reason)
	_zones.clear()


func active_count() -> int:
	return _runners.size() + _zones.size()
