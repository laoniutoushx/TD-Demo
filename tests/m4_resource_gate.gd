extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var audit = load("res://tests/m4_resource_audit.gd").new()
	var report: Dictionary = audit.scan("--inject-invalid-clip" in OS.get_cmdline_user_args())
	print("M4_RESOURCE_GATE ", JSON.stringify(report))
	quit(0 if report.errors.is_empty() else 1)
