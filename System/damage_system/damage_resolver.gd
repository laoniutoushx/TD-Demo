extends RefCounted

const DamageTypeMatrixScript = preload("res://System/damage_system/damage_type_matrix.gd")
const CombatRng = preload("res://System/combat/combat_rng.gd")
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")


static var _cached_deities_sec: Dictionary = {}
static var _sos_ref: WeakRef
static var _active_battle_ref: WeakRef
static var damage_trace: Callable
static var _batch_simple_hits := "--batch-simple-hits" in OS.get_cmdline_user_args()
static var _reuse_hit_traits := "--reuse-hit-traits" in OS.get_cmdline_user_args()
static var _skip_guaranteed_skill_evasion := "--skip-guaranteed-skill-evasion" in OS.get_cmdline_user_args()

static func _next_randf() -> float:
	return CombatRng.next_float()

class DamageResult extends RefCounted:
	var exposed := false
	var target_alive := false
	var missed := false
	var immune := false
	var immune_reason: StringName = &""
	var critical := false
	var spell_critical := false
	var mana_shield_damage := 0.0
	var mana_consumed := 0.0
	var shell_damage := 0.0
	var shield_damage := 0.0
	var health_damage := 0.0
	var shell_broken := false
	var killed := false


static func resolve(ctx: DamageCtx, source_modifiers := true, target_modifiers := true) -> DamageResult:
	if not Pressure.enabled:
		return _resolve_traced(ctx, source_modifiers, target_modifiers)
	var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
	Pressure.damage_depth += 1
	var result := _resolve_traced(ctx, source_modifiers, target_modifiers)
	Pressure.damage_depth -= 1
	Pressure.end("damage_resolution", started)
	if result.health_damage + result.shell_damage + result.shield_damage + result.mana_shield_damage > 0.0:
		Pressure.count("damaging_hits")
	return result


static func _resolve_traced(ctx: DamageCtx, source_modifiers: bool, target_modifiers: bool) -> DamageResult:
	if not damage_trace.is_valid() or ctx == null:
		return _resolve(ctx, source_modifiers, target_modifiers)
	var entry := {
		"attack_id": ctx.attack_uid,
		"source": ctx.source.get_instance_id() if is_instance_valid(ctx.source) else 0,
		"target": ctx.target.get_instance_id() if is_instance_valid(ctx.target) else 0,
		"role": str(ctx.hit_role),
		"input_damage": ctx.damage,
	}
	var result := _resolve(ctx, source_modifiers, target_modifiers)
	entry.merge({
		"critical": ctx.damage_type == DamageCtx.DamageType.CRITICAL or result.critical,
		"spell_critical": result.spell_critical, "missed": result.missed, "immune": result.immune,
		"shield": result.shield_damage, "shell": result.shell_damage,
		"mana_shield": result.mana_shield_damage, "health_damage": result.health_damage,
	})
	damage_trace.call(entry)
	return result


