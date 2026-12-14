extends SceneTree

signal buffered(payload: Callable)

func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var bus := root.get_node("SignalBufferSystem")
	var seen := []
	var first := func(_payload): seen.append(1)
	var second := func(_payload): seen.append(2)
	bus.buffer_signal(buffered, first)
	bus.connect_buffered(buffered, first)
	bus.buffer_signal(buffered, first)
	bus.connect_buffered(buffered, second)
	assert(seen == [1, 1])
	bus.buffer_signal(buffered, first)
	assert(seen == [1, 1, 1, 2])
	var host := Node.new()
	root.add_child(host)
	var util = load("res://Scripts/utils/CommonUtil.gd")
	var order := []
	for i in 100:
		util.delay_execution(0.01, host, order.append.bind(i))
	assert(host.get_child_count() == 1)
	paused = true
	await process_frame
	await process_frame
	assert(order.is_empty())
	paused = false
	await process_frame
	await process_frame
	assert(order == range(100))
	util.delay_execution(0.01, host, order.clear)
	host.free()
	await process_frame
	await process_frame
	assert(order.size() == 100)
	var bar = load("res://Components/message_bar/message_bar.tscn").instantiate()
	root.add_child(bar)
	for i in 3500:
		bar.set_message(str(i))
	assert(bar.find_children("*", "Timer", true, false).is_empty())
	bar._process(1.8)
	bar.set_message("latest")
	bar._process(0.3)
	assert(bar.msg.text == "latest")
	bar._process(1.8)
	assert(bar.msg.text.is_empty())
	bar.free()
	var text = load("res://Components/floating_text/FloatingTextSystem.tscn").instantiate()
	text.max_pool_size = 3
	root.add_child(text)
	for round_index in 2:
		for i in 100:
			text.spawn(Vector3.ZERO, str(i))
		assert(text.get_child_count() == 3 and text.available_texts.is_empty())
		text.reset_session()
		assert(text.available_texts.size() == 3)
	text.free()
	var system = load("res://System/vfx_system/VFXSystem.gd").new()
	root.add_child(system)
	for round_index in 2:
		system.set_graphics_quality("medium")
		var hosts := []
		for i in 20:
			var effect := Node3D.new()
			root.add_child(effect)
			hosts.append(effect)
			var allowed = system.effect_light(effect, Vector3.ZERO, Color.WHITE, 3.0, 1.0, 0)
			assert(allowed == (i < 3))
		assert(system.effect_light(hosts[4], Vector3.ZERO, Color.RED, 4.0, 1.0, 2))
		assert(system.find_children("*", "OmniLight3D", true, false).size() == 3)
		hosts[4].hide()
		assert(system.active_vfx_light_count() == 2)
		for effect in hosts:
			effect.free()
		assert(system.active_vfx_light_count() == 0)
		system.reset_session()
		await process_frame
	system.set_graphics_quality("high")
	for path in ["lightning_arc/vfx_sky_lightning_running", "lightning_arc/vfx_electro_shock_running", "level_up/vfx_level_up_tower_burning"]:
		var scene = load("res://VFX/" + path + ".tscn")
		var effects := []
		for i in 10:
			var effect = scene.instantiate()
			root.add_child(effect)
			effects.append(effect)
			if path.begins_with("level_up"):
				effect.seek_preview(0.25)
			else:
				effect._flash(1.0)
			assert(effect.find_children("*", "OmniLight3D", true, false).is_empty())
		assert(system.active_vfx_light_count() > 0 and system.active_vfx_light_count() <= 6)
		for effect in effects:
			effect.free()
		assert(system.active_vfx_light_count() == 0)
	system.free()
	print("PHASE0_OK")
	quit()
