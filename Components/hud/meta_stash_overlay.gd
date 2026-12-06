class_name MetaStashOverlay
extends PanelContainer

signal stash_changed()

const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")
const PANEL_SIZE := Vector2(560.0, 400.0)

var _cap_label: Label
var _list: ItemList
var _detail_label: Label
var _status_label: Label


func _ready() -> void:
	visible = false
	theme = HudPanelStyleScript.make_compact_theme(14)
	custom_minimum_size = PANEL_SIZE
	size = PANEL_SIZE
	clip_contents = true
	add_to_group("blocks_world_input")

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	margin.add_child(vbox)

	var header := HBoxContainer.new()
	vbox.add_child(header)
	var title := Label.new()
	title.text = "局外仓库（单局最多携带 2 件入场）"
	title.add_theme_font_size_override("font_size", 17)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	_cap_label = Label.new()
	_cap_label.text = "容量: 0 / 24"
	_cap_label.add_theme_font_size_override("font_size", 15)
	header.add_child(_cap_label)
	var close_btn := Button.new()
	close_btn.name = "CloseStashButton"
	close_btn.text = "关闭"
	close_btn.add_theme_font_size_override("font_size", 14)
	close_btn.pressed.connect(close_stash)
	header.add_child(close_btn)

	_list = ItemList.new()
	_list.select_mode = ItemList.SELECT_MULTI
	_list.custom_minimum_size = Vector2(520.0, 180.0)
	_list.add_theme_font_size_override("font_size", 14)
	_list.multi_selected.connect(func(_idx, _sel): _update_detail())
	_list.item_selected.connect(func(_idx): _update_detail())
	vbox.add_child(_list)

	_detail_label = Label.new()
	_detail_label.custom_minimum_size = Vector2(520.0, 38.0)
	_detail_label.add_theme_font_size_override("font_size", 13)
	_detail_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vbox.add_child(_detail_label)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 8)
	vbox.add_child(btn_row)

	var loadout_btn := Button.new()
	loadout_btn.name = "SetLoadoutButton"
	loadout_btn.text = "设为开局携带"
	loadout_btn.add_theme_font_size_override("font_size", 14)
	loadout_btn.pressed.connect(func(): action_set_loadout())
	btn_row.add_child(loadout_btn)

	var clear_btn := Button.new()
	clear_btn.name = "ClearLoadoutButton"
	clear_btn.text = "清空携带"
	clear_btn.add_theme_font_size_override("font_size", 14)
	clear_btn.pressed.connect(func():
		var lc: Variant = _get_lc()
		if lc != null:
			lc.pending_stash_indices.clear()
		_status_label.text = "已清空开局携带队列"
		refresh()
		stash_changed.emit()
	)
	btn_row.add_child(clear_btn)

	var discard_btn := Button.new()
	discard_btn.name = "DiscardStashButton"
	discard_btn.text = "丢弃选中"
	discard_btn.add_theme_font_size_override("font_size", 14)
	discard_btn.pressed.connect(func(): action_discard_selected())
	btn_row.add_child(discard_btn)

	_status_label = Label.new()
	_status_label.text = ""
	_status_label.add_theme_font_size_override("font_size", 13)
	vbox.add_child(_status_label)

	_center_in_viewport()
	refresh()


func _get_lc() -> Variant:
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
		return SOS.main.level_controller
	return null


func _center_in_viewport() -> void:
	set_anchors_preset(Control.PRESET_TOP_LEFT)
	var min_sz := get_combined_minimum_size()
	var target_sz := Vector2(maxf(PANEL_SIZE.x, min_sz.x), maxf(PANEL_SIZE.y, min_sz.y))
	var vp := get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		vp = Vector2(1080.0, 768.0)
	size = Vector2(minf(target_sz.x, vp.x - 32.0), minf(target_sz.y, vp.y - 32.0))
	position = Vector2(
		clampf((vp.x - size.x) * 0.5, 16.0, maxf(16.0, vp.x - size.x - 16.0)),
		clampf((vp.y - size.y) * 0.5, 16.0, maxf(16.0, vp.y - size.y - 16.0))
	)


func open_stash() -> void:
	if not is_instance_valid(self) or not preload("res://Scripts/utils/BattleInput.gd").ui().acquire(self, &"panel", close_stash): return
	refresh()
	visible = true
	_center_in_viewport()
	call_deferred(&"_center_in_viewport")


