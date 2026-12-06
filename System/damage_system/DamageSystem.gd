extends Node3D
class_name DamageSystem

const DamageResolverScript = preload("res://System/damage_system/damage_resolver.gd")

var _tick := 0.0
var attack_serial := 0
var _attack_clock := 0.0
var _scheduled_attacks: Array[Dictionary] = []

func attack_delay(source: BaseUnit) -> float:
	var speed_scale := 1.0
	var ctrl: Variant = source.get_animation_controller() if source.has_method(&"get_animation_controller") else null
	if ctrl != null and ctrl.get_active_semantic() == &"attack":
		speed_scale = ctrl.get_active_speed_scale()
	elif is_instance_valid(source._ap):
		speed_scale = source._ap.speed_scale
	if source.anim_ack_normalized >= 0 and is_instance_valid(source._ap) and source._ap.has_animation(source.anim_attack):
		return source._ap.get_animation(source.anim_attack).length * source.anim_ack_normalized / maxf(speed_scale, 0.001)
	return maxf(0.0, source.anim_ack_point)

func _ready() -> void:
	SystemUtil.damage_system = self


func action(source: BaseUnit, target: BaseUnit, additional_targets: Array = []):
	if not is_instance_valid(source) or not is_instance_valid(target):
		return
	var generation = SOS.main.level_controller.session_id
	attack_serial += 1
	var attack_uid := "%d:%d" % [generation, attack_serial]
	_scheduled_attacks.append({
		"at": _attack_clock + attack_delay(source), "session": generation,
		"uid": attack_uid, "source": weakref(source), "target": weakref(target),
		"extra": additional_targets.map(func(unit): return weakref(unit)),
	})


func _physics_process(delta: float) -> void:
	_tick += delta
	if _scheduled_attacks.is_empty():
		return
	_attack_clock += delta
	var pending := _scheduled_attacks
	_scheduled_attacks = []
	for attack in pending:
		if attack["session"] != SOS.main.level_controller.session_id or not SOS.main.level_controller.battle_active:
			continue
		if attack["at"] > _attack_clock:
			_scheduled_attacks.append(attack)
			continue
		var source: BaseUnit = attack["source"].get_ref()
		var target: BaseUnit = attack["target"].get_ref()
		if not is_instance_valid(source) or not is_instance_valid(target) or not SystemUtil.skill_system._session_valid(attack["session"], source):
			continue
		_fire_scheduled_attack(source, target, attack["extra"], attack["uid"])


func _fire_scheduled_attack(source: BaseUnit, target: BaseUnit, additional_targets: Array, attack_uid: String) -> void:
	if not source.is_alive() or (source is Turret and not (source as Turret).can_fire_at(target)):
		return

	var fire_pos_marks: Array = CommonUtil.get_fire_pos(source)

	# 并发處理所有火力点 - 不等待完成
	if not fire_pos_marks.is_empty():
		source.runtime.attack_counter += 1
		source.runtime.record_primary_attack_round(attack_uid)
		var best_orb: Resource = source.runtime.get_best_enabled_orb()
		if best_orb != null and not bool(best_orb.get(&"consume_per_projectile")):
			source.runtime.consume_orb_for_attack(attack_uid, source)
		var level := SOS.main.level_controller._cur_scene as Level
		if is_instance_valid(level) and level.combat_context != null:
			level.combat_context.emit_combat_event(&"on_attack_fired", CombatEventPayload.create(&"on_attack_fired", attack_uid, source, target))
	process_all_fire_positions_concurrent(source, target, fire_pos_marks, attack_uid)
	if not fire_pos_marks.is_empty():
		for reference in additional_targets:
			var extra_target: BaseUnit = reference.get_ref()
			if is_instance_valid(source) and is_instance_valid(extra_target) and source is Turret and source.can_fire_at(extra_target):
				process_single_fire_position_async(source, extra_target, fire_pos_marks[0], attack_uid, &"split")

	# 火力点轮换
	if not is_instance_valid(source):
		return
	source.current_fire_pos_key = CommonUtil.get_next_fire_pos_key(source)


