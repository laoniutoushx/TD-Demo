class_name LinePierceSpillEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

@export var spill_length: float = 11.0
@export var spill_width: float = 2.6
@export var spill_damage_ratio: float = 0.85
@export var flat_bonus: float = 0.0
@export var use_primary_hit_damage: bool = true
@export var max_targets: int = 0
@export_enum("AUTO", "PHYSICAL", "MAGICAL", "PURE") var damage_category: int = 3
@export var can_crit: bool = false
@export var can_spell_crit: bool = false
@export var pierces_magic_immune: bool = true
@export var beam_vfx: PackedScene = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _LinePierceSpillRuntime.new(self)


class _LinePierceSpillRuntime extends EffectRuntime:
	var _def: LinePierceSpillEffect

	func _init(p_def: LinePierceSpillEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		var primary := ctx.get_target()
		if not is_instance_valid(source) or not (source is Node3D) or not is_instance_valid(primary) or not (primary is Node3D):
			return
		var src_pos: Vector3 = (source as Node3D).global_position
		var pri_pos: Vector3 = WorldPose.position_of(primary)
		var fwd_2d := Vector2(pri_pos.x - src_pos.x, pri_pos.z - src_pos.z)
		if fwd_2d.length_squared() < 0.0001:
			return
		fwd_2d = fwd_2d.normalized()
		var right_2d := Vector2(-fwd_2d.y, fwd_2d.x)

		var base_dmg: float = float(source.get(&"attack_value")) if source.get(&"attack_value") != null else 0.0
		if _def.use_primary_hit_damage:
			var payload := ctx.source_snapshot.get("event_payload") as CombatEventPayload
			if payload != null and payload.damage_ctx != null:
				base_dmg = float(payload.damage_ctx.damage)
		var rate_cap := 0.45 + 0.10 * float(ctx.derived_attack_tier() - 1)
		var spill_dmg := minf(base_dmg * _def.spill_damage_ratio + _def.flat_bonus, base_dmg * rate_cap)
		if spill_dmg <= 0.0:
			return

		var half_w := _def.spill_width * 0.5
		var src_group: int = int(source.get(&"player_group")) if source.get(&"player_group") != null else 0
		var hits: Array[Dictionary] = []
		var q_center := pri_pos + Vector3(fwd_2d.x, 0.0, fwd_2d.y) * (_def.spill_length * 0.5)
		var q_radius := _def.spill_length * 0.5 + half_w + 2.0

		for node in SkillSystem.query_enemies_or_all(q_center, q_radius, true):
			if not is_instance_valid(node) or not (node is Node3D) or not node.has_method(&"is_alive"):
				continue
			if node == primary or not bool(node.call(&"is_alive")):
				continue
			if node.get(&"player_group") != null and int(node.get(&"player_group")) == src_group:
				continue
			if node.has_method(&"is_targetable") and not bool(node.call(&"is_targetable")):
				continue
			var pos: Vector3 = WorldPose.position_of(node)
			var rel := Vector2(pos.x - pri_pos.x, pos.z - pri_pos.z)
			var along := rel.dot(fwd_2d)
			var perp := absf(rel.dot(right_2d))
			if along > 0.05 and along <= _def.spill_length and perp <= half_w:
				hits.append({"unit": node, "along": along})

		hits.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
			return float(a["along"]) < float(b["along"])
		)

		var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
		var dmg_res_cls := load("res://System/damage_system/damage_resolver.gd")
		var limit := hits.size() if _def.max_targets <= 0 else mini(_def.max_targets, hits.size())
		for i in limit:
			var victim: Object = hits[i]["unit"]
			var s_ctx: Variant = dmg_ctx_cls.new(source, victim, spill_dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
			s_ctx.is_secondary = true
			s_ctx.damage_category = int(_def.damage_category)
			s_ctx.can_crit = _def.can_crit
			s_ctx.can_spell_crit = _def.can_spell_crit
			s_ctx.pierces_magic_immune = _def.pierces_magic_immune
			s_ctx.hit_role = &"line_pierce_spill"
			ctx.apply_lineage_to_damage(s_ctx)
			dmg_res_cls.apply_combat_context_defaults(s_ctx, source)
			if victim.has_method(&"take_damage"):
				victim.call(&"take_damage", s_ctx)

		if _def.beam_vfx != null and (source as Node).get_parent() != null:
			var vfx := _def.beam_vfx.instantiate() as Node3D
			if is_instance_valid(vfx):
				(source as Node).get_parent().add_child(vfx)
				vfx.global_position = pri_pos
				CommonUtil.safe_look_at(vfx, pri_pos, pri_pos + Vector3(fwd_2d.x, 0.0, fwd_2d.y))
