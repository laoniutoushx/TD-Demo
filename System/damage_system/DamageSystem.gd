extends Node3D

class_name DamageSystem
const CombatCoverage = preload("res://System/combat/combat_coverage.gd")

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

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
		extra_refs.append(preload("res://System/combat/unit_reference.gd").retain(unit))
	_scheduled_attacks.append({
		"at": _attack_clock + delay, "session": generation,
		"uid": attack_uid, "source": preload("res://System/combat/unit_reference.gd").of(source),
		"target": preload("res://System/combat/unit_reference.gd").retain(target),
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
		"source": preload("res://System/combat/unit_reference.gd").of(source), "mark": weakref(fire_pos_mark),
		"session": SOS.main.level_controller.session_id, "uid": attack_uid,
		"retention": retention, "damage": base_damage_override,
		"remaining": source.bounce_times, "landed": 0,
		"visited": {preload("res://System/combat/unit_reference.gd").hit_key(initial_target): true},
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
	state["visited"][preload("res://System/combat/unit_reference.gd").hit_key(target)] = true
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
	if CpuDetail.active: CpuDetail.push("bounce")
	_launch_next_bounce(position, target_id, state)
	if CpuDetail.active: CpuDetail.pop()




func _resolve_projectile_hit(context: DamageCtx, on_hit: BuffDefinition) -> void:
	var source := context.source
	var target := context.target
	if not is_instance_valid(target) or not target.is_alive() or target.is_queued_for_deletion():
		return
	var result: DamageResolverScript.DamageResult
	if CpuDetail.active: CpuDetail.push("primary")
	result = DamageResolverScript.resolve(context, false)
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
	if CpuDetail.active: CpuDetail.pop()
	if CpuDetail.active: CpuDetail.push("splash")
	if context.hit_role == &"primary" and not context.is_secondary and source_active and not result.missed and source.splash_radius > 0.0 and is_instance_valid(target) and target.is_inside_tree():
		var origin: Vector3 = target.get_world_position()
		var observed: Variant
		var splash_ctx: DamageCtx
		var scratch: DamageResolverScript.DamageResult
		var index := SystemUtil.skill_system.spatial_index
		if CpuDetail.active: CpuDetail.push("query")
		var candidates := index.query_radius_members(&"enemy", origin, source.splash_radius)
		if CpuDetail.active: CpuDetail.pop()
		var primary_handle := int(target.get_meta(&"_world_proxy", 0))
		if Pressure.profile_scale_work:
			Pressure.count_work(&"splash_queries", 1)
			Pressure.count_work(&"splash_candidates", candidates.size())
		var cursor := 0
		var retry := 0
		while cursor < candidates.size():
			var enemy: Variant = candidates[cursor]
			cursor += 1
			var handle := enemy is int
			if handle and (enemy == primary_handle or not is_instance_valid(source)):
				continue
			if handle or (is_instance_valid(enemy) and enemy != target and enemy is BaseUnit and enemy.is_targetable() and enemy.is_inside_tree() and enemy.get_world_position().distance_to(origin) <= source.splash_radius):
				var amount := context.damage * _derived_ratio(source, 0.35, 0.05)
				if splash_ctx == null:
					splash_ctx = DamageCtx.new(source, null if handle else enemy, amount, context.damage_type, context.damage_source_type)
				else:
					splash_ctx.target = null if handle else enemy
					splash_ctx.damage = amount
					splash_ctx.damage_type = context.damage_type
					splash_ctx.damage_source_type = context.damage_source_type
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
				if handle:
					if observed == null:
						observed = _take_splash()
					if CpuDetail.active: CpuDetail.push("splash_batch")
					var advanced: int = observed.captured(splash_ctx, candidates, cursor - 1,
						null, null, amount, origin, source.splash_radius, primary_handle)
					if CpuDetail.active: CpuDetail.pop()
					if advanced > 0:
						cursor += advanced - 1
						splash_ctx = null
						continue
					if Pressure.enabled:
						Pressure.count("splash_fallback_category_" + str(splash_ctx.resolve_damage_category()))
					enemy = index.resolve_member(enemy, &"projectile_splash")
					if not is_instance_valid(enemy) or not enemy.is_targetable() or enemy.get_world_position().distance_to(origin) > source.splash_radius:
						continue
					splash_ctx.target = enemy
				if enemy.runtime.vitals_borrowed:
					if observed == null:
						observed = _take_splash()
					var consumed: int = observed.splash(splash_ctx, target, origin, source.splash_radius, candidates, cursor - 1)
					if consumed > 0:
						cursor += consumed - 1
						splash_ctx = null
						continue
					if CpuDetail.active: CpuDetail.push("fallback")
					DamageResolverScript.resolve(splash_ctx, false)
					if CpuDetail.active: CpuDetail.pop()
					splash_ctx = null
					continue
				# Physical splash has no new hit/crit roll. A callback may change the
				# source, position, tier or defenses of the very next target.
				if (_spell_prefix and _native_pulses and _splash_scratch and cursor >= retry
						and candidates.size() - cursor >= 2 and enemy.runtime.vitals != null):
					var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
					if Pressure.CpuDetail.damage: Pressure.CpuDetail.push("splash_prefix")
					var count := _commit_spell_prefix(null, null, source, candidates, cursor - 1,
						false, origin, source.splash_radius, {}, amount, -1, -1.0, splash_ctx, target)
					if Pressure.CpuDetail.damage: Pressure.CpuDetail.pop()
					Pressure.end("damage_resolution", started)
					retry = cursor + count + (1 if count > 0 else 4)
					if count > 0:
						cursor += count - 1
						continue
				if _splash_scratch:
					if scratch == null:
						scratch = DamageResolverScript.DamageResult.new()
					if DamageResolverScript.try_splash(splash_ctx, scratch, source, enemy):
						if scratch.exposed or scratch.killed or scratch.shell_broken:
							splash_ctx = null
							scratch = null
						continue
				if CpuDetail.active: CpuDetail.push("fallback")
				DamageResolverScript.resolve(splash_ctx, false)
				if CpuDetail.active: CpuDetail.pop()
				splash_ctx = null
		if observed != null:
			observed.clear_references()
			_idle_splash = observed
	if CpuDetail.active: CpuDetail.pop()
	if CpuDetail.active: CpuDetail.push("orb")
	if context.hit_role == &"primary" and context.attack_orb != null and source_active and is_instance_valid(target) and target.is_alive() and not result.missed:
		_apply_attack_orb_hit_effects(context, primary_event_id)
	if result.target_alive and not result.missed and not result.immune and source_active and on_hit != null:
		if is_instance_valid(level) and level.combat_context != null:
			var source_ref: WeakRef = preload("res://System/combat/unit_reference.gd").of(source)
			var target_ref: WeakRef = preload("res://System/combat/unit_reference.gd").retain(target)
			level.combat_context.triggers.enqueue(context.attack_uid, on_hit.buff_id, 1, func() -> void:
				var owner = source_ref.get_ref()
				var victim = target_ref.get_ref()
				if is_instance_valid(owner) and owner.is_alive() and is_instance_valid(victim) and victim.is_alive():
					SystemUtil.buff_system.buff_service.acquire(on_hit, owner, victim)
			)
	if CpuDetail.active: CpuDetail.pop()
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
	var index: SpatialUnitIndex = SystemUtil.skill_system.spatial_index
	if index.has_handles():
		return index.first_bounce_enemy(center_position, range_distance, excluded_team, target_unit_id, visited)
	for unit in SystemUtil.skill_system.query_combat_units(&"enemy", center_position, range_distance):
		if unit is BaseUnit and unit.is_targetable() and unit.get_instance_id() != target_unit_id and not visited.has(unit.get_instance_id()) and unit.player_group != excluded_team:
			if BaseUnit.world_position_of(unit).distance_to(center_position) <= range_distance:
				return unit
	return null


# 技能伤害
var _idle_splash: RefCounted


func _take_splash() -> RefCounted:
	var batch := _idle_splash
	_idle_splash = null
	return batch if batch != null else load("res://System/combat/observed_skill_batch.gd").new()


var _splash_scratch := CombatRuntime.has(&"splash-scratch")
var _span_traits := CombatRuntime.has(&"span-traits")
var _shield_span := CombatRuntime.has(&"shield-span")
var _area_span := CombatRuntime.has(&"area-span")
var _spell_prefix := CombatRuntime.has(&"spell-prefix")
var _native_pulses := CombatRuntime.has(&"native-vitals")
var _pulse_scratch := CombatRuntime.has(&"pulse-scratch")
var _range_pulse := CombatRuntime.has(&"range-pulse")


class SkillPulse:
	static var _typed_pulse := CombatRuntime.has(&"typed-pulse")
	var source_ref: WeakRef
	var ctx: DamageCtx
	var result: DamageResolverScript.DamageResult
	var fast: bool
	var _observed: Variant

	func submit_world(skill: Skill, source: BaseUnit, targets: Array, first: int, value: float,
			element := -1, radius := -1.0, center := Vector3.ZERO, visited := {}, affected: Array = []) -> int:
		if _observed == null:
			_observed = load("res://System/combat/observed_skill_batch.gd").new()
		return _observed.submit(self, skill, source, targets, first, value, element, radius, center, visited, affected)

	func _init(source: BaseUnit, enabled: bool) -> void:
		source_ref = preload("res://System/combat/unit_reference.gd").of(source)
		fast = enabled

	func prepare(skill: Skill, source: BaseUnit, target: BaseUnit, value: float, element_override := -1) -> void:
		if ctx == null:
			ctx = DamageCtx.new(null, target, value, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
			ctx._source_ref = source_ref
			ctx.skill = skill
		else:
			if target == null:
				ctx._target_ref = null
			elif _typed_pulse:
				if target._combat_weak == null or target._combat_weak.get_ref() != target:
					target._combat_weak = weakref(target)
				ctx._target_ref = target._combat_weak
			else:
				ctx.target = target
			ctx.damage = value
			ctx.damage_type = DamageCtx.DamageType.NORMAL
			ctx.is_spell_crit = false
			ctx.damage_dealt_mult = 1.0
			ctx.armor_min_damage_ratio = 0.0
		ctx.attack_element_type = skill.attack_element_type if skill.attack_element_type > 0 else source.attack_element_type
		if element_override >= 0:
			ctx.attack_element_type = element_override
		var meta := skill.skill_meta_res
		if meta != null:
			ctx.can_crit = meta.can_crit
			ctx.can_spell_crit = meta.can_spell_crit
			ctx.can_miss = meta.can_miss
			ctx.pierces_magic_immune = meta.pierces_magic_immune
			ctx.damage_category = meta.damage_category as DamageCtx.DamageCategory
		else:
			ctx.can_crit = false
			ctx.can_spell_crit = true
			ctx.can_miss = false
			ctx.pierces_magic_immune = false
			ctx.damage_category = DamageCtx.DamageCategory.AUTO
		if _typed_pulse:
			if ctx.attack_element_type == 0:
				ctx.attack_element_type = source.attack_element_type
			ctx.damage *= source.runtime.get_spirit_skill_mult()
			var battle := DamageResolverScript._get_active_battle()
			if battle != null:
				ctx.armor_min_damage_ratio = float(battle.global_stats.get(&"armor_min_damage_ratio", 0.0))
		else:
			DamageResolverScript.apply_combat_context_defaults(ctx, source)


	func hit(skill: Skill, source: BaseUnit, target: BaseUnit, value: float, element_override := -1) -> bool:
		var pulse_time := Time.get_ticks_usec() if Pressure.profile_pulse else -1
		prepare(skill, source, target, value, element_override)
		if pulse_time >= 0:
			Pressure.strike_mark(&"context", pulse_time)
		if fast:
			if result == null:
				result = DamageResolverScript.DamageResult.new()
			var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
			Pressure.damage_depth += 1
			if Pressure.CpuDetail.damage: Pressure.CpuDetail.push("magic_pulse")
			var committed := DamageResolverScript.try_magic_pulse(ctx, result, source, target)
			if Pressure.CpuDetail.damage: Pressure.CpuDetail.pop()
			Pressure.damage_depth -= 1
			Pressure.end("damage_resolution", started)
			if committed:
				if Pressure.enabled:
					Pressure.count("pulse_scratch_hits")
					DamageResolverScript._record_hit(ctx, result)
				var alive := result.target_alive and not result.missed and not result.immune
				if result.exposed or result.killed or result.shell_broken:
					ctx = null
					result = null
				return alive
			if Pressure.sample_damage_sources and Pressure.sample_index % 127 == 0:
				_sample_fallback(source, target)
		var fallback := ctx
		ctx = null
		return target.take_skill_damage(fallback)


	func _sample_fallback(source: BaseUnit, target: BaseUnit) -> void:
		var battle := DamageResolverScript._get_active_battle()
		var buffs: BuffService = battle.resolve_buff_service() if battle != null else null
		var flags: int = target._enemy_flags if target is Enemy else -1
		var sample := str(source.clazz.clz_name if source.clazz != null else "?", " flags=", flags,
			" miss=", ctx.can_miss, " category=", ctx.resolve_damage_category(),
			" callbacks=", source.action_damage_callback_list.size(), "/", target.take_damage_callback_list.size(),
			" immune=", target.is_magic_immune(), " temp=", target.runtime.temporary_shields.size(),
			" traits=", buffs.hit_traits_for_damage(target.get_instance_id()) if buffs != null else -1)
		Pressure.pulse_fallbacks[sample] = int(Pressure.pulse_fallbacks.get(sample, 0)) + 1


# Process one captured membership list in order. Source stats, skill level,
# immunities, crit rolls and death handlers remain live between hits.
func skill_damage_batch(skill: Skill, source: BaseUnit, targets: Array) -> void:
	if not is_instance_valid(skill) or not is_instance_valid(source):
		return
	var pulse := SkillPulse.new(source, _pulse_scratch)
	if Pressure.enabled:
		Pressure.count("skill_pulses")
		Pressure.peak("skill_pulse_targets", targets.size())
	var cursor := 0
	var next_attempt := 0
	while cursor < targets.size():
		var raw: Variant = targets[cursor]
		cursor += 1
		if raw is int:
			if not is_instance_valid(source) or not is_instance_valid(skill):
				break
			var index := SystemUtil.skill_system.spatial_index
			if skill.get_script() == Skill:
				if pulse._observed == null:
					pulse._observed = load("res://System/combat/observed_skill_batch.gd").new()
				pulse.prepare(skill, source, null, skill.value)
				var advanced: int = pulse._observed.captured(pulse.ctx, targets, cursor - 1, pulse, skill, skill.value)
				if advanced > 0:
					cursor += advanced - 1
					continue
			raw = index.resolve_member(raw, &"skill_fallback")
		if not is_instance_valid(raw) or not raw is BaseUnit:
			continue
		var target := raw as BaseUnit
		if not target.is_alive():
			continue
		if not is_instance_valid(source) or not is_instance_valid(skill):
			break
		if target.runtime.vitals_borrowed:
			var consumed := pulse.submit_world(skill, source, targets, cursor - 1, skill.value)
			if consumed > 0:
				cursor += consumed - 1
				continue
			pulse.hit(skill, source, target, skill.value)
			continue
		if (_native_pulses and pulse.fast and cursor >= next_attempt and target.runtime.vitals != null and targets.size() - cursor >= 2
				and skill.get_script() == Skill):
			var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
			if Pressure.CpuDetail.damage: Pressure.CpuDetail.push("pulse_prefix")
			var committed := _commit_spell_prefix(pulse, skill, source, targets, cursor - 1) if _spell_prefix else _commit_quiet_pulse(pulse, skill, source, targets, cursor - 1)
			if _spell_prefix:
				# The first row after an accepted span already failed its checks.
				next_attempt = cursor + committed + (1 if committed > 0 else 6)
			if Pressure.CpuDetail.damage: Pressure.CpuDetail.pop()
			Pressure.end("damage_resolution", started)
			if committed > 0:
				cursor += committed - 1
				continue
		pulse.hit(skill, source, target, skill.value)


func _commit_spell_prefix(pulse: SkillPulse, skill: Skill, source: BaseUnit, targets: Array, start: int,
		area := false, center := Vector3.ZERO, radius := 0.0, visited := {}, value := 0.0, element := -1,
		pure_ratio := -1.0, splash: DamageCtx = null, primary: BaseUnit = null) -> int:
	const Bars = preload("res://Components/health_bar/screen_health_bars.gd")
	const Runtime = preload("res://System/combat/unit_runtime.gd")
	var first := targets[start] as Enemy
	var physical := splash != null
	if (physical and (splash.damage_source_type != DamageCtx.DamageSourceType.UNIT
			or splash.damage_type not in [DamageCtx.DamageType.NORMAL, DamageCtx.DamageType.CRITICAL]
			or source.hit_chance < 1.0 or first == null or first.player_group == 0 or not is_instance_valid(primary))):
		return 0
	if (not BaseUnit._split_vitals or first == null or first.get_script() != Enemy
			or not DamageResolverScript._pulse_affixes or not first.damage_contact_silent()
			or DamageResolverScript.damage_trace.is_valid() or (not physical and not source.action_damage_callback_list.is_empty())):
		return 0
	var text_system := SystemUtil.floating_text_system
	if text_system != null and (text_system.get_script() != FloatingTextSystem or not text_system.normal_budget_full()):
		return 0
	var battle := DamageResolverScript._get_active_battle()
	if (battle == null or not battle.accepting_events or battle.damage_monitor.is_valid()
			or not battle.use_rule_event_shortcut or battle.rules.observes_normal_damage(source, null)
			or battle.global_stats.get(&"origination_dual_curse_mult", 0.0) > 0.0):
		return 0
	var buffs: BuffService = battle.resolve_buff_service()
	if buffs == null or buffs.get_script() != BuffService:
		return 0
	var bar: Object
	for link in SignalBus.unit_take_damage.get_connections():
		var receiver: Object = link.callable.get_object()
		if (bar != null or link.flags != 0 or not is_instance_valid(receiver) or receiver.get_script() != Bars
				or not receiver._coalesce_hud or link.callable != Callable(receiver, &"_on_unit_take_damage")):
			return 0
		bar = receiver
	var ctx: DamageCtx
	if physical:
		ctx = splash
	elif pure_ratio >= 0.0:
		if not _spell_prefix or not _native_pulses or first.runtime.vitals == null or source.get_script() == null or source.get_script().resource_path != "res://Unit/turret/scenes/turret.gd":
			return 0
		ctx = DamageCtx.new(source, first, value, DamageCtx.DamageType.NORMAL, DamageCtx.DamageSourceType.SKILL)
		ctx.attack_element_type = source.attack_element_type if element <= 0 else element
		ctx.ignore_defense = true
		ctx.is_secondary = true
		ctx.can_spell_crit = false
	else:
		pulse.prepare(skill, source, first, value if area else skill.value, element)
		ctx = pulse.ctx
		if ctx.can_miss or ctx.resolve_damage_category() != DamageCtx.DamageCategory.MAGICAL:
			return 0
	# Elemental modifiers must be constant across the span. Per-target
	# burning and slowed predicates remain on the scalar path.
	if not physical and (ctx.attack_element_type == 3 and battle.draft.get_card_level(&"gonggong_tide") > 0
			or ctx.attack_element_type == 4 and battle.draft.get_card_level(&"zhurong_melt") > 0):
		return 0
	var audio := -1
	if is_instance_valid(SOS.main) and SOS.main.config.sound_volume > 0.0:
		audio = int(CommonUtil._sfx_throttle.get(BaseUnit.DAMAGE_CONTACT_AUDIO, 0)) + 35
	var crit_ok: bool = (text_system == null or (text_system.available_texts.is_empty()
		and text_system.get_child_count() >= text_system.max_pool_size))
	crit_ok = crit_ok and not battle.rules.has_listeners(&"on_damage_dealt", source, null)
	var scoped: Dictionary = battle.rules._by_unit_event.get(&"on_damage_dealt", {})
	var store := first.runtime.vitals
	var config := {
		"shield_span": _shield_span,
		"audit": Pressure.proof != null or Pressure.sample_damage_sources,
		"text": text_system._bucket_channels if text_system != null else {},
		"normal_channel": FloatingTextSystem.CHANNEL_BITS[&"pure" if pure_ratio >= 0.0 else &"magic_normal"],
		"critical_channel": FloatingTextSystem.CHANNEL_BITS[&"spell_crit"],
		"blocked": BaseUnit.CTRL_NO_DAMAGE | BaseUnit.CTRL_NO_MAGIC_DAMAGE, "audio": audio,
		"trauma": BaseUnit._last_crit_trauma_ms + 150, "element": first.defense_element_type, "team": first.player_group,
		"factor": (DamageTypeMatrix.get_multiplier(ctx.attack_element_type, first.defense_element_type)
			if physical else DamageResolverScript._element_multiplier(ctx, first, source, battle, buffs, true, true)),
		"damage": ctx.damage, "outgoing": maxf(0.0, source.damage_dealt_mult), "pen": source.magic_pen,
		"chance": source.spell_crit_chance if ctx.can_spell_crit else 0.0,
		"multiplier": source.spell_crit_multiplier, "elite": 1.0 + maxf(source.boss_dmg, 0.0),
		"allow_critical": crit_ok}
	if physical:
		config.primary = primary.get_instance_id()
		config.physical_crit = ctx.damage_type == DamageCtx.DamageType.CRITICAL
		if config.physical_crit and not crit_ok:
			return 0
		config.splash_center = center
		config.radius = radius
		config.blocked = BaseUnit.CTRL_NO_DAMAGE | BaseUnit.CTRL_NO_PHYS_DAMAGE | BaseUnit.CTRL_NO_TARGET
		config.normal_channel = FloatingTextSystem.CHANNEL_BITS[&"phys_normal"]
		config.critical_channel = FloatingTextSystem.CHANNEL_BITS[&"phys_crit"]
		config.chance = 0.0
		config.pen = source.armor_pen
		config.armor_min = ctx.armor_min_damage_ratio
		config.shell_multiplier = maxf(ctx.shell_multiplier, 0.001)
		config.outgoing = maxf(0.0, ctx.damage_dealt_mult)
	if pure_ratio >= 0.0:
		config.pure_ratio = pure_ratio
		config.spirit = source.runtime.get_spirit_skill_mult()
	# Capture only the segment up to the next observer. No callbacks or rolls.
	var ids := []
	var handles := PackedInt64Array()
	var elites := PackedByteArray()
	var seen := {}
	for i in range(start, targets.size()):
		if not is_instance_valid(targets[i]) or not targets[i] is Enemy:
			break
		var actor: Enemy = targets[i]
		if actor.get_script() != Enemy or not actor.is_inside_tree() or actor.is_queued_for_deletion():
			break
		var id := actor.get_instance_id()
		if scoped.has(id) or (bar != null and not is_instance_valid(bar.states.get(id))):
			break
		if buffs._groups.has(id):
			var flags: int = buffs._hit_traits.get(id, -1)
			if flags < 0 and _span_traits:
				flags = buffs.hit_traits_for_damage(id)
			if flags and not (not physical and _shield_span and flags == BuffService.HIT_MANA_SHIELD and actor.mana <= 0):
				break
		if (actor.player_group != first.player_group or not actor._is_logic_alive or actor._boss_enraged_flag
				or (actor._control_block_mask & int(config.blocked)) != 0 or actor.has_meta(&"invulnerable")
				or actor.has_meta(&"physical_immune" if physical else &"magic_immune")
				or actor.health_changed.has_connections() or actor.hud_state_changed.has_connections()
				or not actor.take_damage_callback_list.is_empty()):
			break
		if physical and (actor == primary or actor.evasion_chance > 0.0):
			break
		if i != start and (area or physical):
			if visited.has(id) or seen.has(id):
				break
			var point := actor.get_world_position()
			if physical:
				if point.distance_to(center) > radius:
					break
			else:
				var d := (point - center).abs()
				var half := actor._transformed_aabb.size * 0.5
				if (d.x > radius + 3 or d.z > radius + 3
						or Vector2(maxf(d.x-half.x, 0), maxf(d.z-half.z, 0)).length_squared() > radius*radius):
					break
		var definition := actor.clazz as EnemyResource
		var state = actor.runtime
		if (definition == null or definition.get_script() != EnemyResource or definition.is_boss
				or state == null or state.get_script() != Runtime or state.vitals != store
				or not state.temporary_shields.is_empty() or (physical and not state.legacy_evasion_rolls.is_empty())):
			break
		if area:
			seen[id] = true
		ids.append(id)
		handles.append(state.vitals_handle)
		elites.append(int(definition.population_weight >= 2))
	if ids.is_empty():
		return 0
	config.area = area
	config.handles = handles
	config.elites = elites
	config.output = {}
	var amounts: PackedFloat64Array = store.spell_prefix(ids, 0, config, DamageResolverScript.CombatRng.current)
	if Pressure.profile_pulse:
		Pressure.count("span_stop_%d" % store.spell_stop_reason())
	var counts: Vector2i = store.spell_counts()
	var committed := counts.x
	if committed == 0:
		return 0
	for i in committed:
		var id: int = ids[i]
		if bar != null:
			bar.states[id].has_taken_damage = true
			bar._dirty_ids[id] = true
		if area:
			visited[id] = true
	if CombatCoverage.active:
		for i in committed:
			CombatCoverage.add_event("hits", CombatCoverage.identity(targets[start + i]))
	for index in config.output.wounded:
		var unit = targets[start + index]
		if is_instance_valid(unit):
			unit.emit_signal(&"_system_vitals_changed", unit)
	if Pressure.proof != null:
		for i in committed:
			Pressure.proof.hit(source, targets[start + i], absf(amounts[i]), amounts[i] < 0.0)
	battle._event_serial += committed
	if Pressure.enabled:
		Pressure.count_work(&"native_splash_hits" if physical else &"native_spell_span_hits", committed)
		if pure_ratio >= 0.0:
			Pressure.count_work(&"native_pure_span_hits", committed)
		if area:
			Pressure.count_work(&"native_area_span_hits", committed)
		Pressure.peak("native_spell_span", committed)
		if Pressure.sample_damage_sources:
			var sample := DamageResolverScript.DamageResult.new()
			for amount in amounts:
				sample.health_damage = absf(amount)
				DamageResolverScript._record_hit(ctx, sample)
		else:
			Pressure.count_work(&"damaging_hits", committed)
	return committed


# A prefix ends at the first observer, defense, audio/text allocation or lethal
# hit. Rolls beyond the accepted prefix must stay available to the scalar resolver.
func _commit_quiet_pulse(pulse: SkillPulse, skill: Skill, source: BaseUnit, targets: Array, start: int) -> int:
	const Bars = preload("res://Components/health_bar/screen_health_bars.gd")
	const Kernel = preload("res://System/unit_system/enemy_movement_kernel.gd")
	var battle := DamageResolverScript._get_active_battle()
	if (battle == null or not battle.accepting_events or battle.damage_monitor.is_valid()
			or not battle.use_rule_event_shortcut or DamageResolverScript.damage_trace.is_valid()
			or not source.action_damage_callback_list.is_empty()
			or battle.global_stats.get(&"origination_dual_curse_mult", 0.0) > 0.0):
		return 0
	var buffs: BuffService = battle.resolve_buff_service()
	if buffs == null or buffs.get_script() != BuffService:
		return 0
	var first := targets[start] as BaseUnit
	var store := first.runtime.vitals
	var text_system = SystemUtil.floating_text_system
	if text_system != null and text_system.get_script() != FloatingTextSystem:
		return 0
	var bars := []
	for link in SignalBus.unit_take_damage.get_connections():
		var receiver: Object = link.callable.get_object()
		if (link.flags != 0 or not is_instance_valid(receiver) or receiver.get_script() != Bars
				or not receiver._coalesce_hud or link.callable != Callable(receiver, &"_on_unit_take_damage")):
			return 0
		bars.append(receiver)
	pulse.prepare(skill, source, first, skill.value)
	var ctx := pulse.ctx
	if ctx.can_miss or ctx.resolve_damage_category() != DamageCtx.DamageCategory.MAGICAL:
		return 0
	var base := maxf(ctx.damage, 0.0) * maxf(source.damage_dealt_mult, 0.0)
	var handles := PackedInt64Array()
	var amounts := PackedFloat64Array()
	# No script callback during planning. Save the live RNG state after each
	# ordinary roll so a shorter native commit consumes exactly its own rolls.
	var rng: RandomNumberGenerator = DamageResolverScript.CombatRng.current
	var states := PackedInt64Array()
	var rolls := ctx.can_spell_crit and source.spell_crit_chance > 0.0
	if rolls:
		if rng == null:
			return 0
		states.append(rng.state)
	for i in range(start, targets.size()):
		var raw: Variant = targets[i]
		if not is_instance_valid(raw) or not raw is Enemy or raw.get_script() != Enemy:
			break
		var enemy := raw as Enemy
		var runtime := enemy.runtime
		var id := enemy.get_instance_id()
		if (runtime.vitals != store or runtime.defense_mask != 0 or not runtime.temporary_shields.is_empty()
				or enemy._enemy_flags != 0 or enemy._boss_enraged_flag or not enemy.clazz is EnemyResource
				or enemy.clazz.is_boss or enemy.clazz.population_weight >= 2 or not enemy.is_alive()
				or not enemy.is_inside_tree() or enemy.is_queued_for_deletion() or enemy.is_magic_immune()
				or enemy.health_changed.has_connections() or not enemy.take_damage_callback_list.is_empty()
				or (text_system != null and not text_system.normal_damage_saturated(id))
				or not enemy.damage_contact_silent() or buffs.hit_traits_for_damage(id) != 0
				or battle.rules.observes_normal_damage(source, enemy)):
			break
		var quiet := true
		for bar in bars:
			if not is_instance_valid(bar.states.get(id)):
				quiet = false
				break
		for link in enemy.hud_state_changed.get_connections():
			var sink: Object = link.callable.get_object()
			if link.flags != 0 or not is_instance_valid(sink):
				quiet = false
				break
			if sink.get_script() == Kernel and link.callable == Callable(sink, &"refresh_vitals"):
				continue
			if sink in bars and link.callable == Callable(sink, &"_on_unit_hud_state_changed").bind(id):
				continue
			quiet = false
			break
		if not quiet:
			break
		var amount := base * maxf(enemy.damage_taken_mult, 0.0) * DamageResolverScript._element_multiplier(
			ctx, enemy, source, battle, buffs, true, true)
		if enemy.use_layered_defense or not is_zero_approx(enemy.magic_resistance):
			amount = DamageResolverScript.magic_after_resistance(amount, enemy.magic_resistance, source.magic_pen)
		if enemy.max_hit_hp_ratio > 0.0 and enemy.max_health > 0.0:
			amount = minf(amount, enemy.max_health * enemy.max_hit_hp_ratio)
		var hp: float = runtime.health
		if amount <= 0.0 or amount >= hp or hp > enemy.max_health or is_equal_approx(hp, hp - amount):
			break
		if rolls:
			var chance := maxf(0.0, source.spell_crit_chance - clampf(enemy.crit_chance_resist, 0.0, 0.75))
			if chance > 0.0 and rng.randf() < chance:
				break
			states.append(rng.state)
		handles.append(runtime.vitals_handle)
		amounts.append(amount)
	var committed: int = store.commit_prefix(handles, amounts) if handles.size() >= 2 else 0
	if rolls:
		rng.state = states[committed]
	if committed == 0:
		return 0
	for i in committed:
		var unit := targets[start + i] as Enemy
		if CombatCoverage.active: CombatCoverage.add_event("hits", CombatCoverage.identity(unit))
		unit.notify_hud_state_changed()
		SignalBus.unit_take_damage.emit(unit.get_instance_id(), unit, amounts[i])
	battle._event_serial += committed
	if Pressure.enabled:
		Pressure.count_work(&"native_health_hits", committed)
		Pressure.peak("native_health_prefix", committed)
		if Pressure.sample_damage_sources:
			var sample := DamageResolverScript.DamageResult.new()
			for i in committed:
				sample.health_damage = amounts[i]
				DamageResolverScript._record_hit(ctx, sample)
		else:
			Pressure.count_work(&"damaging_hits", committed)
	return committed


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
func skill_range_damage(skill: Skill, source: BaseUnit, target_position: Vector3, affect_range: float = 5, damage_override: float = -1.0, element_override: int = -1, handle_impacts := false) -> Array:
	var affected: Array = []
	if not is_instance_valid(skill) or not is_instance_valid(source):
		return affected
	var dmg_val: float = damage_override if damage_override >= 0.0 else skill.value
	var pulse := SkillPulse.new(source, true) if _range_pulse else null
	var visited: Dictionary = {}
	var index: SpatialUnitIndex = SystemUtil.skill_system.spatial_index if is_instance_valid(SystemUtil.skill_system) else null
	var candidates: Array
	if index != null and index.has_mixed_world():
		candidates = index.query_radius_members(&"enemy", target_position, affect_range + 3.0, true)
	else:
		candidates = SystemUtil.skill_system.query_combat_units(&"enemy", target_position, affect_range + 3.0, true) if is_instance_valid(SystemUtil.skill_system) else get_tree().get_nodes_in_group("enemy")
	if Pressure.enabled:
		Pressure.count("skill_area_queries")
		Pressure.count_work(&"skill_area_candidates", candidates.size())
		Pressure.peak("skill_area_candidates_per_query", candidates.size())
	var cursor := 0
	var next_attempt := 0
	var meteor := CombatRuntime.candidate and handle_impacts and index != null and index.has_mixed_world()
	var meteor_hits: Variant
	var meteor_offsets: Variant
	if meteor:
		if (index._world.has_method(&"gather_meteor") and "meteor_half" in index._proxy_pool
				and not index._proxy_pool.meteor_half.is_empty()):
			meteor_hits = []
			meteor_offsets = []
		else:
			meteor = false
	while cursor < candidates.size():
		var candidate: Variant = candidates[cursor]
		cursor += 1
		if not is_instance_valid(source) or not is_instance_valid(skill):
			break
		# The internal meteor consumer accepts generation handles. Other
		# callers keep the public Array[BaseUnit] survivor contract.
		if (handle_impacts and candidate is int and pulse != null and skill.get_script() == Skill
				and source.player_group == 0 and CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, skill.target_type)
				and meteor):
			var start := cursor - 1
			var end: int = index._world.gather_meteor(candidates, start, target_position, affect_range,
				index._proxy_pool.meteor_half, meteor_hits, meteor_offsets)
			if end > start:
				if Pressure.enabled:
					Pressure.count("meteor_scans")
					Pressure.count_work(&"meteor_geometry_skips", end - start - meteor_hits.size())
				if meteor_hits.is_empty():
					cursor = end
					continue
				if pulse._observed == null:
					pulse._observed = load("res://System/combat/observed_skill_batch.gd").new()
				if Pressure.enabled:
					Pressure.count("meteor_commands")
					Pressure.peak("meteor_span", meteor_hits.size())
				var consumed: int = pulse._observed.impact(pulse, skill, source, meteor_hits, dmg_val, element_override, affected)
				if consumed > 0:
					if Pressure.enabled:
						Pressure.count_work(&"meteor_consumed", consumed)
					# The last hit may have moved a later candidate synchronously.
					cursor = meteor_offsets[consumed - 1]
					continue
			if Pressure.enabled:
				Pressure.count("meteor_boundary" if end == start else "meteor_rejected")
		elif (handle_impacts and candidate is int and pulse != null and skill.get_script() == Skill
				and source.player_group == 0 and CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, skill.target_type)
				and index.existing_proxy(candidate) == null):
			var span: Array = []
			var start := cursor - 1
			for i in range(start, mini(start + 64, candidates.size())):
				var h: Variant = candidates[i]
				if not h is int or index.existing_proxy(h) != null or not index._proxy_pool.overlaps_spell(h, target_position, affect_range):
					break
				span.append(h)
			if not span.is_empty():
				if pulse._observed == null:
					pulse._observed = load("res://System/combat/observed_skill_batch.gd").new()
				var consumed: int = pulse._observed.impact(pulse, skill, source, span, dmg_val, element_override, affected)
				if consumed > 0:
					cursor = start + consumed
					continue
		if candidate is int:
			candidate = index.spell_candidate(candidate, target_position, affect_range)
			candidates[cursor - 1] = candidate
		if not is_instance_valid(candidate):
			continue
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
			if pulse != null:
				if unit.runtime.vitals_borrowed:
					var consumed := pulse.submit_world(skill, source, candidates, cursor - 1, dmg_val, element_override,
						affect_range, target_position, visited, affected)
					if consumed > 0:
						cursor += consumed - 1
						continue
					if pulse.hit(skill, source, unit, dmg_val, element_override):
						affected.append(unit)
					continue
				if (_area_span and _spell_prefix and cursor >= next_attempt and candidates.size() - cursor >= 2
						and unit == candidate and unit is Enemy and unit.runtime.vitals != null and skill.get_script() == Skill):
					var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
					if Pressure.CpuDetail.damage: Pressure.CpuDetail.push("spell_prefix")
					var span := _commit_spell_prefix(pulse, skill, source, candidates, cursor - 1,
						true, target_position, affect_range, visited, dmg_val, element_override)
					if Pressure.CpuDetail.damage: Pressure.CpuDetail.pop()
					Pressure.end("damage_resolution", started)
					next_attempt = cursor + span + (1 if span > 0 else 6)
					if span > 0:
						for i in range(cursor - 1, cursor - 1 + span):
							affected.append(candidates[i])
						cursor += span - 1
						continue
				if pulse.hit(skill, source, unit, dmg_val, element_override):
					affected.append(unit)
				continue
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
	if Pressure.enabled:
		Pressure.count_work(&"skill_area_survivors", affected.size())
		Pressure.peak("skill_area_survivors_per_query", affected.size())
	return affected


func reset_session() -> void:
	_idle_splash = null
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