func close_stash() -> void:
	if preload("res://Scripts/utils/BattleInput.gd").ui() != null: preload("res://Scripts/utils/BattleInput.gd").ui().release(self)
	visible = false


func refresh() -> void:
	if not is_instance_valid(_list):
		return
	_list.clear()
	var lc: Variant = _get_lc()
	var svc = lc.save_service if lc != null else null
	var items: Array = svc.get_stash_items() if svc != null else []
	var pending: Array = lc.pending_stash_indices if lc != null else []
	var t_names := ["白", "绿", "蓝", "红", "紫", "橙"]
	for i in items.size():
		var raw: Dictionary = items[i] if items[i] is Dictionary else {}
		var tier_str: String = t_names[clampi(int(raw.get("rarity_tier", 0)), 0, 5)]
		var title_s := str(raw.get("title", ""))
		if title_s.is_empty():
			title_s = str(raw.get("code", "装备#%d" % (i + 1)))
		var affixes: Dictionary = raw.get("random_affixes", {}) if raw.get("random_affixes") is Dictionary else {}
		var af_parts: Array[String] = []
		for k in affixes.keys():
			af_parts.append("%s:%.2f" % [str(k), float(affixes[k])])
		var tag := " [已选携带]" if (i in pending) else ""
		_list.add_item("[%s] %s (%s)%s" % [tier_str, title_s, ", ".join(af_parts), tag])
	if is_instance_valid(_cap_label):
		var max_cap: int = svc.MAX_STASH_SIZE if svc != null else 24
		_cap_label.text = "容量: %d / %d" % [items.size(), max_cap]
	_update_detail()


func _update_detail() -> void:
	if not is_instance_valid(_detail_label):
		return
	var lc: Variant = _get_lc()
	var svc = lc.save_service if lc != null else null
	var items: Array = svc.get_stash_items() if svc != null else []
	var sel := get_selected_indices()
	if sel.is_empty() or sel[0] >= items.size():
		_detail_label.text = "选中仓库装备可设为开局携带（最多 2 件，进入战役时自动扣除并放入背包）或丢弃。"
		return
	var raw: Dictionary = items[sel[0]]
	var title_s := str(raw.get("title", raw.get("code", "装备")))
	var growth_s := " | 成长装" if bool(raw.get("is_growth_equip", false)) else ""
	var crit_n := int(raw.get("guaranteed_crit_interval", 0))
	var crit_s := " | 每%d轮必暴" % crit_n if crit_n > 0 else ""
	_detail_label.text = "%s%s%s | 携带数: %d/2" % [title_s, growth_s, crit_s, lc.pending_stash_indices.size() if lc != null else 0]


func select_indices(indices: Array) -> void:
	if not is_instance_valid(_list):
		return
	_list.deselect_all()
	for raw_idx in indices:
		var idx := int(raw_idx)
		if idx >= 0 and idx < _list.item_count:
			_list.select(idx, false)
	_update_detail()


func get_selected_indices() -> Array[int]:
	var out: Array[int] = []
	if not is_instance_valid(_list):
		return out
	for i in _list.get_selected_items():
		out.append(int(i))
	return out


func action_set_loadout() -> bool:
	var lc: Variant = _get_lc()
	if lc == null or lc.save_service == null:
		return false
	var sel := get_selected_indices()
	if sel.is_empty():
		_status_label.text = "请先选择 1~2 件装备"
		return false
	var max_slots: int = lc.save_service.MAX_LOADOUT_SLOTS
	if sel.size() > max_slots:
		_status_label.text = "单局最多携带 %d 件装备" % max_slots
		return false
	lc.pending_stash_indices = sel.duplicate()
	_status_label.text = "已设置 %d 件开局携带装备" % sel.size()
	refresh()
	stash_changed.emit()
	return true


func action_discard_selected() -> bool:
	var lc: Variant = _get_lc()
	if lc == null or lc.save_service == null:
		return false
	var sel := get_selected_indices()
	if sel.is_empty():
		_status_label.text = "请先选择要丢弃的装备"
		return false
	sel.sort()
	for k in range(sel.size() - 1, -1, -1):
		lc.save_service.remove_stash_item_and_save(sel[k])
	lc.pending_stash_indices.clear()
	_status_label.text = "已丢弃 %d 件装备" % sel.size()
	refresh()
	stash_changed.emit()
	return true
