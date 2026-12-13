extends Node3D
class_name DamageSystem

const DamageResolverScript = preload("res://System/damage_system/damage_resolver.gd")
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
const DISPATCH_RANGE_GRACE := 1.5

var dispatch_range_grace_enabled := true

class AttackCompletion extends RefCounted:
	signal finished

	func complete() -> void:
		finished.emit()


var _tick := 0.0
var attack_serial := 0
var _attack_clock := 0.0
var _scheduled_attacks: Array[Dictionary] = []
var _scheduled_attack_buffer: Array[Dictionary] = []
var _active_hit_flashes: Dictionary = {} # unit_id -> {"ref": WeakRef, "remaining": float}
var _hit_flash_mat: StandardMaterial3D = null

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
	set_process(false)
	_hit_flash_mat = StandardMaterial3D.new()
	_hit_flash_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_hit_flash_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_hit_flash_mat.albedo_color = Color(1.0, 1.0, 1.0, 0.45)


func _process(delta: float) -> void:
	if _active_hit_flashes.is_empty():
		set_process(false)
		return
	var to_remove: Array[int] = []
	for uid in _active_hit_flashes.keys():
		var entry: Dictionary = _active_hit_flashes[uid]
		var rem: float = float(entry["remaining"]) - delta
		var unit: BaseUnit = (entry["ref"] as WeakRef).get_ref() as BaseUnit
		if rem <= 0.0 or not is_instance_valid(unit) or not unit.is_alive():
			if is_instance_valid(unit):
				unit.set_hit_flash(false, null)
			to_remove.append(uid)
		else:
			entry["remaining"] = rem
	for uid in to_remove:
		_active_hit_flashes.erase(uid)
	if _active_hit_flashes.is_empty():
		set_process(false)


func action(source: BaseUnit, target: BaseUnit, additional_targets: Array = []):
	if not is_instance_valid(source) or not is_instance_valid(target):
		return
	var generation = SOS.main.level_controller.session_id
	attack_serial += 1
	Pressure.count("submitted_attacks")
	Pressure.tower_event(source, "scheduled")
	var attack_uid := "%d:%d" % [generation, attack_serial]
	var delay := attack_delay(source)
	var range_grace := 0.0
	if dispatch_range_grace_enabled and delay > 0.0 and source is Turret and (source as Turret).can_fire_at(target):
		range_grace = DISPATCH_RANGE_GRACE
	if not Pressure.traced_towers.is_empty() and source is Turret:
		Pressure.trace_attack(attack_uid, source, target, "queued", delay)
	var extra_refs: Array[WeakRef] = []
	for unit in additional_targets:
		extra_refs.append(weakref(unit))
	_scheduled_attacks.append({
		"at": _attack_clock + delay, "session": generation,
		"uid": attack_uid, "source": weakref(source), "target": weakref(target),
		"extra": extra_refs, "range_grace": range_grace,
	})


func _physics_process(delta: float) -> void:
	_tick += delta
	if _scheduled_attacks.is_empty():
		return
	_attack_clock += delta
	var started := Pressure.begin()
	var pending := _scheduled_attacks
	var due: Array[Dictionary] = []
	# Attacks enqueued during dispatch belong to the next physics step.
	_scheduled_attacks = _scheduled_attack_buffer
	_scheduled_attack_buffer = pending
	for attack in pending:
		if attack["session"] != SOS.main.level_controller.session_id or not SOS.main.level_controller.battle_active:
			continue
		if attack["at"] > _attack_clock:
			_scheduled_attacks.append(attack)
			continue
		due.append(attack)
	pending.clear()
	Pressure.end("attack_schedule", started)
	var dispatch_started := Pressure.begin()
	for attack in due:
		if attack["session"] != SOS.main.level_controller.session_id or not SOS.main.level_controller.battle_active:
			continue
		var source: BaseUnit = attack["source"].get_ref()
		var target: BaseUnit = attack["target"].get_ref()
		if not is_instance_valid(source) or not is_instance_valid(target) or not SystemUtil.skill_system._session_valid(attack["session"], source):
			if is_instance_valid(source):
				Pressure.tower_event(source, "invalid_at_dispatch")
			continue
		_fire_scheduled_attack(source, target, attack["extra"], attack["uid"], attack["range_grace"])
	Pressure.end("attack_dispatch", dispatch_started)