static func _resolve(ctx: DamageCtx, source_modifiers: bool, target_modifiers: bool) -> DamageResult:
	var result := DamageResult.new()
	if ctx == null or not is_instance_valid(ctx.target) or ctx.target.is_queued_for_deletion() or not ctx.target.is_alive():
		return result
	var target := ctx.target
	var target_node: Variant = target
	var impact_position := Vector3.ZERO
	if target_node is Node3D:
		impact_position = target.get_world_position() if target_node.is_inside_tree() else target_node.position
	var battle := _get_active_battle()
	if battle != null and not battle.accepting_events:
		return result
	if source_modifiers and is_instance_valid(ctx.source):
		roll_source_critical(ctx)
		ctx.damage_dealt_mult = ctx.source.damage_dealt_mult
		ctx = ctx.source.action_damage(ctx)
	if ctx == null or not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_alive():
		return result
	if source_modifiers or target_modifiers:
		target.play_damage_contact_audio()
	if target_modifiers and not target.take_damage_callback_list.is_empty():
		var callbacks := target.take_damage_callback_list
		if callbacks.size() == 1:
			var callback: Callable = callbacks[0]
			if callback.is_valid():
				ctx = callback.call(ctx)
			if ctx == null or not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_alive():
				return result
		else:
			for callback in callbacks.duplicate():
				if callback.is_valid():
					ctx = callback.call(ctx)
					if ctx == null or not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_alive():
						return result
	if not is_instance_valid(target) or not target.is_alive():
		return result

	result.target_alive = true
	var guaranteed_skill_hit := _skip_guaranteed_skill_evasion and ctx.damage_source_type == DamageCtx.DamageSourceType.SKILL and not ctx.can_miss
	if target_modifiers and not guaranteed_skill_hit and ctx.damage_type != DamageCtx.DamageType.MISS:
		var target_can_move := true
		if target.has_method(&"can_move"):
			target_can_move = bool(target.call(&"can_move"))
		var source_hit := _source_hit_chance(ctx)
		var bonus_hit := maxf(0.0, source_hit - 1.0)
		if target_can_move and (ctx.damage_source_type != DamageCtx.DamageSourceType.SKILL or ctx.can_miss):
			for roll in target.runtime.legacy_evasion_rolls.values():
				if roll == null:
					continue
				if bonus_hit <= 0.0:
					if roll.next():
						ctx.damage_type = DamageCtx.DamageType.MISS
						break
				else:
					var eff_roll := maxf(0.0, roll.chance - bonus_hit)
					if eff_roll > 0.0 and _next_randf() < eff_roll:
						ctx.damage_type = DamageCtx.DamageType.MISS
						break
		if ctx.damage_type != DamageCtx.DamageType.MISS and (ctx.damage_source_type == DamageCtx.DamageSourceType.UNIT or ctx.can_miss):
			var raw_evasion := target.evasion_chance if target_can_move else 0.0
			var miss_chance := effective_miss_chance(source_hit, raw_evasion)
			if miss_chance > 0.0 and _next_randf() < miss_chance:
				ctx.damage_type = DamageCtx.DamageType.MISS

	result.missed = ctx.damage_type == DamageCtx.DamageType.MISS
	if result.missed:
		target.notify_damage_resolved(ctx, 0.0)
		return result

	var dmg_cat: DamageCtx.DamageCategory = ctx.resolve_damage_category()
	if target_modifiers:
		if target.is_invulnerable():
			result.immune = true
			result.immune_reason = &"invulnerable"
			ctx.immune_reason = &"invulnerable"
			target.notify_damage_resolved(ctx, 0.0)
			return result
		if dmg_cat == DamageCtx.DamageCategory.PHYSICAL and target.is_physical_immune():
			result.immune = true
			result.immune_reason = &"physical_immune"
			ctx.immune_reason = &"physical_immune"
			target.notify_damage_resolved(ctx, 0.0)
			return result
		if dmg_cat == DamageCtx.DamageCategory.MAGICAL and not ctx.pierces_magic_immune and target.is_magic_immune():
			result.immune = true
			result.immune_reason = &"magic_immune"
			ctx.immune_reason = &"magic_immune"
			target.notify_damage_resolved(ctx, 0.0)
			return result

	result.spell_critical = ctx.is_spell_crit or ctx.damage_type == DamageCtx.DamageType.SPELL_CRITICAL
	result.critical = ctx.damage_type == DamageCtx.DamageType.CRITICAL or result.spell_critical


	var buff_service: BuffService = battle.resolve_buff_service() if battle != null else null

	var taken_mult := target.damage_taken_mult if target_modifiers else 1.0
	var type_mult: float = DamageTypeMatrixScript.get_multiplier(ctx.attack_element_type, target.defense_element_type)
	# Crit, source and target callbacks, immunity and evasion have already run.
	# Commit through the same event and health path, including reentrant hooks.
	if (_batch_simple_hits and target_modifiers and source_modifiers and not damage_trace.is_valid()
			and ctx.damage_source_type == DamageCtx.DamageSourceType.SKILL and ctx.attack_element_type == 0
			and dmg_cat == DamageCtx.DamageCategory.MAGICAL
			and target.armor_shell_remaining == 0.0 and target.shield_remaining == 0.0
			and target.magic_resistance == 0.0 and target.max_hit_hp_ratio <= 0.0
			and target.runtime.temporary_shields.is_empty() and target is Enemy
			and (target as Enemy)._enemy_flags == 0 and target.get(&"_boss_enraged_flag") != true
			and target.clazz != null and not target.clazz.get(&"is_boss")
			and int(target.clazz.get(&"population_weight")) < 2
			and battle != null and float(battle.global_stats.get(&"origination_dual_curse_mult", 0.0)) <= 0.0
			and buff_service != null and buff_service.hit_traits_for_damage(target.get_instance_id()) == 0):
		var amount := maxf(ctx.damage, 0.0) * maxf(ctx.damage_dealt_mult, 0.0) * maxf(taken_mult, 0.0) * type_mult
		if amount > 0.0 and amount < target.health:
			Pressure.peak("simple_skill_hit", 1)
			return _commit_hit(ctx, result, target, battle, buff_service, impact_position, amount, true, 0, buff_service.hit_traits_revision)
	if ctx.attack_element_type >= 1 and ctx.attack_element_type <= 5:
		if _cached_deities_sec.is_empty():
			_cached_deities_sec = ItemSystem.Balance.section("deities")
		var settings := _cached_deities_sec
		var global_aff := float(battle.draft.affinity.get(ctx.attack_element_type, 0.0)) if battle != null else 0.0
		var unit_aff := float(ctx.source.runtime.get_element_affinity(ctx.attack_element_type)) if is_instance_valid(ctx.source) and ctx.source.get(&"runtime") != null else 0.0
		var off_aff := global_aff + unit_aff
		if off_aff > 0.0 and source_modifiers and is_instance_valid(ctx.source) and ctx.source.player_group == 0:
			type_mult *= 1.0 + float(settings.get("offense_cap", 0.30)) * off_aff / (maxf(0.001, float(settings.get("offense_half", 40))) + off_aff)
		if global_aff > 0.0 and target_modifiers and target.player_group == 0:
			type_mult *= 1.0 - float(settings.get("defense_cap", 0.20)) * global_aff / (maxf(0.001, float(settings.get("defense_half", 50))) + global_aff)
		if source_modifiers and is_instance_valid(ctx.source):
			var elem_power := _source_stat(ctx, &"element_power")
			if not is_zero_approx(elem_power):
				type_mult *= maxf(0.1, 1.0 + elem_power)
	if battle != null and source_modifiers and ctx.attack_element_type == 3 and is_instance_valid(ctx.source) and ctx.source.player_group == 0:
		var chill_rank := int(battle.draft.get_card_level(&"gonggong_tide"))
		if chill_rank > 0 and target.move_speed < target.base_move_speed:
			type_mult *= 1.0 + float(battle.draft.ranked_value(&"gonggong_tide", [0.04, 0.07, 0.10]))
	if battle != null and source_modifiers and is_instance_valid(ctx.source) and ctx.source.player_group == 0:
		match ctx.attack_element_type:
			2:
				var rank := int(battle.draft.get_card_level(&"qing_teng"))
				if rank > 0 and ctx.damage_source_type == DamageCtx.DamageSourceType.SKILL:
					type_mult *= 1.0 + float(battle.draft.ranked_value(&"qing_teng", [0.04, 0.07, 0.10]))
			4:
				var rank := int(battle.draft.get_card_level(&"zhurong_melt"))
				if rank > 0 and buff_service != null and buff_service.has_active_group(target, &"five_deity_burn"):
					type_mult *= 1.0 + float(battle.draft.ranked_value(&"zhurong_melt", [0.03, 0.05, 0.07]))
	var boss_mult := 1.0
	var is_boss_or_elite: bool = target.clazz != null and (target.clazz.get(&"is_boss") == true or (target.clazz.get(&"population_weight") != null and int(target.clazz.get(&"population_weight")) >= 2))
	if is_boss_or_elite:
		boss_mult += maxf(0.0, _source_stat(ctx, &"boss_dmg"))
	var orig_mult := 1.0
	if battle != null and buff_service != null:
		var o_bonus: float = float(battle.global_stats.get(&"origination_dual_curse_mult", 0.0))
		if o_bonus > 0.0 and buff_service.count_distinct_curse_groups(target) >= 2:
			orig_mult += o_bonus
	var remaining: float = maxf(ctx.damage, 0.0) * maxf(ctx.damage_dealt_mult, 0.0) * maxf(taken_mult, 0.0) * type_mult * boss_mult * orig_mult
	if target.get(&"_boss_enraged_flag") == true:
		remaining *= 0.45
	var hit_traits := -1
	var hit_traits_revision := -1
	if _reuse_hit_traits and target_modifiers and buff_service != null:
		hit_traits = buff_service.hit_traits_for_damage(target.get_instance_id())
		hit_traits_revision = buff_service.hit_traits_revision
	var ms_spec: Dictionary = {}
	if target_modifiers and buff_service != null and (hit_traits & BuffService.HIT_MANA_SHIELD) != 0:
		ms_spec = buff_service.get_mana_shield_spec(target)
	if not ms_spec.is_empty() and bool(ms_spec.get("before_defense", false)):
		remaining = _apply_mana_shield(target, ms_spec, remaining, result)
	if target_modifiers and not ctx.bypasses_defense():
		if dmg_cat == DamageCtx.DamageCategory.MAGICAL:
			if target.use_layered_defense or not is_zero_approx(target.magic_resistance):
				var m_pen := clampf(_source_stat(ctx, &"magic_pen"), 0.0, 0.85)
				var raw_mr: float = target.magic_resistance
				var eff_mr: float = raw_mr * (1.0 - m_pen) if raw_mr >= 0.0 else raw_mr
				remaining *= clampf(1.0 - clampf(eff_mr, -0.65, 0.90), 0.10, 1.65)
		elif target.use_layered_defense:
			var pen := clampf(_source_stat(ctx, &"armor_pen"), 0.0, 0.85)
			var eff_armor := target.armor_amount * (1.0 - pen) if target.armor_amount >= 0.0 else target.armor_amount
			if eff_armor < 0.0:
				remaining *= minf(1.75, 2.0 - pow(0.94, absf(eff_armor)))
			else:
				var armor_ratio := 1.0 / (1.0 + 0.06 * eff_armor)
				if ctx.armor_min_damage_ratio > 0.0:
					armor_ratio = maxf(ctx.armor_min_damage_ratio, armor_ratio)
				remaining *= armor_ratio
		if target.max_hit_hp_ratio > 0.0 and target.max_health > 0.0:
			remaining = minf(remaining, target.max_health * target.max_hit_hp_ratio)
		if not ms_spec.is_empty() and not bool(ms_spec.get("before_defense", false)):
			remaining = _apply_mana_shield(target, ms_spec, remaining, result)
		if target.use_layered_defense:
			var shell_multiplier := maxf(ctx.shell_multiplier, 0.001)
			result.shell_damage = minf(target.armor_shell_remaining, remaining * shell_multiplier)
			target.armor_shell_remaining -= result.shell_damage
			remaining = maxf(0.0, remaining - result.shell_damage / shell_multiplier)
			result.shell_broken = result.shell_damage > 0.0 and target.armor_shell_remaining <= 0.0
	else:
		if target_modifiers and target.max_hit_hp_ratio > 0.0 and target.max_health > 0.0:
			remaining = minf(remaining, target.max_health * target.max_hit_hp_ratio)
		if not ms_spec.is_empty() and not bool(ms_spec.get("before_defense", false)):
			remaining = _apply_mana_shield(target, ms_spec, remaining, result)
	if target_modifiers:
		result.shield_damage = target.runtime.absorb_temporary_shield_damage(remaining)
		remaining -= result.shield_damage
		if target.use_layered_defense:
			var absorbed := minf(target.shield_remaining, remaining)
			result.shield_damage += absorbed
			target.shield_remaining -= absorbed
			remaining -= absorbed

	return _commit_hit(ctx, result, target, battle, buff_service, impact_position, remaining, target_modifiers, hit_traits, hit_traits_revision)


