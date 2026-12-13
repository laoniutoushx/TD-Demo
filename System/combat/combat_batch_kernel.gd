class_name CombatBatchKernel
extends "res://System/combat/prepared_skill_hits.gd"

const ScreenHealthBars = preload("res://Components/health_bar/screen_health_bars.gd")
var _units: Array[BaseUnit] = []
var _amounts := PackedFloat64Array()


## Cue generation consumes RNG before each hit. Never pre-roll the next target.
func submit(targets: Array[BaseUnit], impact: BuffDefinition, before_hit: Callable,
		after_first: Callable) -> void:
	_batch_enabled = true
	if impact != null and _buffs != null and impact.controls.size() == 1:
		_buffs.reserve_timed_controls(targets.size())
	var first := true
	for target in targets:
		if not is_instance_valid(target) or not target.is_alive():
			continue
		before_hit.call(target)
		var alive := hit(target)
		if alive and impact != null and _buffs != null and is_instance_valid(target) and target.is_alive():
			# Control notifications may synchronously start another cast.
			_flush_notifications()
			var started := Pressure.begin() if Pressure.profile_scale_work else -1
			apply_impact(target, impact)
			Pressure.end("fullscreen_buff_acquire", started)
		if first:
			_flush_notifications()
			after_first.call(target)
			first = false
	_flush_notifications()


func _flush_notifications() -> void:
	if _units.is_empty():
		return
	var units := _units
	var amounts := _amounts
	_units = []
	_amounts = PackedFloat64Array()
	SignalBus.damage_batch.emit(units, amounts)


func _commit_simple(target: BaseUnit, battle: Object, pos: Vector3, amount: float) -> void:
	if battle.damage_monitor.is_valid() or target.health_changed.has_connections() or not _only_batch_sinks(target):
		_flush_notifications()
		super._commit_simple(target, battle, pos, amount)
		return
	target.runtime.health = clampf(target.health - amount, 0.0, target.max_health)
	if target.effects_changed.is_valid() and (target.health_recove_rate_factor > 0.0 or target.health_regen_pct > 0.0):
		target.effects_changed.call(target)
	_result.health_damage = amount
	_units.append(target)
	_amounts.append(amount)
	target.notify_damage_resolved(_ctx, amount, true)
	# Even the shortcut increments the event serial.
	battle.prepare_rule_only_event(&"on_damage_dealt", _ctx.source, target)
	if Pressure.enabled:
		Pressure.peak("batch_damage_commits", _commits + 1)


func _only_batch_sinks(target: BaseUnit) -> bool:
	for connection in target.hud_state_changed.get_connections():
		var listener: Callable = connection.callable
		if listener == target.effects_changed and listener.get_method() == &"refresh_effects":
			continue
		if not listener.get_object() is ScreenHealthBars or listener.get_method() != &"_on_unit_hud_state_changed":
			return false
	var monitor: Callable = SignalBus.get_meta(&"pressure_damage_listener", Callable())
	for connection in SignalBus.unit_take_damage.get_connections():
		var listener: Callable = connection.callable
		if listener != monitor and not (listener.get_object() is ScreenHealthBars and listener.get_method() == &"_on_unit_take_damage"):
			return false
	return true
