class_name RoguelikeForgeOverlay
extends PanelContainer

signal forge_action_completed(action_name: StringName, success: bool)

const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")
const ItemFormatterScript = preload("res://System/item_system/item_description_formatter.gd")
const PANEL_SIZE := Vector2(580.0, 490.0)

var _recovery_button: Button
var _dust_label: Label
var _status_label: Label
var _detail_rtl: RichTextLabel
var _detail_label: RichTextLabel:
	get:
		return _detail_rtl
var _grid_scroll: ScrollContainer
var _grid_container: GridContainer
var _equipped_list: ItemList
var _legendary_recipe: OptionButton
var _selected_unit: BaseUnit = null
var _equipped_refs: Array = []
var _selected_indices: Array[int] = []
var _card_panels: Array[PanelContainer] = []


func _ready() -> void:
	visible = false
	if is_instance_valid(SystemUtil.item_system) and not SystemUtil.item_system.loot_recorded.is_connected(_on_loot_recorded):
		SystemUtil.item_system.loot_recorded.connect(_on_loot_recorded)
	theme = HudPanelStyleScript.make_compact_theme(14)
	custom_minimum_size = PANEL_SIZE
	size = PANEL_SIZE
	clip_contents = true
	add_to_group("blocks_world_input")

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	add_child(margin)

	var root_box := VBoxContainer.new()
	root_box.add_theme_constant_override("separation", 6)
	margin.add_child(root_box)

	var header := HBoxContainer.new()
	root_box.add_child(header)
	var title := Label.new()
	title.text = "神匠仓库塔 · 装备锻造"
	title.add_theme_font_size_override("font_size", 17)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title)
	_dust_label = Label.new()
	_dust_label.text = "粉尘: 0"
	_dust_label.add_theme_font_size_override("font_size", 15)
	header.add_child(_dust_label)
	_recovery_button = Button.new()
	header.add_child(_recovery_button)
	_recovery_button.mouse_entered.connect(func():
		var warehouse := _warehouse()
		if warehouse != null:
			warehouse.preview_recovery_range(true)
	)
	_recovery_button.mouse_exited.connect(_hide_recovery_preview)
	_recovery_button.pressed.connect(func():
		var warehouse := _warehouse()
		if warehouse != null and not warehouse.upgrade_recovery():
			SOS.main.message_bar.set_message("金币不足或回收已满级")
		_refresh_recovery()
	)
	var close_btn := Button.new()
	close_btn.name = "CloseForgeButton"
	close_btn.text = "关闭"
	close_btn.add_theme_font_size_override("font_size", 14)
	close_btn.pressed.connect(close_forge)
	header.add_child(close_btn)

	_grid_scroll = ScrollContainer.new()
	_grid_scroll.name = "WarehouseGridScroll"
	_grid_scroll.custom_minimum_size = Vector2(548.0, 148.0)
	_grid_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_box.add_child(_grid_scroll)

	_grid_container = GridContainer.new()
	_grid_container.name = "WarehouseGrid"
	_grid_container.columns = 4
	_grid_container.add_theme_constant_override("h_separation", 6)
	_grid_container.add_theme_constant_override("v_separation", 6)
	_grid_scroll.add_child(_grid_container)

	_detail_rtl = RichTextLabel.new()
	_detail_rtl.name = "ForgeDetailRichText"
	_detail_rtl.bbcode_enabled = true
	_detail_rtl.custom_minimum_size = Vector2(548.0, 86.0)
	_detail_rtl.add_theme_font_size_override("normal_font_size", 12)
	_detail_rtl.add_theme_font_size_override("bold_font_size", 12)
	_detail_rtl.text = "左键选中（Shift 多选），右键拿起装备点击防御塔/地面；悬停查看完整属性与合成路径"
	root_box.add_child(_detail_rtl)

	_legendary_recipe = OptionButton.new()
	_legendary_recipe.add_theme_font_size_override("font_size", 13)
	var merge_svc := load("res://System/item_system/item_merge_service.gd")
	var leg_recipes: Dictionary = merge_svc.get_legendary_recipes()
	var l_idx := 0
	for rid in leg_recipes.keys():
		var rec: Variant = leg_recipes[rid]
		var r_title := str(rec.get(&"title")) if rec is Resource else String(rid)
		_legendary_recipe.add_item("%s (%s)" % [r_title, String(rid)], l_idx)
		_legendary_recipe.set_item_metadata(l_idx, StringName(str(rid)))
		l_idx += 1
	_legendary_recipe.item_selected.connect(func(_idx: int) -> void: _update_item_detail())
	root_box.add_child(_legendary_recipe)

	var btn_row1 := HBoxContainer.new()
	btn_row1.add_theme_constant_override("separation", 6)
	root_box.add_child(btn_row1)
	for pair in [
		["一键合成", func(): action_auto_merge_all()],
		["合成选中", func(): action_merge_selected()],
		["定向锻造", func(): action_directed_upgrade()],
		["分解", func(): action_salvage_selected()],
	]:
		var btn := Button.new()
		btn.text = pair[0]
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.add_theme_font_size_override("font_size", 13)
		btn.pressed.connect(pair[1])
		btn_row1.add_child(btn)

	var btn_row2 := HBoxContainer.new()
	btn_row2.add_theme_constant_override("separation", 6)
	root_box.add_child(btn_row2)
	for pair in [
		["橙装合成", func(): action_craft_legendary()],
		["装备到选中塔", func(): action_equip_selected()],
	]:
		var btn := Button.new()
		btn.text = pair[0]
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.add_theme_font_size_override("font_size", 13)
		btn.pressed.connect(pair[1])
		btn_row2.add_child(btn)

	var eq_header := HBoxContainer.new()
	root_box.add_child(eq_header)
	var eq_lbl := Label.new()
	eq_lbl.text = "当前选中塔已装备（选中可卸下回仓库）："
	eq_lbl.add_theme_font_size_override("font_size", 13)
	eq_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	eq_header.add_child(eq_lbl)
	var unequip_btn := Button.new()
	unequip_btn.text = "卸下选中"
	unequip_btn.add_theme_font_size_override("font_size", 13)
	unequip_btn.pressed.connect(func(): action_unequip_selected())
	eq_header.add_child(unequip_btn)

	_equipped_list = ItemList.new()
	_equipped_list.custom_minimum_size = Vector2(548.0, 56.0)
	_equipped_list.add_theme_font_size_override("font_size", 13)
	root_box.add_child(_equipped_list)

	_status_label = Label.new()
	_status_label.text = ""
	_status_label.add_theme_font_size_override("font_size", 13)
	root_box.add_child(_status_label)

	_center_in_viewport()
	refresh()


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


