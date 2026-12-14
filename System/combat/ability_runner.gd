class_name AbilityRunner
extends RefCounted

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

signal phase_entered(phase_id: StringName, generation: int)
signal phase_exited(phase_id: StringName, reason: StringName)
signal completed(reason: StringName)

var plan: CombatCompiler.CompiledAbility
var ctx: ExecutionContext
var caster_scope := CombatTypes.LeaseScope.new()
var world_scope := CombatTypes.LeaseScope.new()
var presentation_port: Object = null
var buff_service: BuffService = null
var control_service: ControlService = null

var _current_phase: PhaseDefinition = null
var _phase_elapsed: float = 0.0
var _phase_hops: int = 0
var _sustained_runtimes: Array[EffectRuntime] = []
var _gates: Dictionary = {} # gate_name -> CombatGate
var _cue_handles: Array = []
var _ability_cue_handles: Array = []
var _in_world_scope: bool = false
var _finished: bool = false
var _disposed: bool = false
var _session_valid_fn: Callable = Callable()
var _commit_cost_fn: Callable = Callable()
var _cost_committed: bool = false
var _source_is_alive: Callable


func _init(
	p_plan: CombatCompiler.CompiledAbility,
	p_ctx: ExecutionContext,
	p_presentation_port: Object = null,
	p_buff_service: BuffService = null,
	p_control_service: ControlService = null
) -> void:
	plan = p_plan
	ctx = p_ctx
	var source := ctx.get_source()
	if is_instance_valid(source) and source.has_method(&"is_alive"):
		_source_is_alive = Callable(source, &"is_alive")
	presentation_port = p_presentation_port
	buff_service = p_buff_service
	control_service = p_control_service


func set_session_validator(fn: Callable) -> void:
	_session_valid_fn = fn


func set_commit_cost_callback(fn: Callable) -> void:
	_commit_cost_fn = fn


func is_finished() -> bool:
	return _finished


func start() -> void:
	if _finished or plan == null or ctx == null:
		return
	if _session_valid_fn.is_valid() and not bool(_session_valid_fn.call(ctx.session_id)):
		cancel(&"session_invalid")
		return
	if _is_interrupted_by_control():
		cancel(&"interrupted")
		return
	_enter_phase(plan.entry_phase)


func signal_gate(gate_name: StringName, phase_gen: int = -1) -> bool:
	if _finished:
		return false
	if phase_gen >= 0 and phase_gen != ctx.phase_generation:
		if ctx.trace_enabled:
			ctx.record_trace(&"stale_gate_dropped", {"gate": gate_name, "got_gen": phase_gen})
		return false
	if not _gates.has(gate_name):
		return false
	var gate: CombatGate = _gates[gate_name]
	var ok := gate.signal_event()
	if ctx.trace_enabled:
		ctx.record_trace(&"gate_latched" if ok else &"gate_ignored", {"gate": gate_name})
	return ok


func _start_effect(runtime: EffectRuntime, definition: EffectDefinition) -> void:
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := metrics.begin() if metrics.profile_phase2 else -1
	if metrics.profile_cpu_detail:
		if CpuDetail.names == null:
			CpuDetail.names = {}
		CpuDetail.names[runtime.get_script()] = definition.get_script().resource_path.get_file().get_basename()
	if CpuDetail.active:
		CpuDetail.effect(runtime, "start:")
	runtime.start(ctx)
	if CpuDetail.active: CpuDetail.pop()
	metrics.end("ability_effect_start", started)


func advance(delta: float) -> void:
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := metrics.begin() if metrics.profile_phase2 else -1
	advance_profiled(delta)
	metrics.end("ability_advance", started)


func advance_profiled(delta: float) -> void:
	if _finished or _disposed:
		return
	if _session_valid_fn.is_valid() and not bool(_session_valid_fn.call(ctx.session_id)):
		cancel(&"session_invalid")
		return

	if not _in_world_scope and _is_interrupted_by_control():
		cancel(&"interrupted")
		return

	if _current_phase == null:
		_finish(&"no_phase")
		return

	var remaining_delta: float = maxf(0.0, delta)
	while not _finished and not _disposed and _current_phase != null:
		var step_delta: float = _compute_next_step(_current_phase, remaining_delta)

		_phase_elapsed += step_delta
		remaining_delta -= step_delta

		for key in _gates:
			(_gates[key] as CombatGate).advance(step_delta)

		const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
		var sustained_started := Pressure.begin() if Pressure.profile_phase2 else -1
		for rt in _sustained_runtimes:
			if not rt.disposed:
				if CpuDetail.active: CpuDetail.effect(rt, "effect:")
				rt.advance(step_delta)
				if CpuDetail.active: CpuDetail.pop()
		Pressure.end("ability_sustained_advance", sustained_started)

		var cues_started := Pressure.begin() if Pressure.profile_phase2 else -1
		_update_phase_cues()
		Pressure.end("ability_phase_cues", cues_started)

		var transitioned := false
		for trans in _current_phase.transitions:
			if _eval_condition(trans.condition):
				_consume_condition_gates(trans.condition)
				_transition_to(trans.target_phase, &"condition")
				transitioned = true
				break

		if transitioned:
			if remaining_delta <= 0.0:
				break
			continue

		if _phase_elapsed >= _current_phase.max_duration - 0.000001:
			if ctx.trace_enabled:
				ctx.record_trace(&"phase_timeout", {"phase": _current_phase.phase_id, "target": _current_phase.timeout_target})
			_transition_to(_current_phase.timeout_target, &"timeout")
			if remaining_delta <= 0.0:
				break
			continue

		break


