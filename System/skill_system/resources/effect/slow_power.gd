class_name SlowPower extends Node3D

var _emitter_rt: EffectRuntime = null


func action(skill_context: SkillContext) -> void:
	var skill: Skill = skill_context.skill
	var source_unit: BaseUnit = skill_context.source
	if not is_instance_valid(source_unit) or not source_unit.is_alive() or not is_instance_valid(skill):
		return

	_dispose_emitter()

	var ratio: float = 0.5
	for buff: Buff in skill.buff_map.values():
		if is_instance_valid(buff):
			if buff.value_unit == BuffResource.VALUE_UNIT.PERCENT:
				ratio = clampf(1.0 - buff.value / 100.0, 0.1, 1.0)
			break

	var mod := AttributeModifierDef.new()
	mod.attribute = &"move_speed"
	mod.op = CombatTypes.ModOp.MULTIPLY
	mod.value = ratio

	var buff_def := BuffDefinition.new()
	buff_def.buff_id = &"slow_power_aura"
	buff_def.group_id = &"move_slow"
	buff_def.lifetime_mode = CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
	buff_def.stacking = CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE
	buff_def.modifiers = [mod]
	buff_def.tags = [&"slow"]

	var selector := TargetSelector.new()
	selector.team = CombatTypes.TeamFilter.ENEMY
	selector.exclude_source = true
	selector.require_alive = true

	var emitter := AreaEffectEmitter.new()
	emitter.radius = skill.range
	emitter.on_enter_damage_once = false
	emitter.on_enter_buff = buff_def
	emitter.targets = selector

	var session_id: int = SOS.main.level_controller.session_id if is_instance_valid(SOS.main) else 0
	var exec_ctx := ExecutionContext.create_for_cast(session_id, 0, source_unit, null, source_unit.global_position)
	_emitter_rt = emitter.create_runtime(exec_ctx)
	_emitter_rt.start(exec_ctx)
	if is_instance_valid(SystemUtil.skill_system):
		var zone := _SlowZoneAdapter.new(_emitter_rt)
		SystemUtil.skill_system.combat_ticker.register_zone(zone, 0)

	if not source_unit.logical_death.is_connected(_on_source_ended):
		source_unit.logical_death.connect(_on_source_ended, CONNECT_ONE_SHOT)


func _on_source_ended(_unit: BaseUnit) -> void:
	_dispose_emitter()


func _dispose_emitter() -> void:
	if _emitter_rt != null:
		_emitter_rt.dispose()
		_emitter_rt = null


func _exit_tree() -> void:
	_dispose_emitter()


class _SlowZoneAdapter extends RefCounted:
	var zone_key: String = ""
	var _rt: EffectRuntime

	func _init(rt: EffectRuntime) -> void:
		_rt = rt

	func is_finished() -> bool:
		return _rt == null or _rt.disposed

	func advance(delta: float) -> void:
		if _rt != null and not _rt.disposed:
			_rt.advance(delta)

	func cancel(_reason: StringName = &"cancelled") -> void:
		if _rt != null:
			_rt.dispose()
			_rt = null
