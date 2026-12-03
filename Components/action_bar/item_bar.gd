class_name ItemBarComponent extends ActionBar.BaseBarComponent


var cur_active_slot: BaseSlot	


func _ready() -> void:
	super._ready()
	if not SignalBus.unit_item_added.is_connected(_on_unit_item_added):
		SignalBus.unit_item_added.connect(_on_unit_item_added)
	if not SignalBus.unit_item_removed.is_connected(_on_unit_item_removed):
		SignalBus.unit_item_removed.connect(_on_unit_item_removed)
	if not SignalBus.unit_item_slots_changed.is_connected(_on_unit_item_slots_changed):
		SignalBus.unit_item_slots_changed.connect(_on_unit_item_slots_changed)


func _on_unit_item_slots_changed(unit: BaseUnit) -> void:
	if not is_instance_valid(_action_bar) or not is_instance_valid(_action_bar.active_unit) or unit != _action_bar.active_unit:
		return
	for slot in _slots:
		if is_instance_valid(slot) and _action_bar.has_method(&"deregister_active"):
			_action_bar.deregister_active(slot.active_callback)
	for child in _item_bar.get_children():
		child.queue_free()
	_slots.clear()
	_slot_num = 0
	_slot_fill_num = 0
	setup_for_unit({unit.get_instance_id(): unit})


func _on_unit_item_added(unit: BaseUnit, item: Item) -> void:
	if is_instance_valid(_action_bar.active_unit) and unit == _action_bar.active_unit and is_instance_valid(item):
		pick_up(item)


func _on_unit_item_removed(unit: BaseUnit, item: Item) -> void:
	if is_instance_valid(_action_bar.active_unit) and unit == _action_bar.active_unit and is_instance_valid(item) and is_instance_valid(item.slot):
		drop_item(item.slot)



# 装配 skill 时，需要检查 skill 状态，当 skill 处于 release 状态时，需要处理 progress_bar  等信息
func setup_for_unit(unit_map: Dictionary):
	var unit: BaseUnit = unit_map.values()[0]
	var unlocked := 3
	var max_slots := 3
	if is_instance_valid(unit) and unit.get(&"runtime") != null:
		unlocked = unit.runtime.get_unlocked_item_slots()
		max_slots = unit.runtime.get_max_item_slots()
	var item_map: Dictionary = unit.item_map
	if item_map != null and item_map.keys().size() > 0:
		for code in item_map.keys():
			if _slot_num < 3:	# 0,1,2 三个槽位
				var item: Item = item_map[code]
				var _slot = _create_item_slot(item)
				item.slot = _slot
				_bind_mapping_key(_slot, _slot_num)

	# 如果 _slot_num < 3 ，剩余槽位创建 item_slot_empty 占位槽，区分已解锁 / 未解锁 / 无槽位
	while _slot_num < 3:
		var slot_idx: int = int(_slot_num)
		var _slot = super.add_element(UUID.v4(), _item_bar, func(a1, a2): pass, _action_bar.item_slot_empty)
		if is_instance_valid(_slot):
			if slot_idx < unlocked:
				_slot.modulate = Color(1, 1, 1, 1)
				_slot.tooltip_text = "空装备槽"
			elif slot_idx < max_slots:
				_slot.modulate = Color(0.55, 0.55, 0.62, 0.78)
				_slot.tooltip_text = "未解锁装备槽（升星或赐福解锁）"
				if _slot.get(&"short_cut") is Label:
					(_slot.get(&"short_cut") as Label).text = "锁"
			else:
				_slot.modulate = Color(0.32, 0.32, 0.36, 0.45)
				_slot.tooltip_text = "该单位无此装备槽"
				if _slot.get(&"short_cut") is Label:
					(_slot.get(&"short_cut") as Label).text = "—"
		_slot_num += 1




