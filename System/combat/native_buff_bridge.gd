extends RefCounted

# Only the audited snapshot damage is eligible. Unknown effects keep a
# target, including AoEs with a primary-target fallback at the origin.
static func supported(entry: Dictionary, world: Object) -> bool:
	var def: BuffDefinition = entry.definition
	if (def.buff_id != &"doom_execution_mark" or def.group_id != &"doom_mark"
			or def.on_expire_effects.size() != 1 or not world.has_method(&"missing_health_damage")):
		return false
	var effect := def.on_expire_effects[0] as DamageEffect
	return (effect != null and effect.get_script() == DamageEffect and effect.hit_role == &"doom_expire"
		and effect.ignore_defense and effect.force_skill_source and not effect.apply_source_modifiers
		and effect.damage_multiplier == 0 and effect.anchor_hp_ratio == 0 and effect.target_max_hp_ratio == 0
		and effect.shielded_damage_multiplier < 0 and effect.scale_by_buff_stacks_group == &"")


static func expire(entry: Dictionary, world: Object, h: int) -> bool:
	if not supported(entry, world) or entry.source_ref == null:
		return false
	var source: Object = entry.source_ref.get_ref()
	if not is_instance_valid(source) or not source is BaseUnit:
		return false
	var effect: DamageEffect = entry.definition.on_expire_effects[0]
	var amount: float = world.missing_health_damage(h, effect.flat_bonus, effect.target_missing_hp_ratio)
	if amount < 0:
		return false
	var snapshot: Dictionary = entry.context
	var payload := snapshot.get("event_payload") as CombatEventPayload
	var position: Vector3 = world.position_at(h)
	var ctx: ExecutionContext
	if payload != null:
		ctx = ExecutionContext.from_event_payload(payload, source)
		ctx.target_pos = position
	else:
		ctx = ExecutionContext.create_for_cast(snapshot.get("session_id", 0), snapshot.get("cast_id", 0), source, null, position)
		ctx.root_event_id = str(snapshot.get("root_event_id", ""))
		ctx.parent_event_id = snapshot.get("parent_event_id", 0)
		ctx.proc_depth = snapshot.get("proc_depth", 0)
	ctx.source_snapshot.merge(snapshot, true)
	ctx.source_snapshot[&"periodic_damage_scale"] = 1.0
	var rt: Variant = effect.create_runtime(ctx)
	var hit: DamageCtx = rt._make_context(ctx, source, null, amount)
	preload("res://System/damage_system/damage_resolver.gd").apply_combat_context_defaults(hit, source)
	rt.dispose()
	return preload("res://System/combat/observed_skill_batch.gd").new().expiry_hit(hit, h)
