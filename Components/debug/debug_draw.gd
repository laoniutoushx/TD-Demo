extends Node3D


@onready var status_label: Label = %StatusLabel
@onready var level_label: Label = %LevelLabel

static var is_show := false


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("cycle_debug_menu"):
		is_show = not is_show
		if is_show:
			_ensure_debug_viewport()
			visible = true
			set_physics_process(true)
			refresh_turret_status()
		else:
			visible = false
			set_physics_process(false)


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	if is_show:
		$Sprite3D.texture = $Sprite3D/SubViewport.get_texture()
		refresh_turret_status()
		show()
		set_physics_process(true)
	else:
		$Sprite3D.texture = null
		var vp := get_node_or_null("Sprite3D/SubViewport") as SubViewport
		if vp != null:
			vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
			vp.queue_free()
		status_label = null
		level_label = null
		hide()
		set_physics_process(false)


func _ensure_debug_viewport() -> void:
	if get_node_or_null("Sprite3D/SubViewport") != null:
		return
	var vp := SubViewport.new()
	vp.name = "SubViewport"
	vp.transparent_bg = true
	vp.size = Vector2i(1024, 1024)
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	var ctrl := Control.new()
	ctrl.set_anchors_preset(Control.PRESET_FULL_RECT)
	var vbox := VBoxContainer.new()
	vbox.custom_minimum_size = Vector2(200, 0)
	vbox.set_anchors_preset(Control.PRESET_CENTER)
	var s_lbl := Label.new()
	s_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	var l_lbl := Label.new()
	l_lbl.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(s_lbl)
	vbox.add_child(l_lbl)
	ctrl.add_child(vbox)
	vp.add_child(ctrl)
	$Sprite3D.add_child(vp)
	$Sprite3D.texture = vp.get_texture()
	status_label = s_lbl
	level_label = l_lbl


func _physics_process(_delta: float) -> void:
	refresh_turret_status()


func refresh_turret_status():
	if not is_instance_valid(status_label) or not is_instance_valid(level_label):
		return
	if owner is Turret:
		var turret_status_enum_type_str = Turret.TurretState.keys()[(owner as Turret).current_state]
		status_label.text = turret_status_enum_type_str
		var u: BaseUnit = owner as BaseUnit
		var u_exp: int = int(u.runtime.unit_exp) if u.runtime != null else 0
		level_label.text = "Lv %d EXP %d" % [u.get_unit_level(), u_exp]

