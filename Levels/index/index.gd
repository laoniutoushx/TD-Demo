extends Control

@onready var index_ui: Control = %IndexUi
@onready var subviewport: SubViewport = %SubViewport
@onready var bg_level: Node3D = %BGLevel
@onready var bgm_player: AudioStreamPlayer2D = $BGMPlayer

var _drift_time: float = 0.0
var _showcase_cam: Camera3D = null
var _cam_base_pos: Vector3 = Vector3.ZERO
var _cam_base_rot: Vector3 = Vector3.ZERO


func _ready() -> void:
	SOS.main.apply_graphics(self)
	index_ui._hide()
	var prototype_button := Button.new()
	prototype_button.theme = HudPanelStyleScript.make_compact_theme(15)
	prototype_button.text = "五波战斗原型"
	prototype_button.add_theme_font_size_override("font_size", 15)
	add_child(prototype_button)
	prototype_button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	prototype_button.offset_top = 16.0
	prototype_button.offset_right = -20.0
	prototype_button.offset_left = -180.0
	prototype_button.offset_bottom = 52.0
	prototype_button.pressed.connect(SOS.main.level_controller.start_prototype)

	_build_save_and_stage_panel()

	if bg_level:
		_showcase_cam = bg_level.get_node_or_null("Camera3D") as Camera3D
		if _showcase_cam:
			_cam_base_pos = _showcase_cam.position
			_cam_base_rot = _showcase_cam.rotation_degrees

	SignalBus.bgm_volume_changed.connect(_on_bgm_volume_changed)
	if bgm_player:
		bgm_player.bus = "Music"
		bgm_player.volume_db = 0.0

	await _wait_for_rendering_with_feedback()
	_show_ui_smoothly()


func _process(delta: float) -> void:
	if _showcase_cam == null:
		return
	_drift_time += delta
	_showcase_cam.position = _cam_base_pos + Vector3(
		sin(_drift_time * 0.16) * 0.45,
		sin(_drift_time * 0.22) * 0.12,
		cos(_drift_time * 0.13) * 0.30
	)
	_showcase_cam.rotation_degrees = _cam_base_rot + Vector3(
		sin(_drift_time * 0.19) * 0.35,
		sin(_drift_time * 0.14) * 0.85,
		0.0
	)


func _exit_tree() -> void:
	if SignalBus.bgm_volume_changed.is_connected(_on_bgm_volume_changed):
		SignalBus.bgm_volume_changed.disconnect(_on_bgm_volume_changed)


const ContentRegistryScript = preload("res://System/combat/content_registry.gd")
const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")
const MetaStashOverlayScript = preload("res://Components/hud/meta_stash_overlay.gd")

var _save_summary_label: Label = null
var _stage2_button: Button = null
var _campaign_list_box: VBoxContainer = null
var _campaign_buttons: Array[Dictionary] = []  # [{"button": Button, "stage_id": int, "campaign_id": StringName, "title": String}]
var _stash_overlay: Control = null


func _build_save_and_stage_panel() -> void:
	var panel := PanelContainer.new()
	panel.name = "SaveAndStagePanel"
	panel.theme = HudPanelStyleScript.make_compact_theme(15)
	add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	panel.offset_left = -480.0
	panel.offset_right = -20.0
	panel.offset_top = 64.0
	panel.custom_minimum_size = Vector2(460.0, 160.0)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	panel.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	margin.add_child(vbox)
	_save_summary_label = Label.new()
	_save_summary_label.add_theme_font_size_override("font_size", 15)
	_save_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vbox.add_child(_save_summary_label)

	var slot_row := HBoxContainer.new()
	slot_row.add_theme_constant_override("separation", 6)
	vbox.add_child(slot_row)
	for sid in [1, 2, 3]:
		var btn := Button.new()
		btn.text = "档案 %d" % sid
		btn.add_theme_font_size_override("font_size", 14)
		btn.pressed.connect(func() -> void:
			if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.save_service != null:
				SOS.main.level_controller.save_service.load_slot(sid)
				SOS.main.level_controller.pending_stash_indices.clear()
				_refresh_save_panel()
				if is_instance_valid(_stash_overlay) and _stash_overlay.visible:
					_stash_overlay.refresh()
		)
		slot_row.add_child(btn)

	var stash_btn := Button.new()
	stash_btn.name = "OpenStashButton"
	stash_btn.text = "局外仓库"
	stash_btn.add_theme_font_size_override("font_size", 14)
	stash_btn.pressed.connect(func() -> void:
		if is_instance_valid(_stash_overlay):
			_stash_overlay.open_stash()
	)
	slot_row.add_child(stash_btn)

	_campaign_list_box = VBoxContainer.new()
	_campaign_list_box.name = "CampaignEntryList"
	_campaign_list_box.add_theme_constant_override("separation", 6)
	vbox.add_child(_campaign_list_box)
	var stash_layer := CanvasLayer.new()
	stash_layer.layer = 150
	add_child(stash_layer)
	_stash_overlay = MetaStashOverlayScript.new()
	_stash_overlay.z_index = 200
	stash_layer.add_child(_stash_overlay)
	_stash_overlay.stash_changed.connect(_refresh_save_panel)
	var balance_lab = preload("res://Components/hud/balance_lab.gd").new()
	stash_layer.add_child(balance_lab)
	var lab_button := Button.new()
	lab_button.text = "平衡实验室"
	slot_row.add_child(lab_button)
	lab_button.pressed.connect(balance_lab.open)
	refresh_campaign_entries()


