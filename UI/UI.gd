extends Node


@onready var layer: CanvasLayer = %CanvasLayer
@onready var talent_choose: Control = %TalentChoose



func _ready() -> void:
	var settings_layer := CanvasLayer.new()
	settings_layer.name = "SettingsButtonLayer"
	settings_layer.layer = 140
	add_child(settings_layer)

	var settings := Button.new()
	settings.text = "设置"
	settings.tooltip_text = "设置（F10）"
	settings_layer.add_child(settings)
	settings.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	settings.offset_left = -86
	settings.offset_right = -18
	settings.offset_top = 12
	settings.offset_bottom = 44
	settings.add_to_group("blocks_world_input")
	settings.add_to_group("ui_settings_button")
	settings.pressed.connect(SOS.main.level_controller.open_settings)

	if is_instance_valid(talent_choose):
		var talent_layer := CanvasLayer.new()
		talent_layer.name = "TalentOverlayLayer"
		talent_layer.layer = 132
		add_child(talent_layer)
		talent_choose.reparent(talent_layer, false)
		talent_choose.mouse_filter = Control.MOUSE_FILTER_STOP
		talent_choose.add_to_group("blocks_world_input")
	# HUD layout spacers and information are not interactive controls.
	_set_information_passthrough($CanvasLayer/HeaderContainer)
	_set_information_passthrough($CanvasLayer/PanelContainer)
	# SignalBus.unit_logic_death.connect(_on_enemy_death)
	SignalBus.money_changed.connect(_on_money_changed)
	SignalBus.wood_changed.connect(_on_wood_changed)

	SignalBus.wave_start.connect(_on_wave_start)
	SignalBus.wave_end.connect(_on_wave_end)


	# 初始化
	_on_money_changed(null, SOS.main.player_controller.money)
	_on_wood_changed(null, SOS.main.player_controller.wood)
	var initial_waves: Variant = get_tree().get_meta(Constants.WAVE_RESOURCE, [])
	if initial_waves is Array and not (initial_waves as Array).is_empty():
		set_wave_overview(0, (initial_waves as Array).size())


	if is_instance_valid(%WavePanel):
		%WavePanel.resized.connect(reset_wave_tip_pivot_offset_center)
		%WavePanel.modulate.a = 0.0
		%WavePanel.visible = false
	reset_wave_tip_pivot_offset_center()

	
	pass


func set_wave_overview(current_wave: int, total_waves: int) -> void:
	var wave_label: Label = %WaveLabel
	if is_instance_valid(wave_label):
		wave_label.text = "Wave: %d/%d" % [maxi(0, current_wave), maxi(1, total_waves)]


func ui_toggle():
	layer.visible = !layer.visible


func _on_money_changed(enemy: Object, money: int):
	var money_label = %MoneyLabel
	money_label.text = str(money)


func _on_wood_changed(enemy: Object, wood: int):
	var wood_label = %WoodLabel
	wood_label.text = str(wood)
	
 
func _on_wave_start(wave_index: int, wave_resource: WaveResource, wave_resources: Array):
	reset_wave_tip_pivot_offset_center()

	var wave_label = %WaveLabel
	wave_label.text = "Wave: " + str(wave_index + 1) + "/" + str(wave_resources.size())
	
	# var wave_progress = %WaveProgress
	# wave_progress.max_value = base_level.wave_resources.size()
	# wave_progress.value = wave_index + 1

	# 你的代码修改为：
	var wave_tip = %WaveTip
	wave_tip.text = "敌人开始进攻!!!\n-第%s波-" % [CommonUtil.number_to_chinese(wave_index + 1)]
	# wave_tip.text = "第 " + str(wave_index + 1) + " 波怪物正在赶来！"

	# 播放动效
	if is_instance_valid(%WavePanel):
		%WavePanel.visible = true
		%WavePanel.modulate.a = 1.0
	%AnimationPlayer.stop()
	%AnimationPlayer.play("wave_tip")


func _on_wave_end(wave_index: int, wave_resource: WaveResource, wave_resources: Array):
	reset_wave_tip_pivot_offset_center()

	var wave_label = %WaveLabel
	wave_label.text = "Wave: " + str(wave_index + 1) + "/" + str(wave_resources.size())
	
	# var wave_progress = %WaveProgress
	# wave_progress.max_value = base_level.wave_resources.size()
	# wave_progress.value = wave_index + 1	

	var wave_tip = %WaveTip
	wave_tip.text = "准备防御第 " + str(wave_index + 1) + " 波怪物！"


func reset_wave_tip_pivot_offset_center():
	%WavePanel.pivot_offset = %WavePanel.size / 2 # 设置偏移量（中心位置）
func _set_information_passthrough(node: Node) -> void:
	if node is BaseButton:
		node.add_to_group("blocks_world_input")
		return
	if node is Control: node.mouse_filter = Control.MOUSE_FILTER_IGNORE
	for child in node.get_children(): _set_information_passthrough(child)
