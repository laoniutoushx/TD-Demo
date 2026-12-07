extends Control

const BattleInput = preload("res://Scripts/utils/BattleInput.gd")

@export_enum("GREEDY", "COOLDOWN", "SHUTDOWN") var talent_code: String
@export var talent_icon: Texture2D
@export_multiline var talent_text: String = "No talents available."


@onready var talent_label: RichTextLabel = %TalentContent
@onready var ap: AnimationPlayer = %AnimationPlayer
@onready var choose_talent_bar_container: Control = %ChooseTalentBarContainer
@onready var color_rect: ColorRect = %ColorRect

var _selecting := false


func _ready() -> void:
	set_process_input(false)
	talent_label.text = talent_text
	if talent_icon != null:
		$ChooseTalentBarContainer/HBoxContainer/PanelContainer/CenterContainer/TextureRect.texture = talent_icon

	self.pivot_offset = self.size / 2
	var mat := choose_talent_bar_container.material
	if mat is ShaderMaterial:
		choose_talent_bar_container.material = mat.duplicate()

	if is_instance_valid(color_rect) and not color_rect.gui_input.is_connected(_on_color_rect_gui_input):
		color_rect.gui_input.connect(_on_color_rect_gui_input)


func _talent_panel() -> Control:
	var cur: Node = get_parent()
	while is_instance_valid(cur):
		if cur.has_method(&"can_cancel_ui"):
			return cur as Control
		cur = cur.get_parent()
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
		var scene := SOS.main.level_controller._cur_scene
		if is_instance_valid(scene) and scene.get(&"ui") != null:
			return scene.ui.talent_choose as Control
	return null


func reset_card_state() -> void:
	_selecting = false
	if is_instance_valid(ap):
		ap.play("RESET")


func _on_color_rect_mouse_entered() -> void:
	if not _selecting and is_instance_valid(ap):
		ap.play("burning")


func _on_color_rect_mouse_exited() -> void:
	if not _selecting and is_instance_valid(ap):
		ap.play("RESET")


func _on_color_rect_gui_input(event: InputEvent) -> void:
	if not is_visible_in_tree():
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
		var panel := _talent_panel()
		var ui = BattleInput.ui()
		if not is_instance_valid(panel) or ui == null or not ui.owns(panel, &"talent"):
			return
		if panel.get(&"committing") == true or _selecting:
			return
		color_rect.accept_event()
		ui.consume_press(event)
		panel.set(&"committing", true)
		_on_talent_selected()


func _on_talent_selected() -> void:
	_selecting = true
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
		if talent_code == "GREEDY":
			SOS.main.player_controller.add_talent("greedy_talent")
		elif talent_code == "COOLDOWN":
			SOS.main.player_controller.add_talent("cooldown_talent")
		elif talent_code == "SHUTDOWN":
			SOS.main.player_controller.add_talent("shutdown_talent")
	if is_instance_valid(ap):
		ap.play("selected")


func _on_animation_player_animation_finished(anim_name: StringName) -> void:
	if anim_name != &"selected":
		return
	_selecting = false
	var panel := _talent_panel()
	if is_instance_valid(panel):
		panel.set(&"committing", false)
		panel.hide()
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
		SOS.main.player_controller.player_status = PlayerController.PLAYER_STATUS.DEFAULT
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
		var scene := SOS.main.level_controller._cur_scene
		if is_instance_valid(scene) and scene.get(&"action_bar") != null:
			scene.action_bar.restore_from_aiming()
			scene.action_bar.player_bar_comp.reset_slot_for_player()
	var ui = BattleInput.ui()
	if ui != null and is_instance_valid(panel):
		ui.release(panel)
