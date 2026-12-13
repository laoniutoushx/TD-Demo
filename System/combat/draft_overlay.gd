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

const BattleInput = preload("res://Scripts/utils/BattleInput.gd")
const Marker = preload("res://Components/hud/world_target_marker.gd")
const EXTRA_DEITY := ["赵公明", "财", "财运与锻造", Color("#ffd481")]
const DEITIES := {
	&"flame": ["祝融", "火", "灼烧、焚爆与范围伤害", Color("#ff8a70")],
	&"thunder": ["雷震子", "金", "连锁弹跳与雷击", Color("#d3b3ff")],
	&"wood": ["句芒", "木", "回蓝、支援与木材", Color("#74d999")],
	&"frost": ["共工", "水", "冰霜、迟缓与控场", Color("#80d9ff")],
	&"earth": ["后土", "土", "护壳、坚守与削甲", Color("#9cdf91")],
}
var _markers: Dictionary = {}
var _outlined_target: BaseUnit
var _saved_overlays: Dictionary = {}
var _target_outline: ShaderMaterial
var _opening_pick := false
var _random_button: Button
var _level: Node = null
var _cards_box: HBoxContainer
var _reroll_button: Button
var _skip_button: Button
var _title_label: Label
var _pending_card: TacticalCardDefinition
var allow_skip: bool = true
var _backdrop: ColorRect = null
var _pending_deity_level: WeakRef = null


static func mount(level: Node) -> DraftOverlay:
	var layer := CanvasLayer.new()
	layer.name = "DraftOverlayLayer"
	# Above battle HUD and slot inspectors, below settings and results.
	layer.layer = 130
	level.add_child(layer)
	var backdrop := ColorRect.new()
	backdrop.name = "DraftModalBackdrop"
	backdrop.color = Color(0.0, 0.0, 0.0, 0.35)
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	backdrop.add_to_group("blocks_world_input")
	backdrop.visible = false
	layer.add_child(backdrop)
	var overlay := DraftOverlay.new()
	overlay._backdrop = backdrop
	layer.add_child(overlay)
	return overlay


func _ready() -> void:
	visible = false
	theme = HudPanelStyleScript.make_compact_theme(15)
	theme.default_font = ThemeDB.fallback_font
	mouse_filter = Control.MOUSE_FILTER_STOP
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
	_random_button = Button.new()
	_random_button.text = "随机分配"
	_random_button.pressed.connect(_random_target)
	_random_button.hide()
	header.add_child(_random_button)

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


func _sync_backdrop() -> void:
	if is_instance_valid(_backdrop):
		_backdrop.visible = visible and _pending_card == null


func _disconnect_deity_retry() -> void:
	_pending_deity_level = null
	var ui = BattleInput.ui()
	if ui != null and ui.idle.is_connected(_on_ui_idle_retry_deity):
		ui.idle.disconnect(_on_ui_idle_retry_deity)


func _on_ui_idle_retry_deity() -> void:
	var lvl := _pending_deity_level.get_ref() as Node if _pending_deity_level != null else null
	_pending_deity_level = null
	if is_instance_valid(lvl) and lvl.is_inside_tree():
		open_deity_selection(lvl)


func open_deity_selection(level: Node) -> void:
	_disconnect_deity_retry()
	var ui = BattleInput.ui()
	if ui == null or not ui.acquire(self, &"draft", abort_draft):
		if ui != null and not ui.idle.is_connected(_on_ui_idle_retry_deity):
			_pending_deity_level = weakref(level)
			ui.idle.connect(_on_ui_idle_retry_deity, CONNECT_ONE_SHOT)
		return
	_level = level
	_opening_pick = true
	_title_label.text = "开局神谕 · 选择一位神明"
	var draft: CardDraftService = level.combat_context.draft
	_rebuild_cards([])
	_reroll_button.hide()
	var choices := DEITIES.keys()
	for i in 3:
		var id: StringName = choices.pop_at(draft.rng.randi_range(0, choices.size() - 1))
		var deity: Array = DEITIES[id]
		var button := Button.new()
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.text = "%s\n\n%s\n\n%s" % [deity[1], deity[0], deity[2]]
		button.add_theme_color_override("font_color", deity[3])
		button.add_theme_font_size_override("font_size", 20)
		button.pressed.connect(_select_deity.bind(id))
		_cards_box.add_child(button)
	show()
	_sync_backdrop()
	_center_in_viewport()


