extends RefCounted

const DamageTypeMatrixScript = preload("res://System/damage_system/damage_type_matrix.gd")

class DamageResult extends RefCounted:
	var target_alive := false
	var missed := false
	var critical := false
	var shell_damage := 0.0
	var shield_damage := 0.0
	var health_damage := 0.0
	var shell_broken := false
	var killed := false


static func resolve(ctx: DamageCtx, source_modifiers := true, target_modifiers := true) -> DamageResult:
	var result := DamageResult.new()
	if ctx == null or not is_instance_valid(ctx.target) or not ctx.target.is_alive():
		return result
	var target := ctx.target
	if source_modifiers and is_instance_valid(ctx.source):
		roll_source_critical(ctx)
		ctx.damage_dealt_mult = ctx.source.damage_dealt_mult
		ctx = ctx.source.action_damage(ctx)
	if ctx == null:
		return result
	if source_modifiers or target_modifiers:
		target.play_damage_contact_audio()
	if target_modifiers:
		for callback in target.take_damage_callback_list.duplicate():
			if callback.is_valid():
				ctx = callback.call(ctx)
				if ctx == null:
					return result
	if not is_instance_valid(target) or not target.is_alive():
		return result

	result.target_alive = true
	if target_modifiers and ctx.damage_type != DamageCtx.DamageType.MISS:
		var target_can_move := true
		if target.has_method(&"can_move"):
			target_can_move = bool(target.call(&"can_move"))
		if target_can_move:
			if ctx.damage_source_type != DamageCtx.DamageSourceType.SKILL or ctx.can_miss:
				for roll in target.runtime.legacy_evasion_rolls.values():
					if roll != null and roll.next():
						ctx.damage_type = DamageCtx.DamageType.MISS
						break
			if ctx.damage_type != DamageCtx.DamageType.MISS and target.evasion_chance > 0.0:
				if (ctx.damage_source_type == DamageCtx.DamageSourceType.UNIT or ctx.can_miss) and randf() < target.evasion_chance:
					ctx.damage_type = DamageCtx.DamageType.MISS

	result.missed = ctx.damage_type == DamageCtx.DamageType.MISS
	if result.missed:
		target.notify_damage_resolved(ctx, 0.0)
		return result

	result.critical = ctx.damage_type == DamageCtx.DamageType.CRITICAL


	var active_level := _get_active_level()
	var buff_service: BuffService = null
	if is_instance_valid(active_level) and active_level.get(&"combat_context") != null:
		buff_service = active_level.get(&"combat_context").resolve_buff_service()

	var taken_mult := target.damage_taken_mult if target_modifiers else 1.0
	var type_mult: float = DamageTypeMatrixScript.get_multiplier(ctx.attack_element_type, target.defense_element_type)
	var boss_mult := 1.0
	var is_boss_or_elite: bool = target.clazz != null and (target.clazz.get(&"is_boss") == true or (target.clazz.get(&"population_weight") != null and int(target.clazz.get(&"population_weight")) >= 2))
	if is_instance_valid(ctx.source) and is_boss_or_elite and ctx.source.get(&"boss_dmg") != null:
		boss_mult += maxf(0.0, float(ctx.source.get(&"boss_dmg")))
	var orig_mult := 1.0
	if is_instance_valid(active_level) and active_level.get(&"combat_context") != null and buff_service != null:
		var o_bonus: float = float(active_level.get(&"combat_context").global_stats.get(&"origination_dual_curse_mult", 0.0))
		if o_bonus > 0.0 and buff_service.count_distinct_curse_groups(target) >= 2:
			orig_mult += o_bonus
	var remaining: float = maxf(ctx.damage, 0.0) * maxf(ctx.damage_dealt_mult, 0.0) * maxf(taken_mult, 0.0) * type_mult * boss_mult * orig_mult
	if target.get(&"_boss_enraged_flag") == true:
		remaining *= 0.45
	if target_modifiers and target.use_layered_defense and not ctx.ignore_defense:
		if ctx.damage_source_type == DamageCtx.DamageSourceType.SKILL:
			remaining *= clampf(1.0 - clampf(target.magic_resistance, -0.50, 0.95), 0.05, 1.50)
		else:
			var pen := clampf(float(ctx.source.get(&"armor_pen")), 0.0, 0.85) if (is_instance_valid(ctx.source) and ctx.source.get(&"armor_pen") != null) else 0.0
			var eff_armor := target.armor_amount * (1.0 - pen) if target.armor_amount >= 0.0 else target.armor_amount
			if eff_armor < 0.0:
				remaining *= 1.0 + minf(0.75, absf(eff_armor) * 0.03)
			elif ctx.armor_min_damage_ratio > 0.0:
				remaining = maxf(remaining * ctx.armor_min_damage_ratio, remaining - eff_armor)
			else:
				remaining = maxf(0.0, remaining - eff_armor)
		var shell_multiplier := maxf(ctx.shell_multiplier, 0.001)
		result.shell_damage = minf(target.armor_shell_remaining, remaining * shell_multiplier)
		target.armor_shell_remaining -= result.shell_damage
		remaining = maxf(0.0, remaining - result.shell_damage / shell_multiplier)
		result.shell_broken = result.shell_damage > 0.0 and target.armor_shell_remaining <= 0.0
	if target_modifiers:
		result.shield_damage = target.runtime.absorb_temporary_shield_damage(remaining)
		remaining -= result.shield_damage
		if target.use_layered_defense:
			var absorbed := minf(target.shield_remaining, remaining)
			result.shield_damage += absorbed
			target.shield_remaining -= absorbed
			remaining -= absorbed

	result.health_damage = minf(remaining, maxf(target.health, 0.0))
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
		hitch_ratio = buff_service.get_hitch_share_ratio(target)
		if hitch_ratio > 0.0:
			hitch_targets = buff_service.get_hitch_targets(target)
	if result.health_damage > 0.0:
		target.health -= result.health_damage
		if target.health <= 0.0:
			result.killed = true
			result.target_alive = false
			target._last_fatal_damage_ctx = ctx
			target.do_logical_death()
		elif buff_service != null and target_modifiers:
			buff_service.notify_damage_taken(target, result.health_damage, ctx.source)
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
	target.notify_damage_resolved(ctx, result.shell_damage + result.shield_damage + result.health_damage)
	_emit_resolution_events(ctx, result, target_buff_tags, target_buff_stacks)
	return result


