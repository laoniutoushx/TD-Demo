extends RefCounted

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


	var taken_mult := target.damage_taken_mult if target_modifiers else 1.0
	var remaining := maxf(ctx.damage, 0.0) * maxf(ctx.damage_dealt_mult, 0.0) * maxf(taken_mult, 0.0)
	if target_modifiers and target.use_layered_defense:
		if ctx.damage_source_type == DamageCtx.DamageSourceType.SKILL:
			remaining *= 1.0 - clampf(target.magic_resistance, 0.0, 1.0)
		else:
			remaining = maxf(0.0, remaining - target.armor_amount)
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
	if result.health_damage > 0.0:
		target.health -= result.health_damage
		if target.health <= 0.0:
			result.killed = true
			result.target_alive = false
			target._last_fatal_damage_ctx = ctx
			target.do_logical_death()
	target.notify_damage_resolved(ctx, result.shell_damage + result.shield_damage + result.health_damage)
	_emit_resolution_events(ctx, result)
	return result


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


static func _emit_resolution_events(ctx: DamageCtx, result: DamageResult) -> void:
	if not is_instance_valid(SOS.main) or not is_instance_valid(SOS.main.level_controller):
		return
	var level := SOS.main.level_controller._cur_scene as Level
	if not is_instance_valid(level) or level.combat_context == null:
		return
	var root_id := ctx.attack_uid
	if result.shell_broken:
		var shell_payload := CombatEventPayload.create(&"on_shell_broken", root_id, ctx.source, ctx.target, ctx.proc_depth)
		shell_payload.parent_event_id = ctx.parent_event_id
		shell_payload.damage_ctx = ctx
		shell_payload.damage_result = result
		level.combat_context.emit_combat_event(&"on_shell_broken", shell_payload)
	if result.killed:
		var kill_payload := CombatEventPayload.create(&"on_unit_killed", root_id, ctx.source, ctx.target, ctx.proc_depth, {"from_ult": ctx.from_ult})
		kill_payload.parent_event_id = ctx.parent_event_id
		kill_payload.damage_ctx = ctx
		kill_payload.damage_result = result
		level.combat_context.record_kill(kill_payload)
