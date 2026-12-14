extends RefCounted
## Numeric compiler for ordinary, exclusively World-owned enemies.
## Callers supply a context after apply_combat_context_defaults, exactly as
## for receive_damage(). Never multiply spirit or roll crit a second time.
## Split at anything that can change source statistics or consume RNG
## between hits (per-target cues, proc callbacks, mutable source snapshots).
const CombatRuntime = preload("res://System/combat/combat_runtime.gd")
const Resolver = preload("res://System/damage_system/damage_resolver.gd")
const Matrix = preload("res://System/damage_system/damage_type_matrix.gd")
const RandomStream = preload("res://System/combat/combat_rng.gd")
const STRIDE := 21
enum Outcome { DAMAGE, MISS, IMMUNE, ZERO }
enum Slot {
	CATEGORY, BASE, OUTGOING, FALLBACK_ELEMENT, PENETRATION, ARMOR_FLOOR, SHELL,
	CRIT_CHANCE, CRIT_MULTIPLIER, EXTRA_HP_PERCENT, ELITE_MULTIPLIER, BYPASS,
	NORMAL, METAL, WOOD, WATER, FIRE, EARTH, HERO, HIT_CHANCE, PIERCE_MAGIC_IMMUNE,
}
var _emission: Variant
var args := PackedFloat64Array()
var rng: RandomNumberGenerator
var rejected: StringName = &""


# An extra slot selects pre-crit AoE arithmetic. Legacy 24-slot commands
# still apply EXTRA_HP_PERCENT after the roll.
func set_pre_percent(base: float, ratio: float, spirit: float) -> void:
	args[Slot.BASE] = base
	args[Slot.EXTRA_HP_PERCENT] = ratio
	args.append(spirit)


func _reject(why: StringName) -> bool:
	rejected = why
	args.clear()
	rng = null
	return false


const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
const Observation = preload("res://System/combat/view_observation.gd")
var _landing_order := [0]
var _landing_packet := []
var _landing_visuals := []


# Every primary is an event barrier. Settle the numeric hit in World, then
# commit at the exact existing health/signal boundary before the next flight.
func land_projectile(ctx: DamageCtx, target: BaseUnit) -> Variant:
	if (ctx.damage_type not in [DamageCtx.DamageType.NORMAL, DamageCtx.DamageType.CRITICAL]
			or ctx.target != target or target.player_group == 0 or not target.is_inside_tree()
			or target.get(&"_boss_enraged_flag") == true or target.clazz is EnemyResource and target.clazz.is_boss):
		return null
	var battle := Resolver._get_active_battle()
	var world: Object = target.runtime.vitals
	if battle == null or not battle.accepting_events or battle.world != world:
		return null
	var buffs: BuffService = battle.resolve_buff_service()
	if buffs == null or buffs.get_script() != BuffService or not projectile(ctx, true):
		return null
	var bits := Observation.bind()
	var mode: int = bits.SPAN_VIEWS
	var bonus := float(battle.global_stats.get(&"origination_dual_curse_mult", 0.0))
	var weights := PackedFloat64Array()
	if bonus > 0:
		weights = PackedFloat64Array([1.0 + bonus, 1.0])
		mode |= int(bits.SPAN_CURSE)
	var h: int = target.runtime.vitals_handle
	_landing_order[0] = h
	var position := target.get_world_position()
	var packet := _landing_packet
	# No SPAN_PRESENT or silent mode. Dirty rows reject before drawing RNG.
	var consumed: int = world.apply_damage_span(_landing_order, 0, args, rng, Vector3.ZERO, -1, 0,
		false, 0, {}, packet, weights, 0, _landing_visuals, mode)
	if consumed != 1 or packet.size() != 11:
		return null
	var result := Resolver.DamageResult.new()
	result.target_alive = true
	if packet[8] == Outcome.MISS:
		result.missed = true
		ctx.damage_type = DamageCtx.DamageType.MISS
		target.notify_damage_resolved(ctx, 0.0)
	elif packet[8] == Outcome.IMMUNE:
		result.immune = true
		result.immune_reason = &"invulnerable" if target.is_invulnerable() else &"physical_immune"
		ctx.immune_reason = result.immune_reason
		target.notify_damage_resolved(ctx, 0.0)
	else:
		result.critical = ctx.damage_type == DamageCtx.DamageType.CRITICAL
		result.shell_damage = packet[4]
		result.shield_damage = packet[5]
		result.shell_broken = packet[7]
		Resolver._commit_hit(ctx, result, target, battle, buffs, position, packet[3], true, 0, buffs.hit_traits_revision, true)
		if packet[10]:
			world.confirm_lethal(h)
	if Pressure.enabled:
		Pressure.count("native_projectile_landing")
		Resolver._record_hit(ctx, result)
	return result


