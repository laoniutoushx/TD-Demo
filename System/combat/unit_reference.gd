extends RefCounted

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

# Keep this helper usable by standalone tests before autoloads exist.
static var _enabled := CombatRuntime.has(&"unit-pool")


# Reuse only the immutable weak handle of this exact public lifetime.
# A duplicated scene may carry another actor's handle, so verify the owner.
static func of(value: Object) -> WeakRef:
	if not is_instance_valid(value):
		return null
	if (_enabled or value.has_meta(&"_world_proxy")) and value.has_method(&"_cached_combat_reference"):
		return value.call(&"_cached_combat_reference")
	return weakref(value)


## A scheduled attack, cast or flight retains its facade while it owns
## this WeakRef. The facade owns only a weak link back to that token.
## Never use the unit's permanently cached reference as this token.
static func retain(value: Object) -> WeakRef:
	if not is_instance_valid(value):
		return null
	if not value.has_meta(&"_world_proxy"):
		return of(value)
	var token: WeakRef
	if value.has_meta(&"_world_target_ref"):
		token = value.get_meta(&"_world_target_ref").get_ref()
	if token == null:
		token = weakref(value)
		value.set_meta(&"_world_target_ref", weakref(token))
	return token


static func is_retained(value: Object) -> bool:
	return is_instance_valid(value) and value.has_meta(&"_world_target_ref") \
		and value.get_meta(&"_world_target_ref").get_ref() != null


## Use only in per-effect visited sets. Node IDs are positive, and the
## negated birth-stamped handle survives facade release and recreation.
static func hit_key(unit: Object) -> int:
	return -int(unit.get_meta(&"_world_proxy")) if unit.has_meta(&"_world_proxy") else unit.get_instance_id()