func _create_item_slot(item: Item) -> BaseSlot:	
	var slot_instance: BaseSlot = super.add_element(item.id, _item_bar, func(a1, a2): pass, _action_bar.item_slot)
	
	slot_instance.custome_init(
		item,
		item.icon_path,
		BaseSlot.SLOT_TYPE.ITEM, 
		item.unit.player_group == SOS.main.player_controller.get_player_group_idx()
	)
	# click signal listener
	slot_instance.slot_clicked.connect(_on_slot_clicked)


	# slot_state = SLOT_STATE.IN_ACTIVE

	# skill init
	slot_instance.timer = item.cool_down_timer
	slot_instance.progress_bar.max_value = item.cooldown

	# # if skill status = Cool_Down
	# if skill.current_state == skill.SKILL_STATE.Cool_Down:
	# 	slot_instance.progress_bar.value = skill.cool_down_timer.time_left
	# 	slot_instance.progress_bar.visible = true
	# 	slot_instance.set_process(true)

	_slot_num += 1
	if slot_instance.reference:
		_slot_fill_num += 1	

	return slot_instance

	


# 绑定快捷键
# 按键主动绑定到显示的 slot 上（每次切换 action bar 时动态绑定）
func _bind_mapping_key(slot: BaseSlot, idx: int):
	if slot.short_cut == null:
		return

	var short_cut_text = ""
	if idx == 1:
		short_cut_text = "1"
	elif idx == 2:
		short_cut_text = "2"
	elif idx == 3:
		short_cut_text = "3"
	elif idx == 4:
		short_cut_text = "4"
	elif idx == 5:
		short_cut_text = "5"	

	slot.mapping_key = short_cut_text
	slot.short_cut.text = short_cut_text


# func add_element(ele: Variant):
# 	ele = (ele as Item)
# 	if not _item_bar.has_node(ele.id):
# 		var _s: BaseSlot = _create_item_slot(ele)
# 		_action_bar.register_active(_s.active_callback)
# 		_item_bar.add_child(_s)
# 	else:
# 		printerr("ERROR: item slot already exists for %s" % ele.id)
# 		return
	
# 	# cur_active_slot = _s
# 	print("slot added %s" % ele.id)



func pick_up(item: Item) -> void:
	if item == null:
		printerr("ERROR: item is null")
		return

	if _slot_fill_num >= 3:
		printerr("ERROR: item bar is full, cannot add more items")
		return
	
	# 取出一个槽，放入元素
	for slot in _slots:
		if slot.reference == null :  # 找到一个空槽位
		# if slot and slot.reference == null :  # 找到一个空槽位
			# 找到一个空槽位
			slot.custome_init(
						item,
						item.icon_path,
						BaseSlot.SLOT_TYPE.ITEM, 
						true
					)
			item.slot = slot
			_slot_fill_num += 1
			break


func drop_item(slot: BaseSlot) -> void:
	if slot == null:
		printerr("ERROR: item is null")
		return
	
	# 删除掉 item slot
	slot.custome_init(
		null,
		"",
		BaseSlot.SLOT_TYPE.ITEM, 
		false
	)

	slot.reference = null

	# 清除当前激活槽位
	if cur_active_slot == slot:
		cur_active_slot = null

	_slot_fill_num -= 1

	
func remove_element(ele: Variant):
	ele = (ele as Item)
	if _item_bar.has_node(ele.id):
		var _s: BaseSlot = _item_bar.get_node(ele.id)
		_action_bar.deregister_active(_s.active_callback)
		_s.queue_free()
		_slot_num -= 1
		# 不是空槽位
		if _s.reference:
			_slot_fill_num -= 1		
		
		
func clear():
	_slots = []
	for child in _item_bar.get_children():
		if child is BaseSlot:
			_action_bar.deregister_active(child.active_callback)

		child.queue_free()
	_slot_num = 0
	_slot_fill_num = 0


func _on_slot_clicked(slot: BaseSlot):
	if slot != null and slot.reference is Item:
		var it := slot.reference as Item
		if is_instance_valid(it.unit) and it.unit.player_group != 0:
			return
	cur_active_slot = slot
	CommonUtil.debug_log(["slot cliecked %s" % "hahaha"])
	# skill indicator show
	# var skill: Skill = (slot.reference as Skill)


	# if CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.TARGETED, skill.release_type):
	# 	if CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):
	# 		skill.change_state(Skill.SKILL_STATE.Building_Indicate)
	# 	else:
	# 		skill.change_state(Skill.SKILL_STATE.Targeted_Indicate)

	# if CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.CIRCLE_RANGE, skill.release_type):
	# 	skill.change_state(Skill.SKILL_STATE.Circle_Range_Indicate)


	
	
