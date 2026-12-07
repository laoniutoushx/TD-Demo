extends PanelContainer

const Balance = preload("res://System/combat/balance_profile.gd")
const SECTIONS := {"economy": "经济", "deities": "神明", "ordinary": "普通卡", "drops": "掉落", "equipment": "装备", "recovery": "自动回收", "towers": "防御塔", "waves": "波次", "simulation": "塔组策略"}
var _editors: Dictionary = {}
var _status: Label
var _report: TextEdit
var _chart: Control
var _chart_rows: Array = []
var _stage: SpinBox
var _runs: SpinBox
var _seed: SpinBox
var _strategy: OptionButton
var _pid := -1
var _request_path := ""
var _poll := 0.0


func _ready() -> void:
	set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	offset_left = 36
	offset_top = 36
	offset_right = -36
	offset_bottom = -36
	var layout := VBoxContainer.new()
	add_child(layout)
	var header := HBoxContainer.new()
	layout.add_child(header)
	_button(header, "关闭", close)
	_button(header, "确认并保存", _save)
	_button(header, "载入已保存", func(): _load_profile(Balance.load_saved()))
	_button(header, "恢复正式默认草稿", func(): _load_profile(Balance.defaults()))
	_button(header, "导出草稿", _export_profile)
	_button(header, "导入 JSON", _import_profile)
	_status = Label.new()
	layout.add_child(_status)
	var tabs := TabContainer.new()
	tabs.size_flags_vertical = Control.SIZE_EXPAND_FILL
	layout.add_child(tabs)
	for key in SECTIONS:
		var editor := TextEdit.new()
		editor.name = SECTIONS[key]
		tabs.add_child(editor)
		_editors[key] = editor
	var simulation := VBoxContainer.new()
	simulation.name = "逐波模拟"
	tabs.add_child(simulation)
	var options := HBoxContainer.new()
	simulation.add_child(options)
	_stage = _number(options, "关卡", 1, 2, 1)
	_runs = _number(options, "局数", 1, 500, 30)
	_seed = _number(options, "种子", 0, 2147483647, 42)
	_strategy = OptionButton.new()
	for name in ["balanced", "sniper", "splash", "elemental", "control", "economy", "all"]:
		_strategy.add_item(name)
	options.add_child(_strategy)
	_button(options, "运行正式模拟", _simulate)
	_button(options, "取消模拟", _cancel_simulation)
	_chart = Control.new()
	_chart.custom_minimum_size = Vector2(0, 174)
	_chart.draw.connect(_draw_chart)
	simulation.add_child(_chart)
	_report = TextEdit.new()
	_report.editable = false
	_report.size_flags_vertical = Control.SIZE_EXPAND_FILL
	simulation.add_child(_report)
	_load_profile(Balance.load_saved())
	hide()


func open() -> void:
	if SOS.main.level_controller.game_ui.acquire(self, &"panel", close):
		show()


func close() -> void:
	hide()
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and is_instance_valid(SOS.main.level_controller.game_ui):
		SOS.main.level_controller.game_ui.release(self)


func _button(parent: Control, caption: String, action: Callable) -> void:
	var button := Button.new()
	button.text = caption
	parent.add_child(button)
	button.pressed.connect(action)


func _number(parent: Control, caption: String, lo: int, hi: int, initial: int) -> SpinBox:
	var label := Label.new()
	label.text = caption
	parent.add_child(label)
	var number := SpinBox.new()
	number.min_value = lo
	number.max_value = hi
	number.value = initial
	parent.add_child(number)
	return number


func _load_profile(profile: Dictionary) -> void:
	for key in _editors:
		_editors[key].text = JSON.stringify(profile[key], "  ")
	_status.text = "保存后从下次开局生效。模拟可运行当前草稿。"


func _draft() -> Dictionary:
	var profile := {"schema_version": 1}
	for key in _editors:
		var parser := JSON.new()
		if parser.parse(_editors[key].text) != OK:
			_status.text = "%s · 第 %d 行：%s" % [SECTIONS[key], parser.get_error_line(), parser.get_error_message()]
			return {}
		profile[key] = parser.data
	var problem := Balance.validate(profile)
	if not problem.is_empty():
		_status.text = problem
		return {}
	return profile


func _save() -> void:
	var profile := _draft()
	if not profile.is_empty():
		_status.text = "已保存，下次开局生效。" if Balance.save(profile) == OK else "保存失败。"


func _choose_file(mode: FileDialog.FileMode, action: Callable) -> void:
	var dialog := FileDialog.new()
	dialog.access = FileDialog.ACCESS_FILESYSTEM
	dialog.file_mode = mode
	dialog.add_filter("*.json", "JSON")
	add_child(dialog)
	dialog.file_selected.connect(func(path):
		action.call(path)
		dialog.queue_free()
	)
	dialog.canceled.connect(dialog.queue_free)
	dialog.popup_centered_ratio(0.68)


