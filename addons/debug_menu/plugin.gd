@tool
extends EditorPlugin

# Only change project autoloads on an explicit plugin enable/disable.
# Editor shutdown can run after ResourceUID has already been cleared.
func _enable_plugin() -> void:
	if ProjectSettings.has_setting("autoload/DebugMenu"):
		return
	add_autoload_singleton("DebugMenu", "res://addons/debug_menu/debug_menu.tscn")

	# FIXME: This appears to do nothing.
#	if not ProjectSettings.has_setting("application/config/version"):
#		ProjectSettings.set_setting("application/config/version", "1.0.0")
#
#	ProjectSettings.set_initial_value("application/config/version", "1.0.0")
#	ProjectSettings.add_property_info({
#		name = "application/config/version",
#		type = TYPE_STRING,
#	})
#
#	if not InputMap.has_action("cycle_debug_menu"):
#		InputMap.add_action("cycle_debug_menu")
#		var event := InputEventKey.new()
#		event.keycode = KEY_F3
#		InputMap.action_add_event("cycle_debug_menu", event)
#
#	ProjectSettings.save()


func _disable_plugin() -> void:
	if ProjectSettings.has_setting("autoload/DebugMenu"):
		remove_autoload_singleton("DebugMenu")
	# Don't remove the project setting's value and input map action,
	# as the plugin may be re-enabled in the future.