func _fire_scheduled_attack(source: BaseUnit, target: BaseUnit, additional_targets: Array, attack_uid: String, range_grace: float = 0.0) -> void:
	if not Pressure.traced_towers.is_empty() and source is Turret:
		Pressure.trace_attack(attack_uid, source, target, "dispatch")
	if not source.is_alive() or (source is Turret and not (source as Turret).can_fire_at(target, range_grace)):
		Pressure.tower_event(source, "ineligible_at_dispatch")
		if Pressure.audit_towers and source is Turret and is_instance_valid(target):
			if not target.is_targetable():
				Pressure.tower_event(source, "untargetable_at_dispatch")
			elif source._horizontal_distance_squared(target) > source.attack_range * source.attack_range:
				Pressure.tower_event(source, "out_of_range_at_dispatch")
		return

	var fire_pos_marks: Array = CommonUtil.get_fire_pos(source)
	if fire_pos_marks.is_empty():
		Pressure.tower_event(source, "no_fire_marker")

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
				_launch_attack(source, extra_target, fire_pos_marks[0], attack_uid, &"split")

	# 火力点轮换
	if not is_instance_valid(source):
		return
	source.current_fire_pos_key = CommonUtil.get_next_fire_pos_key(source)


# 并发处理所有火力点 - 核心方法
func process_all_fire_positions_concurrent(source: BaseUnit, target: BaseUnit, fire_pos_marks: Array, attack_uid := "") -> void:
	# 直接启动所有并发任务，所有火力点共享同一根攻击事件 ID (attack_uid)
	for index in fire_pos_marks.size():
		var fire_pos_mark: Marker3D = fire_pos_marks[index]
		var finished := Callable()
		if index == 0 and Pressure.enabled:
			finished = Pressure.count.bind("completed_attacks")
		_launch_attack(source, target, fire_pos_mark, attack_uid, &"primary" if index == 0 else &"split", finished)

	# 可选：如果需要等待所有任务完成，可以使用信号或计数器
	# 这里不等待，实现真正的"发射后不管"并发


# 单个火力点的异步处理 - 完全独立
func process_single_fire_position_async(source: BaseUnit, original_target: BaseUnit, fire_pos_mark: Marker3D, attack_uid := "", role: StringName = &"primary") -> void:
	var completion := AttackCompletion.new()
	if _launch_attack(source, original_target, fire_pos_mark, attack_uid, role, completion.complete):
		await completion.finished


func _launch_attack(source: BaseUnit, original_target: BaseUnit, fire_pos_mark: Marker3D, attack_uid: String, role: StringName, finished := Callable()) -> bool:
	if not _attack_node_attached(source) or not _attack_node_attached(original_target) or not _attack_node_attached(fire_pos_mark):
		return false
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
		return false
	if role != &"primary":
		snapshot.damage *= _derived_ratio(source, 0.45)
	var proj_tint := Color.WHITE
	if snapshot.attack_orb != null and snapshot.attack_orb.get(&"projectile_tint") != null:
		proj_tint = snapshot.attack_orb.get(&"projectile_tint") as Color
	var callback := _on_attack_arrived.bind(snapshot, on_hit, weakref(fire_pos_mark), session, rolled_atk, finished)
	return SystemUtil.barrage_system.launch_flight(source, fire_pos, current_target, fire_pos_mark, callback, true, proj_tint)