func _select_deity(id: StringName) -> void:
	if not BattleInput.ui().owns(self, &"draft"): return
	var draft: CardDraftService = _level.combat_context.draft
	var candidates: Array[TacticalCardDefinition] = []
	for card in draft.pool:
		if card.pantheon == id and card.min_wave == 0 and not card.extra_blessing and draft.is_card_eligible(card) and card.card_scope not in [TacticalCardDefinition.CardScope.EQUIPMENT, TacticalCardDefinition.CardScope.TARGET_UNIT]:
			candidates.append(card)
	var offer: Array[TacticalCardDefinition] = []
	for i in mini(3, candidates.size()):
		offer.append(candidates.pop_at(draft.rng.randi_range(0, candidates.size() - 1)))
	draft.current_offer = offer
	_title_label.text = "%s · 选择一项赐福" % DEITIES[id][0]
	_rebuild_cards(offer)


func open_queued_draft(level: Node) -> bool:
	if not is_instance_valid(level) or level.get(&"combat_context") == null:
		return false
	var ctx = level.get(&"combat_context")
	if ctx.draft.offer_queue.is_empty():
		return false
	var ui = BattleInput.ui()
	if ui == null or not ui.acquire(self, &"draft", abort_draft):
		return false
	_level = level
	var types: Dictionary = ctx.draft._collect_deployed_tower_types(ctx)
	var cards: Array = []
	while cards.is_empty() and not ctx.draft.offer_queue.is_empty():
		cards = ctx.draft.pop_next_offer(types)
		if cards.is_empty() and is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			SOS.main.message_bar.set_message("当前没有可领取普通卡的防御塔")
	if cards.is_empty():
		ui.release(self)
		return false
	_opening_pick = false
	_title_label.text = "普通抽卡 · 单塔强化" if ctx.draft.active_offer_meta.get("ordinary", false) else "神明祝福 · 选择一项" if not ctx.draft.active_offer_meta.is_empty() else DRAFT_TITLE
	_rebuild_cards(cards)
	visible = true
	_sync_backdrop()
	_center_in_viewport()
	call_deferred(&"_center_in_viewport")
	return true


func open_draft(level: Node, offer_count: int = 3) -> bool:
	_level = level
	if not is_instance_valid(_level) or _level.get(&"combat_context") == null:
		return false
	var ui = BattleInput.ui()
	if ui == null or not ui.acquire(self, &"draft", abort_draft):
		return false
	var ctx = _level.get(&"combat_context")
	var offer: Array = ctx.draft.current_offer
	if offer.is_empty():
		offer = ctx.draft.roll_offer(offer_count)
	if offer.is_empty():
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			SOS.main.message_bar.set_message("当前牌池已抽完")
		ui.release(self)
		return false
	_opening_pick = false
	_title_label.text = "普通抽卡 · 单塔强化" if ctx.draft.active_offer_meta.get("ordinary", false) else "神明祝福 · 选择一项" if not ctx.draft.active_offer_meta.is_empty() else DRAFT_TITLE
	_rebuild_cards(offer)
	visible = true
	_sync_backdrop()
	_center_in_viewport()
	call_deferred(&"_center_in_viewport")
	return true


func close_draft() -> void:
	_disconnect_deity_retry()
	_opening_pick = false
	_cancel_targeting()
	var ctx = _level.get(&"combat_context") if is_instance_valid(_level) else null
	if ctx != null:
		ctx.draft.current_offer.clear()
		ctx.draft.active_offer_meta.clear()
	visible = false
	_sync_backdrop()
	if BattleInput.ui() != null:
		BattleInput.ui().release(self)
	draft_closed.emit()


func abort_draft() -> void:
	_disconnect_deity_retry()
	_opening_pick = false
	_cancel_targeting()
	hide()
	_sync_backdrop()
	var context = _level.get(&"combat_context") if is_instance_valid(_level) else null
	if context != null:
		context.draft.current_offer.clear()
		context.draft.active_offer_meta.clear()
		context.draft.offer_queue.clear()


func set_ui_suspended(suspended: bool) -> void:
	visible = not suspended
	_sync_backdrop()
	if suspended:
		_outline_target(null)
	for marker in _markers.values():
		if is_instance_valid(marker):
			marker.visible = not suspended


