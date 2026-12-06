extends RefCounted

const MAX_DEPTH := 8
const MAX_PER_TICK := 5
const STEPS_PER_TICK := 4096
const ROOT_TTL_TICKS := 1200

class Trigger extends RefCounted:
	var root: String
	var subscription: StringName
	var depth: int
	var action: Callable


var tick := 0
var rejected := 0
var peak_pending := 0
var deferred_steps := 0
var rejected_rule_limit := 0
var _read_index := 0
var _pending: Array[Trigger] = []
var _expiry_buckets: Dictionary = {}
var _seen_roots: Dictionary[String, int] = {}
var _tick_counts: Dictionary[StringName, int] = {}


func enqueue(root: String, subscription: StringName, depth: int, action: Callable) -> bool:
	var key := "%s/%s" % [root, subscription]
	if depth > MAX_DEPTH or _seen_roots.has(key):
		rejected += 1
		return false
	var expires := tick + ROOT_TTL_TICKS
	_seen_roots[key] = expires
	_expiry_buckets.get_or_add(expires, []).append(key)
	var trigger := Trigger.new()
	trigger.root = root
	trigger.subscription = subscription
	trigger.depth = depth
	trigger.action = action
	_pending.append(trigger)
	peak_pending = maxi(peak_pending, _pending.size() - _read_index)
	return true


func advance() -> void:
	tick += 1
	_tick_counts.clear()
	for key in _expiry_buckets.get(tick, []):
		if int(_seen_roots.get(key, -1)) == tick:
			_seen_roots.erase(key)
	_expiry_buckets.erase(tick)
	for index in STEPS_PER_TICK:
		if _read_index >= _pending.size():
			break
		var trigger := _pending[_read_index]
		_read_index += 1
		var count: int = _tick_counts.get(trigger.subscription, 0)
		if count >= MAX_PER_TICK:
			_seen_roots.erase("%s/%s" % [trigger.root, trigger.subscription])
			rejected += 1
			rejected_rule_limit += 1
			continue
		_tick_counts[trigger.subscription] = count + 1
		if trigger.action.is_valid():
			trigger.action.call()

	deferred_steps = _pending.size() - _read_index
	if deferred_steps == 0:
		_pending.clear()
	else:
		_pending = _pending.slice(_read_index)
	_read_index = 0


func clear() -> void:
	_pending.clear()
	_read_index = 0
	_seen_roots.clear()
	_expiry_buckets.clear()
	deferred_steps = 0
	peak_pending = 0
	_tick_counts.clear()