func _on_attack_arrived(position: Vector3, target: BaseUnit, snapshot: DamageCtx, on_hit: BuffDefinition, mark_ref: WeakRef, session: int, rolled_atk: float, finished: Callable) -> void:
	if not is_instance_valid(target) or not _attack_session_active(session):
		_complete_attack(finished)
		return
	var source := snapshot.source
	var target_id := target.get_instance_id()
	var attack_uid := snapshot.attack_uid
	var primary := snapshot.hit_role == &"primary"
	_resolve_projectile_hit(snapshot, on_hit if primary else null)
	var mark := mark_ref.get_ref() as Marker3D
	if primary and _attack_session_active(session) and _attack_node_attached(source) and source.is_alive() and source.bounce_times > 0 and _attack_node_attached(target) and _attack_node_attached(mark):
		process_bounce_chain(source, target, position, target_id, mark, attack_uid, rolled_atk, finished)
	else:
		_complete_attack(finished)


func _complete_attack(finished: Callable) -> void:
	if finished.is_valid():
		finished.call()


func _attack_node_attached(node: Variant) -> bool:
	return is_instance_valid(node) and node is Node and not node.is_queued_for_deletion() and node.is_inside_tree()


func _attack_session_active(session: int) -> bool:
	if not is_instance_valid(SOS.main):
		return false
	var controller := SOS.main.level_controller
	return is_instance_valid(controller) and controller.battle_active and controller.session_id == session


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
func process_bounce_chain(source: BaseUnit, initial_target: BaseUnit, dest_pos: Vector3, target_unit_id: int, fire_pos_mark: Marker3D, attack_uid := "", base_damage_override: float = -1.0, finished := Callable()) -> void:
	if not _attack_node_attached(source) or not source.is_alive() or source.bounce_times <= 0 or not _attack_node_attached(initial_target) or not _attack_node_attached(fire_pos_mark):
		_complete_attack(finished)
		return
	var level := SOS.main.level_controller._cur_scene as Level
	var retention := _derived_ratio(source, 0.60)
	if is_instance_valid(level) and level.combat_context != null:
		var extra_retention := 0.0
		if source.attack_element_type == 1 and int(level.combat_context.draft.affinity.get(1, 0)) > 0:
			extra_retention = maxf(0.0, level.combat_context.draft.ranked_value(&"leizhenzi_chain", [0.0, 0.05, 0.10]))
		retention *= clampf(float(level.combat_context.global_stats.get(&"bounce_damage_retention", 1.0)) + extra_retention, 0.0, 1.0)
	var state := {
		"source": weakref(source), "mark": weakref(fire_pos_mark),
		"session": SOS.main.level_controller.session_id, "uid": attack_uid,
		"retention": retention, "damage": base_damage_override,
		"remaining": source.bounce_times, "landed": 0, "visited": {target_unit_id: true},
		"finished": finished,
	}
	_launch_next_bounce(dest_pos, target_unit_id, state)


func _launch_next_bounce(position: Vector3, target_id: int, state: Dictionary) -> void:
	if not _attack_session_active(state["session"]):
		_complete_attack(state["finished"])
		return
	var source := (state["source"] as WeakRef).get_ref() as BaseUnit
	var mark := (state["mark"] as WeakRef).get_ref() as Marker3D
	if not _attack_node_attached(source) or not source.is_alive() or not _attack_node_attached(mark):
		_complete_attack(state["finished"])
		return
	var target: BaseUnit = null
	if target_id != 0 and state["remaining"] > 0:
		target = get_units_in_range_physics_3d(position, source.bounce_distance, target_id, source.player_group, state["visited"])
	if target == null:
		var level := SOS.main.level_controller._cur_scene as Level
		if state["landed"] > 0 and is_instance_valid(level) and level.combat_context != null:
			var payload := CombatEventPayload.create(&"on_bounce_chain_end", state["uid"], source)
			payload.position = position
			level.combat_context.emit_combat_event(&"on_bounce_chain_end", payload)
		_complete_attack(state["finished"])
		return
	state["visited"][target.get_instance_id()] = true
	state["remaining"] -= 1
	var snapshot := _create_attack_snapshot(source, target, state["uid"], &"bounce", state["damage"])
	if snapshot == null:
		_complete_attack(state["finished"])
		return
	snapshot.damage *= pow(state["retention"], state["landed"] + 1)
	if not SystemUtil.barrage_system.launch_flight(source, position, target, mark, _on_bounce_arrived.bind(snapshot, state), true):
		_complete_attack(state["finished"])