func _export_profile() -> void:
	var profile := _draft()
	if not profile.is_empty():
		_choose_file(FileDialog.FILE_MODE_SAVE_FILE, func(path):
			var file := FileAccess.open(path, FileAccess.WRITE)
			if file != null:
				file.store_string(JSON.stringify(profile, "  "))
				_status.text = "已导出 " + path
			else:
				_status.text = "导出失败。"
		)


func _import_profile() -> void:
	_choose_file(FileDialog.FILE_MODE_OPEN_FILE, func(path):
		var profile := Balance._read(path)
		var problem := Balance.validate(profile)
		if problem.is_empty():
			_load_profile(profile)
		else:
			_status.text = problem
	)


func _simulate() -> void:
	if _pid > 0:
		return
	var profile := _draft()
	if profile.is_empty():
		return
	var directory := ProjectSettings.globalize_path("user://balance_profiles")
	DirAccess.make_dir_recursive_absolute(directory)
	_request_path = directory.path_join("simulation-%d.json" % Time.get_ticks_usec())
	var file := FileAccess.open(_request_path, FileAccess.WRITE)
	if file == null:
		_status.text = "创建模拟任务失败。"
		return
	file.store_string(JSON.stringify({"profile": profile, "stage": int(_stage.value), "runs": int(_runs.value), "seed": int(_seed.value), "strategy": _strategy.text, "write_progress": true}))
	file.close()
	var args := PackedStringArray(["--headless", "--fixed-fps", "60", "--log-file", _request_path + ".log"])
	if OS.has_feature("editor"):
		args.append_array(["--path", ProjectSettings.globalize_path("res://")])
	args.append_array(["--", "--balance-scenario=" + _request_path])
	_pid = OS.create_process(OS.get_executable_path(), args)
	_status.text = "正在模拟…" if _pid > 0 else "无法启动无头模拟。"


func _process(delta: float) -> void:
	if _pid <= 0:
		return
	_poll += delta
	if _poll < 0.5:
		return
	_poll = 0.0
	if OS.is_process_running(_pid):
		var progress := Balance._read(_request_path + ".progress.json")
		if not progress.is_empty():
			_status.text = "正在模拟… %d / %d 局" % [progress.done, progress.total]
		return
	_pid = -1
	var path := _request_path + ".result.json"
	var data := Balance._read(path)
	if data.is_empty():
		_status.text = "模拟未输出报告。"
		return
	var lines := PackedStringArray(["波次 | 到达 | P10 | P50 | P90 | 最低 | 最高"])
	for row in data.get("summary", []):
		if int(row.complete) == 0:
			lines.append("%s · %d | %d | 无完整样本" % [row.get("strategy", ""), row.wave, row.reached])
		else:
			lines.append("%s · %d | %d | %.1f | %.1f | %.1f | %.1f | %.1f" % [row.get("strategy", ""), row.wave, row.reached, row.p10, row.p50, row.p90, row.min.dps, row.max.dps])
	_report.text = "\n".join(lines)
	var groups: Array = data.get("summary", [])
	var group: String = groups[0].get("strategy", "") if not groups.is_empty() else ""
	_chart_rows = groups.filter(func(row): return row.complete > 0 and row.strategy == group)
	_chart.queue_redraw()
	_status.text = "包含边界种子与行动记录的完整报告已保存至 " + path


func _cancel_simulation() -> void:
	if _pid > 0 and OS.is_process_running(_pid):
		OS.kill(_pid)
		_pid = -1
		_status.text = "已取消模拟。"


func _draw_chart() -> void:
	if _chart_rows.is_empty():
		return
	var font := ThemeDB.fallback_font
	var group: String = _chart_rows[0].strategy
	_chart.draw_string(font, Vector2(12, 15), "%s · 实战 DPS   P10 / P50 / P90" % group, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color.WHITE)
	var chart := Rect2(Vector2(38, 25), _chart.size - Vector2(52, 46))
	var high := 1.0
	for row in _chart_rows:
		high = maxf(high, float(row.p90))
	var last_wave := maxi(1, int(_chart_rows.back().wave))
	_chart.draw_rect(chart, Color("#193039"))
	_chart.draw_string(font, chart.position + Vector2(3, 14), "%.0f" % high, HORIZONTAL_ALIGNMENT_LEFT, -1, 12)
	var lines := ["p10", "p50", "p90"]
	var colors := [Color("#8ad5ff"), Color("#ffed86"), Color("#94e7ac")]
	for index in lines.size():
		var points := PackedVector2Array()
		for row in _chart_rows:
			var x := chart.position.x + float(row.wave) / last_wave * chart.size.x
			var y := chart.end.y - float(row[lines[index]]) / high * chart.size.y
			points.append(Vector2(x, y))
		if points.size() > 1:
			_chart.draw_polyline(points, colors[index], 2.0, true)
		for point in points:
			_chart.draw_circle(point, 2.5, colors[index], true)
