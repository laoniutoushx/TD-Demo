class_name DraftOverlay
extends PanelContainer

signal draft_closed()

const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")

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
var _skip_button: Button
var _title_label: Label
var _pending_card: TacticalCardDefinition
var allow_skip: bool = true


func _ready() -> void:
	visible = false
	theme = HudPanelStyleScript.make_compact_theme(15)
	theme.default_font = ThemeDB.fallback_font
	mouse_filter = Control.MOUSE_FILTER_STOP
	SignalBus.player_selected_units.connect(_on_target_selected)
	add_to_group("blocks_world_input")
	custom_minimum_size = Vector2(720.0, 320.0)
	size = Vector2(720.0, 320.0)
	clip_contents = true
	_center_in_viewport()

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	add_child(margin)

	var root_box := VBoxContainer.new()
	root_box.add_theme_constant_override("separation", 10)
	margin.add_child(root_box)

	var header := HBoxContainer.new()
	root_box.add_child(header)
	_title_label = Label.new()
	_title_label.text = "战术补给 · 三选一"
	_title_label.add_theme_font_size_override("font_size", 18)
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(_title_label)

	_reroll_button = Button.new()
	_reroll_button.add_theme_font_size_override("font_size", 15)
	_reroll_button.pressed.connect(_on_reroll_pressed)
	header.add_child(_reroll_button)

	_skip_button = Button.new()
	_skip_button.text = "跳过"
	_skip_button.add_theme_font_size_override("font_size", 15)
	_skip_button.pressed.connect(func() -> void:
		if allow_skip:
			close_draft()
	)
	header.add_child(_skip_button)

	_cards_box = HBoxContainer.new()
	_cards_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_cards_box.add_theme_constant_override("separation", 10)
	root_box.add_child(_cards_box)


func _center_in_viewport() -> void:
	set_anchors_preset(Control.PRESET_TOP_LEFT)
	var card_count := maxi(3, _cards_box.get_child_count()) if is_instance_valid(_cards_box) else 3
	var target_sz := Vector2(740.0 if card_count <= 3 else 820.0, 340.0)
	var vp := get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		vp = Vector2(1080.0, 768.0)
	reset_size()
	var min_sz := get_combined_minimum_size()
	size = Vector2(
		clampf(maxf(target_sz.x, min_sz.x), target_sz.x, vp.x - 32.0),
		clampf(maxf(target_sz.y, min_sz.y), target_sz.y, minf(456.0, vp.y - 32.0))
	)
	position = Vector2(
		clampf((vp.x - size.x) * 0.5, 16.0, maxf(16.0, vp.x - size.x - 16.0)),
		clampf((vp.y - size.y) * 0.5 + 32.0, 240.0, maxf(16.0, vp.y - size.y - 16.0))
	)


