extends RefCounted

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")
## Reuse cast scratch only while it cannot escape to hooks or fatal-hit state.
const Resolver = preload("res://System/damage_system/damage_resolver.gd")
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
static var _fast := CombatRuntime.has(&"cast-scratch")
var _ctx: DamageCtx
var _result: Resolver.DamageResult
var _busy := false
var _batch_enabled := false
var _commits := 0

var _source: WeakRef
var _damage: float
var _attack_uid: String
var _parent_event_id: int
var _proc_depth: int
var _buffs: BuffService
var _prepared: BuffService.PreparedSource
var _empty_context := {}


func _init(cast: ExecutionContext, source: BaseUnit, amount: float, buffs: BuffService) -> void:
	_buffs = buffs
	if buffs != null:
		_prepared = buffs.prepare_source(source)
	_source = _prepared.reference if _prepared != null else weakref(source)
	_damage = amount
	var lineage := DamageCtx.new(null, null, amount)
	cast.apply_lineage_to_damage(lineage)
	_attack_uid = lineage.attack_uid
	_parent_event_id = lineage.parent_event_id
	_proc_depth = lineage.proc_depth


func hit(target: BaseUnit) -> bool:
	if not (_fast or _batch_enabled) or not Pressure.enabled:
		return _hit(target)
	var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
	Pressure.damage_depth += 1
	if Pressure.CpuDetail.damage: Pressure.CpuDetail.push("prepared_hit")
	var alive := _hit(target)
	if Pressure.CpuDetail.damage: Pressure.CpuDetail.pop()
	Pressure.damage_depth -= 1
	Pressure.end("damage_resolution", started)
	return alive


func _hit(target: BaseUnit) -> bool:
	if (_fast or _batch_enabled) and not _busy:
		var mark := Time.get_ticks_usec() if Pressure.profile_strike else -1
		var source := _source.get_ref() as BaseUnit
		var battle := Resolver._get_active_battle()
		if (source != null and battle != null and battle.accepting_events and battle.use_rule_event_shortcut
				and target is Enemy and (target as Enemy)._enemy_flags == 0
				and target.is_alive() and not target.is_queued_for_deletion() and target.is_inside_tree()
				and source.action_damage_callback_list.is_empty() and target.take_damage_callback_list.is_empty()
				and source.spell_crit_chance <= 0.0 and not target.is_magic_immune()
				and not Resolver.damage_trace.is_valid() and not battle.rules.observes_normal_damage(source, target)
				and target.runtime.defense_mask == 0
				and target.runtime.temporary_shields.is_empty() and not (target as Enemy)._boss_enraged_flag
				and target.clazz != null and not target.clazz.get(&"is_boss") and int(target.clazz.get(&"population_weight")) < 2
				and float(battle.global_stats.get(&"origination_dual_curse_mult", 0.0)) <= 0.0
				and _buffs != null and battle.resolve_buff_service() == _buffs
				and _buffs.hit_traits_for_damage(target.get_instance_id()) == 0):
			if mark >= 0:
				mark = Pressure.strike_mark(&"damage_check", mark)
			var dealt := source.damage_dealt_mult
			var amount := maxf(_damage, 0.0) * maxf(dealt, 0.0) * maxf(target.damage_taken_mult, 0.0) * DamageTypeMatrix.get_multiplier(0, target.defense_element_type)
			if target.use_layered_defense or not is_zero_approx(target.magic_resistance):
				amount = Resolver.magic_after_resistance(amount, target.magic_resistance, source.magic_pen)
			if target.max_hit_hp_ratio > 0.0 and target.max_health > 0.0:
				amount = minf(amount, target.max_health * target.max_hit_hp_ratio)
			if amount > 0.0 and amount < target.health:
				_busy = true
				if _ctx == null:
					_ctx = _new_context(target)
					_result = Resolver.DamageResult.new()
				else:
					_ctx.target = target
				_ctx.damage = _damage
				_ctx.damage_dealt_mult = dealt
				_result.target_alive = true
				var pos: Vector3 = target.get_world_position()
				if mark >= 0:
					mark = Pressure.strike_mark(&"damage_math_pose", mark)
				target.play_damage_contact_audio()
				if mark >= 0:
					Pressure.strike_mark(&"contact_audio", mark)
				_commit_simple(target, battle, pos, amount)
				var alive := _result.target_alive
				if _result.exposed or _result.killed:
					_ctx = null
					_result = null
				_busy = false
				_commits += 1
				if Pressure.enabled:
					Pressure.count("damaging_hits")
					Pressure.peak("scratch_hits_per_cast", _commits)
				return alive
	_flush_notifications()
	return target.take_skill_damage(_new_context(target))


func _flush_notifications() -> void:
	pass


func _commit_simple(target: BaseUnit, battle: Object, pos: Vector3, amount: float) -> void:
	# Always recheck hitch/detonation after user callbacks.
	Resolver._commit_hit(_ctx, _result, target, battle, _buffs, pos, amount, true, -1, -1)


func _new_context(target: BaseUnit) -> DamageCtx:
	var damage := DamageCtx.new(null, target, _damage, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
	damage._source_ref = _source
	damage.attack_uid = _attack_uid
	damage.parent_event_id = _parent_event_id
	damage.proc_depth = _proc_depth
	return damage


func apply_impact(target: BaseUnit, definition: BuffDefinition) -> void:
	# BuffService duplicates the context for each retained lease.
	_buffs.acquire(definition, _source.get_ref(), target, _empty_context, _prepared, false)