func set_selected_unit(unit: BaseUnit) -> void:
	_selected_unit = unit
	refresh()


func _warehouse() -> WarehouseTower:
	var level = SOS.main.level_controller._cur_scene
	return level.get(&"warehouse_tower") as WarehouseTower if is_instance_valid(level) else null


func _refresh_recovery() -> void:
	var tower := _warehouse()
	_recovery_button.visible = tower != null
	if tower == null:
		return
	_recovery_button.disabled = tower.recovery_level >= 3
	var ranges: Array = ItemSystem.Balance.section("recovery").get("ranges", [18, 36, -1])
	var radius := float(ranges[mini(tower.recovery_level, 2)])
	_recovery_button.tooltip_text = "升级后覆盖 %.0f 米 · 只回收怪物掉落" % radius if radius >= 0.0 else "全图回收 · 只回收怪物掉落"
	_recovery_button.text = "自动回收 Lv.3" if _recovery_button.disabled else "回收 Lv.%d · %d 金" % [tower.recovery_level + 1, tower.recovery_cost()]


func _exit_tree() -> void:
	if is_instance_valid(SystemUtil.item_system) and SystemUtil.item_system.loot_recorded.is_connected(_on_loot_recorded):
		SystemUtil.item_system.loot_recorded.disconnect(_on_loot_recorded)


