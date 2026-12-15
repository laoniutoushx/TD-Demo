extends RefCounted
## Synchronous combat scopes only. Children are indexed by parent and tag.
class Scope:
	var path := ""
	var parent := 0
	var children := {}
	var calls := 0
	var us := 0
	var self_us := 0
	var nested := 0
	var start := 0


static var active := false
static var damage := false
static var aura := false
static var rows: Variant
static var names: Variant
static var pending_numeric := {}
static var coverage := {}
static var proxy_hits := {}
static var hits: Variant
static var current := 0
static var errors := 0

static func reset(mode := "all") -> void:
	rows = [Scope.new()]
	if names == null:
		names = {}
	pending_numeric.clear()
	coverage = {"hits": {}, "kills": {}, "expirations": {}}
	proxy_hits = {}
	hits = {}
	current = 0
	errors = 0
	active = true
	damage = mode in ["all", "damage"]
	aura = mode in ["all", "aura"]

static func effect(obj: Object, phase: String) -> void:
	var script: Script = obj.get_script()
	if not names.has(script):
		var label := script.resource_path.get_file().get_slice("::", 0).get_basename()
		if "_rt" in obj and phase == "zone:":
			label = "aura_adapter"
		elif "runtime" in obj and phase == "zone:":
			label = "enemy_aura"
		elif label.is_empty() and "_def" in obj and obj.get("_def") != null:
			label = obj.get("_def").get_script().resource_path.get_file().get_basename()
		names[script] = label if label else "unknown"
	push(phase + names[script])

static func push(tag: String) -> void:
	var parent: Scope = rows[current]
	var idx: int = parent.children.get(tag, 0)
	if idx == 0:
		idx = rows.size()
		parent.children[tag] = idx
		var child := Scope.new()
		child.path = parent.path + "/" + tag
		child.parent = current
		rows.append(child)
	current = idx
	var row: Scope = rows[idx]
	row.calls += 1
	row.nested = 0
	row.start = Time.get_ticks_usec()

static func pop() -> void:
	var now := Time.get_ticks_usec()
	if current == 0:
		errors += 1
		return
	var row: Scope = rows[current]
	var elapsed: int = now - row.start
	row.us += elapsed
	row.self_us += elapsed - row.nested
	current = row.parent
	if current:
		rows[current].nested += elapsed

static func add_event(metric: String, kind: String, count := 1) -> void:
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


static func proxy_hit(ctx: Variant, target: Object, origin: String, reason: String) -> void:
	var source: Variant = ctx.source
	var label := str(source.clazz.clz_name) if is_instance_valid(source) and source.clazz != null else "unknown"
	if ctx.skill is Object and is_instance_valid(ctx.skill) and "id" in ctx.skill:
		label = str(ctx.skill.id)
	var key := "%s|%s|%s|%s|%s|%s" % [origin,
		label, ctx.hit_role, rows[current].path, identity(target), reason]
	proxy_hits[key] = proxy_hits.get(key, 0) + 1


static func script_hit(ctx: Variant) -> void:
	var id := str(ctx.skill.id) if ctx.skill is Object and is_instance_valid(ctx.skill) and "id" in ctx.skill else "unbound"
	var key := "%s|%s|%s" % [id, ctx.hit_role, rows[current].path]
	hits[key] = hits.get(key, 0) + 1

static func finish() -> Dictionary:
	active = false
	var out := {"errors": errors + int(current != 0), "damage": damage, "aura": aura,
		"hits": hits, "proxy_hits": proxy_hits, "coverage": coverage, "rows": []}
	damage = false
	aura = false
	for i in range(1, rows.size()):
		var r: Scope = rows[i]
		out.rows.append({"path": r.path, "calls": r.calls, "us": r.us, "self_us": r.self_us})
	names = null
	rows = null
	hits = null
	return out
