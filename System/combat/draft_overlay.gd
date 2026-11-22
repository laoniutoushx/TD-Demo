class_name DraftOverlay
extends PanelContainer

signal draft_closed()

const SCOPE_LABELS := {
	TacticalCardDefinition.CardScope.GRANT_TOWER: "解锁新塔",
	TacticalCardDefinition.CardScope.TARGET_UNIT: "单位改造",
	TacticalCardDefinition.CardScope.TOWER_TYPE: "塔型改造",
	TacticalCardDefinition.CardScope.SYNERGY_BOOST: "羁绊增幅",
	TacticalCardDefinition.CardScope.GLOBAL_RULE: "全局规则",
	TacticalCardDefinition.CardScope.COMMAND_SKILL: "指挥技能",
	TacticalCardDefinition.CardScope.EQUIPMENT: "装备",
}

var _level: Node = null
var _cards_box: HBoxContainer
var _reroll_button: Button
var _title_label: Label
var _pending_card: TacticalCardDefinition


func _ready() -> void:
	visible = false
	SignalBus.player_selected_units.connect(_on_target_selected)
	add_to_group("blocks_world_input")
	set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	custom_minimum_size = Vector2(680.0, 280.0)
	offset_left = -340.0
	offset_right = 340.0
	offset_top = -140.0
	offset_bottom = 140.0

	var root_box := VBoxContainer.new()
	root_box.add_theme_constant_override("separation", 12)
	add_child(root_box)

	var header := HBoxContainer.new()
	root_box.add_child(header)
	_title_label = Label.new()
	_title_label.text = "战术补给 · 三选一"
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(_title_label)

	_reroll_button = Button.new()
	_reroll_button.pressed.connect(_on_reroll_pressed)
	header.add_child(_reroll_button)

	var skip_btn := Button.new()
	skip_btn.text = "跳过"
	skip_btn.pressed.connect(close_draft)
	header.add_child(skip_btn)

	_cards_box = HBoxContainer.new()
	_cards_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_cards_box.add_theme_constant_override("separation", 12)
	root_box.add_child(_cards_box)


func open_draft(level: Node, offer_count: int = 3) -> bool:
	_level = level
	if not is_instance_valid(_level) or _level.get(&"combat_context") == null:
		return false
	var ctx = _level.get(&"combat_context")
	var offer: Array = ctx.draft.current_offer
	if offer.is_empty():
		offer = ctx.draft.roll_offer(offer_count)
	if offer.is_empty():
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			SOS.main.message_bar.set_message("当前牌池已抽完")
		return false
	_rebuild_cards(offer)
	visible = true
	return true


func close_draft() -> void:
	_cancel_targeting()
	var ctx = _level.get(&"combat_context") if is_instance_valid(_level) else null
	if ctx != null:
		ctx.draft.current_offer.clear()
	visible = false
	draft_closed.emit()


func _rebuild_cards(offer: Array) -> void:
	for child in _cards_box.get_children():
		child.queue_free()
	var ctx = _level.get(&"combat_context")
	var rerolls: int = ctx.draft.rerolls_remaining if ctx != null else 0
	_reroll_button.text = "重抽 (%d)" % rerolls
	_reroll_button.disabled = rerolls <= 0

	for card in offer:
		var panel := PanelContainer.new()
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_cards_box.add_child(panel)

		var vbox := VBoxContainer.new()
		vbox.add_theme_constant_override("separation", 8)
		panel.add_child(vbox)

		var badge := Label.new()
		badge.text = "[%s]" % SCOPE_LABELS.get(card.card_scope, "战术")
		vbox.add_child(badge)

		var name_lbl := Label.new()
		name_lbl.text = card.title if not card.title.is_empty() else String(card.card_id)
		vbox.add_child(name_lbl)

		var desc_lbl := Label.new()
		desc_lbl.text = card.desc
		desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		desc_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
		vbox.add_child(desc_lbl)

		var pick_btn := Button.new()
		pick_btn.text = "选择"
		pick_btn.pressed.connect(_on_pick_card.bind(card))
		vbox.add_child(pick_btn)


func _on_reroll_pressed() -> void:
	if _pending_card != null:
		return
	if not is_instance_valid(_level) or _level.get(&"combat_context") == null:
		return
	var next_offer: Array = _level.get(&"combat_context").draft.reroll(3)
	if not next_offer.is_empty():
		_rebuild_cards(next_offer)


func _on_pick_card(card: TacticalCardDefinition) -> void:
	if not is_instance_valid(_level) or _level.get(&"combat_context") == null:
		return
	var ctx = _level.get(&"combat_context")
	var selected_unit := _get_selected_single_unit()
	var target_unit: Object = null
	var builder_unit: Object = _level.get(&"builder")

	if not visible or not ctx.draft.current_offer.has(card):
		return
	if card.card_scope in [TacticalCardDefinition.CardScope.TARGET_UNIT, TacticalCardDefinition.CardScope.EQUIPMENT]:
		_pending_card = card
		_title_label.text = "请选择一座己方防御塔 · 右键或 ESC 返回"
		_cards_box.hide()
		_reroll_button.hide()
		return
	elif card.card_scope == TacticalCardDefinition.CardScope.GRANT_TOWER:
		if selected_unit != null and selected_unit.get_parent() == _level:
			builder_unit = selected_unit

	if ctx.draft.apply_card(card, ctx, target_unit, builder_unit):
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			SOS.main.message_bar.set_message("已领取：%s" % card.title)
		close_draft()


func _get_selected_single_unit() -> BaseUnit:
	var selection := PlayerController.PlayerSelect.unit_map()
	if selection.size() == 1:
		return selection.values()[0] as BaseUnit
	return null


func _on_target_selected(units: Dictionary, _position: Vector3, _status: int) -> void:
	if not visible or _pending_card == null or not is_instance_valid(_level) or units.size() != 1:
		return
	var target := units.values()[0] as Turret
	if not is_instance_valid(target) or not target.is_alive() or target.player_group != 0 or target.get_parent() != _level.get(&"turret_manager"):
		return
	if not target.has_meta(&"paid_feathers"):
		return
	var ctx = _level.get(&"combat_context")
	if ctx.draft.current_offer.has(_pending_card) and ctx.draft.apply_card(_pending_card, ctx, target):
		close_draft()


func _input(event: InputEvent) -> void:
	if not visible or _pending_card == null:
		return
	var cancel_key: bool = event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE
	var cancel_click: bool = event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT
	if cancel_key or cancel_click:
		_cancel_targeting()
		get_viewport().set_input_as_handled()


func _cancel_targeting() -> void:
	_pending_card = null
	_title_label.text = "战术补给 · 三选一"
	_cards_box.show()
	_reroll_button.show()