func _on_loot_recorded(action: StringName, _item: Variant) -> void:
	if action == &"auto_pickup" and visible:
		refresh()


func open_forge() -> void:
	var ui = preload("res://Scripts/utils/BattleInput.gd").ui()
	if not is_instance_valid(self) or ui == null or not ui.acquire(self, &"panel", close_forge):
		return
	_refresh_recovery()
	refresh()
	visible = true
	_center_in_viewport()
	call_deferred(&"_center_in_viewport")


func _hide_recovery_preview() -> void:
	var warehouse := _warehouse()
	if warehouse != null:
		warehouse.preview_recovery_range(false)


func close_forge() -> void:
	_hide_recovery_preview()
	visible = false
	var ui = preload("res://Scripts/utils/BattleInput.gd").ui()
	if ui != null:
		ui.release(self)


func set_ui_suspended(is_suspended: bool) -> void:
	visible = not is_suspended
	if is_suspended:
		_hide_recovery_preview()


func toggle_forge() -> void:
	if visible:
		close_forge()
	else:
		open_forge()


func _make_card_style(tier: int, selected: bool) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(0.14, 0.17, 0.22, 0.92) if selected else Color(0.10, 0.12, 0.15, 0.88)
	sb.border_width_left = 2
	sb.border_width_right = 2
	sb.border_width_top = 2
	sb.border_width_bottom = 2
	if selected:
		sb.border_color = Color(0.98, 0.80, 0.08, 1.0)
	else:
		sb.border_color = Color.from_string(ItemFormatterScript.get_rarity_color(tier), Color.GRAY)
	sb.set_corner_radius_all(5)
	return sb


func _resolve_icon(icon_path: String) -> Texture2D:
	if not icon_path.is_empty() and icon_path.begins_with("res://") and ResourceLoader.exists(icon_path):
		var tex := load(icon_path)
		if tex is Texture2D:
			return tex as Texture2D
	return preload("res://icon.svg")


func refresh() -> void:
	if not is_instance_valid(_grid_container) or not is_instance_valid(SystemUtil.item_system):
		return
	for child in _grid_container.get_children():
		child.queue_free()
	_card_panels.clear()
	var items: Array = SystemUtil.item_system.backpack_items
	var valid_sel: Array[int] = []
	for idx in _selected_indices:
		if idx >= 0 and idx < items.size():
			valid_sel.append(idx)
	_selected_indices = valid_sel

	for i in items.size():
		var it: ItemResource = items[i]
		var card := _build_item_card(i, it)
		_grid_container.add_child(card)
		_card_panels.append(card)
	_dust_label.text = "粉尘: %d" % SystemUtil.item_system.dust_balance
	_refresh_equipped_list()
	_update_item_detail()