func _on_bounce_arrived(position: Vector3, target: BaseUnit, snapshot: DamageCtx, state: Dictionary) -> void:
	if not is_instance_valid(target) or not _attack_session_active(state["session"]):
		_complete_attack(state["finished"])
		return
	var target_id := target.get_instance_id()
	_resolve_projectile_hit(snapshot, null)
	state["landed"] += 1
	_launch_next_bounce(position, target_id, state)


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
		var origin: Vector3 = target.get_world_position()
		for enemy in SystemUtil.skill_system.query_combat_units(&"enemy", origin, source.splash_radius):
			if enemy != target and enemy is BaseUnit and enemy.is_targetable() and enemy.is_inside_tree() and enemy.get_world_position().distance_to(origin) <= source.splash_radius:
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
	if not is_instance_valid(target) or not target is BaseUnit or not target.is_alive():
		return
	var uid := target.get_instance_id()
	if _active_hit_flashes.has(uid):
		_active_hit_flashes[uid]["remaining"] = 0.1
		return
	target.set_hit_flash(true, _hit_flash_mat)
	_active_hit_flashes[uid] = {"ref": weakref(target), "remaining": 0.1}
	set_process(true)


# 弹丸销毁与击中火花特效
func _vfx_projectile_destory(target: BaseUnit):
	if not _attack_node_attached(target):
		return
	if is_instance_valid(SystemUtil.vfx_system):
		if not SystemUtil.vfx_system.admit_repeated_cue(&"hit_sparks", 6):
			return
		var sparks = SystemUtil.vfx_system.create_vfx("hit_sparks", null, true)
		if sparks:
			if not sparks.is_inside_tree() or not target.is_inside_tree():
				SystemUtil.vfx_system.recycle_vfx(sparks)
				return
			var target_pos: Vector3 = target.get_world_position()
			var height = target._height if "_height" in target else 1.0
			sparks.global_position = target_pos + Vector3.UP * (height * 0.5)
			if sparks.has_method("play"):
				sparks.play()


# 范围内单位查找
func get_units_in_range_physics_3d(center_position: Vector3, range_distance: float, target_unit_id: int, excluded_team: int = -1, visited: Dictionary = {}) -> BaseUnit:
	for unit in SystemUtil.skill_system.query_combat_units(&"enemy", center_position, range_distance):
		if unit is BaseUnit and unit.is_targetable() and unit.get_instance_id() != target_unit_id and not visited.has(unit.get_instance_id()) and unit.player_group != excluded_team:
			if BaseUnit.world_position_of(unit).distance_to(center_position) <= range_distance:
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
	var candidates := SystemUtil.skill_system.query_combat_units(&"enemy", target_position, affect_range + 3.0, true) if is_instance_valid(SystemUtil.skill_system) else get_tree().get_nodes_in_group("enemy")
	for candidate in candidates:
		var unit = candidate if candidate is BaseUnit else candidate.owner
		if not is_instance_valid(unit) or not unit is BaseUnit or not unit.is_alive():
			continue
		var id = unit.get_instance_id()
		if visited.has(id):
			continue
		visited[id] = true
		if unit.player_group == source.player_group or not CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, skill.target_type):
			continue
		var world_position: Vector3 = unit.get_world_position()
		var dx: float = absf(world_position.x - target_position.x)
		var dz: float = absf(world_position.z - target_position.z)
		var coarse_bound: float = affect_range + 3.0
		if dx > coarse_bound or dz > coarse_bound:
			continue
		var half_size = unit._transformed_aabb.size * 0.5
		var offset = (world_position - target_position).abs()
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
	for entry in _active_hit_flashes.values():
		var unit: BaseUnit = (entry["ref"] as WeakRef).get_ref() as BaseUnit
		if is_instance_valid(unit):
			unit.set_hit_flash(false, null)
	_active_hit_flashes.clear()
	set_process(false)
	_scheduled_attacks.clear()
	_attack_clock = 0.0
	attack_serial = 0
	_tick = 0.0
