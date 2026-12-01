class_name DamageEffect
extends EffectDefinition

const ANCHOR_UNIT_HP := 30.0

@export var damage_multiplier: float = 1.0
@export var shielded_damage_multiplier: float = -1.0
@export var flat_bonus: float = 0.0
@export var anchor_hp_ratio: float = 0.0
@export var shell_multiplier: float = 1.0
@export var attack_element_override: int = -1
@export var hit_role: StringName = &""
@export var force_skill_source := false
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
		var mult := _def.damage_multiplier
		if _def.shielded_damage_multiplier >= 0.0:
			var has_shield := (target.get(&"shield_remaining") != null and float(target.get(&"shield_remaining")) > 0.0) \
				or (target.get(&"armor_shell_remaining") != null and float(target.get(&"armor_shell_remaining")) > 0.0)
			if has_shield:
				mult = _def.shielded_damage_multiplier
		var base_dmg := float(ctx.source_snapshot.get("base_damage", 0.0)) * mult \
			+ _def.flat_bonus + _def.anchor_hp_ratio * ANCHOR_UNIT_HP
		var source := ctx.get_source()
		if target.has_method(&"apply_snapshot_damage"):
			target.call(&"apply_snapshot_damage", base_dmg)
		elif target.has_method(&"take_damage"):
			var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
			var src_type: int = dmg_ctx_cls.DamageSourceType.SKILL if _def.force_skill_source else dmg_ctx_cls.DamageSourceType.UNIT
			var dmg_ctx: Variant = dmg_ctx_cls.new(source if is_instance_valid(source) else null, target, base_dmg, dmg_ctx_cls.DamageType.NORMAL, src_type)
			dmg_ctx.shell_multiplier = _def.shell_multiplier
			dmg_ctx.is_secondary = _def.is_secondary
			if _def.hit_role != &"":
				dmg_ctx.hit_role = _def.hit_role
			if _def.attack_element_override >= 0:
				dmg_ctx.attack_element_type = _def.attack_element_override
			elif ctx.source_snapshot.has("attack_element_type"):
				dmg_ctx.attack_element_type = int(ctx.source_snapshot.get("attack_element_type", 0))
			ctx.apply_lineage_to_damage(dmg_ctx)
			if not _def.apply_source_modifiers and target.has_method(&"receive_damage"):
				dmg_ctx.damage_source_type = dmg_ctx_cls.DamageSourceType.SKILL
				load("res://System/damage_system/damage_resolver.gd").apply_combat_context_defaults(dmg_ctx, source)
				target.call(&"receive_damage", dmg_ctx, false, true)
			else:
				load("res://System/damage_system/damage_resolver.gd").apply_combat_context_defaults(dmg_ctx, source)
				target.call(&"take_damage", dmg_ctx)
