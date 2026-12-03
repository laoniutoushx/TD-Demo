class_name UnitSlotIndicator extends BaseSlotIndicator


@onready var title: Label = %Title
@onready var level: Label = %Level

@onready var mana: Label = %Mana
@onready var health: Label = %Health
@onready var money_cost: Label = %MoneyCost
@onready var wood_cost: Label = %WoodCost

@onready var desc: RichTextLabel = %Desc

@onready var element_phase: Label = %ElementPhase
@onready var damage: Label = %Damage
@onready var attack_range: Label = %AttackRange
@onready var target_type: Label = %TargetType
@onready var attack_num: Label = %AttackNum


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	super._ready()
	_detail_timer = Timer.new()
	_detail_timer.wait_time = 0.15
	add_child(_detail_timer)
	_detail_timer.timeout.connect(_refresh_visible_details)
	visibility_changed.connect(_sync_detail_timer)
	if SystemUtil.buff_system != null and SystemUtil.buff_system.attribute_service != null:
		if not SystemUtil.buff_system.attribute_service.attribute_changed.is_connected(_on_attribute_changed):
			SystemUtil.buff_system.attribute_service.attribute_changed.connect(_on_attribute_changed)


func _on_attribute_changed(target: Object, _attribute: StringName, _effective: float, _base_val: float) -> void:
	if not visible or not is_instance_valid(cur_slot):
		return
	if cur_slot.reference == target:
		refresh_slot_indicator_info(cur_slot)


func refresh_slot_indicator_info(_slot: BaseSlot) -> void:
	if not _slot.reference:
		return 

	if _slot.reference is BaseUnit:
		_slot_info(_slot)


# 依据 base_slot 显示对应提示信息（数据驱动）
func _slot_info(_slot: BaseSlot) -> void:
	var unit = _slot.reference as BaseUnit
	var level_comp: LevelComp = CommonUtil.get_component_by_name(unit, "LevelComp")
	var rt: Variant = unit.get(&"runtime")
	var star := int(rt.get(&"star_level")) if rt != null and rt.get(&"star_level") != null else 1

	# Meta
	if unit.title:
		title.text = "%s (%d★)" % [str(unit.title), star]
		title.visible = true
	else:
		title.visible = false

	if level_comp:
		level.text = "Lv.%s" % [str(level_comp.level)]
		level.visible = true
	else:
		level.visible = false

	var desc_lines: Array[String] = []
	if unit.desc and not str(unit.desc).strip_edges().is_empty():
		desc_lines.append(str(unit.desc))
	if rt != null:
		desc_lines.append("[color=#A7F3D0]力:%.0f 敏:%.0f 灵:%.0f 骨:%.0f[/color]" % [
			float(rt.get(&"strength")), float(rt.get(&"agility")), float(rt.get(&"spirit")), float(rt.get(&"constitution"))
		])
		var unlocked: int = int(rt.call(&"get_unlocked_item_slots")) if rt.has_method(&"get_unlocked_item_slots") else 3
		var max_slots: int = int(rt.call(&"get_max_item_slots")) if rt.has_method(&"get_max_item_slots") else 3
		desc_lines.append("[color=#FDE68A]装备槽位: %d / %d (上限 %d)[/color]" % [unit.item_map.size(), unlocked, max_slots])
	if not desc_lines.is_empty():
		desc.text = "\n".join(desc_lines)
		desc.visible = true
	else:
		desc.visible = false

	# Cost / Survivability
	if unit.health > -1:
		health.text = "生命：%.0f/%.0f · 护甲：%.0f · 魔抗：%.0f%%" % [
			unit.health, unit.max_health, float(unit.armor_amount), float(unit.magic_resistance) * 100.0
		]
		health.visible = true
	else:
		health.visible = false

	if unit.mana > -1:
		mana.text = "魔法：%.0f/%.0f" % [unit.mana, unit.max_mana]
		mana.visible = true
	else:
		mana.visible = false

	# Functional
	if unit.element_phase:
		var element_phase_str = CommonUtil.bit_set_to_str(unit.element_phase, BaseUnitResource.ELEMENT_PHASE_STR, ' | ')
		element_phase.text = "五行：%s" % str(element_phase_str)
		element_phase.visible = true
	else:
		element_phase.visible = false

	var atk := float(unit.attack_value)
	var atk_bounds: Vector2 = unit.get_attack_damage_bounds() if unit.has_method(&"get_attack_damage_bounds") else Vector2(atk, atk)
	var atk_str := "%.0f-%.0f" % [atk_bounds.x, atk_bounds.y] if (atk_bounds.y - atk_bounds.x) >= 0.5 else "%.0f" % atk
	var aspd := float(unit.attack_speed)
	var dps := atk * float(unit.attack_rate)
	damage.text = "攻击：%s · 间隔：%.2fs · DPS：%.0f" % [atk_str, aspd, dps]
	damage.visible = true

	var crit_c := float(unit.crit_chance) * 100.0 if unit.get(&"crit_chance") != null else 0.0
	var crit_m := float(unit.crit_multiplier) if unit.get(&"crit_multiplier") != null else 1.5
	attack_num.text = "暴击：%.0f%% (×%.1f) · 弹跳：%d" % [crit_c, crit_m, int(unit.bounce_times)]
	attack_num.visible = true

	if unit.attack_range:
		attack_range.text = "射程：%.1fm · 移速：%.0f" % [float(unit.attack_range), float(unit.move_speed)]
		attack_range.visible = true
	else:
		attack_range.visible = false

	# if unit.target_type:
	# 	var target_type_str = CommonUtil.bit_set_to_str(unit.target_type, SkillMetaResource.SKILL_TARGET_TYPE_CHN)
	# 	target_type.text = "目标类型： %s" % str(target_type_str)
	#   target_type.visible = true
	# else:
	# 	target_type.visible = false


var _detail_timer: Timer
func _refresh_visible_details() -> void:
	if visible and is_instance_valid(cur_slot):
		refresh_slot_indicator_info(cur_slot)
func _sync_detail_timer() -> void:
	if visible:
		_detail_timer.start()
	else:
		_detail_timer.stop()