static func _get_active_level() -> Object:
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return null
	var sos_node := (loop as SceneTree).root.get_node_or_null(^"SOS")
	if not is_instance_valid(sos_node) or sos_node.get(&"main") == null:
		return null
	var lc: Variant = sos_node.get(&"main").get(&"level_controller")
	if not is_instance_valid(lc):
		return null
	return lc.get(&"_cur_scene")


static func apply_combat_context_defaults(ctx: DamageCtx, source: Object = null) -> void:
	if ctx == null:
		return
	if is_instance_valid(source):
		if ctx.attack_element_type == 0 and source.get(&"attack_element_type") != null:
			ctx.attack_element_type = int(source.get(&"attack_element_type"))
		if ctx.damage_source_type == DamageCtx.DamageSourceType.SKILL and source.get(&"runtime") != null:
			ctx.damage *= source.runtime.get_spirit_skill_mult()
	var lvl := _get_active_level()
	if is_instance_valid(lvl) and lvl.get(&"combat_context") != null and ctx.armor_min_damage_ratio <= 0.0:
		ctx.armor_min_damage_ratio = float(lvl.get(&"combat_context").global_stats.get(&"armor_min_damage_ratio", 0.0))


static func roll_source_critical(ctx: DamageCtx) -> void:
	var source := ctx.source
	if not is_instance_valid(source) or ctx.damage_type != DamageCtx.DamageType.NORMAL:
		return
	if ctx.damage_source_type != DamageCtx.DamageSourceType.SKILL or ctx.can_crit:
		for id in source.runtime.legacy_critical_rolls:
			var roll: ProbabilityController = source.runtime.legacy_critical_rolls[id]
			if roll != null and roll.next():
				ctx.damage_type = DamageCtx.DamageType.CRITICAL
				ctx.damage *= source.runtime.legacy_critical_multipliers[id]
	if ctx.damage_type == DamageCtx.DamageType.NORMAL and source.crit_chance > 0.0:
		if (ctx.damage_source_type == DamageCtx.DamageSourceType.UNIT or ctx.can_crit) and randf() < source.crit_chance:
			ctx.damage_type = DamageCtx.DamageType.CRITICAL
			ctx.damage *= maxf(source.crit_multiplier, 1.0)


static func _emit_resolution_events(ctx: DamageCtx, result: DamageResult, target_buff_tags: Array[StringName], target_buff_stacks: Dictionary) -> void:
	var level := _get_active_level()
	if not is_instance_valid(level) or level.get(&"combat_context") == null:
		return
	var root_id := ctx.attack_uid
	var total_dmg: float = result.shell_damage + result.shield_damage + result.health_damage
	if not result.missed and total_dmg > 0.0 and is_instance_valid(ctx.source) and is_instance_valid(ctx.target):
		var dealt_payload := CombatEventPayload.create(&"on_damage_dealt", root_id, ctx.source, ctx.target, ctx.proc_depth, {
			"attack_round": ctx.attack_round,
			"is_secondary": ctx.is_secondary,
			"tags": target_buff_tags,
			"buff_stacks": target_buff_stacks,
		})
		dealt_payload.parent_event_id = ctx.parent_event_id
		dealt_payload.damage_ctx = ctx
		dealt_payload.damage_result = result
		level.combat_context.emit_combat_event(&"on_damage_dealt", dealt_payload)
	if result.shell_broken:
		var shell_payload := CombatEventPayload.create(&"on_shell_broken", root_id, ctx.source, ctx.target, ctx.proc_depth, {"tags": target_buff_tags})
		shell_payload.parent_event_id = ctx.parent_event_id
		shell_payload.damage_ctx = ctx
		shell_payload.damage_result = result
		level.combat_context.emit_combat_event(&"on_shell_broken", shell_payload)
	if result.killed:
		var kill_payload := CombatEventPayload.create(&"on_unit_killed", root_id, ctx.source, ctx.target, ctx.proc_depth, {
			"from_ult": ctx.from_ult, "tags": target_buff_tags, "buff_stacks": target_buff_stacks,
		})
		kill_payload.parent_event_id = ctx.parent_event_id
		kill_payload.damage_ctx = ctx
		kill_payload.damage_result = result
		level.combat_context.record_kill(kill_payload)
