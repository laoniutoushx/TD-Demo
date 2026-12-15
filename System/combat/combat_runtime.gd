extends RefCounted

## Process-wide policy. Never change state ownership part way through a match.
## Reference A keeps the explicit flags of historical M3 diagnostics. Actual
## games and candidate B select coherent groups, never individual switches.
const ABI := 18
# Features are a compatibility lookup for callers. Candidate and the
# explicit production rehearsal always select the complete Route D set.
const ROUTE_D := [
	&"movement-kernel", &"native-corridor", &"native-crowd-buffer", &"pose-authority",
	&"sparse-effects", &"vat-controls", &"native-ranges", &"merge-vat-surfaces",
	&"range-effects", &"regen-ranges", &"preserve-ranges", &"incremental-corridor",
	&"native-shadows", &"native-spatial", &"native-first", &"campaign-vat",
	&"sparse-hud", &"native-hud", &"packed-vat-tiers", &"native-holds",
	&"unit-pool", &"split-vitals", &"cache-enemy-layout", &"native-vitals",
	&"quiet-regen", &"indexed-loot", &"vat-deaths", &"reuse-decals",
	&"native-buff-timeline", &"compact-modifiers", &"direct-aura", &"initial-aura",
	&"pure-span", &"aura-roster", &"area-span", &"span-traits",
	&"shield-span", &"spell-prefix", &"typed-pulse", &"fused-aura",
	&"shared-aura-source", &"native-overlap", &"capped-aura", &"pulse-scratch",
	&"native-capped-aura", &"pulse-affixes", &"range-pulse", &"skip-resolved-bursts",
	&"batch-impacts", &"splash-scratch", &"batch-starfall", &"batch-skill-pulses",
	&"compact-damage-tags", &"reuse-hit-traits", &"batch-simple-hits", &"combat-batch",
	&"batch-sky-lightning", &"prepare-strike-hits", &"cast-scratch", &"timed-control-store",
	&"flat-unit-control", &"cohort-stuns", &"native-stun-insert", &"native-stun-resume",
	&"quiet-near-strikes", &"quiet-strikes", &"direct-movement-control", &"packed-holds",
	&"group-deadlines", &"packed-strike-cues", &"joined-holds", &"watch-vfx-lights",
	&"sleep-cold-bolts", &"stream-strikes", &"stream-strike-contacts", &"mesh-strikes",
	&"native-stream", &"timed-scorch",
]
const REQUIRED := [&"TDCorridor", &"TDEnemyPoses", &"TDCrowdBuffer", &"TDSpatialQuery",
	&"TDHudGeometry", &"TDBuffTimeline", &"TDCombatWorld",
	&"TDImpactRefreshRequest", &"TDImpactRefreshResult",
	&"TDDamageCommand", &"TDDamageSpanRequest", &"TDDamageSpanResult", &"TDHitVisualBuffer"]
# Default remains on the previously shipped path until the independent
# production gate passes. "default" is retained in historical capture logs.
static var profile := "default"
static var candidate := false
static var cpu_closure := false
static var native_ready := false
static var native_failure := ""
static var _attempted := false
static var _enabled: Dictionary = _select()


static func _select() -> Dictionary:
	if Engine.is_editor_hint():
		return {}
	var args := OS.get_cmdline_user_args()
	var enabled := {}
	if "--combat-profile=reference" in args:
		profile = "reference"
		return enabled
	if "--combat-profile=candidate" in args or "--combat-profile=production" in args:
		profile = "production" if "--combat-profile=production" in args else "candidate"
		if ensure_native():
			candidate = true
			cpu_closure = true
			for feature in ROUTE_D:
				enabled[feature] = true
		return enabled
	# A project test script may request historical M3 switches. Ignore
	# individual switches from the normal game and exported production.
	var engine_args := OS.get_cmdline_args()
	var script := engine_args.find("--script")
	if script < 0:
		script = engine_args.find("-s")
	if script < 0 or script + 1 >= engine_args.size():
		return enabled
	var path := ProjectSettings.localize_path(engine_args[script + 1].simplify_path())
	if not (path.begins_with("res://tests/") or path.begins_with("tests/")) or not path.ends_with(".gd"):
		return enabled
	if "--combat-profile=manual" in args or "--movement-kernel" in args or "--native-corridor" in args:
		profile = "reference"
		for arg in args:
			if arg.begins_with("--"):
				enabled[StringName(arg.trim_prefix("--"))] = true
		if enabled.has(&"native-corridor") and not ensure_native():
			return {}
	return enabled


static func has(key: StringName) -> bool:
	return _enabled.has(key)


static func snapshot() -> Dictionary:
	return {"profile": profile, "abi": ABI if native_ready else 0,
		"native_failure": native_failure, "features": _enabled.keys()}


static func ensure_native() -> bool:
	if _attempted:
		return native_ready
	_attempted = true
	var path := OS.get_executable_path().get_base_dir().path_join("native-flight/flight_step.gdextension")
	if OS.has_feature("editor"):
		var folder := "native-flight-stage" if "--stage" in OS.get_cmdline_user_args() else "native-flight"
		path = ProjectSettings.globalize_path("res://.godot/%s/flight_step.gdextension" % folder)
	if not FileAccess.file_exists(path):
		native_failure = "missing extension descriptor"
	elif not GDExtensionManager.is_extension_loaded(path) and GDExtensionManager.load_extension(path) != GDExtensionManager.LOAD_STATUS_OK:
		native_failure = "extension load failed"
	else:
		var corridor := ClassDB.instantiate(&"TDCorridor") as RefCounted if ClassDB.class_exists(&"TDCorridor") else null
		if (corridor == null or not corridor.has_method(&"runtime_abi") or corridor.call(&"runtime_abi") != ABI
				or not _supports_snapshot(&"TDCombatWorld", &"commit_motion", 7)
				or not _supports_snapshot(&"TDCrowdBuffer", &"strike_span", 3)
				or not _supports_snapshot(&"TDHudGeometry", &"project", 4)):
			native_failure = "unsupported runtime ABI"
		else:
			for required in REQUIRED:
				if not ClassDB.class_exists(required):
					native_failure = "missing class " + String(required)
					break
	native_ready = native_failure.is_empty()
	if not native_ready:
		push_warning("Combat falling back to scene actors: " + native_failure)
	return native_ready


# Reject earlier ABI 14 development builds before handing them snapshots.
static func _supports_snapshot(type: StringName, operation: StringName, count: int) -> bool:
	if not ClassDB.class_exists(type):
		return false
	for method in ClassDB.class_get_method_list(type, true):
		if method.name == operation:
			return method.args.size() == count
	return false