# 并发处理所有火力点 - 核心方法
func process_all_fire_positions_concurrent(source: BaseUnit, target: BaseUnit, fire_pos_marks: Array, attack_uid := "") -> void:
	# 直接启动所有并发任务，所有火力点共享同一根攻击事件 ID (attack_uid)
	for index in fire_pos_marks.size():
		var fire_pos_mark: Marker3D = fire_pos_marks[index]
		process_single_fire_position_async(source, target, fire_pos_mark, attack_uid, &"primary" if index == 0 else &"split")

	# 可选：如果需要等待所有任务完成，可以使用信号或计数器
	# 这里不等待，实现真正的"发射后不管"并发


# 单个火力点的异步处理 - 完全独立
func process_single_fire_position_async(source: BaseUnit, original_target: BaseUnit, fire_pos_mark: Marker3D, attack_uid := "", role: StringName = &"primary") -> void:
	if not is_instance_valid(source) or not is_instance_valid(original_target) or not is_instance_valid(fire_pos_mark):
		return
	var fire_pos = fire_pos_mark.global_position
	var current_target = original_target

	# 播放火力点动画

	if fire_pos_mark and fire_pos_mark.ap and fire_pos_mark.fire_animation:
		# fire_pos_mark.ap.play(fire_pos_mark.fire_animation)
		CommonUtil.play_attack_animation_with_reset_v1(fire_pos_mark.ap, fire_pos_mark.fire_animation, source.attack_speed, source.max_attack_anim_speed_scale)

	var controller := SOS.main.level_controller
	var session := controller.session_id
	var tower := source.clazz as TurretResource
	var on_hit := tower.on_primary_hit_buff if tower != null else null
	var per_proj_orb: Resource = source.runtime.get_best_enabled_orb() if source.runtime != null else null
	if role == &"primary" and per_proj_orb != null and bool(per_proj_orb.get(&"consume_per_projectile")):
		source.runtime.consume_orb_for_attack(attack_uid, source)
	var rolled_atk: float = source.roll_attack_damage() if source.has_method(&"roll_attack_damage") else source.attack_value
	var snapshot := _create_attack_snapshot(source, current_target, attack_uid, role, rolled_atk)
	if snapshot == null:
		return
	if role != &"primary":
		snapshot.damage *= _derived_ratio(source, 0.45)
	var proj_tint := Color.WHITE
	if snapshot.attack_orb != null and snapshot.attack_orb.get(&"projectile_tint") != null:
		proj_tint = snapshot.attack_orb.get(&"projectile_tint") as Color
	var arrival = await SystemUtil.barrage_system.action(source, fire_pos, current_target, fire_pos_mark, attack_uid, true, proj_tint)
	if arrival.is_empty() or not is_instance_valid(controller) or not controller.battle_active or controller.session_id != session:
		return
	_resolve_projectile_hit(snapshot, on_hit if role == &"primary" else null)
	if role == &"primary" and is_instance_valid(current_target) and is_instance_valid(source) and source.is_alive() and source.is_inside_tree() and is_instance_valid(fire_pos_mark):
		await process_bounce_chain(source, current_target, arrival[0], arrival[1], fire_pos_mark, attack_uid, rolled_atk)