func _rebuild_cards(offer: Array) -> void:
	for child in _cards_box.get_children():
		_cards_box.remove_child(child)
		child.queue_free()
	var ctx = _level.get(&"combat_context")
	var rerolls: int = ctx.draft.rerolls_remaining if ctx != null else 0
	_reroll_button.text = "重抽 (%d)" % rerolls
	_reroll_button.disabled = rerolls <= 0
	_reroll_button.visible = not _opening_pick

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
		if DEITIES.has(card.pantheon) or card.pantheon == &"fate":
			var deity: Array = DEITIES.get(card.pantheon, EXTRA_DEITY)
			badge.text = "%s · %s  |  %s" % [deity[1], deity[0], badge.text]
			badge.add_theme_color_override("font_color", deity[3])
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

		var ordinary := CardDraftService.OrdinaryCards.is_ordinary(card)
		var unit_rank := ordinary or (card.core_blessing and card.card_scope == TacticalCardDefinition.CardScope.TARGET_UNIT)
		var cur_lv: int = 0 if unit_rank else ctx.draft.get_card_level(card.card_id)
		var max_lv: int = ctx.draft.get_card_max_level(card)
		var next_lv := mini(cur_lv + 1, max_lv)
		vbox.add_child(HSeparator.new())
		if card.immediate_feathers <= 0 and not unit_rank:
			_add_level_progress(vbox, cur_lv, next_lv, max_lv)

		var diff_text: String = "" if unit_rank else ctx.draft.format_card_level_diff(card)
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
	if _pending_card != null or not BattleInput.ui().owns(self, &"draft"):
		return
	if not is_instance_valid(_level) or _level.get(&"combat_context") == null:
		return
	var next_offer: Array = _level.get(&"combat_context").draft.reroll_current(_level.combat_context.draft._collect_deployed_tower_types(_level.combat_context))
	if not next_offer.is_empty():
		_rebuild_cards(next_offer)


func _on_pick_card(card: TacticalCardDefinition) -> void:
	if not is_instance_valid(_level) or _level.get(&"combat_context") == null:
		return
	var ctx = _level.get(&"combat_context")

	if not visible or not BattleInput.ui().owns(self, &"draft") or not ctx.draft.current_offer.has(card):
		return
	if card.card_scope in [TacticalCardDefinition.CardScope.TARGET_UNIT, TacticalCardDefinition.CardScope.EQUIPMENT]:
		if not BattleInput.ui().acquire(self, &"draft_target", abort_draft): return
		_pending_card = card
		_title_label.text = "选择防御塔 · 右键 / ESC 随机"
		var transfer = _level.get(&"item_transfer_controller")
		if is_instance_valid(transfer):
			transfer.cancel_transfer()
		_random_button.show()
		_skip_button.hide()
		_cards_box.hide()
		_reroll_button.hide()
		_sync_backdrop()
		_center_in_viewport()
		return
	var builder: Variant = _level.get(&"builder")
	var builder_unit: BaseUnit = builder as BaseUnit if PlayerController.is_live_selection_unit(builder) else null
	if card.card_scope == TacticalCardDefinition.CardScope.GRANT_TOWER:
		var selected_unit := _get_selected_single_unit()
		if selected_unit != null and selected_unit.get_parent() == _level:
			builder_unit = selected_unit

	if ctx.draft.apply_card(card, ctx, null, builder_unit):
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


func _targets() -> Array[BaseUnit]:
	if _pending_card == null or not is_instance_valid(_level):
		return []
	var ctx = _level.combat_context
	return ctx.draft.eligible_targets(_pending_card, ctx)


func _pick_target(point: Vector2, targets: Array[BaseUnit]) -> BaseUnit:
	var camera := get_viewport().get_camera_3d()
	if camera != null and BattleInput.pointer_available(get_viewport(), point, self):
		for unit in RTSPicker.pick_all_units(camera, point):
			if targets.has(unit):
				return unit
	return null


func _process(_delta: float) -> void:
	if not visible or _pending_card == null or BattleInput.ui() == null or not BattleInput.ui().owns(self, &"draft_target"):
		return
	var targets := _targets()
	if targets.is_empty():
		_random_target()
		return
	var hovered := _pick_target(get_viewport().get_mouse_position(), targets)
	_outline_target(hovered)
	if hovered != null and (CardDraftService.OrdinaryCards.is_ordinary(_pending_card) or _pending_card.core_blessing):
		var level: int = _level.combat_context.unit_card_level(hovered, "card:%s" % _pending_card.card_id)
		_title_label.text = "%s · %d → %d / %d" % [hovered.title, level, level + 1, _pending_card.max_stacks]
	else:
		_title_label.text = "选择防御塔 · 右键 / ESC 随机"
	for target in _markers.keys():
		if not is_instance_valid(target) or not targets.has(target):
			if is_instance_valid(_markers[target]):
				_markers[target].queue_free()
			_markers.erase(target)
	for target in targets:
		if not _markers.has(target):
			var marker := Marker.new()
			preload("res://System/unit_system/world_pose.gd").attach_visual(target, marker)
			marker.top_level = true
			_markers[target] = marker
		var ring: MeshInstance3D = _markers[target]
		ring.global_position = preload("res://System/unit_system/world_pose.gd").position_of(target) + Vector3.UP * 0.17
		ring.call(&"style", Color("#ffe096") if target == hovered else Color("#58e7ca99"), 1.45 if target == hovered else 1.1)


