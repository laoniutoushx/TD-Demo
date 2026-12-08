extends RefCounted

static var enabled := false
static var counts: Dictionary = {}
static var step_usec: Dictionary = {}
static var damage_depth := 0
static var audit_towers := false
static var tower_activity: Dictionary = {}
static var profile_native_animation := false
static var native_animation_ms: Array[float] = []


static func begin() -> int:
	return Time.get_ticks_usec() if enabled else -1


static func end(segment: String, started: int) -> void:
	if started >= 0:
		step_usec[segment] = int(step_usec.get(segment, 0)) + Time.get_ticks_usec() - started


static func count(event: String) -> void:
	if enabled:
		counts[event] = int(counts.get(event, 0)) + 1


static func tower_event(tower: Node, event: String) -> void:
	if audit_towers:
		var row: Dictionary = tower_activity.get_or_add(tower.get_instance_id(), {})
		row[event] = int(row.get(event, 0)) + 1