func _compute_next_step(phase: PhaseDefinition, max_step: float) -> float:
	if max_step <= 0.0:
		return 0.0
	var best: float = minf(max_step, maxf(0.0, phase.max_duration - _phase_elapsed))
	for trans in phase.transitions:
		if trans != null and trans.condition != null:
			var t_step := _condition_step_hint(trans.condition, best)
			if t_step >= 0.0:
				best = minf(best, t_step)
	return maxf(0.0, best)


func _condition_step_hint(cond: ConditionDefinition, current_best: float) -> float:
	if cond == null:
		return -1.0
	match cond.kind:
		ConditionDefinition.Kind.ALWAYS:
			return 0.0
		ConditionDefinition.Kind.ELAPSED:
			return maxf(0.0, cond.threshold - _phase_elapsed)
		ConditionDefinition.Kind.GATE:
			if _gates.has(cond.gate_name):
				var g: CombatGate = _gates[cond.gate_name]
				if g.is_open():
					return 0.0
				if g.timeout > 0.0:
					return maxf(0.0, g.timeout - g.elapsed)
			return -1.0
		ConditionDefinition.Kind.ALL:
			var worst_child: float = 0.0
			for c in cond.children:
				var h := _condition_step_hint(c, current_best)
				if h < 0.0:
					return -1.0
				worst_child = maxf(worst_child, h)
			return worst_child
		ConditionDefinition.Kind.ANY:
			var best_child: float = -1.0
			for c in cond.children:
				var h := _condition_step_hint(c, current_best)
				if h >= 0.0:
					best_child = h if best_child < 0.0 else minf(best_child, h)
			return best_child
	return -1.0


func cancel(reason: StringName = &"cancel") -> void:
	if _finished:
		return
	if ctx.trace_enabled:
		ctx.record_trace(&"cancelled", {"reason": reason})
	for rt in _sustained_runtimes:
		rt.cancel(reason)
	_exit_current_phase(reason)
	_finish(reason)


func dispose() -> void:
	if _disposed:
		return
	_disposed = true
	_cleanup_runtimes()
	_stop_phase_cues(&"dispose")
	_stop_ability_cues(&"dispose")
	caster_scope.release_all()
	world_scope.release_all()


func _enter_phase(phase_id: StringName) -> void:
	if phase_id == &"end" or phase_id == &"cancel":
		_finish(phase_id)
		return
	if not plan.phase_map.has(phase_id):
		_finish(&"missing_phase")
		return
	_phase_hops += 1
	if _phase_hops > plan.definition.max_phase_hops:
		if ctx.trace_enabled:
			ctx.record_trace(&"max_phase_hops_exceeded", {"hops": _phase_hops})
		_finish(&"cancel")
		return

	var phase: PhaseDefinition = plan.phase_map[phase_id]
	if _commit_cost_fn.is_valid() and not _cost_committed:
		var should_commit: bool = phase.commits_cost if plan.has_explicit_commit else not (phase_id == &"windup" or phase_id == &"prepare" or (phase.on_enter.is_empty() and phase.sustained.is_empty()))
		if should_commit:
			if not bool(_commit_cost_fn.call()):
				cancel(&"cost_failed")
				return
			_cost_committed = true
	_current_phase = phase
	_phase_elapsed = 0.0
	ctx.phase_generation += 1
	if phase.transfers_to_world_scope:
		_in_world_scope = true

	_setup_phase_gates(phase)
	if ctx.trace_enabled:
		ctx.record_trace(&"phase_enter", {"phase": phase_id})
	phase_entered.emit(phase_id, ctx.phase_generation)

	for eff in phase.on_enter:
		_run_instant_effect(eff)

	for eff in phase.sustained:
		if eff != null:
			var rt := eff.create_runtime(ctx)
			if rt != null:
				_sustained_runtimes.append(rt)
				_start_effect(rt, eff)

	_emit_phase_cues(phase)


func _is_cancel_reason(reason: StringName) -> bool:
	return reason in [&"cancel", &"cancelled", &"interrupted", &"session_invalid", &"cost_failed", &"world_exit", &"session_reset"]


func _exit_current_phase(reason: StringName) -> void:
	if _current_phase == null:
		return
	var exiting := _current_phase
	if _is_cancel_reason(reason):
		for eff in exiting.on_cancel:
			_run_instant_effect(eff)
	else:
		for eff in exiting.on_exit:
			_run_instant_effect(eff)
	_cleanup_runtimes()
	_stop_phase_cues(reason)
	_gates.clear()
	if ctx.trace_enabled:
		ctx.record_trace(&"phase_exit", {"phase": exiting.phase_id, "reason": reason})
	phase_exited.emit(exiting.phase_id, reason)
	_current_phase = null


