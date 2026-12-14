class_name ExecutionContext
extends RefCounted

var session_id: int = 0
var cast_id: int = 0
var phase_generation: int = 0
var root_event_id: String = ""
var parent_event_id: int = 0
var proc_depth: int = 0
var origin_pos: Vector3 = Vector3.ZERO
var direction: Vector3 = Vector3.FORWARD
var target_pos: Vector3 = Vector3.ZERO
var source_ref: WeakRef = null
var target_ref: WeakRef = null
var source_snapshot: Dictionary = {}
var params: Dictionary = {}
var trace: Array[Dictionary] = []
var trace_enabled := false


static func create_for_cast(
	p_session_id: int,
	p_cast_id: int,
	source: Object,
	target: Object = null,
	p_target_pos: Vector3 = Vector3.ZERO
) -> ExecutionContext:
	var ctx := ExecutionContext.new()
	ctx.session_id = p_session_id
	ctx.cast_id = p_cast_id
	ctx.target_pos = p_target_pos
	if is_instance_valid(source):
		ctx.source_ref = preload("res://System/combat/unit_reference.gd").of(source)
		if source is Node3D:
			var src_node := source as Node3D
			ctx.origin_pos = src_node.global_position if src_node.is_inside_tree() else src_node.position
		ctx.source_snapshot = _snapshot_source(source)
	if is_instance_valid(target):
		ctx.target_ref = preload("res://System/combat/unit_reference.gd").retain(target)
		if target is Node3D and p_target_pos == Vector3.ZERO:
			var tgt_node := target as Node3D
			ctx.target_pos = tgt_node.global_position if tgt_node.is_inside_tree() else tgt_node.position
	var delta_vec := ctx.target_pos - ctx.origin_pos
	delta_vec.y = 0.0
	if delta_vec.length_squared() > 0.0001:
		ctx.direction = delta_vec.normalized()
	elif source is Node3D:
		var src_node_dir := source as Node3D
		var fwd := -(src_node_dir.global_basis.z if src_node_dir.is_inside_tree() else src_node_dir.basis.z)
		fwd.y = 0.0
		if fwd.length_squared() > 0.0001:
			ctx.direction = fwd.normalized()
	return ctx


static func _snapshot_source(source: Object) -> Dictionary:
	var owner_idx: Variant = source.get(&"player_owner_idx")
	var atk_val: Variant = source.get(&"attack_value")
	var crit_chance: Variant = source.get(&"critical_hit_chance")
	var crit_mult: Variant = source.get(&"critical_hit_factor")
	var atk_spd: Variant = source.get(&"attack_speed")
	var level_val: Variant = source.get(&"level")
	return {
		"source_id": source.get_instance_id(),
		"team": int(owner_idx) if owner_idx != null else 0,
		"level": int(level_val) if level_val != null else 1,
		"base_damage": float(atk_val) if atk_val != null else 0.0,
		"crit_chance": float(crit_chance) if crit_chance != null else 0.0,
		"crit_multiplier": float(crit_mult) if crit_mult != null else 1.5,
		"attack_interval": maxf(0.05, float(atk_spd)) if atk_spd != null else 1.0,
	}


func get_snapshot_node(key: String) -> Object:
	var entry: Variant = source_snapshot.get(key)
	if not is_instance_valid(entry):
		return null
	return entry.get_ref() if entry is WeakRef else entry


func get_source() -> Object:
	return source_ref.get_ref() if source_ref != null else null


func get_target() -> Object:
	return target_ref.get_ref() if target_ref != null else null


static func from_event_payload(payload: CombatEventPayload, source: Object, target: Object = null) -> ExecutionContext:
	var pos: Vector3 = payload.position if payload != null else Vector3.ZERO
	var sid: int = payload.session_id if payload != null else 0
	var eid: int = payload.event_id if payload != null else 0
	var ctx := create_for_cast(sid, eid, source, target, pos)
	if payload != null:
		ctx.root_event_id = payload.root_id
		ctx.parent_event_id = payload.event_id
		ctx.proc_depth = payload.depth + 1
		ctx.source_snapshot["event_payload"] = payload
	return ctx


func derive_for_target(new_target: Object, new_pos: Vector3 = Vector3.ZERO, increment_depth: bool = true) -> ExecutionContext:
	var src := get_source()
	var resolved_pos: Vector3 = new_pos if new_pos != Vector3.ZERO else target_pos
	var child := create_for_cast(session_id, cast_id, src, new_target, resolved_pos)
	child.direction = direction
	child.root_event_id = root_event_id
	child.parent_event_id = parent_event_id
	child.proc_depth = proc_depth + (1 if increment_depth else 0)
	child.params = params.duplicate()
	child.source_snapshot = source_snapshot.duplicate()
	return child


func derived_attack_tier() -> int:
	var owner := get_source()
	var runtime: Variant = owner.get(&"runtime") if is_instance_valid(owner) else null
	return clampi(int(runtime.star_level), 1, 3) if runtime != null else 1


func apply_lineage_to_damage(dmg_ctx: Variant) -> void:
	if dmg_ctx == null:
		return
	var r_id: String = root_event_id
	var p_id: int = parent_event_id
	var d: int = proc_depth
	var parent: CombatEventPayload = source_snapshot.get("event_payload") as CombatEventPayload
	if parent != null:
		if r_id.is_empty():
			r_id = parent.root_id
		if p_id == 0:
			p_id = parent.event_id
		if d == 0:
			d = parent.depth + 1
	if not r_id.is_empty():
		dmg_ctx.attack_uid = r_id
	if p_id != 0:
		dmg_ctx.parent_event_id = p_id
	if d > 0:
		dmg_ctx.proc_depth = d


func record_trace(event: StringName, detail: Dictionary = {}) -> void:
	if not trace_enabled:
		return
	trace.append({
		"cast_id": cast_id,
		"phase_gen": phase_generation,
		"event": event,
		"detail": detail,
	})
