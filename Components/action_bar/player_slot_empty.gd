extends BaseSlot



# mouse left click handler
func _on_slot_left_clicked(slot: BaseSlot) -> void:

	var level = SOS.main.level_controller._cur_scene
	var panel: Control = level.ui.talent_choose
	if not preload("res://Scripts/utils/BattleInput.gd").ui().acquire(panel, &"talent", func():
		if is_instance_valid(panel):
			panel.hide()
			if panel.has_method(&"reset_cards"):
				panel.reset_cards()
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
			SOS.main.player_controller.player_status = PlayerController.PLAYER_STATUS.DEFAULT
		if is_instance_valid(level) and is_instance_valid(level.action_bar):
			level.action_bar.restore_from_aiming()
	): return
	# 切换玩家状态
	SOS.main.player_controller.player_status = SOS.main.player_controller.PLAYER_STATUS.CHOOSING_TALENT

	# 隐藏其他 UI（UI & ActionBar）
	SOS.main.level_controller._cur_scene.action_bar.temp_hide_for_aiming()
	# SOS.main.level_controller._cur_scene.ui.ui_toggle()


	# show player talent choose ui
	SystemUtil.talent_system.show_player_talent_ui()







func _on_mouse_entered() -> void:
	super._on_mouse_entered()


func _on_mouse_exited() -> void:
	super._on_mouse_exited()

