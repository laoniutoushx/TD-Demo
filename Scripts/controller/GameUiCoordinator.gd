extends Node

signal idle
var mode: StringName = &"idle"
var scene_state: StringName = &"menu"
var revision := 0
var suspended := false
var active_owner: Node
var _cancel: Callable
var _was_paused := false
var _closed := false
var _suspended_visible := false
var _exit_callback: Callable
var _consumed_mouse: Dictionary = {}


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func enter_scene(code: String) -> void:
	scene_state = &"battle" if code in ["level1", "test_arena"] else &"result" if code == "game_over" else &"menu"
	_closed = false


func available() -> bool:
	return not _closed and not suspended and not get_tree().paused and mode == &"idle"


func owns(node: Node, expected: StringName = &"") -> bool:
	return not _closed and not suspended and not get_tree().paused and active_owner == node and (expected == &"" or mode == expected)


func acquire(node: Node, next: StringName, cancel: Callable = Callable()) -> bool:
	if _closed or suspended or get_tree().paused or not is_instance_valid(node):
		return false
	var scene: Node = get_parent()._cur_scene
	var player: Node = get_parent().get_parent().player_controller
	var in_scene := is_instance_valid(scene) and (scene == node or scene.is_ancestor_of(node))
	var in_player := scene_state == &"battle" and is_instance_valid(player) and player.is_ancestor_of(node)
	if not in_scene and not in_player:
		return false
	if mode != &"idle" and active_owner != node:
		if mode != &"panel" or next not in [&"panel", &"transfer"]:
			return false
		_cancel_current()
	revision += 1
	active_owner = node
	mode = next
	_cancel = cancel
	_hide_inspectors()
	if not _exit_callback.is_valid():
		_exit_callback = _owner_exiting.bind(weakref(node))
		node.tree_exiting.connect(_exit_callback, CONNECT_ONE_SHOT)
	return true


func release(node: Node) -> void:
	if active_owner != node:
		return
	_clear()
	_notify_idle.call_deferred(revision)


func _clear() -> void:
	if is_instance_valid(active_owner) and _exit_callback.is_valid() and active_owner.tree_exiting.is_connected(_exit_callback):
		active_owner.tree_exiting.disconnect(_exit_callback)
	_exit_callback = Callable()
	revision += 1
	mode = &"idle"
	active_owner = null
	_cancel = Callable()


func _notify_idle(expected: int) -> void:
	if expected == revision and available():
		idle.emit()


func _owner_exiting(ref: WeakRef) -> void:
	if active_owner == ref.get_ref():
		release(active_owner)


func _cancel_current() -> void:
	var cancel := _cancel
	if cancel.is_valid():
		cancel.call()
	_clear()


func suspend() -> void:
	if suspended:
		return
	suspended = true
	_hide_inspectors()
	_was_paused = get_tree().paused
	if is_instance_valid(active_owner) and active_owner.has_method(&"set_ui_suspended"):
		active_owner.call(&"set_ui_suspended", true)
	elif active_owner is Control or active_owner is Window:
		_suspended_visible = active_owner.visible
		active_owner.hide()
	get_tree().paused = true


func resume() -> void:
	if not suspended:
		return
	suspended = false
	get_tree().paused = _was_paused
	if is_instance_valid(active_owner) and active_owner.has_method(&"ui_operation_valid") and not active_owner.call(&"ui_operation_valid"):
		_cancel_current()
	if is_instance_valid(active_owner) and active_owner.has_method(&"set_ui_suspended"):
		active_owner.call(&"set_ui_suspended", false)
	elif _suspended_visible and (active_owner is Control or active_owner is Window):
		active_owner.show()
	_suspended_visible = false
	_notify_idle.call_deferred(revision)


func shutdown() -> void:
	_closed = true
	_consumed_mouse.clear()
	scene_state = &"transition"
	if suspended:
		suspended = false
		get_tree().paused = _was_paused
	_cancel_current()
	var focused_control := get_viewport().gui_get_focus_owner()
	if is_instance_valid(focused_control):
		focused_control.release_focus()
	_hide_inspectors()


func _hide_inspectors() -> void:
	var main = get_parent().get_parent()
	for indicator in [main.skill_slot_indicator, main.unit_slot_indicator, main.item_slot_indicator, main.buff_slot_indicator]:
		if is_instance_valid(indicator):
			indicator.hide()


func _process(_delta: float) -> void:
	if not suspended and is_instance_valid(active_owner) and active_owner.has_method(&"ui_operation_valid") and not active_owner.call(&"ui_operation_valid"):
		_cancel_current()
		_notify_idle.call_deferred(revision)


func consume_press(event: InputEventMouseButton) -> void:
	if event.pressed:
		_consumed_mouse[event.button_index] = revision
	get_viewport().set_input_as_handled()


func _input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		if event.pressed:
			_consumed_mouse.erase(event.button_index)
		elif _consumed_mouse.erase(event.button_index):
			get_viewport().set_input_as_handled()
		return
	if _closed or not event is InputEventKey or not event.pressed or event.echo:
		return
	var settings_key: bool = event.keycode == KEY_F10 and scene_state == &"battle"
	if settings_key and not suspended:
		get_viewport().set_input_as_handled()
		get_parent().open_settings()
	elif suspended and (event.keycode == KEY_ESCAPE or settings_key):
		get_viewport().set_input_as_handled()
		var settings: Control = get_parent()._settings
		if is_instance_valid(settings):
			settings.toggle()
	elif event.keycode == KEY_ESCAPE and mode in [&"panel", &"talent"]:
		get_viewport().set_input_as_handled()
		_cancel_current()
		_notify_idle.call_deferred(revision)