func projectile(ctx: DamageCtx, landing := false) -> bool:
	if _emission == null:
		if not ClassDB.class_exists(&"TDDamageEmission"):
			return false
		_emission = ClassDB.instantiate(&"TDDamageEmission")
	if (ctx.get_script() != DamageCtx or (not landing and (ctx.target != null or ctx.hit_role != &"splash"))
			or ctx.damage_source_type != DamageCtx.DamageSourceType.UNIT or ctx.is_spell_crit
			or ctx.resolve_damage_category() != DamageCtx.DamageCategory.PHYSICAL
			or ctx.bypasses_defense() or ctx.pierces_magic_immune or Resolver.damage_trace.is_valid()):
		return false
	rng = RandomStream.current
	var hit := Resolver._source_hit_chance(ctx)
	if hit < 0.0 or rng == null:
		return false
	args = _emission.projectile(Matrix.emission_matrix(), ctx.attack_element_type, ctx.damage,
		ctx.damage_dealt_mult, Resolver._source_stat(ctx, &"armor_pen"), ctx.armor_min_damage_ratio,
		ctx.shell_multiplier, Resolver._source_stat(ctx, &"boss_dmg"), hit)
	if args.is_empty():
		return false
	rejected = &""
	return true


func compile(ctx: DamageCtx, battle: Object, source_modifiers := true, target_modifiers := true, packed := false, captured_curses := false) -> bool:
	if ctx == null or ctx.get_script() != DamageCtx:
		return _reject(&"damage_context")
	if battle != null and not battle.accepting_events:
		return _reject(&"closed_battle")
	if not target_modifiers:
		return _reject(&"raw_damage")
	if ctx.damage_type != DamageCtx.DamageType.NORMAL or ctx.is_spell_crit:
		return _reject(&"resolved_damage_type")
	if Resolver.damage_trace.is_valid():
		return _reject(&"script_trace")
	var category := ctx.resolve_damage_category()
	if category < DamageCtx.DamageCategory.PHYSICAL or category > DamageCtx.DamageCategory.PURE:
		return _reject(&"category")
	var source := ctx.source
	var modify := source_modifiers and is_instance_valid(source)
	if modify:
		if source.get_script() not in [BaseUnit, Enemy, Turret]:
			return _reject(&"source_script")
		if not source.action_damage_callback_list.is_empty():
			return _reject(&"source_callbacks")
	# A bound script target may have state not represented by World rows.
	# The usual multi-target template has no target at all.
	var target := ctx.target
	if is_instance_valid(target):
		if (target.player_group == 0 or target.get(&"_boss_enraged_flag") == true
				or (target.clazz is EnemyResource and target.clazz.is_boss)):
			return _reject(&"non_ordinary_target")
		if not target.take_damage_callback_list.is_empty() or not target.runtime.legacy_evasion_rolls.is_empty():
			return _reject(&"target_callbacks")
		if not target.runtime.temporary_shields.is_empty():
			return _reject(&"temporary_shields")
		if battle != null:
			var service: BuffService = battle.resolve_buff_service()
			if service != null and service.hit_traits_for_damage(target.get_instance_id()) != 0:
				return _reject(&"target_hit_traits")
	if not (packed and captured_curses) and battle != null and float(battle.global_stats.get(&"origination_dual_curse_mult", 0.0)) > 0:
		return _reject(&"curse_group_count")

	# Order in damage_resolver.gd:274-384, 599-615 and 685-725.
	# World checks liveness for each target, rolls source crit only when its
	# chance after target resistance is positive, rolls miss only when its
	# effective chance is positive, then checks invulnerability/immunity.
	# No random draw is made by the compiler, including on rejection.
	var chance := 0.0
	var multiplier := 1.0
	var physical := category == DamageCtx.DamageCategory.PHYSICAL
	var skill := ctx.damage_source_type == DamageCtx.DamageSourceType.SKILL
	var unit := ctx.damage_source_type == DamageCtx.DamageSourceType.UNIT
	if modify and physical:
		if (not skill or ctx.can_crit) and not source.runtime.legacy_critical_rolls.is_empty():
			return _reject(&"legacy_critical_roll")
		if unit or ctx.can_crit:
			chance = source.crit_chance
			multiplier = source.crit_multiplier
	elif modify and category == DamageCtx.DamageCategory.MAGICAL and ctx.can_spell_crit:
		chance = source.spell_crit_chance
		multiplier = source.spell_crit_multiplier
	var hit := -1.0
	if unit or ctx.can_miss:
		hit = Resolver._source_hit_chance(ctx)
		if hit < 0.0:
			return _reject(&"negative_hit_chance")
	rng = RandomStream.current
	if rng == null and (chance > 0 or hit >= 0):
		return _reject(&"missing_rng")

	# First 12 fields mirror td::Hit. The input DamageCtx already includes
	# any percentage contribution evaluated by its originating effect.
	if packed and CombatRuntime.native_emission_trial and (_emission != null or ClassDB.class_exists(&"TDDamageEmission")):
		if _emission == null:
			_emission = ClassDB.instantiate(&"TDDamageEmission")
		_emission.source_hit(category, ctx.damage, source.damage_dealt_mult if modify else ctx.damage_dealt_mult,
			Resolver._source_stat(ctx, &"armor_pen" if physical else &"magic_pen"), ctx.armor_min_damage_ratio,
			ctx.shell_multiplier, Resolver._source_stat(ctx, &"boss_dmg"), ctx.bypasses_defense())
		_emission.roll_policy(chance, multiplier, hit, ctx.pierces_magic_immune)
		return _compile_elements(ctx, battle, source, modify, skill, true)
	args.resize(STRIDE + 3 if packed else STRIDE)
	if packed:
		args[21] = 1.0 # gonggong_tide
		args[22] = 1.0 # zhurong_melt
		args[23] = 0.0 # approved borrowed view has five_deity_burn
	args[Slot.CATEGORY] = category
	args[Slot.BASE] = ctx.damage
	args[Slot.OUTGOING] = source.damage_dealt_mult if modify else ctx.damage_dealt_mult
	args[Slot.PENETRATION] = Resolver._source_stat(ctx, &"armor_pen" if physical else &"magic_pen")
	args[Slot.ARMOR_FLOOR] = ctx.armor_min_damage_ratio
	args[Slot.SHELL] = ctx.shell_multiplier
	args[Slot.CRIT_CHANCE] = chance
	args[Slot.CRIT_MULTIPLIER] = multiplier
	args[Slot.EXTRA_HP_PERCENT] = 0.0
	args[Slot.ELITE_MULTIPLIER] = 1.0 + maxf(0.0, Resolver._source_stat(ctx, &"boss_dmg"))
	args[Slot.BYPASS] = int(ctx.bypasses_defense())
	args[Slot.HIT_CHANCE] = hit
	args[Slot.PIERCE_MAGIC_IMMUNE] = int(ctx.pierces_magic_immune)
	if not _compile_elements(ctx, battle, source, modify, skill):
		return false
	for i in args.size():
		if not is_finite(args[i]):
			return _reject(&"nonfinite_damage")
	rejected = &""
	return true


