class_name PopulationHud
extends PanelContainer

const PopulationCapServiceScript := preload("res://System/combat/population_cap_service.gd")
const HudPanelStyleScript := preload("res://Components/hud/hud_panel_style.gd")

var _pop_label: Label
var _grace_label: Label
var _bound_service: PopulationCapServiceScript = null
var _loop_mode: bool = false


func _ready() -> void:
	theme = HudPanelStyleScript.make_compact_theme(15)
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 8)
	margin.add_theme_constant_override("margin_right", 8)
	margin.add_theme_constant_override("margin_top", 4)
	margin.add_theme_constant_override("margin_bottom", 4)
	add_child(margin)
	var box := VBoxContainer.new()
	margin.add_child(box)
	_pop_label = Label.new()
	_pop_label.text = "全屏人口: 0 / 50"
	_pop_label.add_theme_font_size_override("font_size", 15)
	box.add_child(_pop_label)
	_grace_label = Label.new()
	_grace_label.visible = false
	_grace_label.add_theme_font_size_override("font_size", 13)
	_grace_label.modulate = Color(1.0, 0.25, 0.25)
	box.add_child(_grace_label)


func bind_service(service: PopulationCapServiceScript) -> void:
	if _bound_service == service:
		return
	_bound_service = service
	if service == null:
		return
	if not service.population_changed.is_connected(_on_population_changed):
		service.population_changed.connect(_on_population_changed)
	if not service.grace_warning_updated.is_connected(_on_grace_warning_updated):
		service.grace_warning_updated.connect(_on_grace_warning_updated)
	_on_population_changed(service.current_population, service.max_population)


func set_loop_mode(enabled: bool) -> void:
	_loop_mode = enabled
	if _bound_service != null:
		_on_population_changed(_bound_service.current_population, _bound_service.max_population)


func _on_population_changed(current: int, max_pop: int) -> void:
	if _pop_label != null:
		var prefix := "全屏人口(循环)" if _loop_mode else "全屏人口"
		_pop_label.text = "%s: %d / %d" % [prefix, current, max_pop]
		_pop_label.modulate = Color(1.0, 0.3, 0.3) if current >= max_pop else (Color(1.0, 0.85, 0.3) if current >= int(max_pop * 0.7) else Color.WHITE)


func _on_grace_warning_updated(remaining: float, active: bool) -> void:
	if _grace_label != null:
		_grace_label.visible = active
		if active:
			_grace_label.text = "警告！人口超限，%.1fs 后防线崩溃！" % remaining
