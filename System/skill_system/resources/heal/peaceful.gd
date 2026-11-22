class_name Peaceful extends Node3D
# 白风

const ModifyUnitPool = preload("res://System/combat/effects/modify_unit_pool_effect.gd")

var _emitter_rt: EffectRuntime = null
var _vfx: Node3D = null


func action(skill_context: SkillContext) -> void:
	var skill: Skill = skill_context.skill
	var source_unit: BaseUnit = skill_context.source
	if not is_instance_valid(source_unit) or not source_unit.is_alive() or not is_instance_valid(skill):
		return

	_cleanup()

	if is_instance_valid(SystemUtil.vfx_system):
		_vfx = SystemUtil.vfx_system.create_vfx("peaceful", SystemUtil.vfx_system.VFX_TYPE.BURNING)
		if is_instance_valid(_vfx):
			source_unit.add_child(_vfx)
			_vfx.position.y = source_unit._height / 2.0

	var heal_amount: float = maxf(0.0, skill.value)
	var pool_eff = ModifyUnitPool.new()
	pool_eff.mana_pool = false
	pool_eff.amount = heal_amount

	var buff_def := BuffDefinition.new()
	buff_def.buff_id = &"peaceful_regen"
	buff_def.group_id = &"peaceful_regen"
	buff_def.lifetime_mode = CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT
	buff_def.stacking = CombatTypes.StackingPolicy.REFRESH
	buff_def.period = 1.0
	buff_def.periodic_effects = [pool_eff]

	var selector := TargetSelector.new()
	selector.team = CombatTypes.TeamFilter.ALLY
	selector.exclude_source = false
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
		SystemUtil.skill_system.combat_ticker.register_zone(_PeacefulZoneAdapter.new(_emitter_rt), 0)

	if not skill.skill_cast_end.is_connected(_on_skill_cast_end):
		skill.skill_cast_end.connect(_on_skill_cast_end, CONNECT_ONE_SHOT)


func _on_skill_cast_end(_skill_context: SkillContext) -> void:
	_cleanup()


func _cleanup() -> void:
	if _emitter_rt != null:
		_emitter_rt.dispose()
		_emitter_rt = null
	if is_instance_valid(_vfx):
		_vfx.queue_free()
		_vfx = null


func _exit_tree() -> void:
	_cleanup()


class _PeacefulZoneAdapter extends RefCounted:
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
