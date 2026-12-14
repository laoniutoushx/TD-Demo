extends RefCounted

const MAX_DEPTH := 8
const MAX_PER_TICK := 5
const STEPS_PER_TICK := 4096
const ROOT_TTL_TICKS := 1200

class Trigger extends RefCounted:
	var dedup_key: String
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
var _trigger_pool: Array[Trigger] = []
var _expiry_buckets: Dictionary = {}
var _seen_roots: Dictionary[String, int] = {}
var _tick_counts: Dictionary[StringName, int] = {}


# Counts include already consumed entries until advance finishes. Never
# predict the limit across a deferred step boundary.
var _front_counts: Dictionary[StringName, int] = {}


func guaranteed_rejection(root: String, subscription: StringName, depth: int, prior_insertions := 0) -> bool:
	return depth > MAX_DEPTH or _seen_roots.has("%s/%s" % [root, subscription]) or (
		_pending.size() + prior_insertions < STEPS_PER_TICK and int(_front_counts.get(subscription, 0)) >= MAX_PER_TICK)


func enqueue(root: String, subscription: StringName, depth: int, action: Callable) -> bool:
	var key := "%s/%s" % [root, subscription]
	if depth > MAX_DEPTH or _seen_roots.has(key):
		rejected += 1
		return false
	var expires := tick + ROOT_TTL_TICKS
	_seen_roots[key] = expires
	_expiry_buckets.get_or_add(expires, []).append(key)
	var trigger: Trigger = Trigger.new() if _trigger_pool.is_empty() else _trigger_pool.pop_back()
	trigger.dedup_key = key
	trigger.subscription = subscription
	trigger.depth = depth
	trigger.action = action
	if _pending.size() < STEPS_PER_TICK:
		_front_counts[subscription] = int(_front_counts.get(subscription, 0)) + 1
	_pending.append(trigger)
	peak_pending = maxi(peak_pending, _pending.size() - _read_index)
	return true


func advance() -> void:
	tick += 1
	_tick_counts.clear()
	if _expiry_buckets.has(tick):
		for key in _expiry_buckets[tick]:
			if int(_seen_roots.get(key, -1)) == tick:
				_seen_roots.erase(key)
		_expiry_buckets.erase(tick)
	for index in STEPS_PER_TICK:
		if _read_index >= _pending.size():
			break
		var trigger := _pending[_read_index]
		_pending[_read_index] = null
		_read_index += 1
		var count: int = _tick_counts.get(trigger.subscription, 0)
		if count >= MAX_PER_TICK:
			_seen_roots.erase(trigger.dedup_key)
			rejected += 1
			rejected_rule_limit += 1
		else:
			_tick_counts[trigger.subscription] = count + 1
			if trigger.action.is_valid():
				trigger.action.call()
		trigger.action = Callable()
		trigger.dedup_key = ""
		trigger.subscription = &""
		_trigger_pool.append(trigger)

	_front_counts.clear()
	deferred_steps = _pending.size() - _read_index
	if deferred_steps == 0:
		_pending.clear()
	else:
		_pending = _pending.slice(_read_index)
		for i in mini(STEPS_PER_TICK, _pending.size()):
			var sub := _pending[i].subscription
			_front_counts[sub] = int(_front_counts.get(sub, 0)) + 1
	_read_index = 0


func clear() -> void:
	_front_counts.clear()
	_pending.clear()
	_read_index = 0
	_seen_roots.clear()
	_expiry_buckets.clear()
	deferred_steps = 0
	peak_pending = 0
	_tick_counts.clear()