func _create_attack_snapshot(source: BaseUnit, target: BaseUnit, attack_uid: String, role: StringName, base_damage_override: float = -1.0) -> DamageCtx:
	var atk_dmg: float = base_damage_override if base_damage_override >= 0.0 else (source.roll_attack_damage() if source.has_method(&"roll_attack_damage") else source.attack_value)
	var snapshot := DamageCtx.new(source, target, atk_dmg)
	snapshot.source_stats = {
		&"armor_pen": source.armor_pen,
		&"magic_pen": source.magic_pen,
		&"boss_dmg": source.get(&"boss_dmg"),
		&"hit_chance": source.hit_chance,
	}
	snapshot.fired_by_illusion = source.is_illusion
	snapshot.credit_ref = weakref(source.resolve_credit_unit())
	snapshot.attack_uid = attack_uid
	snapshot.attack_round = source.runtime.attack_counter if source.runtime != null else 0
	snapshot.hit_role = role
	snapshot.is_secondary = role != &"primary"
	snapshot.damage_dealt_mult = source.damage_dealt_mult
	snapshot.attack_element_type = source.attack_element_type
	var tower := source.clazz as TurretResource
	if tower != null and tower.attack_damage_category > 0:
		snapshot.damage_category = (tower.attack_damage_category + 1) as DamageCtx.DamageCategory
	snapshot.shell_multiplier = source.shell_damage_mult
	if tower != null and is_equal_approx(snapshot.shell_multiplier, 1.0):
		snapshot.shell_multiplier = tower.shell_damage_multiplier
	var orb: Resource = source.runtime.get_empowered_orb(attack_uid) if (role == &"primary" and source.runtime != null) else null
	if orb != null:
		snapshot.attack_orb = orb
		if not bool(orb.get(&"extra_damage_as_secondary")):
			var extra := _compute_orb_bonus_damage(source, orb)
			snapshot.damage += extra
			var cat_ov := int(orb.get(&"damage_category_override"))
			if cat_ov > 0:
				snapshot.damage_category = cat_ov as DamageCtx.DamageCategory
			var elem_ov := int(orb.get(&"attack_element_override"))
			if elem_ov > 0:
				snapshot.attack_element_type = elem_ov
			if bool(orb.get(&"pierces_magic_immune")):
				snapshot.pierces_magic_immune = true
	DamageResolverScript.apply_combat_context_defaults(snapshot, source)
	if role == &"primary":
		DamageResolverScript.roll_source_critical(snapshot)
	if role == &"primary" and source.runtime != null and source.runtime.is_guaranteed_crit_round(attack_uid):
		if snapshot.damage_type != DamageCtx.DamageType.CRITICAL:
			snapshot.damage_type = DamageCtx.DamageType.CRITICAL
			snapshot.damage *= DamageResolverScript.effective_crit_multiplier(maxf(source.crit_multiplier, 1.5), target)
	return source.action_damage(snapshot) if role == &"primary" else snapshot


func _compute_orb_bonus_damage(source: BaseUnit, orb: Resource) -> float:
	if not is_instance_valid(source) or orb == null:
		return 0.0
	var spi := float(source.runtime.spirit) if source.runtime != null else 0.0
	return maxf(0.0,
		float(orb.get(&"bonus_flat_damage"))
		+ source.attack_value * float(orb.get(&"bonus_atk_ratio"))
		+ source.attack_value * spi * float(orb.get(&"bonus_spirit_ratio"))
		+ source.mana * float(orb.get(&"bonus_current_mana_ratio"))
	)


func _derived_ratio(source: BaseUnit, base_ratio: float, level_step: float = 0.10) -> float:
	var tier := clampi(source.runtime.star_level, 1, 3) if source.runtime != null else 1
	return base_ratio + float(tier - 1) * level_step


# 处理弹跳链
func process_bounce_chain(source: BaseUnit, _initial_target: BaseUnit, dest_pos: Vector3, target_unit_id: int, fire_pos_mark: Marker3D, attack_uid := "", base_damage_override: float = -1.0) -> void:
	var current_dest_pos = dest_pos
	var current_target_unit_id = target_unit_id
	var level := SOS.main.level_controller._cur_scene as Level
	var retention := _derived_ratio(source, 0.60)
	if is_instance_valid(level) and level.combat_context != null:
		var extra_retention := 0.0
		if source.attack_element_type == 1 and int(level.combat_context.draft.affinity.get(1, 0)) > 0:
			extra_retention = maxf(0.0, level.combat_context.draft.ranked_value(&"leizhenzi_chain", [0.0, 0.05, 0.10]))
		retention *= clampf(float(level.combat_context.global_stats.get(&"bounce_damage_retention", 1.0)) + extra_retention, 0.0, 1.0)
	var visited := {target_unit_id: true}
	var landed := false

	# 弹跳处理
	for bounce_count in range(source.bounce_times):
		if not current_target_unit_id:
			break

		# 寻找下一个弹跳目标
		var next_target = get_units_in_range_physics_3d(current_dest_pos, source.bounce_distance, current_target_unit_id, source.player_group, visited)

		if not next_target:
			break

		# 计算新的发射位置
		visited[next_target.get_instance_id()] = true
		var new_fire_pos: Vector3 = current_dest_pos

		var controller := SOS.main.level_controller
		var session := controller.session_id
		var snapshot := _create_attack_snapshot(source, next_target, attack_uid, &"bounce", base_damage_override)
		if snapshot == null:
			return
		snapshot.damage *= pow(retention, bounce_count + 1)
		var bounce_result = await SystemUtil.barrage_system.action(source, new_fire_pos, next_target, fire_pos_mark, attack_uid, true)
		if bounce_result.is_empty() or not is_instance_valid(controller) or not controller.battle_active or controller.session_id != session:
			return
		_resolve_projectile_hit(snapshot, null)
		if not is_instance_valid(source) or not source.is_alive() or not source.is_inside_tree() or not is_instance_valid(fire_pos_mark):
			return

		current_dest_pos = bounce_result[0]
		current_target_unit_id = bounce_result[1]
		landed = true
	if landed and is_instance_valid(level) and level.combat_context != null and is_instance_valid(source):
		var payload := CombatEventPayload.create(&"on_bounce_chain_end", attack_uid, source)
		payload.position = current_dest_pos
		level.combat_context.emit_combat_event(&"on_bounce_chain_end", payload)


