class_name CustomFormulaRandomStrikeEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

@export_range(0.0, 1.0, 0.01) var trigger_chance: float = 0.35
@export var search_radius: float = 9.0
@export var target_count: int = 2
@export var exclude_primary_target: bool = true
@export var flat_damage: float = 0.0
@export var source_attack_ratio: float = 0.0
@export var source_str_ratio: float = 0.0
@export var source_agi_ratio: float = 0.0
@export var source_spi_ratio: float = 0.0
@export var source_con_ratio: float = 0.0
@export var source_mana_ratio: float = 0.0
@export var source_max_mana_ratio: float = 0.0
@export var source_health_ratio: float = 0.0
@export var source_max_health_ratio: float = 0.0
@export var target_health_ratio: float = 0.0
@export var target_max_hp_ratio: float = 0.0
@export var target_missing_hp_ratio: float = 0.0
@export var primary_damage_ratio: float = 0.0
@export_enum("AUTO", "PHYSICAL", "MAGICAL", "PURE") var damage_category: int = 2
@export var can_crit: bool = false
@export var can_spell_crit: bool = true
@export var pierces_magic_immune: bool = false
@export var on_hit_buff: BuffDefinition = null
@export var strike_vfx: PackedScene = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _CustomFormulaRandomStrikeRuntime.new(self)