func _build_item_card(idx: int, it: ItemResource) -> PanelContainer:
	var card := PanelContainer.new()
	card.custom_minimum_size = Vector2(128.0, 60.0)
	card.mouse_filter = Control.MOUSE_FILTER_STOP
	var tier: int = ItemFormatterScript.get_rarity_tier(it)
	card.add_theme_stylebox_override("panel", _make_card_style(tier, _selected_indices.has(idx)))

	var m := MarginContainer.new()
	m.mouse_filter = Control.MOUSE_FILTER_IGNORE
	m.add_theme_constant_override("margin_left", 5)
	m.add_theme_constant_override("margin_right", 5)
	m.add_theme_constant_override("margin_top", 4)
	m.add_theme_constant_override("margin_bottom", 4)
	card.add_child(m)

	var hbox := HBoxContainer.new()
	hbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hbox.add_theme_constant_override("separation", 5)
	m.add_child(hbox)

	var tex_rect := TextureRect.new()
	tex_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tex_rect.custom_minimum_size = Vector2(28.0, 28.0)
	tex_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	tex_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	tex_rect.texture = _resolve_icon(it.icon_path if it != null else "")
	hbox.add_child(tex_rect)

	var vbox := VBoxContainer.new()
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 1)
	hbox.add_child(vbox)

	var name_lbl := Label.new()
	name_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	name_lbl.text = ItemFormatterScript.get_short_name(it, 5)
	name_lbl.add_theme_font_size_override("font_size", 12)
	name_lbl.add_theme_color_override("font_color", Color.from_string(ItemFormatterScript.get_rarity_color(tier), Color.WHITE))
	vbox.add_child(name_lbl)

	var tier_lbl := Label.new()
	tier_lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	tier_lbl.text = "[%s]" % ItemFormatterScript.get_rarity_short(tier)
	tier_lbl.add_theme_font_size_override("font_size", 11)
	tier_lbl.add_theme_color_override("font_color", Color(0.75, 0.80, 0.88, 1.0))
	vbox.add_child(tier_lbl)

	card.gui_input.connect(func(ev: InputEvent) -> void:
		if ev is InputEventMouseButton and ev.pressed:
			var mb := ev as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT:
				card.accept_event()
				_on_card_left_clicked(idx, mb.shift_pressed or mb.ctrl_pressed)
			elif mb.button_index == MOUSE_BUTTON_RIGHT:
				card.accept_event()
				var ui = preload("res://Scripts/utils/BattleInput.gd").ui()
				if ui != null:
					ui.consume_press(mb)
				_on_card_right_clicked(idx)
	)
	card.mouse_entered.connect(func() -> void:
		if is_instance_valid(_detail_rtl) and it != null:
			_detail_rtl.text = ItemFormatterScript.format_item_bbcode(it)
	)
	return card


func _on_card_left_clicked(idx: int, multi: bool) -> void:
	if multi:
		if _selected_indices.has(idx):
			_selected_indices.erase(idx)
		else:
			_selected_indices.append(idx)
	else:
		_selected_indices = [idx]
	_refresh_card_highlights()
	_update_item_detail()


func _on_card_right_clicked(idx: int) -> void:
	var lvl: Node = SOS.main.level_controller._cur_scene if (is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller)) else null
	var tc: Variant = lvl.get(&"item_transfer_controller") if is_instance_valid(lvl) else null
	if is_instance_valid(tc):
		tc.begin_transfer_from_backpack(idx)


func _refresh_card_highlights() -> void:
	if not is_instance_valid(SystemUtil.item_system):
		return
	var items: Array = SystemUtil.item_system.backpack_items
	for i in _card_panels.size():
		if i < items.size() and is_instance_valid(_card_panels[i]):
			var tier: int = ItemFormatterScript.get_rarity_tier(items[i])
			_card_panels[i].add_theme_stylebox_override("panel", _make_card_style(tier, _selected_indices.has(i)))


func _refresh_equipped_list() -> void:
	if not is_instance_valid(_equipped_list):
		return
	_equipped_list.clear()
	_equipped_refs.clear()
	if not is_instance_valid(_selected_unit) or not _selected_unit.is_alive():
		return
	for eq in _selected_unit.item_map.values():
		if not is_instance_valid(eq):
			continue
		_equipped_refs.append(eq)
		var tier: int = ItemFormatterScript.get_rarity_tier(eq)
		var tier_str: String = ItemFormatterScript.get_rarity_short(tier)
		var title_s: String = ItemFormatterScript.get_display_name(eq)
		var lv_s := " Lv.%d" % int(eq.get(&"equip_level")) if eq.get(&"is_growth_equip") == true else ""
		_equipped_list.add_item("[%s] %s%s" % [tier_str, title_s, lv_s])


func _get_selected_legendary_dust_cost() -> int:
	if is_instance_valid(_legendary_recipe) and _legendary_recipe.item_count > 0:
		var sel_idx := maxi(0, _legendary_recipe.selected)
		var recipe_id: StringName = _legendary_recipe.get_item_metadata(sel_idx)
		var rec: Resource = load("res://System/combat/content_registry.gd").get_legendary_item_recipe(recipe_id)
		if rec != null:
			return int(rec.get(&"dust_cost"))
	return 80