func _resolve_projectile_hit(context: DamageCtx, on_hit: BuffDefinition) -> void:
	var source := context.source
	var target := context.target
	if not is_instance_valid(target) or not target.is_alive() or target.is_queued_for_deletion():
		return
	var result := DamageResolverScript.resolve(context, false)
	source = context.source
	target = context.target
	var source_active := is_instance_valid(source) and source.is_alive() and not source.is_queued_for_deletion()
	var level := SOS.main.level_controller._cur_scene as Level
	var primary_event_id := 0
	if context.hit_role == &"primary" and source_active and not result.missed and not result.immune and is_instance_valid(target) and is_instance_valid(level) and level.combat_context != null:
		var hit_payload := CombatEventPayload.create(&"on_primary_hit", context.attack_uid, source, target, 0, {"attack_round": context.attack_round})
		hit_payload.damage_ctx = context
		hit_payload.damage_result = result
		level.combat_context.emit_combat_event(&"on_primary_hit", hit_payload)
		primary_event_id = hit_payload.event_id
		source_active = is_instance_valid(source) and source.is_alive() and not source.is_queued_for_deletion()
	if context.hit_role == &"primary" and not context.is_secondary and source_active and not result.missed and source.splash_radius > 0.0 and is_instance_valid(target) and target.is_inside_tree():
		var origin: Vector3 = target.global_position
		for enemy in SystemUtil.skill_system.query_combat_units(&"enemy", origin, source.splash_radius):
			if enemy != target and enemy is BaseUnit and enemy.is_targetable() and enemy.is_inside_tree() and enemy.global_position.distance_to(origin) <= source.splash_radius:
				var splash_ctx := DamageCtx.new(source, enemy, context.damage * _derived_ratio(source, 0.35, 0.05), context.damage_type, context.damage_source_type)
				splash_ctx.attack_uid = context.attack_uid
				splash_ctx.parent_event_id = primary_event_id
				splash_ctx.proc_depth = context.proc_depth + 1
				splash_ctx.hit_role = &"splash"
				splash_ctx.is_secondary = true
				splash_ctx.attack_element_type = context.attack_element_type
				splash_ctx.damage_dealt_mult = context.damage_dealt_mult
				splash_ctx.shell_multiplier = context.shell_multiplier
				splash_ctx.armor_min_damage_ratio = context.armor_min_damage_ratio
				splash_ctx.can_crit = false
				DamageResolverScript.resolve(splash_ctx, false)
	if context.hit_role == &"primary" and context.attack_orb != null and source_active and is_instance_valid(target) and target.is_alive() and not result.missed:
		_apply_attack_orb_hit_effects(context, primary_event_id)
	if result.target_alive and not result.missed and not result.immune and source_active and on_hit != null:
		if is_instance_valid(level) and level.combat_context != null:
			var source_ref: WeakRef = weakref(source)
			var target_ref: WeakRef = weakref(target)
			level.combat_context.triggers.enqueue(context.attack_uid, on_hit.buff_id, 1, func() -> void:
				var owner = source_ref.get_ref()
				var victim = target_ref.get_ref()
				if is_instance_valid(owner) and owner.is_alive() and is_instance_valid(victim) and victim.is_alive():
					SystemUtil.buff_system.buff_service.acquire(on_hit, owner, victim)
			)
	if is_instance_valid(target):
		_under_attack_anim(target)
		_vfx_projectile_destory(target)