func refresh_campaign_entries() -> void:
	if not is_instance_valid(_campaign_list_box):
		return
	for child in _campaign_list_box.get_children():
		child.queue_free()
	_campaign_buttons.clear()
	_stage2_button = null

	var has_stage1_btn := false
	var has_stage2_def := false
	for camp in ContentRegistryScript.get_campaigns_sorted():
		var cid := StringName(str(camp.get(&"campaign_id")))
		var sid := int(camp.get(&"stage_id"))
		var title := str(camp.get(&"title"))
		if title.is_empty():
			title = "第 %d 关 (%s)" % [sid, String(cid)]
		if sid == 2:
			has_stage2_def = true
		var btn := Button.new()
		btn.add_theme_font_size_override("font_size", 15)
		if sid == 1 and not has_stage1_btn:
			btn.name = "Campaign20Button"
			has_stage1_btn = true
		elif sid == 2 and _stage2_button == null:
			btn.name = "Stage2Button"
		else:
			btn.name = "CampaignEntry_%s" % String(cid)
		btn.pressed.connect(func() -> void:
			if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
				SOS.main.level_controller.start_campaign_20(sid, cid)
		)
		_campaign_list_box.add_child(btn)
		if sid == 2 and _stage2_button == null:
			_stage2_button = btn
		_campaign_buttons.append({"button": btn, "stage_id": sid, "campaign_id": cid, "title": title})

	if not has_stage2_def:
		_stage2_button = Button.new()
		_stage2_button.name = "Stage2Button"
		_stage2_button.add_theme_font_size_override("font_size", 15)
		_stage2_button.pressed.connect(func() -> void:
			if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
				SOS.main.level_controller.start_campaign_20(2)
		)
		_campaign_list_box.add_child(_stage2_button)
		_campaign_buttons.append({"button": _stage2_button, "stage_id": 2, "campaign_id": &"", "title": "第 2 关：神域余烬 (20波)"})

	_refresh_save_panel()


func _refresh_save_panel() -> void:
	if not is_instance_valid(SOS.main) or not is_instance_valid(SOS.main.level_controller) or SOS.main.level_controller.save_service == null:
		return
	var svc = SOS.main.level_controller.save_service
	var p: Dictionary = svc.profile
	if is_instance_valid(_save_summary_label):
		var loadout_cnt: int = SOS.main.level_controller.pending_stash_indices.size()
		_save_summary_label.text = "%s | 通关:%d | 解锁塔:%d | 成就:%d | 仓库:%d (携:%d)" % [
			str(p.get("profile_name", "档案 1")),
			int(p.get("total_clears", 0)),
			(p.get("unlocked_towers", []) as Array).size(),
			(p.get("achievements", []) as Array).size(),
			(p.get("stash_items", []) as Array).size(),
			loadout_cnt,
		]
	for entry in _campaign_buttons:
		var btn: Button = entry.get("button") as Button
		if not is_instance_valid(btn):
			continue
		var sid := int(entry.get("stage_id", 1))
		var title := str(entry.get("title", "关卡"))
		var unlocked: bool = svc.is_stage_unlocked(sid)
		btn.disabled = not unlocked
		btn.text = title if unlocked else "%s（通关第 %d 关解锁）" % [title, maxi(1, sid - 1)]


func _on_bgm_volume_changed(_value: float) -> void:
	if bgm_player:
		bgm_player.volume_db = 0.0


func _wait_for_rendering_with_feedback() -> void:
	await get_tree().process_frame
	if subviewport:
		subviewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	for i in range(6):
		await get_tree().process_frame
	while subviewport and subviewport.get_texture() == null:
		await get_tree().process_frame
	await get_tree().create_timer(0.1).timeout


func _show_ui_smoothly() -> void:
	index_ui.modulate.a = 0.0
	index_ui._show()
	var tween := create_tween()
	tween.tween_property(index_ui, "modulate:a", 1.0, 0.32).set_ease(Tween.EASE_OUT).set_trans(Tween.TRANS_QUAD)
