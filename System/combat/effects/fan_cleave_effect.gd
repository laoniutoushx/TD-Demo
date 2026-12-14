class_name FanCleaveEffect
extends EffectDefinition

const DamageResolver = preload("res://System/damage_system/damage_resolver.gd")
const WorldPose = preload("res://System/unit_system/world_pose.gd")

@export var radius: float = 8.5
@export_range(10.0, 360.0, 1.0) var cone_angle_deg: float = 100.0
@export_enum("ATTACKER", "TARGET") var anchor_mode: int = 0
@export var exclude_primary: bool = true
@export var primary_bonus_flat: float = 0.0
@export var primary_bonus_atk_ratio: float = 0.0
@export var cleave_damage_ratio: float = 0.60
@export var flat_bonus: float = 0.0
@export var use_primary_hit_damage: bool = true
@export var ignore_defense: bool = false
@export_enum("AUTO", "PHYSICAL", "MAGICAL", "PURE") var damage_category: int = 1
@export var can_crit: bool = false
@export var can_spell_crit: bool = false
@export var pierces_magic_immune: bool = false
@export var slash_vfx: PackedScene = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _FanCleaveRuntime.new(self)


class _FanCleaveRuntime extends EffectRuntime:
	var _def: FanCleaveEffect

	func _init(p_def: FanCleaveEffect) -> void:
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
			fwd_2d = Vector2(0.0, -1.0)
		else:
			fwd_2d = fwd_2d.normalized()

		var dmg_ctx_cls := preload("res://System/damage_system/damage_ctx.gd")
		var src_atk: float = float(source.get(&"attack_value")) if source.get(&"attack_value") != null else 0.0

		if (_def.primary_bonus_flat > 0.0 or _def.primary_bonus_atk_ratio > 0.0) and primary.has_method(&"is_alive") and bool(primary.call(&"is_alive")):
			var p_bonus := _def.primary_bonus_flat + src_atk * _def.primary_bonus_atk_ratio
			var p_ctx: Variant = dmg_ctx_cls.new(source, primary, p_bonus, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
			p_ctx.is_secondary = true
			p_ctx.ignore_defense = _def.ignore_defense
			p_ctx.damage_category = int(_def.damage_category)
			p_ctx.can_crit = _def.can_crit
			p_ctx.can_spell_crit = _def.can_spell_crit
			p_ctx.pierces_magic_immune = _def.pierces_magic_immune
			p_ctx.hit_role = &"fan_cleave_primary"
			ctx.apply_lineage_to_damage(p_ctx)
			DamageResolver.apply_combat_context_defaults(p_ctx, source)
			if primary.has_method(&"take_damage"):
				primary.call(&"take_damage", p_ctx)

		var origin: Vector3 = pri_pos if _def.anchor_mode == 1 else src_pos
		var base_dmg: float = src_atk
		if _def.use_primary_hit_damage:
			var payload := ctx.source_snapshot.get("event_payload") as CombatEventPayload
			if payload != null and payload.damage_ctx != null:
				base_dmg = float(payload.damage_ctx.damage)
		var rate_cap := 0.45 + 0.10 * float(ctx.derived_attack_tier() - 1)
		var cleave_dmg := minf(base_dmg * _def.cleave_damage_ratio + _def.flat_bonus, base_dmg * rate_cap)
		if cleave_dmg <= 0.0:
			return

		var min_dot := cos(deg_to_rad(clampf(_def.cone_angle_deg, 10.0, 360.0) * 0.5))
		var r_sq := _def.radius * _def.radius
		var src_group: int = int(source.get(&"player_group")) if source.get(&"player_group") != null else 0

		var index := SkillSystem.mixed_enemy_index(_def.radius)
		var batch: Variant
		var members := SkillSystem.sweep_members(index, origin, _def.radius)
		var native: bool = preload("res://System/combat/combat_runtime.gd").native_emission_trial and index != null and src_group == 0 and index._world.has_method(&"gather_cleave")
		var hits := []
		var offsets := []
		var cursor := 0
		while cursor < members.size():
			var member: Variant = members[cursor]
			if native and member is int:
				var end: int = index._world.gather_cleave(members, cursor, origin, fwd_2d, r_sq, min_dot, hits, offsets)
				if end > cursor:
					if hits.is_empty():
						cursor = end
						continue
					if batch == null:
						batch = load("res://System/combat/observed_skill_batch.gd").new()
					var command := _cleave_context(ctx, source, null, cleave_dmg)
					var consumed: int = batch.effect_hits(command, hits, 0)
					if consumed > 0:
						cursor = offsets[consumed - 1]
						continue
					# Unsupported source: return to the original ordered resolver.
					native = false
			cursor += 1
			if not member is int and (not is_instance_valid(member) or not member is Node3D \
					or not member.has_method(&"is_alive") or not member.is_alive()):
				continue
			var pos: Vector3 = index.handle_position(member) if member is int else WorldPose.position_of(member)
			var rel := Vector2(pos.x - origin.x, pos.z - origin.z)
			var d_sq := rel.length_squared()
			if d_sq > r_sq:
				continue
			if d_sq > 0.0001 and fwd_2d.dot(rel.normalized()) < min_dot:
				continue
			var node: Object = member if not member is int else index.existing_proxy(member)
			if member is int and node == null and src_group == 0:
				if not index._world.is_node_free(member) or int(index._world.row_state(member)[10]) & (BaseUnit.CTRL_NO_DAMAGE | BaseUnit.CTRL_NO_TARGET):
					continue
				if batch == null:
					batch = load("res://System/combat/observed_skill_batch.gd").new()
				var direct := _cleave_context(ctx, source, node, cleave_dmg)
				if batch.effect_hits(direct, [member], 0) == 1:
					continue
			node = index.resolve_member(member, &"fan_cleave") if member is int else member
			if node == null or (_def.exclude_primary and node == primary) or (member is int and not bool(node.call(&"is_alive"))):
				continue
			if node.get(&"player_group") != null and int(node.get(&"player_group")) == src_group:
				continue
			if node.has_method(&"is_targetable") and not bool(node.call(&"is_targetable")):
				continue
			var f_ctx := _cleave_context(ctx, source, node, cleave_dmg)
			if node.has_method(&"take_damage"):
				node.call(&"take_damage", f_ctx)

		if _def.slash_vfx != null and (source as Node).get_parent() != null:
			var vfx := _def.slash_vfx.instantiate() as Node3D
			if is_instance_valid(vfx):
				(source as Node).get_parent().add_child(vfx)
				vfx.global_position = origin
				CommonUtil.safe_look_at(vfx, origin, origin + Vector3(fwd_2d.x, 0.0, fwd_2d.y))

	func _cleave_context(ctx: ExecutionContext, source: Object, node: Object, cleave_dmg: float) -> DamageCtx:
		var f_ctx: Variant = DamageCtx.new(source, node, cleave_dmg, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
		f_ctx.is_secondary = true
		f_ctx.ignore_defense = _def.ignore_defense
		f_ctx.damage_category = int(_def.damage_category)
		f_ctx.can_crit = _def.can_crit
		f_ctx.can_spell_crit = _def.can_spell_crit
		f_ctx.pierces_magic_immune = _def.pierces_magic_immune
		f_ctx.hit_role = &"fan_cleave"
		ctx.apply_lineage_to_damage(f_ctx)
		DamageResolver.apply_combat_context_defaults(f_ctx, source)
		return f_ctx
