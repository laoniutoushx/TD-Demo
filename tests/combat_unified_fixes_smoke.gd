extends SceneTree

const CombatTypesScript := preload("res://System/combat/combat_types.gd")
const AttributeModifierDefScript := preload("res://System/combat/attribute_modifier_def.gd")
const BuffDefinitionScript := preload("res://System/combat/buff_definition.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var main_scene := (load("res://Main.tscn") as PackedScene).instantiate()
	root.add_child(main_scene)
	await create_timer(0.5).timeout

	var sys_util := root.get_node(^"SystemUtil")
	var sig_bus := root.get_node(^"SignalBus")
	var buff_sys: Node = sys_util.get(&"buff_system")
	var item_sys: Node = sys_util.get(&"item_system")
	assert(buff_sys != null and item_sys != null, "Autoload systems must be available")
	var attr_svc: AttributeService = buff_sys.get(&"attribute_service") as AttributeService
	var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService

	var BaseUnitCls = load("res://Scripts/base/BaseUnit.gd")
	var BuffCls = load("res://System/buff_system/domain/Buff.gd")
	var BuffResCls = load("res://System/buff_system/domain/buff_resource.gd")
	var ItemCls = load("res://System/item_system/domain/Item.gd")
	var SkillCls = load("res://System/skill_system/domain/Skill.gd")

	# 1. Legacy Buff + recalculate_all() must not overwrite or invert attack_value
	var unit = BaseUnitCls.new()
	unit.base_attack_value = 100.0
	unit.attack_value = 100.0
	unit.base_max_health = 100.0
	unit.max_health = 100.0
	unit.health = 30.0
	unit.base_max_mana = 100.0
	unit.max_mana = 100.0
	unit.mana = 20.0
	unit.base_move_speed = 10.0
	unit.move_speed = 10.0
	root.add_child(unit)
	unit.health = 30.0
	unit.mana = 20.0

	var legacy_atk = BuffCls.new()
	legacy_atk.code = "legacy_atk_50"
	legacy_atk.prop = "attack_value"
	legacy_atk.value = 50.0
	legacy_atk.value_unit = BuffResCls.VALUE_UNIT.PERCENT
	legacy_atk.value_dir = BuffResCls.VALUE_DIR.POSITIVE
	legacy_atk.cooldown = -1.0
	var ref_obj := Node.new()
	root.add_child(ref_obj)

	buff_sys.call(&"apply", legacy_atk, ref_obj, unit)
	assert(is_equal_approx(unit.attack_value, 150.0), "Legacy attack_value buff must scale to 150.0 (got %s)" % unit.attack_value)

	# Buff.refresh() on AttributeService-managed attribute must replace lease, not double-add
	legacy_atk.refresh()
	assert(is_equal_approx(unit.attack_value, 150.0), "Buff.refresh() must keep 150.0 via AttributeService (got %s)" % unit.attack_value)

	# 2. recalculate_all() must keep 150.0 attack_value AND must NOT refill health/mana!
	attr_svc.recalculate_all(unit)
	assert(is_equal_approx(unit.attack_value, 150.0), "recalculate_all must keep 150.0 (got %s)" % unit.attack_value)
	assert(is_equal_approx(unit.health, 30.0), "recalculate_all must NOT refill health (got %s)" % unit.health)
	assert(is_equal_approx(unit.mana, 20.0), "recalculate_all must NOT refill mana (got %s)" % unit.mana)

	buff_sys.call(&"remove", legacy_atk, unit)
	legacy_atk.free()
	assert(is_equal_approx(unit.attack_value, 100.0), "Removing legacy buff must restore 100.0, not 50.0 (got %s)" % unit.attack_value)

	# Also verify max_health shrink clamps health without refilling
	unit.max_health = 20.0
	assert(is_equal_approx(unit.health, 20.0), "Shrinking max_health must clamp health to 20.0")
	unit.max_health = 100.0
	assert(is_equal_approx(unit.health, 20.0), "Expanding max_health must NOT refill health (got %s)" % unit.health)

	# 3. STRONGEST_MAGNITUDE snapshot switches to winning buff and falls back cleanly
	var s20 := _make_slow_def(&"slow20", &"move_slow", 0.8)
	var s40 := _make_slow_def(&"slow40", &"move_slow", 0.6)
	var src1 := Node.new()
	var src2 := Node.new()
	root.add_child(src1)
	root.add_child(src2)
	var l20 := buff_svc.acquire(s20, src1, unit)
	assert(buff_svc.get_group_snapshot(unit, &"move_slow")["buff_id"] == &"slow20", "Initial winner must be slow20")
	var l40 := buff_svc.acquire(s40, src2, unit)
	assert(is_equal_approx(unit.move_speed, 6.0), "Stronger 40% slow must apply -> 6.0")
	assert(buff_svc.get_group_snapshot(unit, &"move_slow")["buff_id"] == &"slow40", "Snapshot must switch to winning slow40")
	buff_svc.release(l40)
	assert(is_equal_approx(unit.move_speed, 8.0), "Fallback to 20% slow -> 8.0")
	assert(buff_svc.get_group_snapshot(unit, &"move_slow")["buff_id"] == &"slow20", "Snapshot must fall back to slow20")
	buff_svc.release(l20)

	# 4. Domain-layer item removal emits SignalBus.unit_item_removed directly
	var removed_events := []
	var rm_cb := func(u, it): removed_events.append([u, it])
	sig_bus.connect(&"unit_item_removed", rm_cb)
	var item = ItemCls.new()
	item.code = "test_sword"
	item.unit = unit
	unit.item_map[item.code] = item
	unit.add_child(item)
	item_sys.call(&"remove_item_from_inventory", item)
	sig_bus.disconnect(&"unit_item_removed", rm_cb)
	assert(removed_events.size() == 1 and removed_events[0][0] == unit and removed_events[0][1] == item, "ItemSystem.remove_item_from_inventory must emit unit_item_removed")

	# 5. Repeated skill slot bind/unbind does not accumulate signal connections (unparented Skill to avoid unrelated _ready UI hooks)
	var sk = SkillCls.new()
	sk.unit = unit
	sk.title = "Test"
	sk.desc = "Desc"
	var slot_scene: PackedScene = load("res://Components/action_bar/base_slot.tscn")
	if slot_scene != null:
		for _i in 3:
			var slot = slot_scene.instantiate()
			root.add_child(slot)
			slot.reference = sk
			sk.skill_disabled.connect(slot._on_skill_disabled)
			sk.skill_level_up.connect(slot._on_skill_level_up)
			assert(sk.skill_level_up.get_connections().size() == 1, "Only 1 connection while slot is alive")
			slot.queue_free()
			await process_frame
		assert(sk.skill_level_up.get_connections().is_empty(), "Connections must be cleaned up on slot exit_tree")
	sk.free()

	# 6. Same-source REFRESH with updated modifiers (e.g. rage_power level-up while active)
	var rage_mod1 := AttributeModifierDefScript.new()
	rage_mod1.attribute = &"attack_value"
	rage_mod1.op = CombatTypesScript.ModOp.PERCENT_ADD
	rage_mod1.value = 0.5
	var rage_def1 := BuffDefinitionScript.new()
	rage_def1.buff_id = &"rage_power"
	rage_def1.group_id = &"rage_power"
	rage_def1.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	rage_def1.duration = 5.0
	rage_def1.stacking = CombatTypesScript.StackingPolicy.REFRESH
	rage_def1.modifiers = [rage_mod1]
	buff_svc.acquire(rage_def1, unit, unit)
	assert(is_equal_approx(unit.attack_value, 150.0), "RagePower lv1 must set attack_value to 150.0 (got %s)" % unit.attack_value)
	buff_svc.advance(2.0)
	var rage_mod2 := AttributeModifierDefScript.new()
	rage_mod2.attribute = &"attack_value"
	rage_mod2.op = CombatTypesScript.ModOp.PERCENT_ADD
	rage_mod2.value = 1.0
	var rage_def2 := BuffDefinitionScript.new()
	rage_def2.buff_id = &"rage_power"
	rage_def2.group_id = &"rage_power"
	rage_def2.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	rage_def2.duration = 5.0
	rage_def2.stacking = CombatTypesScript.StackingPolicy.REFRESH
	rage_def2.modifiers = [rage_mod2]
	buff_svc.acquire(rage_def2, unit, unit)
	assert(is_equal_approx(unit.attack_value, 200.0), "RagePower lv2 recast while active must update attack_value to 200.0 (got %s)" % unit.attack_value)
	var rage_snap := buff_svc.get_group_snapshot(unit, &"rage_power")
	assert(is_equal_approx(float(rage_snap.get("remaining", 0.0)), 5.0), "RagePower recast must refresh remaining to 5.0 (got %s)" % rage_snap.get("remaining", 0.0))
	buff_svc.advance(5.1)
	assert(is_equal_approx(unit.attack_value, 100.0), "RagePower expiry must restore attack_value to 100.0 (got %s)" % unit.attack_value)

	# 7. Same-source REFRESH with changed controls must not flicker unchanged locks
	var ctrl_svc: ControlService = buff_svc.control_service
	var ctrl_events: Array[Array] = []
	var ctrl_cb := func(t: Object, cap: StringName, allowed: bool) -> void:
		if t == unit:
			ctrl_events.append([cap, allowed])
	ctrl_svc.control_changed.connect(ctrl_cb)

	var ctrl_def1 := BuffDefinitionScript.new()
	ctrl_def1.buff_id = &"ctrl_refresh"
	ctrl_def1.group_id = &"ctrl_refresh"
	ctrl_def1.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	ctrl_def1.duration = 4.0
	ctrl_def1.stacking = CombatTypesScript.StackingPolicy.REFRESH
	ctrl_def1.controls.assign([&"move", &"attack"])
	buff_svc.acquire(ctrl_def1, src1, unit)
	assert(ctrl_events == [[&"move", false], [&"attack", false]], "Initial acquire must lock move & attack")
	ctrl_events.clear()

	var ctrl_def2 := BuffDefinitionScript.new()
	ctrl_def2.buff_id = &"ctrl_refresh"
	ctrl_def2.group_id = &"ctrl_refresh"
	ctrl_def2.lifetime_mode = CombatTypesScript.LifetimeMode.TIMED
	ctrl_def2.duration = 4.0
	ctrl_def2.stacking = CombatTypesScript.StackingPolicy.REFRESH
	ctrl_def2.controls.assign([&"move", &"cast"])
	buff_svc.acquire(ctrl_def2, src1, unit)
	assert(ctrl_events == [[&"cast", false], [&"attack", true]], "Refresh must lock cast and unlock attack without flickering move (got %s)" % [ctrl_events])
	assert(not ctrl_svc.is_allowed(unit, &"move") and not ctrl_svc.is_allowed(unit, &"cast") and ctrl_svc.is_allowed(unit, &"attack"))
	ctrl_svc.control_changed.disconnect(ctrl_cb)

	buff_svc.clear_all()
	src1.queue_free()
	src2.queue_free()
	ref_obj.queue_free()
	unit.queue_free()
	main_scene.queue_free()
	await process_frame
	print("UNIFIED_FIXES_OK")
	quit(0)


func _make_slow_def(bid: StringName, gid: StringName, mult: float) -> BuffDefinition:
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
