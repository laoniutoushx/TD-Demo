class_name BarrageSystem extends Node3D

const PROJECTILE_SCENE = preload("res://System/barrage_system/projectile.tscn")

var _generation := 0
var _active_projectiles: Array[Node3D] = []


func _ready() -> void:
	SystemUtil.barrage_system = self
	child_entered_tree.connect(_on_child_entered)
	child_exiting_tree.connect(_on_child_exiting)


func _on_child_entered(node: Node) -> void:
	if node is Node3D and node.has_method(&"step_flight"):
		node.set_physics_process(false)
		_active_projectiles.append(node)


func _on_child_exiting(node: Node) -> void:
	if node is Node3D:
		_active_projectiles.erase(node)


func _physics_process(delta: float) -> void:
	if _active_projectiles.is_empty():
		return
	var idx := _active_projectiles.size() - 1
	while idx >= 0:
		var proj: Node3D = _active_projectiles[idx]
		if not is_instance_valid(proj) or proj.is_queued_for_deletion():
			_active_projectiles.remove_at(idx)
		else:
			proj.step_flight(delta)
		idx -= 1


# Completion belongs to the projectile, not a dynamically allocated signal on
# this persistent system. Cancellation always resolves the waiting attack.
func action(source, fire_pos: Vector3, target, fire_pos_mark: Marker3D, attack_uid := "", independent := false, tint: Color = Color.WHITE) -> Array:
	if not is_instance_valid(source) or not is_instance_valid(target) or not is_instance_valid(fire_pos_mark):
		return []
	if fire_pos_mark.fire_projectile == null:
		return []
	var projectile = PROJECTILE_SCENE.instantiate()
	projectile.source = source
	projectile.independent = independent
	projectile.set_meta("attack_uid", attack_uid)
	projectile.target = target
	projectile.fire_pos = fire_pos
	projectile.speed = source.projectile_speed
	projectile.damage = source.attack_value
	var effect = fire_pos_mark.fire_projectile.instantiate()
	if tint != Color.WHITE and effect is Node:
		_tint_projectile_effect(effect, tint)
	projectile.add_child(effect)
	var target_id = target.get_instance_id()
	var generation := _generation
	add_child(projectile)
	var animation = CommonUtil.get_first_node_by_node_type(effect, "AnimationPlayer")
	if animation and animation.has_animation(Constants.ANIM_RUN):
		animation.play(Constants.ANIM_RUN)
	var completion = await projectile.resolved
	if not completion[1] or (not independent and not is_instance_valid(source)) or not is_instance_valid(target):
		return []
	# The completion signal is emitted while the projectile is leaving its parent.
	# Wait until that tree mutation is finished before the caller can launch another shot.
	var tree := get_tree()
	if tree == null:
		return []
	await tree.process_frame
	if not is_inside_tree() or generation != _generation or not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_inside_tree() or not target.is_alive() or (not independent and not is_instance_valid(source)):
		return []
	return [completion[0], target_id, target]


func _tint_projectile_effect(root: Node, tint: Color) -> void:
	if root is GeometryInstance3D:
		var gi := root as GeometryInstance3D
		var mat := gi.material_override
		if mat is StandardMaterial3D:
			var dup := (mat as StandardMaterial3D).duplicate() as StandardMaterial3D
			dup.albedo_color = tint
			dup.emission = tint
			gi.material_override = dup
	for child in root.get_children():
		_tint_projectile_effect(child, tint)


func reset_session() -> void:
	_generation += 1
	_active_projectiles.clear()
	for projectile in get_children():
		if projectile.has_method(&"cancel_flight"):
			projectile.cancel_flight()
		else:
			projectile.queue_free()
