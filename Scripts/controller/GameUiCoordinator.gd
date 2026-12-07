extends Node

signal idle
signal mode_changed(previous_mode: StringName, next_mode: StringName, owner: Node)

const HARD_MODAL_MODES := [&"draft", &"draft_target", &"talent"]
const ESC_CANCEL_MODES := [&"selection", &"build", &"aim", &"transfer", &"panel", &"talent"]
const RIGHT_CLICK_CANCEL_MODES := [&"build", &"aim", &"transfer"]
const WORLD_TARGET_MODES := [&"build", &"aim", &"transfer", &"draft_target"]
const CROSS_OWNER_TRANSITIONS := {
	&"idle": [&"selection", &"panel", &"build", &"aim", &"transfer", &"talent", &"draft"],
	&"selection": [&"panel", &"build", &"aim", &"transfer", &"talent", &"draft"],
	&"panel": [&"panel", &"transfer"],
	&"build": [&"panel"],
	&"aim": [&"panel"],
	&"transfer": [&"panel"],
	&"talent": [],
	&"draft": [],
	&"draft_target": [],
}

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
var _transitioning := false


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func enter_scene(code: String) -> void:
	scene_state = &"battle" if code in ["level1", "test_arena"] else &"result" if code == "game_over" else &"menu"
	_closed = false


func available() -> bool:
	return not _closed and not suspended and not _transitioning and not get_tree().paused and mode == &"idle"


func owns(node: Node, expected: StringName = &"") -> bool:
	return not _closed and not suspended and not get_tree().paused and active_owner == node and (expected == &"" or mode == expected)


func _node_in_active_scope(node: Node) -> bool:
	var scene: Node = get_parent()._cur_scene
	var player: Node = get_parent().get_parent().player_controller
	var in_scene := is_instance_valid(scene) and (scene == node or scene.is_ancestor_of(node))
	var in_player := scene_state == &"battle" and is_instance_valid(player) and player.is_ancestor_of(node)
	return in_scene or in_player


func _can_same_owner_transition(current: StringName, next: StringName) -> bool:
	return current == next or (current == &"draft" and next == &"draft_target")


func can_acquire(node: Node, next: StringName) -> bool:
	if _closed or suspended or _transitioning or get_tree().paused or not is_instance_valid(node):
		return false
	if not _node_in_active_scope(node):
		return false
	if mode == &"idle":
		return next in CROSS_OWNER_TRANSITIONS[&"idle"]
	if active_owner == node:
		return _can_same_owner_transition(mode, next)
	return next in CROSS_OWNER_TRANSITIONS.get(mode, [])


func acquire(node: Node, next: StringName, cancel: Callable = Callable()) -> bool:
	if not can_acquire(node, next):
		return false
	_transitioning = true
	var prev_mode := mode
	var prev_owner := active_owner
	if mode != &"idle" and active_owner != node:
		_cancel_current_locked()
		if _closed or suspended or get_tree().paused or not is_instance_valid(node) or not _node_in_active_scope(node):
			_transitioning = false
			if mode != prev_mode:
				mode_changed.emit(prev_mode, mode, active_owner)
			return false
	revision += 1
	active_owner = node
	mode = next
	_cancel = cancel
	if prev_owner != node or not _exit_callback.is_valid():
		if is_instance_valid(prev_owner) and _exit_callback.is_valid() and prev_owner.tree_exiting.is_connected(_exit_callback):
			prev_owner.tree_exiting.disconnect(_exit_callback)
		_exit_callback = _owner_exiting.bind(weakref(node))
		if not node.tree_exiting.is_connected(_exit_callback):
			node.tree_exiting.connect(_exit_callback, CONNECT_ONE_SHOT)
	_hide_inspectors()
	if next in WORLD_TARGET_MODES:
		var focused_control := get_viewport().gui_get_focus_owner()
		if is_instance_valid(focused_control):
			focused_control.release_focus()
	_transitioning = false
	mode_changed.emit(prev_mode, next, node)
	return true


func release(node: Node) -> void:
	if active_owner != node or _transitioning:
		return
	_transitioning = true
	var prev_mode := mode
	_clear()
	_enforce_idle_invariants(prev_mode)
	_transitioning = false
	mode_changed.emit(prev_mode, &"idle", null)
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
	if _transitioning or mode == &"idle":
		return
	_transitioning = true
	var prev_mode := mode
	_cancel_current_locked()
	_transitioning = false
	mode_changed.emit(prev_mode, &"idle", null)


func _cancel_current_locked() -> void:
	var prev_mode := mode
	var cancel := _cancel
	_clear()
	if cancel.is_valid():
		cancel.call()
	_enforce_idle_invariants(prev_mode)


func _enforce_idle_invariants(prev_mode: StringName) -> void:
	if mode != &"idle":
		return
	_hide_inspectors()
	var main = get_parent().get_parent()
	if not is_instance_valid(main):
		return
	if prev_mode == &"build":
		if is_instance_valid(main.building_key_indicator) and main.building_key_indicator.has_method(&"set_active"):
			main.building_key_indicator.set_active(false)
		if is_instance_valid(main.turret_manager) and (is_instance_valid(main.turret_manager.turret) or main.turret_manager.skill_context != null):
			main.turret_manager.cancel_preview()
	if prev_mode in [&"build", &"aim", &"transfer", &"talent"]:
		if is_instance_valid(main.player_controller):
			main.player_controller.player_status = PlayerController.PLAYER_STATUS.DEFAULT
			main.player_controller.switch_cursor(Constants.CURSOR_STATUS.DEFAULT)
			main.player_controller.hide_skill_scope()
			main.player_controller.not_limit_move()
	if prev_mode == &"selection":
		Constants.SELECTION_START = false
		PlayerController.PlayerSelect._selecting = false


func suspend() -> void:
	if suspended:
		return
	suspended = true
	_hide_inspectors()
	var focused_control := get_viewport().gui_get_focus_owner()
	if is_instance_valid(focused_control):
		focused_control.release_focus()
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
	if mode != &"idle" and (not is_instance_valid(active_owner) or (active_owner.has_method(&"ui_operation_valid") and not active_owner.call(&"ui_operation_valid"))):
		_suspended_visible = false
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
	if not is_instance_valid(main):
		return
	for indicator in [main.skill_slot_indicator, main.unit_slot_indicator, main.item_slot_indicator, main.buff_slot_indicator]:
		if is_instance_valid(indicator):
			indicator.hide()


func _process(_delta: float) -> void:
	if not suspended and not _transitioning and mode != &"idle":
		if not is_instance_valid(active_owner) or (active_owner.has_method(&"ui_operation_valid") and not active_owner.call(&"ui_operation_valid")):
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
	elif not suspended and not get_tree().paused and event.keycode == KEY_ESCAPE and mode in ESC_CANCEL_MODES:
		if is_instance_valid(active_owner) and active_owner.has_method(&"can_cancel_ui") and not active_owner.call(&"can_cancel_ui"):
			get_viewport().set_input_as_handled()
			return
		get_viewport().set_input_as_handled()
		_cancel_current()
		_notify_idle.call_deferred(revision)


func _unhandled_input(event: InputEvent) -> void:
	if _closed or suspended or get_tree().paused:
		return
	if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT and mode in RIGHT_CLICK_CANCEL_MODES:
		consume_press(event)
		_cancel_current()
		_notify_idle.call_deferred(revision)