func set_allow_skip(allowed: bool) -> void:
	allow_skip = allowed
	if is_instance_valid(_skip_button):
		_skip_button.visible = allowed
		_skip_button.disabled = not allowed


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
	_center_in_viewport()
	call_deferred(&"_center_in_viewport")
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
		_cards_box.remove_child(child)
		child.queue_free()
	var ctx = _level.get(&"combat_context")
	var rerolls: int = ctx.draft.rerolls_remaining if ctx != null else 0
	_reroll_button.text = "重抽 (%d)" % rerolls
	_reroll_button.disabled = rerolls <= 0

	for card in offer:
		var panel := PanelContainer.new()
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		panel.custom_minimum_size = Vector2(180.0, 232.0)
		panel.clip_contents = true
		_cards_box.add_child(panel)

		var card_margin := MarginContainer.new()
		card_margin.add_theme_constant_override("margin_left", 8)
		card_margin.add_theme_constant_override("margin_right", 8)
		card_margin.add_theme_constant_override("margin_top", 8)
		card_margin.add_theme_constant_override("margin_bottom", 8)
		panel.add_child(card_margin)

		var vbox := VBoxContainer.new()
		vbox.add_theme_constant_override("separation", 4)
		card_margin.add_child(vbox)

		var badge := Label.new()
		var scope_txt := str(SCOPE_LABELS.get(card.card_scope, "战术"))
		if card.is_duo_boon:
			badge.text = "[双神联动 · %s]" % scope_txt
			badge.add_theme_color_override("font_color", Color(1.0, 0.84, 0.32, 1.0))
		elif card.is_chaos_boon:
			badge.text = "[混沌契约 · %s]" % scope_txt
			badge.add_theme_color_override("font_color", Color(0.85, 0.55, 1.0, 1.0))
		else:
			badge.text = "[%s]" % scope_txt
		badge.add_theme_font_size_override("font_size", 13)
		badge.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		badge.clip_text = true
		vbox.add_child(badge)

		var name_lbl := Label.new()
		name_lbl.text = card.title if not card.title.is_empty() else String(card.card_id)
		name_lbl.custom_minimum_size = Vector2(160.0, 22.0)
		name_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_lbl.add_theme_font_size_override("font_size", 15)
		name_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		vbox.add_child(name_lbl)

		var cur_lv: int = ctx.draft.get_card_level(card.card_id) if ctx != null else 0
		var max_lv: int = ctx.draft.get_card_max_level(card) if ctx != null else 1
		var level_lbl := Label.new()
		level_lbl.name = "CardLevelLabel"
		level_lbl.text = ctx.draft.format_card_level_badge(card) if ctx != null else "新获得 · Lv.1"
		level_lbl.add_theme_font_size_override("font_size", 12)
		if cur_lv > 0:
			level_lbl.add_theme_color_override("font_color", Color(0.984, 0.749, 0.141, 1.0))
		elif max_lv > 1:
			level_lbl.add_theme_color_override("font_color", Color(0.29, 0.871, 0.502, 1.0))
		else:
			level_lbl.add_theme_color_override("font_color", Color(0.612, 0.639, 0.686, 1.0))
		level_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		level_lbl.clip_text = true
		vbox.add_child(level_lbl)

		var diff_text: String = ctx.draft.format_card_level_diff(card) if ctx != null else ""
		if not diff_text.is_empty():
			var diff_lbl := Label.new()
			diff_lbl.name = "CardDiffLabel"
			diff_lbl.text = diff_text
			diff_lbl.add_theme_font_size_override("font_size", 12)
			diff_lbl.add_theme_color_override("font_color", Color(0.576, 0.773, 0.992, 1.0))
			diff_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			diff_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			vbox.add_child(diff_lbl)

		var desc_lbl := Label.new()
		desc_lbl.text = card.desc
		desc_lbl.custom_minimum_size = Vector2(160.0, 56.0)
		desc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		desc_lbl.add_theme_font_size_override("font_size", 13)
		desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		desc_lbl.size_flags_vertical = Control.SIZE_EXPAND_FILL
		vbox.add_child(desc_lbl)

		var pick_btn := Button.new()
		pick_btn.name = "PickCardButton"
		pick_btn.text = ("升级 (Lv.%d→%d)" % [cur_lv, mini(cur_lv + 1, max_lv)]) if cur_lv > 0 else "选择"
		pick_btn.add_theme_font_size_override("font_size", 15)
		pick_btn.pressed.connect(_on_pick_card.bind(card))
		vbox.add_child(pick_btn)

	_center_in_viewport()
	call_deferred(&"_center_in_viewport")


func _on_reroll_pressed() -> void:
	if _pending_card != null:
		return
	if not is_instance_valid(_level) or _level.get(&"combat_context") == null:
		return
	var next_offer: Array = _level.get(&"combat_context").draft.reroll_current()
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
		var new_lv: int = ctx.draft.get_card_level(card.card_id)
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			SOS.main.message_bar.set_message(("已升级：%s (Lv.%d)" % [card.title, new_lv]) if new_lv > 1 else ("已领取：%s (Lv.1)" % card.title))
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