func _outline_target(target: BaseUnit) -> void:
	if is_instance_valid(_outlined_target) and _outlined_target == target:
		return
	for mesh in _saved_overlays:
		if is_instance_valid(mesh) and mesh.material_overlay == _target_outline:
			mesh.material_overlay = _saved_overlays[mesh]
	_saved_overlays.clear()
	_outlined_target = target
	if not is_instance_valid(target):
		return
	if _target_outline == null:
		_target_outline = preload("res://Asserts/shared/shader/3d/outline/outline_mat.tres").duplicate() as ShaderMaterial
		_target_outline.set_shader_parameter("outline_color", Color("#ffe096"))
		_target_outline.set_shader_parameter("outline_thickness", 0.035)
	for mesh in (target as Turret).get_outline_meshes():
		if is_instance_valid(mesh):
			_saved_overlays[mesh] = mesh.material_overlay
			mesh.material_overlay = _target_outline


func _random_target() -> void:
	if not BattleInput.ui().owns(self, &"draft_target"): return
	var targets := _targets()
	if targets.is_empty():
		SOS.main.message_bar.set_message("当前没有可接收此卡的防御塔")
		close_draft()
		return
	var rng: RandomNumberGenerator = _level.combat_context.draft.rng
	_commit_target(targets[rng.randi_range(0, targets.size() - 1)], true)


func _commit_target(target: BaseUnit, random: bool) -> void:
	var ctx = _level.combat_context
	var card := _pending_card
	if not _targets().has(target) or not ctx.draft.apply_card(card, ctx, target):
		return
	var caption := "%s · %s" % ["随机分配" if random else "已强化", target.title]
	if CardDraftService.OrdinaryCards.is_ordinary(card) or card.core_blessing:
		caption += " · Lv.%d" % ctx.unit_card_level(target, "card:%s" % card.card_id)
	SOS.main.message_bar.set_message("%s · %s" % [caption, card.title])
	Marker.announce(_level as Node3D, target as Turret, caption, Color("#ffe096"))
	close_draft()


func _input(event: InputEvent) -> void:
	if not visible:
		return
	var ui = BattleInput.ui()
	if ui == null:
		return
	if _pending_card == null:
		if ui.owns(self, &"draft") and event is InputEventKey and event.pressed and not event.echo and event.keycode != KEY_F10:
			get_viewport().set_input_as_handled()
		return
	if not ui.owns(self, &"draft_target"):
		return
	if event is InputEventMouseMotion:
		if not _random_button.get_global_rect().has_point(event.position) and not BattleInput.over_ui_group(get_viewport(), event.position, &"ui_settings_button"):
			get_viewport().set_input_as_handled()
	elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		get_viewport().set_input_as_handled()
		_random_target()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT:
		get_viewport().set_input_as_handled()
		if event.pressed:
			BattleInput.ui().consume_press(event)
			_random_target()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if _random_button.get_global_rect().has_point(event.position) or BattleInput.over_ui_group(get_viewport(), event.position, &"ui_settings_button"):
			return
		if event.pressed and not BattleInput.interaction_available(get_viewport()):
			return
		get_viewport().set_input_as_handled()
		if event.pressed:
			var target := _pick_target(event.position, _targets())
			if target != null:
				BattleInput.ui().consume_press(event)
				_commit_target(target, false)


func _cancel_targeting() -> void:
	_outline_target(null)
	_pending_card = null
	for marker in _markers.values():
		if is_instance_valid(marker):
			marker.queue_free()
	_markers.clear()
	_random_button.hide()
	_skip_button.visible = allow_skip
	_cards_box.show()
	_reroll_button.visible = not _opening_pick
	_center_in_viewport()


func _exit_tree() -> void:
	_disconnect_deity_retry()
	_outline_target(null)
	for marker in _markers.values():
		if is_instance_valid(marker):
			marker.queue_free()
	if is_instance_valid(_backdrop):
		_backdrop.queue_free()