func _update_item_detail() -> void:
	if not is_instance_valid(_detail_rtl) or not is_instance_valid(SystemUtil.item_system):
		return
	var sel := get_selected_indices()
	if sel.is_empty() or sel[0] >= SystemUtil.item_system.backpack_items.size():
		_detail_rtl.text = "左键选中（Shift 多选），右键拿起装备点击防御塔/地面；三合一:同阶×3；定向:主胚+同阶×2+25尘；橙装:2紫+%d尘" % _get_selected_legendary_dust_cost()
		return
	var it: ItemResource = SystemUtil.item_system.backpack_items[sel[0]]
	_detail_rtl.text = ItemFormatterScript.format_item_bbcode(it)


func select_indices(indices: Array) -> void:
	_selected_indices.clear()
	var count := SystemUtil.item_system.backpack_items.size() if is_instance_valid(SystemUtil.item_system) else 0
	for raw_idx in indices:
		var idx := int(raw_idx)
		if idx >= 0 and idx < count and not _selected_indices.has(idx):
			_selected_indices.append(idx)
	_refresh_card_highlights()
	_update_item_detail()


func get_selected_indices() -> Array[int]:
	return _selected_indices.duplicate()


func _get_combat_context():
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
		var lvl := SOS.main.level_controller._cur_scene as Level
		if is_instance_valid(lvl):
			return lvl.combat_context
	return null


func action_auto_merge_all() -> int:
	var count := SystemUtil.item_system.auto_merge_all_in_backpack() if is_instance_valid(SystemUtil.item_system) else 0
	_selected_indices.clear()
	_status_label.text = "一键合成完成：共合成 %d 次！" % count if count > 0 else "暂无可三合一的同阶装备"
	refresh()
	forge_action_completed.emit(&"auto_merge_all", count > 0)
	return count


func action_merge_selected() -> bool:
	var sel := get_selected_indices()
	if sel.size() == 2 and is_instance_valid(SystemUtil.item_system):
		var items: Array = SystemUtil.item_system.backpack_items
		if sel[0] >= 0 and sel[1] >= 0 and sel[0] < items.size() and sel[1] < items.size():
			var a: ItemResource = items[sel[0]] as ItemResource
			var b: ItemResource = items[sel[1]] as ItemResource
			if a != null and b != null and a.rarity_tier == 4 and b.rarity_tier == 4:
				return action_craft_legendary()
	return action_merge_three()


func action_merge_three() -> bool:
	var sel := get_selected_indices()
	var out = SystemUtil.item_system.merge_three_from_backpack(sel, _get_combat_context()) if is_instance_valid(SystemUtil.item_system) else null
	var ok := out != null
	if ok:
		_selected_indices.clear()
	_status_label.text = "三合一升品成功！" if ok else "请选择 3 件同品阶装备进行合成"
	refresh()
	forge_action_completed.emit(&"merge_three", ok)
	return ok


func action_directed_upgrade() -> bool:
	var sel := get_selected_indices()
	if sel.size() != 3 or not is_instance_valid(SystemUtil.item_system):
		_status_label.text = "请选择 3 件同阶装备（首件为主胚，消耗 25 粉尘）"
		forge_action_completed.emit(&"directed_upgrade", false)
		return false
	var sacs: Array[int] = [sel[1], sel[2]]
	var out = SystemUtil.item_system.directed_forge_from_backpack(sel[0], sacs, 25)
	var ok := out != null
	if ok:
		_selected_indices.clear()
	_status_label.text = "定向锻造成功（已保留主词条）！" if ok else "定向锻造失败：需 3 件同阶装备且粉尘 >= 25"
	refresh()
	forge_action_completed.emit(&"directed_upgrade", ok)
	return ok


