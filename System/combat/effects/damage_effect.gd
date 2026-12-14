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
@export var ignore_defense: bool = false
@export_enum("AUTO", "PHYSICAL", "MAGICAL", "PURE") var damage_category: int = 0
@export var can_crit: bool = false
@export var can_spell_crit: bool = true
@export var pierces_magic_immune: bool = false
@export var target_max_hp_ratio: float = 0.0
@export var boss_hp_ratio_scale: float = 0.25
@export var target_missing_hp_ratio: float = 0.0
@export var scale_by_buff_stacks_group: StringName = &""
@export var consume_scaled_buff_group: bool = false


func create_runtime(ctx: ExecutionContext) -> EffectRuntime:
	return _DamageRuntime.new(self, ctx)


class _DamageRuntime extends EffectRuntime:
	static var _dmg_ctx_cls: Script = null
	static var _base_unit_cls: Script = null
	static var _dmg_resolver_cls: Script = null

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
		if _def.target_max_hp_ratio > 0.0 and target.get(&"max_health") != null:
			var mhp := maxf(0.0, float(target.get(&"max_health")))
			var pct_res := clampf(float(target.get(&"percent_hp_damage_resist")), 0.0, 0.95) if target.get(&"percent_hp_damage_resist") != null else 0.0
			var t_clz: Variant = target.get(&"clazz")
			var is_boss_t: bool = t_clz != null and t_clz.get(&"is_boss") == true
			var mult_pct := (1.0 - pct_res) if pct_res > 0.0 else (_def.boss_hp_ratio_scale if is_boss_t else 1.0)
			base_dmg += mhp * _def.target_max_hp_ratio * mult_pct
		if _def.target_missing_hp_ratio > 0.0 and target.get(&"max_health") != null and target.get(&"health") != null:
			var missing := maxf(0.0, float(target.get(&"max_health")) - float(target.get(&"health")))
			var pct_res2 := clampf(float(target.get(&"percent_hp_damage_resist")), 0.0, 0.95) if target.get(&"percent_hp_damage_resist") != null else 0.0
			var t_clz2: Variant = target.get(&"clazz")
			var is_boss_t2: bool = t_clz2 != null and t_clz2.get(&"is_boss") == true
			var mult_pct2 := (1.0 - pct_res2) if pct_res2 > 0.0 else (_def.boss_hp_ratio_scale if is_boss_t2 else 1.0)
			base_dmg += missing * _def.target_missing_hp_ratio * mult_pct2
		if _def.scale_by_buff_stacks_group != &"":
			var bs := _resolve_buff_service(ctx)
			if bs != null:
				var stacks: int = bs.get_group_stacks(target, _def.scale_by_buff_stacks_group)
				if stacks > 0:
					base_dmg *= float(stacks)
					if _def.consume_scaled_buff_group:
						bs.remove_group(target, _def.scale_by_buff_stacks_group)
		var source := ctx.get_source()
		base_dmg *= float(ctx.source_snapshot.get(&"periodic_damage_scale", 1.0))
		if target.has_method(&"apply_snapshot_damage"):
			target.call(&"apply_snapshot_damage", base_dmg)
		elif target.has_method(&"take_damage"):
			var dmg_ctx: Variant = _make_context(ctx, source, target, base_dmg)
			if not _def.apply_source_modifiers and target.has_method(&"receive_damage"):
				dmg_ctx.damage_source_type = _dmg_ctx_cls.DamageSourceType.SKILL
				_dmg_resolver_cls.apply_combat_context_defaults(dmg_ctx, source)
				target.call(&"receive_damage", dmg_ctx, false, true)
			else:
				_dmg_resolver_cls.apply_combat_context_defaults(dmg_ctx, source)
				target.call(&"take_damage", dmg_ctx)

	func periodic_template() -> Variant:
		var source := _ctx.get_source()
		if not is_instance_valid(source) or not _def.force_skill_source or not _def.apply_source_modifiers:
			return null
		if (_def.shielded_damage_multiplier >= 0.0 or _def.target_max_hp_ratio > 0.0
				or _def.target_missing_hp_ratio > 0.0 or _def.scale_by_buff_stacks_group != &""):
			return null
		var damage := float(_ctx.source_snapshot.get("base_damage", 0.0)) * _def.damage_multiplier \
			+ _def.flat_bonus + _def.anchor_hp_ratio * ANCHOR_UNIT_HP
		damage *= float(_ctx.source_snapshot.get(&"periodic_damage_scale", 1.0))
		var template: Variant = _make_context(_ctx, source, null, damage)
		if template.source == null:
			return null
		_dmg_resolver_cls.apply_combat_context_defaults(template, source)
		return template


	func _make_context(ctx: ExecutionContext, source: Object, target: Object, base_dmg: float) -> Variant:
		if _dmg_ctx_cls == null:
			_dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
		if _base_unit_cls == null:
			_base_unit_cls = load("res://Scripts/base/BaseUnit.gd")
		if _dmg_resolver_cls == null:
			_dmg_resolver_cls = load("res://System/damage_system/damage_resolver.gd")
		var dmg_ctx_cls := _dmg_ctx_cls
		var src_type: int = dmg_ctx_cls.DamageSourceType.SKILL if _def.force_skill_source else dmg_ctx_cls.DamageSourceType.UNIT
		var valid_src: Variant = source if (is_instance_valid(source) and is_instance_of(source, _base_unit_cls)) else null
		var dmg_ctx: Variant = dmg_ctx_cls.new(valid_src, target, base_dmg, dmg_ctx_cls.DamageType.NORMAL, src_type)
		dmg_ctx.shell_multiplier = _def.shell_multiplier
		dmg_ctx.is_secondary = _def.is_secondary
		dmg_ctx.ignore_defense = _def.ignore_defense
		dmg_ctx.damage_category = int(_def.damage_category)
		dmg_ctx.can_crit = _def.can_crit
		dmg_ctx.can_spell_crit = _def.can_spell_crit
		dmg_ctx.pierces_magic_immune = _def.pierces_magic_immune
		if _def.hit_role != &"":
			dmg_ctx.hit_role = _def.hit_role
		if _def.attack_element_override >= 0:
			dmg_ctx.attack_element_type = _def.attack_element_override
		elif ctx.source_snapshot.has("attack_element_type"):
			dmg_ctx.attack_element_type = int(ctx.source_snapshot.get("attack_element_type", 0))
		ctx.apply_lineage_to_damage(dmg_ctx)
		return dmg_ctx


	func _resolve_buff_service(ctx: ExecutionContext) -> BuffService:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx != null and bctx.has_method(&"resolve_buff_service"):
			var resolved: BuffService = bctx.call(&"resolve_buff_service") as BuffService
			if resolved != null:
				return resolved
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"buff_system") != null:
				return su.get(&"buff_system").get(&"buff_service") as BuffService
		return null