func _transition_to(target_phase: StringName, reason: StringName) -> void:
	var exit_reason: StringName = &"cancel" if target_phase == &"cancel" else reason
	_exit_current_phase(exit_reason)
	_enter_phase(target_phase)


func _finish(reason: StringName) -> void:
	if _finished:
		return
	_finished = true
	dispose()
	completed.emit(reason)


func _run_instant_effect(eff: EffectDefinition) -> void:
	if eff == null:
		return
	var rt := eff.create_runtime(ctx)
	if rt != null:
		_start_effect(rt, eff)
		rt.dispose()


func _cleanup_runtimes() -> void:
	for rt in _sustained_runtimes:
		if not rt.disposed:
			rt.dispose()
	_sustained_runtimes.clear()


func _is_interrupted_by_control() -> bool:
	var src := ctx.get_source()
	if not is_instance_valid(src):
		return true
	if _source_is_alive.is_valid() and not _source_is_alive.call():
		return true
	if control_service == null:
		return false
	for cap in plan.definition.interrupt_controls:
		if not control_service.is_allowed(src, cap):
			return true
	return false


func _setup_phase_gates(phase: PhaseDefinition) -> void:
	_gates.clear()
	for trans in phase.transitions:
		if trans != null and trans.condition != null:
			_collect_gates(trans.condition)


func _collect_gates(cond: ConditionDefinition) -> void:
	if cond == null:
		return
	if cond.kind == ConditionDefinition.Kind.GATE and cond.gate_name != &"":
		var timeout := cond.gate_timeout
		if timeout > 0.0 and ctx.source_snapshot.has("attack_interval"):
			var atk_interval := float(ctx.source_snapshot["attack_interval"])
			if cond.gate_name == &"fire":
				timeout = minf(timeout, atk_interval * 0.5)
		_gates[cond.gate_name] = CombatGate.new(cond.gate_name, timeout)
	for child in cond.children:
		_collect_gates(child)


func _eval_condition(cond: ConditionDefinition) -> bool:
	if cond == null:
		return false
	match cond.kind:
		ConditionDefinition.Kind.ALWAYS:
			return true
		ConditionDefinition.Kind.ALL:
			if cond.children.is_empty():
				return false
			for c in cond.children:
				if not _eval_condition(c):
					return false
			return true
		ConditionDefinition.Kind.ANY:
			for c in cond.children:
				if _eval_condition(c):
					return true
			return false
		ConditionDefinition.Kind.GATE:
			if not _gates.has(cond.gate_name):
				return false
			return (_gates[cond.gate_name] as CombatGate).is_open()
		ConditionDefinition.Kind.THRESHOLD:
			return float(ctx.params.get(cond.param_key, 0.0)) >= cond.threshold
		ConditionDefinition.Kind.ELAPSED:
			return _phase_elapsed >= cond.threshold
	return false


func _consume_condition_gates(cond: ConditionDefinition) -> void:
	if cond == null:
		return
	if cond.kind == ConditionDefinition.Kind.GATE and _gates.has(cond.gate_name):
		(_gates[cond.gate_name] as CombatGate).consume()
	for c in cond.children:
		_consume_condition_gates(c)


func _emit_phase_cues(phase: PhaseDefinition) -> void:
	if presentation_port == null or not presentation_port.has_method(&"emit"):
		return
	for cue in phase.cues:
		if cue != null:
			var handle: Variant = presentation_port.call(&"emit", cue, ctx, self)
			if handle != null:
				if cue.persist_across_phases:
					_ability_cue_handles.append(handle)
				else:
					_cue_handles.append(handle)


func _update_phase_cues() -> void:
	if _cue_handles.is_empty() and _ability_cue_handles.is_empty():
		return
	var port := presentation_port as PresentationPort
	if port != null:
		if ctx.params.is_empty():
			return
		for h in _cue_handles:
			port.update(h, ctx.params)
		for h in _ability_cue_handles:
			port.update(h, ctx.params)
		return
	if presentation_port == null or not presentation_port.has_method(&"update"):
		return
	for h in _cue_handles:
		presentation_port.call(&"update", h, ctx.params)
	for h in _ability_cue_handles:
		presentation_port.call(&"update", h, ctx.params)


func _stop_phase_cues(reason: StringName) -> void:
	if presentation_port == null or not presentation_port.has_method(&"stop"):
		_cue_handles.clear()
		return
	for h in _cue_handles:
		presentation_port.call(&"stop", h, reason)
	_cue_handles.clear()


func _stop_ability_cues(reason: StringName) -> void:
	if presentation_port == null or not presentation_port.has_method(&"stop"):
		_ability_cue_handles.clear()
		return
	for h in _ability_cue_handles:
		presentation_port.call(&"stop", h, reason)
	_ability_cue_handles.clear()
