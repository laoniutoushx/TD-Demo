extends RefCounted


static func make_compact_theme(base_font_size: int = 15) -> Theme:
	var t := Theme.new()
	t.default_font_size = base_font_size

	var panel_sb := StyleBoxFlat.new()
	panel_sb.bg_color = Color(0.08, 0.10, 0.14, 0.94)
	panel_sb.border_color = Color(0.72, 0.60, 0.34, 0.90)
	panel_sb.set_border_width_all(2)
	panel_sb.set_corner_radius_all(6)
	panel_sb.set_content_margin_all(10)
	t.set_stylebox("panel", "PanelContainer", panel_sb)

	var btn_norm := StyleBoxFlat.new()
	btn_norm.bg_color = Color(0.18, 0.22, 0.28, 0.96)
	btn_norm.border_color = Color(0.62, 0.54, 0.34, 0.85)
	btn_norm.set_border_width_all(1)
	btn_norm.set_corner_radius_all(4)
	btn_norm.content_margin_left = 10
	btn_norm.content_margin_right = 10
	btn_norm.content_margin_top = 4
	btn_norm.content_margin_bottom = 4
	t.set_stylebox("normal", "Button", btn_norm)
	t.set_stylebox("normal", "OptionButton", btn_norm)

	var btn_hover := btn_norm.duplicate() as StyleBoxFlat
	btn_hover.bg_color = Color(0.26, 0.31, 0.40, 0.98)
	btn_hover.border_color = Color(0.90, 0.78, 0.46, 1.0)
	t.set_stylebox("hover", "Button", btn_hover)
	t.set_stylebox("hover", "OptionButton", btn_hover)

	var btn_pressed := btn_norm.duplicate() as StyleBoxFlat
	btn_pressed.bg_color = Color(0.13, 0.16, 0.22, 0.98)
	t.set_stylebox("pressed", "Button", btn_pressed)
	t.set_stylebox("pressed", "OptionButton", btn_pressed)

	var btn_dis := btn_norm.duplicate() as StyleBoxFlat
	btn_dis.bg_color = Color(0.12, 0.13, 0.16, 0.75)
	btn_dis.border_color = Color(0.35, 0.35, 0.38, 0.6)
	t.set_stylebox("disabled", "Button", btn_dis)
	t.set_stylebox("disabled", "OptionButton", btn_dis)

	var list_sb := StyleBoxFlat.new()
	list_sb.bg_color = Color(0.05, 0.07, 0.10, 0.92)
	list_sb.border_color = Color(0.45, 0.40, 0.28, 0.80)
	list_sb.set_border_width_all(1)
	list_sb.set_corner_radius_all(4)
	list_sb.set_content_margin_all(6)
	t.set_stylebox("panel", "ItemList", list_sb)

	t.set_color("font_color", "Label", Color(0.95, 0.95, 0.92))
	t.set_color("font_color", "Button", Color(0.96, 0.96, 0.92))
	t.set_color("font_disabled_color", "Button", Color(0.55, 0.56, 0.58))
	t.set_color("font_color", "OptionButton", Color(0.96, 0.96, 0.92))
	t.set_color("font_color", "ItemList", Color(0.94, 0.94, 0.90))
	return t
