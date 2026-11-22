class_name CombatEventPayload
extends RefCounted

var event_name: StringName = &""
var root_id: String = ""
var event_id := 0
var parent_event_id := 0
var session_id := 0
var depth: int = 0
var source: Object = null
var target: Object = null
var position: Vector3 = Vector3.ZERO
var damage_ctx: RefCounted = null
var damage_result: RefCounted = null
var meta: Dictionary = {}


static func create(
	p_event_name: StringName,
	p_root_id: String = "",
	p_source: Object = null,
	p_target: Object = null,
	p_depth: int = 0,
	p_meta: Dictionary = {}
) -> CombatEventPayload:
	var payload := CombatEventPayload.new()
	payload.event_name = p_event_name
	payload.root_id = p_root_id
	payload.source = p_source
	payload.target = p_target
	payload.depth = p_depth
	payload.meta = p_meta.duplicate()
	if is_instance_valid(p_target) and p_target is Node3D and (p_target as Node3D).is_inside_tree():
		payload.position = (p_target as Node3D).global_position
	elif is_instance_valid(p_source) and p_source is Node3D and (p_source as Node3D).is_inside_tree():
		payload.position = (p_source as Node3D).global_position
	return payload
