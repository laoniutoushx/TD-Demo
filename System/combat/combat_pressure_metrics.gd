extends RefCounted

const CpuDetail = preload("res://System/combat/cpu_detail.gd")
static var profile_cpu_detail := "--m4-profile-cpu-detail" in OS.get_cmdline_user_args()
static var enabled := false
static var proof: RefCounted # non-null only during a fixed-clock proof
static var profile_pulse := "--profile-pulse" in OS.get_cmdline_user_args()
static var profile_strike := "--profile-strike" in OS.get_cmdline_user_args()
static var strike_usec := {}


static func strike_mark(key: StringName, started: int) -> int:
	var now := Time.get_ticks_usec()
	strike_usec[key] = int(strike_usec.get(key, 0)) + now - started
	return Time.get_ticks_usec()


static var profile_phase2 := false
static var profile_frame_work := false
static var process_usec: Dictionary = {}
static var process_calls: Dictionary = {}


static func process_begin() -> int:
	return Time.get_ticks_usec() if profile_phase2 or profile_frame_work else -1


static func process_end(segment: StringName, started: int) -> void:
	if started >= 0:
		process_usec[segment] = int(process_usec.get(segment, 0)) + Time.get_ticks_usec() - started
		process_calls[segment] = int(process_calls.get(segment, 0)) + 1
static var counts: Dictionary = {}
static var peaks: Dictionary = {}
static var step_usec: Dictionary = {}
static var damage_depth := 0
static var death_depth := 0
static var death_totals := {}


# Nested chain deaths suspend their parent's diagnostic clock. Segments
# within a single actor may still overlap, e.g. local signals and loot.
static var death_children: Array[int] = []


static func death_clock() -> int:
	return Time.get_ticks_usec() - (death_children.back() if not death_children.is_empty() else 0)


static func death_mark(key: StringName, started: int) -> int:
	if started < 0:
		return -1
	var now := death_clock()
	death_totals[key] = int(death_totals.get(key, 0)) + now - started
	return now

static var sample_damage_sources := false
static var damage_sources := {}
static var sampled_stacks := {}
static var pulse_fallbacks := {}
static var sample_index := 0
static var audit_towers := false
static var tower_activity: Dictionary = {}
static var traced_towers: Dictionary = {}
static var attack_traces: Dictionary = {}
static var profile_native_animation := false
static var native_animation_ms: Array[float] = []
static var profile_buff_expiry := false
static var profile_scale_work := false
static var expiry_depth := 0
static var expiry_sub_usec: Dictionary = {}
static var expiry_sub_calls: Dictionary = {}
static var expiry_work: Dictionary = {}
static var expiry_keys: Dictionary = {}


static func expiry_begin() -> int:
	return Time.get_ticks_usec() if expiry_depth > 0 else -1


static func expiry_end(segment: StringName, started: int) -> void:
	if started >= 0:
		var elapsed := Time.get_ticks_usec() - started
		expiry_sub_usec[segment] = int(expiry_sub_usec.get(segment, 0)) + elapsed
		expiry_sub_calls[segment] = int(expiry_sub_calls.get(segment, 0)) + 1


static func record_expiry_work(segment: StringName, target_id: int, group: StringName, candidates: int) -> bool:
	var row: Dictionary = expiry_work.get_or_add(segment, {"queries": 0, "candidates": 0, "max_candidates": 0, "distinct_keys": 0})
	row.queries += 1
	row.candidates += candidates
	row.max_candidates = maxi(row.max_candidates, candidates)
	var targets: Dictionary = expiry_keys.get_or_add(segment, {})
	var groups: Dictionary = targets.get_or_add(target_id, {})
	if not groups.has(group):
		groups[group] = true
		row.distinct_keys += 1
		return true
	return false


static func begin() -> int:
	return Time.get_ticks_usec() if enabled else -1


static func end(segment: String, started: int) -> void:
	if started >= 0:
		step_usec[segment] = int(step_usec.get(segment, 0)) + Time.get_ticks_usec() - started


static func add_usec(segment: StringName, elapsed: int) -> void:
	if enabled and elapsed > 0:
		step_usec[segment] = int(step_usec.get(segment, 0)) + elapsed


static func count(event: String) -> void:
	if enabled:
		counts[event] = int(counts.get(event, 0)) + 1


# Distinguish submitted spans from rows actually consumed by native code.
static func record_batch(consumed: int, size: int, start: int) -> void:
	if consumed <= 0:
		count("native_batch_boundary")
		return
	count_work(&"native_batch_rows", consumed)
	peak("native_batch_max", consumed)
	if consumed == 1:
		count("single_input" if size == 1 else "single_tail" if start + 1 == size else "single_prefix")
	elif consumed >= 8:
		count_work(&"native_rows_8_plus", consumed)
	count("native_batch_single" if consumed == 1 else ("native_batch_2_7" if consumed < 8 else "native_batch_8_plus"))


static func count_work(event: StringName, amount: int) -> void:
	counts[event] = int(counts.get(event, 0)) + amount


static func peak(metric: String, value: int) -> void:
	if enabled:
		peaks[metric] = maxi(int(peaks.get(metric, 0)), value)


static func tower_event(tower: Node, event: String) -> void:
	if audit_towers:
		var row: Dictionary = tower_activity.get_or_add(tower.get_instance_id(), {})
		row[event] = int(row.get(event, 0)) + 1


static func trace_attack(uid: String, tower: Variant, target: Node, stage: String, delay: float = 0.0) -> void:
	var index: int = traced_towers.get(tower.get_instance_id(), -1)
	if index < 0:
		return
	var row: Dictionary = attack_traces.get_or_add(uid, {"tower": index})
	row[stage] = {
		"tick": Engine.get_physics_frames(),
		"target": target.get_instance_id(),
		"distance": sqrt(tower._horizontal_distance_squared(target)) if target.is_inside_tree() else -1.0,
		"range": tower.attack_range,
		"delay": delay,
	}