static func _commit_hit(ctx: DamageCtx, result: DamageResult, target: BaseUnit, battle: Object,
		buff_service: BuffService, impact_position: Vector3, remaining: float, target_modifiers: bool,
		hit_traits: int, hit_traits_revision: int) -> DamageResult:
	result.health_damage = minf(remaining, maxf(target.health, 0.0))
	if battle != null and battle.damage_monitor.is_valid() and target.player_group != 0 and not target.has_meta(&"resource_enemy") and is_instance_valid(ctx.source) and ctx.source.player_group == 0:
		battle.damage_monitor.call(result.health_damage, result.shell_damage, target.clazz != null and target.clazz.get(&"is_boss") == true, int(target.get_meta(&"origin_wave", 0)))
	var target_buff_tags: Array[StringName] = []
	var target_buff_stacks: Dictionary = {}
	if (result.shell_broken or (result.health_damage > 0.0 and result.health_damage >= target.health)) and buff_service != null:
		for buff in buff_service.get_active_buff_snapshots(target):
			var group := StringName(buff["group_key"])
			target_buff_tags.append(group)
			target_buff_stacks[group] = int(buff["stacks"])
			for tag in buff.get("tags", []):
				if tag not in target_buff_tags:
					target_buff_tags.append(tag)
	var hitch_ratio := 0.0
	var hitch_targets: Array = []
	if target_modifiers and not ctx.is_hitch_echo and result.health_damage > 0.0 and buff_service != null:
		if (hit_traits & BuffService.HIT_HITCH) != 0 or hit_traits_revision != buff_service.hit_traits_revision:
			hitch_ratio = buff_service.get_hitch_share_ratio(target)
		if hitch_ratio > 0.0:
			hitch_targets = buff_service.get_hitch_targets(target)
	if result.health_damage > 0.0:
		target.health -= result.health_damage
		if not is_instance_valid(target) or target.is_queued_for_deletion():
			result.target_alive = false
			return result
		if target.health <= 0.0:
			result.killed = true
			result.target_alive = false
			target._last_fatal_damage_ctx = ctx
			target.do_logical_death()
		elif buff_service != null and target_modifiers:
			var live_target := ctx.target
			if is_instance_valid(live_target) and live_target == target and live_target.is_alive() and not live_target.is_queued_for_deletion():
				if (hit_traits & BuffService.HIT_DETONATE) != 0 or hit_traits_revision != buff_service.hit_traits_revision:
					buff_service.notify_damage_taken(live_target, result.health_damage)
		if hitch_ratio > 0.0 and not hitch_targets.is_empty():
			var echo_dmg := result.health_damage * hitch_ratio
			var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
			for ht in hitch_targets:
				if is_instance_valid(ht) and ht.has_method(&"is_alive") and ht.call(&"is_alive") and ht.has_method(&"receive_damage"):
					var h_ctx = dmg_ctx_cls.new(ctx.source if is_instance_valid(ctx.source) else null, ht, echo_dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
					h_ctx.ignore_defense = true
					h_ctx.is_hitch_echo = true
					h_ctx.is_secondary = true
					h_ctx.hit_role = &"hitch_echo"
					h_ctx.proc_depth = ctx.proc_depth + 1
					ht.call(&"receive_damage", h_ctx, false, true)
	if is_instance_valid(target) and not target.is_queued_for_deletion():
		target.notify_damage_resolved(ctx, result.shell_damage + result.shield_damage + result.mana_shield_damage + result.health_damage)
	_emit_resolution_events(battle, ctx, result, impact_position, target_buff_tags, target_buff_stacks)
	return result


static func _source_hit_chance(ctx: DamageCtx) -> float:
	if ctx == null:
		return 1.0
	if ctx.source_stats.has(&"hit_chance"):
		return float(ctx.source_stats.get(&"hit_chance"))
	if is_instance_valid(ctx.source) and ctx.source.get(&"hit_chance") != null:
		return float(ctx.source.get(&"hit_chance"))
	return 1.0


static func effective_miss_chance(source_hit: float, target_evasion: float) -> float:
	return clampf(target_evasion + (1.0 - source_hit), 0.0, 1.0)


static func _source_stat(ctx: DamageCtx, key: StringName) -> float:
	var value: Variant = ctx.source_stats.get(key) if ctx.source_stats.has(key) else (ctx.source.get(key) if is_instance_valid(ctx.source) else null)
	return float(value) if value != null else 0.0


static func _get_active_level() -> Object:
	var sos_node := _sos_ref.get_ref() as Node if _sos_ref != null else null
	if not is_instance_valid(sos_node) or not sos_node.is_inside_tree():
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return null
		sos_node = (loop as SceneTree).root.get_node_or_null(^"SOS")
		if not is_instance_valid(sos_node):
			return null
		_sos_ref = weakref(sos_node)
	if sos_node.get(&"main") == null:
		return null
	var lc: Variant = sos_node.get(&"main").get(&"level_controller")
	if not is_instance_valid(lc):
		return null
	return lc.get(&"_cur_scene")


static func set_active_battle(battle: Object) -> void:
	_active_battle_ref = weakref(battle) if is_instance_valid(battle) else null


static func clear_active_battle(battle: Object) -> void:
	if _active_battle_ref != null and _active_battle_ref.get_ref() == battle:
		_active_battle_ref = null


static func _get_active_battle() -> Object:
	if _active_battle_ref != null:
		var battle := _active_battle_ref.get_ref() as Object
		if battle != null:
			return battle
	var level := _get_active_level()
	return level.get(&"combat_context") if is_instance_valid(level) else null


static func apply_combat_context_defaults(ctx: DamageCtx, source: Object = null) -> void:
	if ctx == null:
		return
	if is_instance_valid(source):
		if ctx.attack_element_type == 0 and source.get(&"attack_element_type") != null:
			ctx.attack_element_type = int(source.get(&"attack_element_type"))
		if ctx.damage_source_type == DamageCtx.DamageSourceType.SKILL and source.get(&"runtime") != null:
			ctx.damage *= source.runtime.get_spirit_skill_mult()
	if ctx.armor_min_damage_ratio <= 0.0:
		var battle := _get_active_battle()
		if battle != null:
			ctx.armor_min_damage_ratio = float(battle.global_stats.get(&"armor_min_damage_ratio", 0.0))


static func _apply_mana_shield(target: BaseUnit, ms_spec: Dictionary, remaining: float, result: DamageResult) -> float:
	if remaining <= 0.0 or not is_instance_valid(target) or target.mana <= 0.0:
		return remaining
	var absorb_ratio := clampf(float(ms_spec.get("absorb_ratio", 0.0)), 0.0, 1.0)
	var dpm := maxf(0.001, float(ms_spec.get("damage_per_mana", 1.0)))
	if absorb_ratio <= 0.0:
		return remaining
	var absorbed := minf(remaining * absorb_ratio, target.mana * dpm)
	if absorbed <= 0.0:
		return remaining
	var mana_spent := absorbed / dpm
	target.mana = maxf(0.0, target.mana - mana_spent)
	result.mana_shield_damage += absorbed
	result.mana_consumed += mana_spent
	return maxf(0.0, remaining - absorbed)


static func effective_crit_multiplier(raw_mult: float, target: Object) -> float:
	var cd_red := 0.0
	if is_instance_valid(target) and target.get(&"crit_damage_reduction") != null:
		cd_red = clampf(float(target.get(&"crit_damage_reduction")), 0.0, 0.75)
	return 1.0 + maxf(0.0, raw_mult - 1.0) * (1.0 - cd_red)


static func roll_source_critical(ctx: DamageCtx) -> void:
	var source := ctx.source
	if not is_instance_valid(source) or ctx.damage_type != DamageCtx.DamageType.NORMAL:
		return
	var dmg_cat: DamageCtx.DamageCategory = ctx.resolve_damage_category()
	if dmg_cat == DamageCtx.DamageCategory.PURE:
		return
	var crit_res := 0.0
	if is_instance_valid(ctx.target):
		crit_res = clampf(ctx.target.crit_chance_resist, 0.0, 0.75)
	if dmg_cat == DamageCtx.DamageCategory.PHYSICAL:
		if ctx.damage_source_type != DamageCtx.DamageSourceType.SKILL or ctx.can_crit:
			for id in source.runtime.legacy_critical_rolls:
				var roll: ProbabilityController = source.runtime.legacy_critical_rolls[id]
				if roll != null and roll.next():
					ctx.damage_type = DamageCtx.DamageType.CRITICAL
					ctx.damage *= effective_crit_multiplier(source.runtime.legacy_critical_multipliers[id], ctx.target)
		var eff_crit := maxf(0.0, source.crit_chance - crit_res)
		if ctx.damage_type == DamageCtx.DamageType.NORMAL and eff_crit > 0.0:
			if (ctx.damage_source_type == DamageCtx.DamageSourceType.UNIT or ctx.can_crit) and _next_randf() < eff_crit:
				ctx.damage_type = DamageCtx.DamageType.CRITICAL
				ctx.damage *= effective_crit_multiplier(maxf(source.crit_multiplier, 1.0), ctx.target)
	elif dmg_cat == DamageCtx.DamageCategory.MAGICAL:
		if ctx.can_spell_crit:
			var sc_chance: float = maxf(0.0, source.spell_crit_chance - crit_res)
			if sc_chance > 0.0 and _next_randf() < sc_chance:
				var sc_mult: float = source.spell_crit_multiplier
				ctx.damage_type = DamageCtx.DamageType.SPELL_CRITICAL
				ctx.is_spell_crit = true
				ctx.damage *= effective_crit_multiplier(maxf(sc_mult, 1.0), ctx.target)


static func _emit_resolution_events(battle: Object, ctx: DamageCtx, result: DamageResult, impact_position: Vector3, target_buff_tags: Array[StringName], target_buff_stacks: Dictionary) -> void:
	if battle == null or not battle.accepting_events:
		return
	var root_id := ctx.attack_uid
	var total_dmg: float = result.shell_damage + result.shield_damage + result.health_damage
	if not result.missed and total_dmg > 0.0 and is_instance_valid(ctx.source) and is_instance_valid(ctx.target) and battle.prepare_rule_only_event(&"on_damage_dealt", ctx.source, ctx.target):
		result.exposed = true
		var dealt_payload := CombatEventPayload.create(&"on_damage_dealt", root_id, ctx.source, ctx.target, ctx.proc_depth, {
			"attack_round": ctx.attack_round,
			"is_secondary": ctx.is_secondary,
			"tags": target_buff_tags,
			"buff_stacks": target_buff_stacks,
		})
		dealt_payload.position = impact_position
		dealt_payload.parent_event_id = ctx.parent_event_id
		dealt_payload.damage_ctx = ctx
		dealt_payload.damage_result = result
		battle.emit_combat_event(&"on_damage_dealt", dealt_payload)
	if result.shell_broken and battle.prepare_rule_only_event(&"on_shell_broken", ctx.source, ctx.target):
		var shell_payload := CombatEventPayload.create(&"on_shell_broken", root_id, ctx.source, ctx.target, ctx.proc_depth, {"tags": target_buff_tags})
		shell_payload.position = impact_position
		shell_payload.parent_event_id = ctx.parent_event_id
		shell_payload.damage_ctx = ctx
		shell_payload.damage_result = result
		battle.emit_combat_event(&"on_shell_broken", shell_payload)
	if result.killed:
		var kill_src: BaseUnit = ctx.source
		var by_illusion := false
		if is_instance_valid(kill_src) and kill_src.has_method(&"resolve_credit_unit"):
			var credited: Variant = kill_src.call(&"resolve_credit_unit")
			if is_instance_valid(credited) and credited != kill_src:
				kill_src = credited as BaseUnit
				by_illusion = true
		if ctx.credit_ref != null:
			kill_src = ctx.credit_ref.get_ref() as BaseUnit
			if is_instance_valid(kill_src) and (not kill_src.is_alive() or kill_src.is_queued_for_deletion()):
				kill_src = null
			by_illusion = ctx.fired_by_illusion
		var kill_payload := CombatEventPayload.create(&"on_unit_killed", root_id, kill_src, ctx.target, ctx.proc_depth, {
			"from_ult": ctx.from_ult, "tags": target_buff_tags, "buff_stacks": target_buff_stacks, "killed_by_illusion": by_illusion,
		})
		kill_payload.position = impact_position
		kill_payload.parent_event_id = ctx.parent_event_id
		kill_payload.damage_ctx = ctx
		kill_payload.damage_result = result
		battle.record_kill(kill_payload)
