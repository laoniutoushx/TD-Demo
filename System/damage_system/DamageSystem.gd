extends Node3D
class_name DamageSystem

const DamageResolverScript = preload("res://System/damage_system/damage_resolver.gd")

var _tick := 0.0
var attack_serial := 0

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


func action(source: BaseUnit, target: BaseUnit):
	if not is_instance_valid(source) or not is_instance_valid(target):
		return
	var generation = SOS.main.level_controller.session_id
	attack_serial += 1
	var attack_uid := "%d:%d" % [generation, attack_serial]
	# 等待动画回复点
	await CommonUtil.await_timer(attack_delay(source))
	if not is_instance_valid(source) or not is_instance_valid(target) or not SystemUtil.skill_system._session_valid(generation, source):
		return

	if not source.is_alive() or (source is Turret and not (source as Turret).can_fire_at(target)):
		return

	var fire_pos_marks: Array = CommonUtil.get_fire_pos(source)

	# 并发处理所有火力点 - 不等待完成
	if not fire_pos_marks.is_empty():
		source.runtime.attack_counter += 1
		source.runtime.record_primary_attack_round(attack_uid)
		var level := SOS.main.level_controller._cur_scene as Level
		if is_instance_valid(level) and level.combat_context != null:
			level.combat_context.emit_combat_event(&"on_attack_fired", CombatEventPayload.create(&"on_attack_fired", attack_uid, source, target))
	process_all_fire_positions_concurrent(source, target, fire_pos_marks, attack_uid)

	# 火力点轮换
	source.current_fire_pos_key = CommonUtil.get_next_fire_pos_key(source)


# 并发处理所有火力点 - 核心方法
func process_all_fire_positions_concurrent(source: BaseUnit, target: BaseUnit, fire_pos_marks: Array, attack_uid := "") -> void:
	# 直接启动所有并发任务，所有火力点共享同一根攻击事件 ID (attack_uid)
	for index in fire_pos_marks.size():
		var fire_pos_mark: Marker3D = fire_pos_marks[index]
		process_single_fire_position_async(source, target, fire_pos_mark, attack_uid)

	# 可选：如果需要等待所有任务完成，可以使用信号或计数器
	# 这里不等待，实现真正的"发射后不管"并发


# 单个火力点的异步处理 - 完全独立
func process_single_fire_position_async(source: BaseUnit, original_target: BaseUnit, fire_pos_mark: Marker3D, attack_uid := "") -> void:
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
	var snapshot := _create_attack_snapshot(source, current_target, attack_uid, &"primary")
	if snapshot == null:
		return
	var arrival = await SystemUtil.barrage_system.action(source, fire_pos, current_target, fire_pos_mark, attack_uid, true)
	if arrival.is_empty() or not is_instance_valid(controller) or not controller.battle_active or controller.session_id != session:
		return
	_resolve_projectile_hit(snapshot, on_hit)
	if is_instance_valid(source) and source.is_alive() and source.is_inside_tree() and is_instance_valid(fire_pos_mark):
		await process_bounce_chain(source, current_target, arrival[0], arrival[1], fire_pos_mark, attack_uid)


func _create_attack_snapshot(source: BaseUnit, target: BaseUnit, attack_uid: String, role: StringName) -> DamageCtx:
	var snapshot := DamageCtx.new(source, target, source.attack_value)
	snapshot.attack_uid = attack_uid
	snapshot.attack_round = source.runtime.attack_counter if source.runtime != null else 0
	snapshot.hit_role = role
	snapshot.is_secondary = role != &"primary"
	snapshot.damage_dealt_mult = source.damage_dealt_mult
	snapshot.attack_element_type = source.attack_element_type
	var tower := source.clazz as TurretResource
	snapshot.shell_multiplier = source.shell_damage_mult
	if tower != null and is_equal_approx(snapshot.shell_multiplier, 1.0):
		snapshot.shell_multiplier = tower.shell_damage_multiplier
	DamageResolverScript.apply_combat_context_defaults(snapshot, source)
	DamageResolverScript.roll_source_critical(snapshot)
	if role == &"primary" and source.runtime != null and source.runtime.is_guaranteed_crit_round(attack_uid):
		if snapshot.damage_type != DamageCtx.DamageType.CRITICAL:
			snapshot.damage_type = DamageCtx.DamageType.CRITICAL
			snapshot.damage *= maxf(source.crit_multiplier, 1.5)
	return source.action_damage(snapshot)


# 处理弹跳链
func process_bounce_chain(source: BaseUnit, _initial_target: BaseUnit, dest_pos: Vector3, target_unit_id: int, fire_pos_mark: Marker3D, attack_uid := "") -> void:
	var current_dest_pos = dest_pos
	var current_target_unit_id = target_unit_id
	var level := SOS.main.level_controller._cur_scene as Level
	var retention := 1.0
	if is_instance_valid(level) and level.combat_context != null:
		retention = clampf(float(level.combat_context.global_stats.get(&"bounce_damage_retention", 1.0)), 0.0, 1.0)

	# 弹跳处理
	for bounce_count in range(source.bounce_times):
		if not current_target_unit_id:
			break

		# 寻找下一个弹跳目标
		var next_target = get_units_in_range_physics_3d(current_dest_pos, source.bounce_distance, current_target_unit_id, source.player_group)

		if not next_target:
			break

		# 计算新的发射位置
		var new_fire_pos: Vector3 = current_dest_pos

		var controller := SOS.main.level_controller
		var session := controller.session_id
		var snapshot := _create_attack_snapshot(source, next_target, attack_uid, &"bounce")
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


