extends Control

const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")

var _extract_items: Array = []
var _extract_list: ItemList = null
var _extract_btn: Button = null
var _extract_status: Label = null
var _extracted: bool = false

func setup(is_win: bool) -> void:
	var stats = SOS.main.level_controller.result
	%VictoryLabel.visible = is_win
	%FailedLabel.visible = not is_win
	%WaveLabel.text = "完成波次：%d/%d" % [stats.get("wave", 0), stats.get("waves", 0)]
	%DefeatLabel.text = "消灭敌人：%d" % stats.get("defeated", 0)
	%ResLabel.text = "获取资源：%d/%d" % [stats.get("money", 0), stats.get("wood", 0)]
	%ScoreLabel.text = "最终得分：%d" % stats.get("score", 0)
	if stats.has("stage_rewards"):
		var rw: Dictionary = stats["stage_rewards"]
		var reward_lbl := Label.new()
		reward_lbl.name = "StageRewardLabel"
		reward_lbl.add_theme_font_size_override("font_size", 16)
		reward_lbl.custom_minimum_size = Vector2(380.0, 0.0)
		reward_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		reward_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		if rw.get("saved", false) == false:
			reward_lbl.text = "通关奖励：存档写入失败，本局进度未能保存！"
		else:
			var parts: Array[String] = []
			var towers: Array = rw.get("unlocked_towers", [])
			if not towers.is_empty():
				parts.append("解锁高级塔: " + ", ".join(towers))
			var achs: Array = rw.get("achievements", [])
			if not achs.is_empty():
				parts.append("获得成就: " + ", ".join(achs))
			reward_lbl.text = "通关奖励：" + (" | ".join(parts) if not parts.is_empty() else "存档已累计记录通关进度")
		%ScoreLabel.get_parent().add_child(reward_lbl)
	if is_win and stats.has("extractable_items") and (stats["extractable_items"] as Array).size() > 0:
		_build_extract_panel(stats["extractable_items"] as Array)


func _build_extract_panel(items: Array) -> void:
	_extract_items = items
	_extracted = false
	var content_vbox := %ScoreLabel.get_parent().get_parent().get_parent().get_parent()
	if not is_instance_valid(content_vbox):
		return
	var panel := PanelContainer.new()
	panel.name = "StashExtractPanel"
	panel.theme = HudPanelStyleScript.make_compact_theme(14)
	content_vbox.add_child(panel)
	content_vbox.move_child(panel, 1)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 10)
	margin.add_theme_constant_override("margin_right", 10)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 8)
	panel.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	margin.add_child(vbox)

	var hdr := Label.new()
	hdr.text = "战利品入库（胜利可免费存入 1 件至局外仓库）"
	hdr.add_theme_font_size_override("font_size", 14)
	vbox.add_child(hdr)

	_extract_list = ItemList.new()
	_extract_list.custom_minimum_size = Vector2(400.0, 74.0)
	_extract_list.add_theme_font_size_override("font_size", 13)
	var t_names := ["白", "绿", "蓝", "红", "紫", "橙"]
	for i in items.size():
		var it = items[i]
		var tier_s: String = t_names[clampi(int(it.get(&"rarity_tier")), 0, 5)]
		var title_s := str(it.get(&"title"))
		if title_s.is_empty():
			title_s = str(it.get(&"code"))
		_extract_list.add_item("[%s] %s" % [tier_s, title_s])
	if _extract_list.item_count > 0:
		_extract_list.select(0)
	vbox.add_child(_extract_list)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	vbox.add_child(row)

	var svc = SOS.main.level_controller.save_service if (is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller)) else null
	var can_add: bool = svc != null and svc.can_add_stash_item()
	_extract_btn = Button.new()
	_extract_btn.name = "ExtractToStashButton"
	_extract_btn.text = "存入局外仓库"
	_extract_btn.add_theme_font_size_override("font_size", 14)
	_extract_btn.disabled = not can_add
	_extract_btn.pressed.connect(func(): action_extract_selected())
	row.add_child(_extract_btn)

	_extract_status = Label.new()
	_extract_status.add_theme_font_size_override("font_size", 13)
	var cur_cnt: int = svc.get_stash_items().size() if svc != null else 0
	var max_cnt: int = svc.MAX_STASH_SIZE if svc != null else 24
	_extract_status.text = "仓库: %d/%d" % [cur_cnt, max_cnt] if can_add else "仓库已满 (%d/%d)" % [cur_cnt, max_cnt]
	row.add_child(_extract_status)


func action_extract_selected(idx: int = -1) -> bool:
	if _extracted or _extract_items.is_empty():
		return false
	var target_idx := idx
	if target_idx < 0 and is_instance_valid(_extract_list):
		var sel := _extract_list.get_selected_items()
		if not sel.is_empty():
			target_idx = int(sel[0])
	if target_idx < 0 or target_idx >= _extract_items.size():
		return false
	var svc = SOS.main.level_controller.save_service if (is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller)) else null
	if svc == null or not svc.stash_item_and_save(_extract_items[target_idx]):
		if is_instance_valid(_extract_status):
			_extract_status.text = "入库失败：仓库已满或存档不可写"
		return false
	_extracted = true
	if is_instance_valid(_extract_btn):
		_extract_btn.disabled = true
	if is_instance_valid(_extract_status):
		_extract_status.text = "已存入局外仓库！"
	return true

func _on_restart_pressed() -> void:
	SOS.main.level_controller.restart_current_level()

func _on_setting_pressed() -> void:
	SOS.main.level_controller.open_settings()

func _on_menu_pressed() -> void:
	SOS.main.level_controller.return_to_menu()
