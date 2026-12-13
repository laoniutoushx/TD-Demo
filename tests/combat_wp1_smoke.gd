extends SceneTree

const CombatTypesScript := preload("res://System/combat/combat_types.gd")
const AttributeModifierDefScript := preload("res://System/combat/attribute_modifier_def.gd")
const BuffDefinitionScript := preload("res://System/combat/buff_definition.gd")
const AttributeServiceScript := preload("res://System/combat/attribute_service.gd")
const ControlServiceScript := preload("res://System/combat/control_service.gd")
const BuffServiceScript := preload("res://System/combat/buff_service.gd")

class MockUnit extends RefCounted:
	signal logical_death(unit)
	var base_move_speed: float = 10.0
	var move_speed: float = 10.0
	var base_attack_value: float = 100.0
	var attack_value: float = 100.0
	var immune_tags: Array[StringName] = []
	var alive: bool = true
	var control_events: Array = []

	func is_alive() -> bool:
		return alive

	func _on_control_state_changed(cap: StringName, allowed: bool) -> void:
		control_events.append({"cap": cap, "allowed": allowed})

	func die() -> void:
		alive = false
		logical_death.emit(self)


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	var attr_svc := AttributeServiceScript.new()
	var ctrl_svc := ControlServiceScript.new()
	var buff_svc := BuffServiceScript.new(attr_svc, ctrl_svc)
	if "--flat-unit-control" in OS.get_cmdline_user_args():
		var probe := MockUnit.new()
		ctrl_svc.register_unit_target(probe, func(_cap: StringName, _allowed: bool) -> void: pass, probe._on_control_state_changed)
		var first := ctrl_svc.acquire(probe, &"CanMove")
		var stale := CombatTypesScript.Lease.create(first.id, first.generation, &"control")
		ctrl_svc.release(first)
		var current := ctrl_svc.acquire(probe, &"CanMove")
		assert(current.id == stale.id and current.generation != stale.generation)
		ctrl_svc.release(stale)
		assert(not ctrl_svc.is_allowed(probe, &"CanMove"), "A stale handle must not release a reused slot")
		var custom := ctrl_svc.acquire(probe, &"CustomControl")
		ctrl_svc.clear_target(probe.get_instance_id())
		assert(ctrl_svc.is_allowed(probe, &"CanMove") and ctrl_svc.is_allowed(probe, &"CustomControl"))
		ctrl_svc.release(current)
		ctrl_svc.release(custom)

	# 1. StrongestMagnitude slow (20% non-stacking, stronger 40% overrides, then falls back to 20%)
	var unit := MockUnit.new()
	ctrl_svc.register_unit_target(unit, func(_cap: StringName, _allowed: bool) -> void: pass, unit._on_control_state_changed)
	var slow20 := _make_slow_def(&"slow20", &"move_slow", 0.8)
	var slow40 := _make_slow_def(&"slow40", &"move_slow", 0.6)
	var src1 := RefCounted.new()
	var src2 := RefCounted.new()

	var l1 := buff_svc.acquire(slow20, src1, unit)
	assert(l1.is_valid(), "l1 should be valid")
	assert(is_equal_approx(unit.move_speed, 8.0), "20% slow -> 8.0")

	var l1_dup := buff_svc.acquire(slow20, src1, unit)
	assert(l1_dup.id == l1.id, "idempotent acquire for same source")
	assert(is_equal_approx(unit.move_speed, 8.0), "still 8.0")

	var l2 := buff_svc.acquire(slow40, src2, unit)
	assert(is_equal_approx(unit.move_speed, 6.0), "StrongestMagnitude 40% slow -> 6.0")

	buff_svc.release(l2)
	assert(is_equal_approx(unit.move_speed, 8.0), "after 40% leaves, falls back to 20% -> 8.0")
	buff_svc.release(l1)
	assert(is_equal_approx(unit.move_speed, 10.0), "all slows removed -> 10.0")

	# 2. StrongestMagnitude haste (MULTIPLY > 1.0 picks max)
	var haste20 := _make_slow_def(&"haste20", &"move_haste", 1.2)
	var haste50 := _make_slow_def(&"haste50", &"move_haste", 1.5)
	var lh1 := buff_svc.acquire(haste20, src1, unit)
	var lh2 := buff_svc.acquire(haste50, src2, unit)
	assert(is_equal_approx(unit.move_speed, 15.0), "StrongestMagnitude haste picks 1.5 -> 15.0")
	buff_svc.release(lh2)
	assert(is_equal_approx(unit.move_speed, 12.0), "falls back to 1.2 -> 12.0")
	buff_svc.release(lh1)
	assert(is_equal_approx(unit.move_speed, 10.0), "haste removed -> 10.0")

	# 3. LongestRemaining union + ControlService
	var stun_def := BuffDefinitionScript.new()
	stun_def.buff_id = &"stun"
	stun_def.group_id = &"stun"
	stun_def.controls = [&"CanMove", &"CanAttack", &"CanCast"]
	stun_def.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	stun_def.duration = 2.0
	stun_def.stacking = CombatTypesScript.StackingPolicy.LONGEST_REMAINING
	stun_def.tags = [&"control"]

	var ls1 := buff_svc.acquire(stun_def, src1, unit)
	assert(not ctrl_svc.is_allowed(unit, &"CanMove"), "stun disables CanMove")
	buff_svc.advance(1.5)
	var stun_def_short := stun_def.duplicate()
	stun_def_short.duration = 1.0
	var ls2 := buff_svc.acquire(stun_def_short, src2, unit)
	buff_svc.advance(0.6) # ls1 expired (2.0), ls2 still has 0.4 remaining
	assert(not ctrl_svc.is_allowed(unit, &"CanMove"), "union still active via ls2")
	buff_svc.advance(0.5) # ls2 expired
	assert(ctrl_svc.is_allowed(unit, &"CanMove"), "both expired -> CanMove restored")
	buff_svc.release(ls1)
	buff_svc.release(ls2)
	if "--compact-stuns" in OS.get_cmdline_user_args():
		var compact := stun_def.duplicate() as BuffDefinitionScript
		compact.controls = [&"CanMove"]
		var prepared := buff_svc.prepare_source(src1)
		var first := buff_svc.acquire(compact, src1, unit, {}, prepared)
		assert(buff_svc._leases[first.id].has("stun_slot"))
		var second := buff_svc.acquire(compact, src2, unit)
		unit.control_events.clear()
		buff_svc.release(first)
		assert(unit.control_events.is_empty() and not ctrl_svc.is_allowed(unit, &"CanMove"))
		buff_svc.release(second)
		assert(ctrl_svc.is_allowed(unit, &"CanMove"))
		var recycled := buff_svc.acquire(compact, src1, unit, {}, prepared)
		assert(buff_svc._stun_controls.ids.size() == 1)
		var old_id: int = buff_svc._stun_controls.ids[0]
		var old_gen: int = buff_svc._stun_controls.generations[0]
		buff_svc.advance(2.1)
		assert(ctrl_svc.is_allowed(unit, &"CanMove"))
		var current := buff_svc.acquire(compact, src1, unit, {}, prepared)
		ctrl_svc.release_movement(old_id, old_gen)
		assert(not ctrl_svc.is_allowed(unit, &"CanMove"))
		buff_svc.release(current)
		assert(ctrl_svc.is_allowed(unit, &"CanMove"))
		buff_svc.release(recycled)

	# 4. Immunity rejection
	var boss := MockUnit.new()
	boss.immune_tags = [&"control"]
	var lboss := buff_svc.acquire(stun_def, src1, boss)
	assert(not lboss.is_valid(), "immune target must reject control buff")
	assert(ctrl_svc.is_allowed(boss, &"CanMove"), "immune target remains allowed")

	# 5. Periodic tick + REFRESH does not reset period phase
	var dot_def := BuffDefinitionScript.new()
	dot_def.buff_id = &"burn"
	dot_def.group_id = &"burn"
	dot_def.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	dot_def.duration = 2.0
	dot_def.period = 1.0
	dot_def.periodic_effects = [Resource.new()]
	dot_def.stacking = CombatTypesScript.StackingPolicy.REFRESH
	var ticks := [0]
	buff_svc.periodic_triggered.connect(func(_t, _d, _c): ticks[0] += 1)
	var ld1 := buff_svc.acquire(dot_def, src1, unit)
	buff_svc.advance(0.8)
	var ld2 := buff_svc.acquire(dot_def, src2, unit) # refresh duration, should NOT reset 0.8s period accum
	buff_svc.advance(0.3) # 0.8 + 0.3 = 1.1 >= 1.0 -> 1 tick
	assert(ticks[0] == 1, "refresh must not reset period phase (expected 1 tick, got %d)" % ticks[0])
	buff_svc.release(ld1)
	buff_svc.release(ld2)

	# 5b. STACK allows same-source stacking up to max_stacks without exceeding cap
	var stack_def := _make_slow_def(&"stack_slow", &"stack_group", 0.8)
	stack_def.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	stack_def.duration = 2.0
	stack_def.stacking = CombatTypesScript.StackingPolicy.STACK
	stack_def.max_stacks = 2
	var stk1 := buff_svc.acquire(stack_def, src1, unit)
	assert(stk1.is_valid() and is_equal_approx(unit.move_speed, 8.0), "1 stack -> 8.0")
	var stk2 := buff_svc.acquire(stack_def, src1, unit)
	assert(stk2.is_valid() and is_equal_approx(unit.move_speed, 6.4), "2 stacks from same source -> 6.4")
	var stk3 := buff_svc.acquire(stack_def, src1, unit)
	assert(not stk3.is_valid() and is_equal_approx(unit.move_speed, 6.4), "3rd stack capped at max_stacks=2 -> 6.4")
	buff_svc.release(stk1)
	buff_svc.release(stk2)
	assert(is_equal_approx(unit.move_speed, 10.0), "releasing stacks restores 10.0")

	# 5c. LONGEST_REMAINING with multiple sources does NOT double-stack attributes and keeps longest remaining
	var long_def := _make_slow_def(&"long_slow", &"long_group", 0.5)
	long_def.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	long_def.duration = 2.0
	long_def.stacking = CombatTypesScript.StackingPolicy.LONGEST_REMAINING
	var ll1 := buff_svc.acquire(long_def, src1, unit)
	buff_svc.advance(1.5) # 0.5s remaining on ll1
	long_def.duration = 1.0 # shorter than 2.0, but longer than 0.5s remaining
	var ll2 := buff_svc.acquire(long_def, src2, unit)
	assert(is_equal_approx(unit.move_speed, 5.0), "LONGEST_REMAINING must not double-stack across sources (got %s)" % unit.move_speed)
	buff_svc.advance(0.6) # ll1 (0.5s) would have expired, but longest remaining was updated to 1.0s
	assert(is_equal_approx(unit.move_speed, 5.0), "LONGEST_REMAINING keeps slow active for longest duration (got %s)" % unit.move_speed)
	buff_svc.advance(0.5) # total 1.1s >= 1.0s -> expired
	assert(is_equal_approx(unit.move_speed, 10.0), "LONGEST_REMAINING restores 10.0 after expiry (got %s)" % unit.move_speed)
	buff_svc.release(ll1)
	buff_svc.release(ll2)

	var promotion_def := _make_slow_def(&"promoted", &"promotion_group", 0.5)
	promotion_def.stacking = CombatTypesScript.StackingPolicy.REFRESH
	promotion_def.controls.append(&"CanMove")
	var primary := buff_svc.acquire(promotion_def, src1, unit)
	var alias := buff_svc.acquire(promotion_def, src2, unit)
	unit.control_events.clear()
	buff_svc.release(primary)
	assert(unit.control_events.is_empty(), "Promotion must retain the existing movement lock")
	assert(is_equal_approx(unit.move_speed, 5.0))
	buff_svc.release(alias)
	assert(is_equal_approx(unit.move_speed, 10.0))

	# 5d. BuffService snapshots + AttributeService multi-attribute & attribute_changed signal
	var attr_events := []
	attr_svc.attribute_changed.connect(func(t: Object, a: StringName, eff: float, _base: float):
		if t == unit:
			attr_events.append([a, eff])
	)
	var atk_mod := AttributeModifierDefScript.new()
	atk_mod.attribute = &"attack_value"
	atk_mod.op = CombatTypesScript.ModOp.PERCENT_ADD
	atk_mod.value = 0.5
	var atk_def := BuffDefinitionScript.new()
	atk_def.buff_id = &"rage_test"
	atk_def.group_id = &"rage_group"
	atk_def.title = "狂暴"
	atk_def.desc = "攻击力提高 50%"
	atk_def.icon_path = "rage"
	atk_def.modifiers = [atk_mod]
	atk_def.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	atk_def.duration = 2.0
	atk_def.stacking = CombatTypesScript.StackingPolicy.REFRESH
	unit.set(&"base_attack_value", 100.0)
	unit.set(&"attack_value", 100.0)
	var updated_count := [0]
	buff_svc.buff_updated.connect(func(_t, _bid, _gk): updated_count[0] += 1)
	var l_atk := buff_svc.acquire(atk_def, src1, unit)
	assert(is_equal_approx(float(unit.get(&"attack_value")), 150.0), "attack_value buff must scale to 150.0")
	var snaps := buff_svc.get_active_buff_snapshots(unit)
	assert(snaps.size() == 1 and snaps[0]["title"] == "狂暴" and snaps[0]["icon_path"] == "rage" and snaps[0]["is_timed"], "snapshot must expose metadata")
	buff_svc.advance(1.0)
	buff_svc.acquire(atk_def, src1, unit) # same-source refresh emits buff_updated
	assert(updated_count[0] >= 1, "same-source refresh must emit buff_updated")
	var snap_after := buff_svc.get_group_snapshot(unit, &"rage_group")
	assert(is_equal_approx(float(snap_after["remaining"]), 2.0), "refreshed snapshot remaining must reset to 2.0")
	assert(not attr_events.is_empty(), "AttributeService must emit attribute_changed")
	buff_svc.release(l_atk)
	assert(is_equal_approx(float(unit.get(&"attack_value")), 100.0), "releasing attack buff restores 100.0")

	# 6. Death clears all leases
	var l_slow := buff_svc.acquire(slow20, src1, unit)
	assert(l_slow.is_valid())
	unit.die()
	assert(not buff_svc.has_active_group(unit, &"move_slow"), "death clears all active buffs")

	assert(_strongest_expiry_trace(false) == _strongest_expiry_trace(true),
		"Indexed expiry must preserve effective attributes, ties and the notification sequence")
	assert(_strongest_expiry_trace(false, true) == _strongest_expiry_trace(true, true),
		"Reentrant insertion must invalidate the index and preserve mixed-operation reduction")
	assert(_strongest_expiry_trace(false, false, true) == _strongest_expiry_trace(true, false, true),
		"Shared presentation proof must preserve every update for a homogeneous group")
	print("COMBAT_WP1_OK")
	quit(0)


