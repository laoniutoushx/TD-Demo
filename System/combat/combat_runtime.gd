extends RefCounted

## Process-wide policy. Never change state ownership part way through a match.
## Reference A keeps the explicit flags of historical M3 diagnostics. Actual
## games and candidate B select coherent groups, never individual switches.
const ABI := 15
const GROUPS := {
	&"motion": [
		&"movement-kernel", &"native-corridor", &"native-crowd-buffer", &"pose-authority",
		&"sparse-effects", &"vat-controls", &"native-ranges", &"merge-vat-surfaces", &"range-effects",
		&"regen-ranges", &"preserve-ranges", &"incremental-corridor", &"native-shadows",
		&"native-spatial", &"native-first", &"campaign-vat", &"sparse-hud", &"native-hud",
		&"packed-vat-tiers", &"native-holds"
	],
	&"lifecycle": [
		&"unit-pool", &"split-vitals", &"cache-enemy-layout", &"native-vitals", &"quiet-regen",
		&"indexed-loot", &"vat-deaths", &"reuse-decals", &"native-buff-timeline"
	],
	&"combat": [
		&"compact-modifiers", &"direct-aura", &"initial-aura", &"pure-span", &"aura-roster",
		&"area-span", &"span-traits", &"shield-span", &"spell-prefix",
		&"typed-pulse", &"fused-aura", &"shared-aura-source", &"native-overlap",
		&"capped-aura", &"pulse-scratch", &"native-capped-aura", &"pulse-affixes", &"range-pulse",
		&"skip-resolved-bursts", &"batch-impacts", &"splash-scratch", &"batch-starfall",
		&"batch-skill-pulses", &"compact-damage-tags", &"reuse-hit-traits", &"batch-simple-hits"
	],
	&"controls": [
		&"combat-batch", &"batch-sky-lightning", &"prepare-strike-hits", &"cast-scratch",
		&"timed-control-store", &"flat-unit-control", &"cohort-stuns", &"native-stun-insert",
		&"native-stun-resume", &"quiet-near-strikes", &"quiet-strikes", &"direct-movement-control",
		&"packed-holds", &"group-deadlines", &"packed-strike-cues", &"joined-holds"
	],
	&"presentation": [
		&"watch-vfx-lights", &"sleep-cold-bolts", &"stream-strikes", &"stream-strike-contacts",
		&"mesh-strikes", &"native-stream", &"timed-scorch"
	],
}
# Opt-in while parity and graphical performance are being measured.
const PROJECTILE_FEATURES := [&"missile-multimesh", &"managed-skill-projectiles"]
const DEFAULT_GROUPS := []
const REQUIRED := [&"TDCorridor", &"TDEnemyPoses", &"TDCrowdBuffer", &"TDSpatialQuery",
	&"TDHudGeometry", &"TDBuffTimeline", &"TDCombatVitals", &"TDCombatWorld",
	&"TDDamageCommand", &"TDDamageSpanRequest", &"TDDamageSpanResult", &"TDHitVisualBuffer"]
# Candidate uses C4.1 independently of the aura/lifetime comparison.
static var cpu_closure := "--combat-profile=candidate" in OS.get_cmdline_user_args() and "--m4-cpu-closure=off" not in OS.get_cmdline_user_args()
# Stage 0 replays the pre-meteor control,
# 1 keeps gap stops, 2 compacts hits and 3 also trials ordered slows.
static var meteor_trial := _meteor_trial()


static func _meteor_trial() -> int:
	var args := OS.get_cmdline_user_args()
	if "--combat-profile=candidate" in args:
		for stage in [0, 1, 2, 3, 4, 5, 6]:
			if "--m4-meteor=" + str(stage) in args:
				return stage
		return 4
	return 0


static var profile := "default"
static var native_ready := false
static var native_failure := ""
static var _attempted := false
static var _enabled: Dictionary = _select()


static func _select() -> Dictionary:
	if Engine.is_editor_hint():
		return {}
	var args := OS.get_cmdline_user_args()
	var groups: Array = DEFAULT_GROUPS
	var enabled := {}
	for feature in PROJECTILE_FEATURES:
		if "--" + String(feature) in args:
			enabled[feature] = true
	if "--combat-profile=reference" in args:
		profile = "reference"
		return enabled
	if "--combat-profile=candidate" in args:
		profile = "candidate"
		groups = GROUPS.keys()
	elif "--combat-profile=manual" in args or "--movement-kernel" in args or "--native-corridor" in args:
		profile = "manual"
		for arg in args:
			if arg.begins_with("--"):
				enabled[StringName(arg.trim_prefix("--"))] = true
		if enabled.has(&"native-corridor") and not ensure_native():
			return {}
		return enabled
	if not groups.is_empty() and ensure_native():
		for group in groups:
			for entry in GROUPS[group]:
				enabled[entry] = true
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
