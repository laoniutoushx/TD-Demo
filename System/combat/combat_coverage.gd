extends RefCounted

static var active := false
static var pending_numeric := {}
static var coverage := {}

static func begin(story := false) -> void:
	pending_numeric.clear()
	coverage = {"kills": {"native": 0, "elite": 0, "boss": 0}}
	if not story:
		coverage.hits = {"native": 0, "elite": 0, "boss": 0, "proxy": 0}
		coverage.expirations = {"numeric": 0, "actor": 0, "alias": 0, "control": 0,
			"script": 0, "retired_during_expiry": 0, "retained_slot": 0}
	active = true


static func finish() -> Dictionary:
	active = false
	return {"version": 1, "pending": pending_numeric.size(), "parts": coverage}


static func add_event(metric: String, kind: String, count := 1) -> void:
	if not coverage.has(metric):
		return
	var bucket: Dictionary = coverage[metric]
	bucket[kind] = bucket.get(kind, 0) + count


static func finish_numeric(lid: int, kind := "retired_during_expiry") -> void:
	if pending_numeric.erase(lid):
		add_event("expirations", kind)


static func identity(unit: Object) -> String:
	if not is_instance_valid(unit) or not "runtime" in unit:
		return "unknown"
	if unit.runtime.vitals_borrowed:
		return "proxy"
	var spec: Variant = unit.clazz
	if spec == null or not "is_boss" in spec or not "population_weight" in spec:
		return "other_actor"
	return "boss" if spec.is_boss else "elite" if spec.population_weight >= 2 else "ordinary_actor"
