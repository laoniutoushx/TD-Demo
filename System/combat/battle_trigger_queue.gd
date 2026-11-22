extends RefCounted

const MAX_DEPTH := 8
const MAX_PER_TICK := 5
const MAX_QUEUED := 128
const ROOT_TTL_TICKS := 1200

class Trigger extends RefCounted:
	var root: String
	var subscription: StringName
	var depth: int
	var action: Callable


var tick := 0
var rejected := 0
var _pending: Array[Trigger] = []
var _seen_roots: Dictionary[String, int] = {}
var _tick_counts: Dictionary[StringName, int] = {}


func enqueue(root: String, subscription: StringName, depth: int, action: Callable) -> bool:
	var key := "%s/%s" % [root, subscription]
	if depth > MAX_DEPTH or _seen_roots.has(key) or _pending.size() >= MAX_QUEUED:
		rejected += 1
		return false
	_seen_roots[key] = tick + ROOT_TTL_TICKS
	var trigger := Trigger.new()
	trigger.root = root
	trigger.subscription = subscription
	trigger.depth = depth
	trigger.action = action
	_pending.append(trigger)
	return true


func advance() -> void:
	tick += 1
	_tick_counts.clear()
	# Check only the oldest keys. Dictionary insertion order matches expiry order.
	for key in _seen_roots.keys():
		if _seen_roots[key] > tick:
			break
		_seen_roots.erase(key)
	for index in MAX_QUEUED:
		if _pending.is_empty():
			break
		var trigger := _pending.pop_front() as Trigger
		var count: int = _tick_counts.get(trigger.subscription, 0)
		if count >= MAX_PER_TICK:
			_seen_roots.erase("%s/%s" % [trigger.root, trigger.subscription])
			rejected += 1
			continue
		_tick_counts[trigger.subscription] = count + 1
		if trigger.action.is_valid():
			trigger.action.call()


func clear() -> void:
	_pending.clear()
	_seen_roots.clear()
	_tick_counts.clear()
