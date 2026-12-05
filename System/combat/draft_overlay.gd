class_name DraftOverlay
extends PanelContainer

signal draft_closed()

const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")
const LEVEL_FILLED := Color("#5cc9b6")
const LEVEL_NEXT := Color("#ffd17d")
const LEVEL_EMPTY := Color("#334555")
const DRAFT_TITLE := "战术补给 · 选择一张"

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
	get_viewport().size_changed.connect(_center_in_viewport)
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
	_title_label.text = DRAFT_TITLE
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
	var target_sz := Vector2(850.0 if card_count <= 3 else 1020.0, 402.0)
	if _pending_card != null:
		target_sz = Vector2(520.0, 52.0)
	var vp := get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		vp = Vector2(1080.0, 768.0)
	reset_size()
	var min_sz := get_combined_minimum_size()
	size = Vector2(
		maxf(min_sz.x, minf(target_sz.x, vp.x - 32.0)),
		maxf(min_sz.y, minf(target_sz.y, vp.y - 32.0))
	)
	position = Vector2(
		clampf((vp.x - size.x) * 0.5, 16.0, maxf(16.0, vp.x - size.x - 16.0)),
		maxf(16.0, vp.y - size.y - 150.0 if _pending_card != null else (vp.y - size.y) * 0.5)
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

	for card: TacticalCardDefinition in offer:
		var panel := PanelContainer.new()
		panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		panel.custom_minimum_size.x = 180.0
		_cards_box.add_child(panel)

		var card_margin := MarginContainer.new()
		card_margin.add_theme_constant_override("margin_left", 8)
		card_margin.add_theme_constant_override("margin_right", 8)
		card_margin.add_theme_constant_override("margin_top", 8)
		card_margin.add_theme_constant_override("margin_bottom", 8)
		panel.add_child(card_margin)

		var vbox := VBoxContainer.new()
		vbox.add_theme_constant_override("separation", 7)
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
		name_lbl.add_theme_font_size_override("font_size", 21)
		name_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		vbox.add_child(name_lbl)

		var effect_scroll := ScrollContainer.new()
		effect_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
		effect_scroll.custom_minimum_size.y = 66.0
		effect_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
		vbox.add_child(effect_scroll)

		var desc_lbl := Label.new()
		desc_lbl.text = card.desc
		desc_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		desc_lbl.add_theme_font_size_override("font_size", 16)
		desc_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		effect_scroll.add_child(desc_lbl)

		var cur_lv: int = ctx.draft.get_card_level(card.card_id)
		var max_lv: int = ctx.draft.get_card_max_level(card)
		var next_lv := mini(cur_lv + 1, max_lv)
		vbox.add_child(HSeparator.new())
		if card.immediate_feathers <= 0:
			_add_level_progress(vbox, cur_lv, next_lv, max_lv)

		var diff_text: String = ctx.draft.format_card_level_diff(card)
		if not diff_text.is_empty():
			var diff_lbl := Label.new()
			diff_lbl.name = "CardDiffLabel"
			diff_lbl.text = ("%s\n%s" % ["本次升级" if cur_lv > 0 else "本次获得", diff_text])
			diff_lbl.add_theme_font_size_override("font_size", 14)
			diff_lbl.add_theme_color_override("font_color", LEVEL_NEXT)
			diff_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
			vbox.add_child(diff_lbl)

		var pick_btn := Button.new()
		pick_btn.name = "PickCardButton"
		pick_btn.text = "升至 Lv.%d" % next_lv if cur_lv > 0 else "领取"
		pick_btn.add_theme_font_size_override("font_size", 15)
		pick_btn.pressed.connect(_on_pick_card.bind(card))
		vbox.add_child(pick_btn)

	_center_in_viewport()
	call_deferred(&"_center_in_viewport")


func _add_level_progress(parent: VBoxContainer, current: int, next: int, maximum: int) -> void:
	var level_label := Label.new()
	level_label.name = "CardLevelLabel"
	level_label.text = "当前 Lv.%d → Lv.%d / %d" % [current, next, maximum] if current > 0 else "未获得 → Lv.%d / %d" % [next, maximum]
	level_label.add_theme_color_override("font_color", LEVEL_FILLED)
	level_label.add_theme_font_size_override("font_size", 14)
	level_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(level_label)

	var track := HBoxContainer.new()
	track.name = "CardLevelProgress"
	track.add_theme_constant_override("separation", 3)
	parent.add_child(track)
	for level in range(1, maximum + 1):
		var segment := ColorRect.new()
		segment.color = LEVEL_FILLED if level <= current else (LEVEL_NEXT if level == next else LEVEL_EMPTY)
		segment.custom_minimum_size.y = 7.0
		segment.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		segment.mouse_filter = Control.MOUSE_FILTER_IGNORE
		track.add_child(segment)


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
		_center_in_viewport()
		return
	elif card.card_scope == TacticalCardDefinition.CardScope.GRANT_TOWER:
		if selected_unit != null and selected_unit.get_parent() == _level:
			builder_unit = selected_unit

	if ctx.draft.apply_card(card, ctx, target_unit, builder_unit):
		_show_pick_result(card, ctx.draft)
		close_draft()


func _show_pick_result(card: TacticalCardDefinition, draft: CardDraftService) -> void:
	if not is_instance_valid(SOS.main) or not is_instance_valid(SOS.main.message_bar):
		return
	if card.immediate_feathers > 0:
		SOS.main.message_bar.set_message("已领取 %s · 羽灵 +%d" % [card.title, card.immediate_feathers])
		return
	var level := draft.get_card_level(card.card_id)
	var maximum := draft.get_card_max_level(card)
	var action := "已升级" if level > 1 else "已领取"
	SOS.main.message_bar.set_message("%s %s · Lv.%d / %d" % [action, card.title, level, maximum])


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
		_show_pick_result(_pending_card, ctx.draft)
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
	_title_label.text = DRAFT_TITLE
	_cards_box.show()
	_reroll_button.show()
	_center_in_viewport()
