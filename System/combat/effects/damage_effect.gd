class_name DamageEffect
extends EffectDefinition

const ANCHOR_UNIT_HP := 30.0

@export var damage_multiplier: float = 1.0
@export var flat_bonus: float = 0.0
@export var anchor_hp_ratio: float = 0.0
@export var shell_multiplier: float = 1.0
@export var apply_source_modifiers := true
@export var is_secondary := false


func create_runtime(ctx: ExecutionContext) -> EffectRuntime:
	return _DamageRuntime.new(self, ctx)


class _DamageRuntime extends EffectRuntime:
	var _def: DamageEffect
	var _ctx: ExecutionContext

	func _init(p_def: DamageEffect, p_ctx: ExecutionContext) -> void:
		_def = p_def
		_ctx = p_ctx

	func start(ctx: ExecutionContext) -> void:
		var target := ctx.get_target()
		if not is_instance_valid(target):
			return
		if target.has_method(&"is_alive") and not target.call(&"is_alive"):
			return
		var base_dmg := float(ctx.source_snapshot.get("base_damage", 0.0)) * _def.damage_multiplier \
			+ _def.flat_bonus + _def.anchor_hp_ratio * ANCHOR_UNIT_HP
		var source := ctx.get_source()
		if target.has_method(&"apply_snapshot_damage"):
			target.call(&"apply_snapshot_damage", base_dmg)
		elif target.has_method(&"take_damage"):
			var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
			var dmg_ctx: Variant = dmg_ctx_cls.new(source if is_instance_valid(source) else null, target, base_dmg)
			dmg_ctx.shell_multiplier = _def.shell_multiplier
			dmg_ctx.is_secondary = _def.is_secondary
			var parent: CombatEventPayload = ctx.source_snapshot.get("event_payload")
			if parent != null:
				dmg_ctx.attack_uid = parent.root_id
				dmg_ctx.proc_depth = parent.depth + 1
				dmg_ctx.parent_event_id = parent.event_id
			if not _def.apply_source_modifiers and target.has_method(&"receive_damage"):
				dmg_ctx.damage_source_type = dmg_ctx_cls.DamageSourceType.SKILL
				target.call(&"receive_damage", dmg_ctx, false, true)
			else:
				target.call(&"take_damage", dmg_ctx)