class _CustomFormulaRandomStrikeRuntime extends EffectRuntime:
	var _def: CustomFormulaRandomStrikeEffect

	func _init(p_def: CustomFormulaRandomStrikeEffect) -> void:
		_def = p_def

	func _get_buff_service(ctx: ExecutionContext) -> BuffService:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx != null and bctx.has_method(&"resolve_buff_service"):
			return bctx.call(&"resolve_buff_service") as BuffService
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and is_instance_valid(su.get(&"buff_system")):
				return su.get(&"buff_system").get(&"buff_service") as BuffService
		return null

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		var primary := ctx.get_target()
		if not is_instance_valid(source):
			return
		var bctx: Variant = ctx.params.get(&"battle_context")
		var rng: RandomNumberGenerator = bctx.get(&"rng") as RandomNumberGenerator if (bctx != null and bctx.get(&"rng") is RandomNumberGenerator) else null
		var roll := rng.randf() if rng != null else randf()
		if roll > _def.trigger_chance:
			return

		var center := ctx.target_pos
		if is_instance_valid(primary) and primary is Node3D:
			center = WorldPose.position_of(primary)
		elif source is Node3D:
			center = (source as Node3D).global_position

		var r_sq := _def.search_radius * _def.search_radius
		var src_group: int = int(source.get(&"player_group")) if source.get(&"player_group") != null else 0
		var candidates: Array = []
		var index := SkillSystem.mixed_enemy_index(_def.search_radius)
		if index != null:
			candidates = index.planar_enemy_members(center, _def.search_radius, src_group, true,
				primary if _def.exclude_primary_target else null)
		else:
			for node in SkillSystem.query_enemies_or_all(center, _def.search_radius, true):
				if not is_instance_valid(node) or not (node is Node3D) or not node.has_method(&"is_alive"):
					continue
				if _def.exclude_primary_target and node == primary:
					continue
				if not bool(node.call(&"is_alive")):
					continue
				if node.get(&"player_group") != null and int(node.get(&"player_group")) == src_group:
					continue
				if node.has_method(&"is_targetable") and not bool(node.call(&"is_targetable")):
					continue
				var pos: Vector3 = WorldPose.position_of(node)
				if Vector2(pos.x - center.x, pos.z - center.z).length_squared() <= r_sq:
					candidates.append(node)
		if candidates.is_empty():
			return

		# Fisher-Yates shuffle using battle rng when available
		for i in range(candidates.size() - 1, 0, -1):
			var j := rng.randi_range(0, i) if rng != null else randi_range(0, i)
			var tmp: Variant = candidates[i]
			candidates[i] = candidates[j]
			candidates[j] = tmp

		var rt: Variant = source.get(&"runtime")
		var src_atk: float = float(source.get(&"attack_value")) if source.get(&"attack_value") != null else 0.0
		var src_str: float = float(rt.strength) if rt != null else 0.0
		var src_agi: float = float(rt.agility) if rt != null else 0.0
		var src_spi: float = float(rt.spirit) if rt != null else 0.0
		var src_con: float = float(rt.constitution) if rt != null else 0.0
		var src_mp: float = float(source.get(&"mana")) if source.get(&"mana") != null else 0.0
		var src_mmp: float = float(source.get(&"max_mana")) if source.get(&"max_mana") != null else 0.0
		var src_hp: float = float(source.get(&"health")) if source.get(&"health") != null else 0.0
		var src_mhp: float = float(source.get(&"max_health")) if source.get(&"max_health") != null else 0.0
		var pri_dmg: float = 0.0
		if _def.primary_damage_ratio > 0.0:
			var payload := ctx.source_snapshot.get("event_payload") as CombatEventPayload
			if payload != null and payload.damage_ctx != null:
				pri_dmg = float(payload.damage_ctx.damage)

		var source_base := _def.flat_damage \
			+ src_atk * _def.source_attack_ratio \
			+ src_str * _def.source_str_ratio \
			+ src_agi * _def.source_agi_ratio \
			+ src_spi * _def.source_spi_ratio \
			+ src_con * _def.source_con_ratio \
			+ src_mp * _def.source_mana_ratio \
			+ src_mmp * _def.source_max_mana_ratio \
			+ src_hp * _def.source_health_ratio \
			+ src_mhp * _def.source_max_health_ratio \
			+ pri_dmg * _def.primary_damage_ratio

		var dmg_ctx_cls := preload("res://System/damage_system/damage_ctx.gd")
		var dmg_res_cls := preload("res://System/damage_system/damage_resolver.gd")
		var buff_svc := _get_buff_service(ctx) if _def.on_hit_buff != null else null
		var count := mini(maxi(1, _def.target_count), candidates.size())
		var tier := ctx.derived_attack_tier()
		var damage_ratio := 0.45 + 0.10 * float(tier - 1)

		# Resolve all selected members before the first callback can retire
		# another winner. The shuffle above still consumes every old roll.
		if index != null:
			for i in count:
				candidates[i] = index.resolve_member(candidates[i], &"custom_formula_random_strike")
		for idx in count:
			var victim: Object = candidates[idx]
			if not is_instance_valid(victim):
				continue
			var tgt_hp := float(victim.get(&"health")) if victim.get(&"health") != null else 0.0
			var tgt_mhp := float(victim.get(&"max_health")) if victim.get(&"max_health") != null else 0.0
			var tgt_miss := maxf(0.0, tgt_mhp - tgt_hp)
			var pct_res := clampf(float(victim.get(&"percent_hp_damage_resist")), 0.0, 0.95) if victim.get(&"percent_hp_damage_resist") != null else 0.0
			var v_clz: Variant = victim.get(&"clazz")
			var is_b: bool = v_clz != null and v_clz.get(&"is_boss") == true
			var pct_mult := (1.0 - pct_res) if pct_res > 0.0 else (0.25 if is_b else 1.0)
			var total_dmg := source_base + (tgt_hp * _def.target_health_ratio + tgt_mhp * _def.target_max_hp_ratio + tgt_miss * _def.target_missing_hp_ratio) * pct_mult
			total_dmg *= damage_ratio
			if total_dmg > 0.0 and victim.has_method(&"take_damage"):
				var dctx: Variant = dmg_ctx_cls.new(source, victim, total_dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				dctx.is_secondary = true
				dctx.damage_category = int(_def.damage_category)
				dctx.can_crit = _def.can_crit
				dctx.can_spell_crit = _def.can_spell_crit
				dctx.pierces_magic_immune = _def.pierces_magic_immune
				dctx.hit_role = &"distant_strike"
				ctx.apply_lineage_to_damage(dctx)
				dmg_res_cls.apply_combat_context_defaults(dctx, source)
				var ok := bool(victim.call(&"take_damage", dctx))
				if ok and _def.on_hit_buff != null and buff_svc != null and is_instance_valid(victim) and bool(victim.call(&"is_alive")):
					var scaled_buff := _def.on_hit_buff.duplicate() as BuffDefinition
					scaled_buff.duration *= 0.25 + 0.10 * float(tier - 1)
					buff_svc.acquire(scaled_buff, source if is_instance_valid(source) else null, victim)
				if _def.strike_vfx != null and is_instance_valid(victim) and victim is Node3D and (victim as Node).get_parent() != null:
					var vfx := _def.strike_vfx.instantiate() as Node3D
					if is_instance_valid(vfx):
						(victim as Node).get_parent().add_child(vfx)
						vfx.global_position = (victim as Node3D).global_position