func _strongest_expiry_trace(indexed: bool, insert_mixed_modifier := false, shared_definition := false) -> Array:
	var attrs := AttributeServiceScript.new()
	attrs.use_expiry_strongest_index = indexed
	var service := BuffServiceScript.new(attrs)
	service.use_shared_expiry_display = indexed
	var unit := MockUnit.new()
	var trace: Array = []
	var insert_on_update := [false]
	var inserted: Array = []
	attrs.attribute_changed.connect(func(_unit: Object, _attr: StringName, effective: float, _base: float):
		trace.append(effective)
	)
	var on_update := func(target: Object, _bid: StringName, group: StringName):
		trace.append(service.get_group_display_definition(target, group).buff_id)
		if insert_on_update[0]:
			insert_on_update[0] = false
			inserted.append(attrs.acquire_modifier(unit, &"move_speed", CombatTypesScript.ModOp.FLAT_ADD,
				1.0, &"expiry_tie", CombatTypesScript.StackingPolicy.STRONGEST_MAGNITUDE))
	service.buff_updated.connect(on_update)
	var shared := _make_slow_def(&"expiry_shared", &"expiry_tie", 0.75)
	for i in 38:
		var definition := shared if shared_definition else _make_slow_def(
			StringName("expiry_%d" % i), &"expiry_tie", 0.75 if i % 2 == 0 else 1.25)
		definition.duration = 0.1 if i < 20 else 0.2
		service.acquire(definition, i, unit)
	trace.clear()
	insert_on_update[0] = insert_mixed_modifier
	service.advance(0.12)
	service.advance(0.12)
	for lease in inserted:
		attrs.release(lease)
	trace.append(unit.move_speed)
	service.buff_updated.disconnect(on_update)
	return trace


func _make_slow_def(bid: StringName, gid: StringName, mult: float) -> BuffDefinitionScript:
	var mod := AttributeModifierDefScript.new()
	mod.attribute = &"move_speed"
	mod.op = CombatTypesScript.ModOp.MULTIPLY
	mod.value = mult
	var def := BuffDefinitionScript.new()
	def.buff_id = bid
	def.group_id = gid
	def.modifiers = [mod]
	def.lifetime_mode = CombatTypesScript.LifetimeMode.WHILE_SOURCE_PRESENT
	def.stacking = CombatTypesScript.StackingPolicy.STRONGEST_MAGNITUDE
	return def