func _apply_attack_orb_hit_effects(context: DamageCtx, primary_event_id: int) -> void:
	var orb := context.attack_orb
	var source := context.source
	var target := context.target
	if orb == null or not is_instance_valid(source) or not is_instance_valid(target) or not target.is_alive():
		return
	if target.is_invulnerable():
		return
	if bool(orb.get(&"extra_damage_as_secondary")):
		var extra := _compute_orb_bonus_damage(source, orb)
		if extra > 0.0:
			var o_ctx := DamageCtx.new(source, target, extra, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
			o_ctx.attack_uid = context.attack_uid
			o_ctx.parent_event_id = primary_event_id
			o_ctx.proc_depth = context.proc_depth + 1
			o_ctx.hit_role = &"attack_orb"
			o_ctx.is_secondary = true
			var cat_ov := int(orb.get(&"damage_category_override"))
			o_ctx.damage_category = (cat_ov as DamageCtx.DamageCategory) if cat_ov > 0 else DamageCtx.DamageCategory.MAGICAL
			var elem_ov := int(orb.get(&"attack_element_override"))
			o_ctx.attack_element_type = elem_ov if elem_ov > 0 else source.attack_element_type
			o_ctx.pierces_magic_immune = bool(orb.get(&"pierces_magic_immune"))
			DamageResolverScript.apply_combat_context_defaults(o_ctx, source)
			DamageResolverScript.resolve(o_ctx, true, true)
	if not target.is_alive():
		return
	var mb_flat := float(orb.get(&"target_mana_burn"))
	var mb_ratio := float(orb.get(&"target_max_mana_burn_ratio"))
	if (mb_flat > 0.0 or mb_ratio > 0.0) and target.mana > 0.0:
		var is_boss: bool = target.clazz != null and target.clazz.get(&"is_boss") == true
		var eff_ratio := mb_ratio * (0.5 if is_boss else 1.0)
		var burned := minf(target.mana, mb_flat + target.max_mana * eff_ratio)
		if burned > 0.0:
			target.mana = maxf(0.0, target.mana - burned)
			var mb_dmg := burned * maxf(0.0, float(orb.get(&"mana_burn_damage_ratio")))
			if mb_dmg > 0.0:
				var m_ctx := DamageCtx.new(source, target, mb_dmg, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
				m_ctx.attack_uid = context.attack_uid
				m_ctx.parent_event_id = primary_event_id
				m_ctx.proc_depth = context.proc_depth + 1
				m_ctx.hit_role = &"mana_burn"
				m_ctx.is_secondary = true
				m_ctx.damage_category = DamageCtx.DamageCategory.MAGICAL
				m_ctx.pierces_magic_immune = bool(orb.get(&"pierces_magic_immune"))
				DamageResolverScript.apply_combat_context_defaults(m_ctx, source)
				DamageResolverScript.resolve(m_ctx, true, true)
	var buff_def := orb.get(&"on_hit_buff") as BuffDefinition
	if buff_def != null and target.is_alive() and is_instance_valid(SystemUtil.buff_system) and SystemUtil.buff_system.buff_service != null:
		SystemUtil.buff_system.buff_service.acquire(buff_def, source, target)


# 受击动画处理
func _under_attack_anim(target: BaseUnit):
	if not is_instance_valid(target) or not target is BaseUnit:
		return

	var mesh_standing = (target as BaseUnit).get_mesh_standing()
	if mesh_standing == null:
		return

	if mesh_standing.visible:
		return
	mesh_standing.visible = true
	# 延迟隐藏
	CommonUtil.delay_execution(0.1, target,
		func():
			if mesh_standing and is_instance_valid(mesh_standing):
				mesh_standing.visible = false
	)


# 弹丸销毁与击中火花特效
func _vfx_projectile_destory(target: BaseUnit):
	if not is_instance_valid(target) or not target is BaseUnit:
		return
	if is_instance_valid(SystemUtil.vfx_system):
		var sparks = SystemUtil.vfx_system.create_vfx("hit_sparks", null)
		if sparks:
			var parent = target.get_parent() if target.get_parent() else target
			parent.add_child(sparks)
			var target_pos = target.global_position if "global_position" in target else Vector3.ZERO
			var height = target._height if "_height" in target else 1.0
			sparks.global_position = target_pos + Vector3.UP * (height * 0.5)
			if sparks.has_method("play"):
				sparks.play()


# 范围内单位查找
func get_units_in_range_physics_3d(center_position: Vector3, range_distance: float, target_unit_id: int, excluded_team: int = -1, visited: Dictionary = {}) -> BaseUnit:
	for unit in SystemUtil.skill_system.query_combat_units(&"enemy", center_position, range_distance):
		if unit is BaseUnit and unit.is_targetable() and unit.get_instance_id() != target_unit_id and not visited.has(unit.get_instance_id()) and unit.player_group != excluded_team:
			if unit.global_position.distance_to(center_position) <= range_distance:
				return unit
	return null


# 技能伤害
func skill_damage(skill: Variant, source: BaseUnit, target: BaseUnit) -> bool:
	if is_instance_valid(source) and is_instance_valid(target) and target.is_alive():
		var ctx := DamageCtx.new(source, target, skill.value, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
		ctx.skill = skill
		ctx.attack_element_type = source.attack_element_type
		if skill is Object and skill.get(&"attack_element_type") != null and int(skill.get(&"attack_element_type")) > 0:
			ctx.attack_element_type = int(skill.get(&"attack_element_type"))
		if skill is Skill and skill.skill_meta_res:
			ctx.can_crit = skill.skill_meta_res.can_crit
			ctx.can_spell_crit = skill.skill_meta_res.can_spell_crit
			ctx.can_miss = skill.skill_meta_res.can_miss
			ctx.pierces_magic_immune = skill.skill_meta_res.pierces_magic_immune
			ctx.damage_category = skill.skill_meta_res.damage_category as DamageCtx.DamageCategory
		elif skill is SkillMetaResource:
			ctx.can_crit = skill.can_crit
			ctx.can_spell_crit = skill.can_spell_crit
			ctx.can_miss = skill.can_miss
			ctx.pierces_magic_immune = skill.pierces_magic_immune
			ctx.damage_category = skill.damage_category as DamageCtx.DamageCategory
		DamageResolverScript.apply_combat_context_defaults(ctx, source)
		return target.take_skill_damage(ctx)
	return true




# 技能范围伤害（仅返回实际命中且存活的目标，支持不可变伤害快照覆盖）
func skill_range_damage(skill: Skill, source: BaseUnit, target_position: Vector3, affect_range: float = 5, damage_override: float = -1.0, element_override: int = -1) -> Array:
	var affected: Array = []
	if not is_instance_valid(skill) or not is_instance_valid(source):
		return affected
	var dmg_val: float = damage_override if damage_override >= 0.0 else skill.value
	var visited: Dictionary = {}
	for candidate in get_tree().get_nodes_in_group("enemy"):
		var unit = candidate if candidate is BaseUnit else candidate.owner
		if not is_instance_valid(unit) or not unit is BaseUnit or not unit.is_alive():
			continue
		var id = unit.get_instance_id()
		if visited.has(id):
			continue
		visited[id] = true
		if unit.player_group == source.player_group or not CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, skill.target_type):
			continue
		var dx: float = absf(unit.global_position.x - target_position.x)
		var dz: float = absf(unit.global_position.z - target_position.z)
		var coarse_bound: float = affect_range + 3.0
		if dx > coarse_bound or dz > coarse_bound:
			continue
		var half_size = unit._transformed_aabb.size * 0.5
		var offset = (unit.global_position - target_position).abs()
		var edge_distance = Vector2(maxf(offset.x - half_size.x, 0.0), maxf(offset.z - half_size.z, 0.0))
		if edge_distance.length_squared() <= affect_range * affect_range:
			var ctx := DamageCtx.new(source, unit, dmg_val, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
			ctx.skill = skill
			ctx.attack_element_type = source.attack_element_type
			if skill is Object and skill.get(&"attack_element_type") != null and int(skill.get(&"attack_element_type")) > 0:
				ctx.attack_element_type = int(skill.get(&"attack_element_type"))
			if element_override >= 0:
				ctx.attack_element_type = element_override
			if skill.skill_meta_res:
				ctx.can_crit = skill.skill_meta_res.can_crit
				ctx.can_spell_crit = skill.skill_meta_res.can_spell_crit
				ctx.can_miss = skill.skill_meta_res.can_miss
				ctx.pierces_magic_immune = skill.skill_meta_res.pierces_magic_immune
				ctx.damage_category = skill.skill_meta_res.damage_category as DamageCtx.DamageCategory
			DamageResolverScript.apply_combat_context_defaults(ctx, source)
			if unit.take_skill_damage(ctx):
				affected.append(unit)
	return affected


func reset_session() -> void:
	_scheduled_attacks.clear()
	_attack_clock = 0.0
	attack_serial = 0
	_tick = 0.0
