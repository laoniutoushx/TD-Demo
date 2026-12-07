class_name SkillBarComponent extends ActionBar.BaseBarComponent


var cur_active_slot: BaseSlot	

# 装配 skill 时，需要检查 skill 状态，当 skill 处于 release 状态时，需要处理 progress_bar  等信息
const PAGE_SIZE := 8
var _page := 0
var _paged_unit: BaseUnit
var _pager: HBoxContainer
var _skills: Array[Skill] = []
const BUILDING_FLAG := SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING


func setup_for_unit(unit_map: Dictionary) -> void:
	var unit: BaseUnit = unit_map.values()[0]
	if _paged_unit != unit:
		_page = 0
	_paged_unit = unit
	_skills.clear()
	for skill: Skill in unit.skill_map.values():
		if unit.get(&"is_illusion") == true and not CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, skill.release_type):
			continue
		_skills.append(skill)
	if unit.has_meta(&"jingwei_roster"):
		_skills.sort_custom(func(a: Skill, b: Skill) -> bool:
			var a_builds := CommonUtil.is_flag_set(BUILDING_FLAG, a.effect_type)
			var b_builds := CommonUtil.is_flag_set(BUILDING_FLAG, b.effect_type)
			return not a_builds if a_builds != b_builds else a.sort < b.sort
		)
	_render_page()


func _render_page() -> void:
	clear()
	var paged := _skills.size() > PAGE_SIZE and is_instance_valid(_paged_unit) and _paged_unit.has_meta(&"jingwei_roster")
	var page_count := ceili(float(_skills.size()) / PAGE_SIZE) if paged else 1
	_page = clampi(_page, 0, page_count - 1)
	var start := _page * PAGE_SIZE
	var end := mini(_skills.size(), start + PAGE_SIZE) if paged else _skills.size()
	for index in range(start, end):
		var skill := _skills[index]
		var slot := _create_skill_slot(skill)
		skill.slot = slot
		_bind_mapping_key(slot, _slot_num)
	if paged:
		if not is_instance_valid(_pager):
			_pager = HBoxContainer.new()
			var pager_area := Control.new()
			pager_area.mouse_filter = Control.MOUSE_FILTER_IGNORE
			_skill_bar.get_parent().add_child(pager_area)
			pager_area.add_child(_pager)
			_pager.position = Vector2(90, -29)
			_pager.add_to_group("blocks_world_input")
			var previous := Button.new()
			previous.text = "‹"
			previous.pressed.connect(func() -> void:
				if preload("res://Scripts/utils/BattleInput.gd").world_idle():
					_change_page(-1)
			)
			_pager.add_child(previous)
			_pager.add_child(Label.new())
			var next := Button.new()
			next.text = "›"
			next.pressed.connect(func() -> void:
				if preload("res://Scripts/utils/BattleInput.gd").world_idle():
					_change_page(1)
			)
			_pager.add_child(next)
		_pager.show()
		(_pager.get_child(0) as Button).disabled = _page == 0
		(_pager.get_child(1) as Label).text = "%d / %d" % [_page + 1, page_count]
		(_pager.get_child(2) as Button).disabled = _page == page_count - 1


func _change_page(step: int) -> void:
	_page += step
	_render_page()


func _create_skill_slot(skill: Skill) -> BaseSlot:	
	var slot_instance: BaseSlot = super.add_element(skill.id, _skill_bar)
	
	slot_instance.custome_init(
		skill,
		skill.icon_path,
		BaseSlot.SLOT_TYPE.SKILL, 

		# 选中单位所属（玩家） 并且 skill 是否禁用 = false
		skill.unit.player_group == SOS.main.player_controller.get_player_group_idx() 
			and skill._is_disabled == false,
		skill.level
	)
	# click signal listener
	slot_instance.slot_clicked.connect(_on_slot_clicked)


	# slot_state = SLOT_STATE.IN_ACTIVE

	# board effect
	if skill.auto_release:
		slot_instance.boarder_effect.visible = true
		slot_instance.boarder_effect.play("default", 1.0, true)


	# skill init
	slot_instance.timer = skill.cool_down_timer
	slot_instance.progress_bar.max_value = skill.cooldown

	# if skill status = Cool_Down
	if skill.current_state == skill.SKILL_STATE.Cool_Down:
		slot_instance.progress_bar.value = skill.cool_down_timer.time_left
		slot_instance.progress_bar.visible = true
		slot_instance.set_process(true)

	# slot 监听技能禁用与升级信号
	skill.skill_disabled.connect(slot_instance._on_skill_disabled)
	skill.skill_level_up.connect(slot_instance._on_skill_level_up)

	_slot_num += 1

	return slot_instance


# 绑定快捷键
# 按键主动绑定到显示的 slot 上（每次切换 action bar 时动态绑定）
func _bind_mapping_key(slot: BaseSlot, idx: int):
	var keys = ["Q", "W", "E", "R", "T", "Y", "U", "I"]
	var short_cut_text: String = keys[idx - 1] if idx >= 1 and idx <= keys.size() else ""

	slot.mapping_key = short_cut_text
	slot.short_cut.text = short_cut_text
	
	
func remove_element(ele: Variant):
	ele = (ele as Skill)
	if _skill_bar.has_node(ele.id):
		var _s: BaseSlot = _skill_bar.get_node(ele.id)
		_action_bar.deregister_active(_s.active_callback)
		_s.queue_free()
		_slot_num -= 1
		
		
func clear():
	if is_instance_valid(_pager):
		_pager.hide()
	for child: BaseSlot in _skill_bar.get_children():
		_action_bar.deregister_active(child.active_callback)
		if is_instance_valid(child.reference) and child.reference is Skill and child.reference.slot == child:
			child.reference.slot = null
		_skill_bar.remove_child(child)
		child.queue_free()
	_slot_num = 0
	_slot_fill_num = 0


func _on_slot_clicked(slot: BaseSlot):
	if not preload("res://Scripts/utils/BattleInput.gd").world_idle(): return
	cur_active_slot = slot
	CommonUtil.debug_log(["slot cliecked %s" % "hahaha"])
	# skill indicator show
	var skill: Skill = (slot.reference as Skill)

	# 技能禁用状态检测
	# 前置条件检查（魔耗）
	if is_instance_valid(skill.unit) and skill.unit.get(&"is_illusion") == true:
		SOS.main.message_bar.set_message("幻象无法使用主动技能")
		return
	if skill._is_disabled:
		var reason := SOS.main.player_controller.validate_skill_cost(skill.skill_context)
		SOS.main.message_bar.set_message(reason if reason != "" else "技能当前不可用")
		# change_state(SKILL_STATE.Idle)
		return


	# Target
	if CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.TARGETED, skill.release_type):
		skill.manual_user_trigger = true
		if CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):
			skill.change_state(Skill.SKILL_STATE.Building_Indicate)
		else:
			skill.change_state(Skill.SKILL_STATE.Targeted_Indicate)

	# Range 
	if CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.CIRCLE_RANGE, skill.release_type):
		skill.manual_user_trigger = true
		skill.change_state(Skill.SKILL_STATE.Circle_Range_Indicate)

	# Self Cast | No Target
	if (CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.SELF_CAST, skill.release_type)
		or CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.NO_TARGET, skill.release_type)
		):
		skill.change_state(Skill.SKILL_STATE.Release)