func _compile_elements(ctx: DamageCtx, battle: Object, source: BaseUnit, modify: bool, skill: bool, native := false) -> bool:
	# Preserve multiply order from DamageResolver._element_multiplier.
	# Slots 12..18 cover every defense element. Index 3 handles unknown IDs.
	var element := ctx.attack_element_type
	var affinity := 1.0
	var power := 1.0
	var card := 1.0
	var tide := 1.0
	var melt := 1.0
	if modify and element >= 1 and element <= 5:
		var global_aff := float(battle.draft.affinity.get(element, 0.0)) if battle != null else 0.0
		var off_aff := global_aff + source.runtime.get_element_affinity(element)
		if off_aff > 0 and source.player_group == 0:
			var settings := ItemSystem.Balance.section("deities")
			affinity += float(settings.get("offense_cap", 0.30)) * off_aff / (maxf(0.001, float(settings.get("offense_half", 40))) + off_aff)
		var elem_power := float(ctx.source_stats.get(&"element_power", source.element_power))
		if not is_zero_approx(elem_power):
			power = maxf(0.1, 1.0 + elem_power)
		if battle != null and source.player_group == 0:
			if element == 2 and skill and battle.draft.get_card_level(&"qing_teng") > 0:
				card += float(battle.draft.ranked_value(&"qing_teng", [0.04, 0.07, 0.10]))
			if element == 3 and battle.draft.get_card_level(&"gonggong_tide") > 0:
				if not native and args.size() == STRIDE:
					return _reject(&"per_target_speed")
				tide = 1.0 + float(battle.draft.ranked_value(&"gonggong_tide", [0.04, 0.07, 0.10]))
			if element == 4 and battle.draft.get_card_level(&"zhurong_melt") > 0:
				if not native and args.size() == STRIDE:
					return _reject(&"per_target_burn_group")
				melt = 1.0 + float(battle.draft.ranked_value(&"zhurong_melt", [0.03, 0.05, 0.07]))
	if native:
		args = _emission.compile_span(Matrix.emission_matrix(), element, affinity, power, card, tide, melt)
		if args.is_empty():
			return _reject(&"nonfinite_damage")
		rejected = &""
		return true
	if args.size() > STRIDE:
		args[21] = tide
		args[22] = melt
	args[Slot.FALLBACK_ELEMENT] = affinity * power * card
	for defense in Matrix.ELEMENT_COUNT:
		args[Slot.NORMAL + defense] = Matrix.get_multiplier(element, defense) * affinity * power * card
	return true


## Callback (handle, sequence, hp, shell, shield, critical, broken, killed,
## outcome) runs in hit order. A miss/immune/zero still has a callback. The
## return is the count that dealt damage. -1 rejects before changing state.
func submit(world: Object, targets: PackedInt64Array, ctx: DamageCtx, battle: Object,
		on_hit := Callable(), source_modifiers := true, target_modifiers := true) -> int:
	if not is_instance_valid(world) or (not on_hit.is_null() and not on_hit.is_valid()):
		_reject(&"invalid_submission")
		return -1
	if not compile(ctx, battle, source_modifiers, target_modifiers):
		return -1
	var count: int = world.submit_damage_batch(targets, args, rng, on_hit)
	if count < 0:
		_reject(&"world_rejected")
	return count