func _resolve_projectile_hit(context: DamageCtx, on_hit: BuffDefinition) -> void:
	var source := context.source
	var target := context.target
	var source_active := is_instance_valid(source) and source.is_alive()
	if not is_instance_valid(target) or not target.is_alive():
		return
	var result := DamageResolverScript.resolve(context, false)
	var level := SOS.main.level_controller._cur_scene as Level
	var primary_event_id := 0
	if context.hit_role == &"primary" and source_active and not result.missed and is_instance_valid(level) and level.combat_context != null:
		var hit_payload := CombatEventPayload.create(&"on_primary_hit", context.attack_uid, source, target, 0, {"attack_round": context.attack_round})
		hit_payload.damage_ctx = context
		hit_payload.damage_result = result
		level.combat_context.emit_combat_event(&"on_primary_hit", hit_payload)
		primary_event_id = hit_payload.event_id
	if context.hit_role == &"primary" and not context.is_secondary and source_active and not result.missed and source.splash_radius > 0.0 and is_instance_valid(target) and target.is_inside_tree():
		var origin: Vector3 = target.global_position
		for enemy in get_tree().get_nodes_in_group("enemy"):
			if enemy != target and enemy is BaseUnit and enemy.is_alive() and enemy.is_inside_tree() and enemy.global_position.distance_to(origin) <= source.splash_radius:
				var splash_ctx := DamageCtx.new(source, enemy, context.damage * 0.35, context.damage_type, context.damage_source_type)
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
	if result.target_alive and not result.missed and source_active and on_hit != null:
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
func get_units_in_range_physics_3d(center_position: Vector3, range_distance: float, target_unit_id: int, excluded_team: int = -1) -> BaseUnit:
	for unit in SOS.main.get_tree().get_nodes_in_group("enemy"):
		if unit is BaseUnit and unit.is_alive() and unit.get_instance_id() != target_unit_id and unit.player_group != excluded_team:
			if unit.global_position.distance_to(center_position) <= range_distance:
				return unit
	return null


func _process(delta: float) -> void:
	_tick += delta


# 技能伤害
func skill_damage(skill: Variant, source: BaseUnit, target: BaseUnit) -> bool:
	if is_instance_valid(source) and is_instance_valid(target) and target.is_alive():
		var ctx := DamageCtxPool.get_ctx(source, target, skill.value, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
		ctx.skill = skill
		ctx.attack_element_type = source.attack_element_type
		if skill is Object and skill.get(&"attack_element_type") != null and int(skill.get(&"attack_element_type")) > 0:
			ctx.attack_element_type = int(skill.get(&"attack_element_type"))
		if skill is Skill and skill.skill_meta_res:
			ctx.can_crit = skill.skill_meta_res.can_crit
			ctx.can_miss = skill.skill_meta_res.can_miss
		elif skill is SkillMetaResource:
			ctx.can_crit = skill.can_crit
			ctx.can_miss = skill.can_miss
		DamageResolverScript.apply_combat_context_defaults(ctx, source)
		return target.take_skill_damage(ctx)
	return true




# 技能范围伤害（仅返回实际命中且存活的目标，支持不可变伤害快照覆盖）
func skill_range_damage(skill: Skill, source: BaseUnit, target_position: Vector3, affect_range: float = 5, damage_override: float = -1.0) -> Array:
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
			var ctx := DamageCtxPool.get_ctx(source, unit, dmg_val, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
			ctx.skill = skill
			ctx.attack_element_type = source.attack_element_type
			if skill is Object and skill.get(&"attack_element_type") != null and int(skill.get(&"attack_element_type")) > 0:
				ctx.attack_element_type = int(skill.get(&"attack_element_type"))
			if skill.skill_meta_res:
				ctx.can_crit = skill.skill_meta_res.can_crit
				ctx.can_miss = skill.skill_meta_res.can_miss
			DamageResolverScript.apply_combat_context_defaults(ctx, source)
			if unit.take_skill_damage(ctx):
				affected.append(unit)
	return affected

## 伤害池：
class DamageCtxPool extends RefCounted:
	const POOL_SIZE := 64
	static var _pool: Array[DamageCtx] = []

	static func get_ctx(_source: BaseUnit, _target: BaseUnit, _damage: float, _damage_type: DamageCtx.DamageType = DamageCtx.DamageType.NORMAL, _damage_source: DamageCtx.DamageSourceType = DamageCtx.DamageSourceType.UNIT) -> DamageCtx:
		if _pool.is_empty():
			return DamageCtx.new(_source, _target, _damage, _damage_type, _damage_source) # fallback，少数情况
		var context = _pool.pop_back()
		context.source = _source
		context.target = _target
		context.damage = _damage
		context.damage_type = _damage_type
		context.damage_source_type = _damage_source
		context.shell_multiplier = 1.0
		context.damage_dealt_mult = 1.0
		context.attack_uid = ""
		context.attack_round = 0
		context.proc_depth = 0
		context.parent_event_id = 0
		context.hit_role = &"primary"
		context.can_crit = false
		context.can_miss = false
		context.is_secondary = false
		context.from_ult = false
		context.skill = null
		return context

	static func return_ctx(ctx: DamageCtx) -> void:
		if _pool.size() < POOL_SIZE:
			ctx.source = null
			ctx.target = null
			_pool.push_back(ctx)
func reset_session() -> void:
	DamageCtxPool._pool.clear()
