extends RefCounted
## Synchronous combat scopes only. Children are indexed by parent and tag.
static var active := false
static var damage := false
static var aura := false
static var rows: Array
static var names: Dictionary
static var hits: Dictionary
static var current := 0
static var errors := 0

static func reset(mode := "all") -> void:
	rows = [{"children": {}, "path": ""}]
	names = {}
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
		if label.is_empty() and "_def" in obj and obj.get("_def") != null:
			label = obj.get("_def").get_script().resource_path.get_file().get_basename()
		names[script] = label if label else "unknown"
	push(phase + names[script])

static func push(tag: String) -> void:
	var parent: Dictionary = rows[current]
	var idx: int = parent.children.get(tag, 0)
	if idx == 0:
		idx = rows.size()
		parent.children[tag] = idx
		rows.append({"path": parent.path + "/" + tag, "parent": current, "children": {},
			"calls": 0, "us": 0, "self_us": 0, "nested": 0, "start": 0})
	current = idx
	var row: Dictionary = rows[idx]
	row.calls += 1
	row.nested = 0
	row.start = Time.get_ticks_usec()

static func pop() -> void:
	var now := Time.get_ticks_usec()
	if current == 0:
		errors += 1
		return
	var row: Dictionary = rows[current]
	var elapsed: int = now - row.start
	row.us += elapsed
	row.self_us += elapsed - row.nested
	current = row.parent
	if current:
		rows[current].nested += elapsed

static func script_hit(ctx: Variant) -> void:
	var id := str(ctx.skill.id) if ctx.skill is Skill else "unbound"
	var key := "%s|%s|%s" % [id, ctx.hit_role, rows[current].path]
	hits[key] = hits.get(key, 0) + 1

static func finish() -> Dictionary:
	active = false
	var out := {"errors": errors + int(current != 0), "damage": damage, "aura": aura,
		"hits": hits, "rows": []}
	damage = false
	aura = false
	for i in range(1, rows.size()):
		var r: Dictionary = rows[i]
		out.rows.append({"path": r.path, "calls": r.calls, "us": r.us, "self_us": r.self_us})
	return out