func action_salvage_selected() -> bool:
	var sel := get_selected_indices()
	if sel.is_empty() or not is_instance_valid(SystemUtil.item_system):
		_status_label.text = "请先选中要分解的装备"
		forge_action_completed.emit(&"salvage", false)
		return false
	sel.sort()
	var total := 0
	for i in range(sel.size() - 1, -1, -1):
		total += SystemUtil.item_system.salvage_from_backpack(sel[i], _get_combat_context())
	var ok := total > 0
	if ok:
		_selected_indices.clear()
	_status_label.text = "分解获得 %d 粉尘" % total if ok else "分解失败"
	refresh()
	forge_action_completed.emit(&"salvage", ok)
	return ok


func action_craft_legendary() -> bool:
	var sel := get_selected_indices()
	var recipe_id: StringName = _legendary_recipe.get_item_metadata(_legendary_recipe.selected)
	var rec: Resource = load("res://System/combat/content_registry.gd").get_legendary_item_recipe(recipe_id)
	var req_dust: int = int(rec.get(&"dust_cost")) if rec != null else 80
	if SOS.main.level_controller.campaign_active and SOS.main.player_controller.wood < 6:
		_status_label.text = "橙装合成需要 6 木材"
		return false
	if sel.size() != 2 or not is_instance_valid(SystemUtil.item_system):
		_status_label.text = "请选择 2 件紫色装备（消耗 %d 粉尘）" % req_dust
		forge_action_completed.emit(&"craft_legendary", false)
		return false
	var out = SystemUtil.item_system.craft_legendary_from_backpack(sel[0], sel[1], recipe_id, -1)
	var ok := out != null
	if ok:
		_selected_indices.clear()
	_status_label.text = "橙装合成成功：%s！" % (out.title if ok else "") if ok else "橙装合成失败：需 2 件紫装且粉尘 >= %d" % req_dust
	refresh()
	forge_action_completed.emit(&"craft_legendary", ok)
	return ok


func action_unequip_selected(eq_idx: int = -1) -> bool:
	if not is_instance_valid(_selected_unit) or not _selected_unit.is_alive() or not is_instance_valid(SystemUtil.item_system):
		_status_label.text = "请先选中一座己方防御塔"
		forge_action_completed.emit(&"unequip", false)
		return false
	var idx := eq_idx
	if idx < 0 and is_instance_valid(_equipped_list):
		var sel := _equipped_list.get_selected_items()
		if not sel.is_empty():
			idx = int(sel[0])
	if idx < 0 or idx >= _equipped_refs.size():
		_status_label.text = "请在下方已装备列表选中一件装备"
		forge_action_completed.emit(&"unequip", false)
		return false
	var target_item: Item = _equipped_refs[idx] as Item
	var ok: bool = SystemUtil.item_system.unequip_item_to_backpack(target_item, _selected_unit)
	_status_label.text = "已卸下装备并放回仓库" if ok else "卸下失败"
	refresh()
	forge_action_completed.emit(&"unequip", ok)
	return ok


func action_equip_selected() -> bool:
	var sel := get_selected_indices()
	if sel.is_empty() or not is_instance_valid(_selected_unit) or not _selected_unit.is_alive() or not is_instance_valid(SystemUtil.item_system):
		_status_label.text = "请先选中一座己方塔与 1 件仓库装备"
		forge_action_completed.emit(&"equip", false)
		return false
	var idx := sel[0]
	if idx < 0 or idx >= SystemUtil.item_system.backpack_items.size():
		return false
	var item_res: ItemResource = SystemUtil.item_system.backpack_items[idx]
	if SystemUtil.item_system.grant_item(_selected_unit, item_res) != null:
		SystemUtil.item_system.backpack_items.remove_at(idx)
		_selected_indices.clear()
		_status_label.text = "已装备到当前选中塔！"
		refresh()
		forge_action_completed.emit(&"equip", true)
		return true
	_status_label.text = "装备失败：槽位未解锁、已满或已有同类装备"
	forge_action_completed.emit(&"equip", false)
	return false
