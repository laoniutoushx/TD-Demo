extends Control


@onready var start_button = %Start
@onready var canvas_layer: CanvasLayer = $CanvasLayer


func _ready() -> void: 
	if is_instance_valid(start_button) and is_instance_valid(start_button.get_parent()):
		var arena_btn := Button.new()
		arena_btn.name = "TestArenaButton"
		arena_btn.text = "战斗测试场"
		arena_btn.custom_minimum_size = start_button.custom_minimum_size
		arena_btn.pressed.connect(_on_test_arena_pressed)
		var parent := start_button.get_parent()
		parent.add_child(arena_btn)
		parent.move_child(arena_btn, start_button.get_index() + 1)


func _on_test_arena_pressed() -> void:
	SOS.main.level_controller.next_level("test_arena")



func _on_start_pressed() -> void:
	start_button.disabled = true
	SOS.main.level_controller.next_level("level1")

func _on_setting_pressed() -> void:
	SOS.main.level_controller.open_settings()

func _show() -> void:
	canvas_layer.visible = true

func _hide() -> void:
	canvas_layer.visible = false

func _on_exit_pressed() -> void:
	SOS.main.request_quit()
