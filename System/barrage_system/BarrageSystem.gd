class_name BarrageSystem extends Node3D

const PROJECTILE_SCENE = preload("res://System/barrage_system/projectile.tscn")

const MAX_VISIBLE_FLIGHTS := 128

class Flight extends RefCounted:
	signal completed(position: Vector3, arrived: bool)
	var source: WeakRef
	var target: WeakRef
	var independent := false
	var origin: Vector3
	var speed: float
	var arc_factor: float = 4.0
	var elapsed := 0.0
	var progress := 0.0
	var position: Vector3
	var visual: Node3D
	var arrived := false

var _flights: Array[Flight] = []
var _visible_flights := 0
var peak_flights := 0
var merged_flight_visuals := 0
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
	_advance_flights(delta)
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


func _advance_flights(delta: float) -> void:
	if _flights.is_empty():
		return
	var completed: Array[Flight] = []
	var write := 0
	for flight in _flights:
		flight.elapsed += delta
		var target: BaseUnit = flight.target.get_ref()
		if not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_inside_tree() or not target.is_alive() or flight.speed <= 0.0 or flight.elapsed >= 15.0 or (not flight.independent and not is_instance_valid(flight.source.get_ref())):
			completed.append(flight)
			continue
		var target_pos := Vector3(target.global_position.x, target._height * 0.5, target.global_position.z)
		flight.progress = minf(1.0, flight.progress + delta * flight.speed / maxf(flight.origin.distance_to(target_pos), 0.001))
		flight.position = flight.origin.lerp(target_pos, flight.progress) + Vector3.UP * flight.arc_factor * flight.progress * (1.0 - flight.progress)
		if is_instance_valid(flight.visual):
			flight.visual.global_position = flight.position
			if target_pos.distance_squared_to(flight.position) > 0.0025:
				CommonUtil.safe_look_at(flight.visual, flight.position, target_pos)
		if flight.progress >= 1.0 or target_pos.distance_squared_to(flight.position) < 1.0:
			flight.arrived = true
			completed.append(flight)
			continue
		_flights[write] = flight
		write += 1
	_flights.resize(write)
	for flight in completed:
		_release_visual(flight)
		flight.completed.emit(flight.position, flight.arrived)


func _release_visual(flight: Flight) -> void:
	if is_instance_valid(flight.visual):
		flight.visual.queue_free()
		_visible_flights -= 1


func action(source, fire_pos: Vector3, target, fire_pos_mark: Marker3D, _attack_uid := "", independent := false, tint: Color = Color.WHITE) -> Array:
	if not is_instance_valid(source) or not is_instance_valid(target) or not is_instance_valid(fire_pos_mark) or fire_pos_mark.fire_projectile == null:
		return []
	var flight := Flight.new()
	flight.source = weakref(source)
	flight.target = weakref(target)
	flight.independent = independent
	flight.origin = fire_pos
	flight.position = fire_pos
	flight.speed = source.projectile_speed
	flight.arc_factor = maxf(0.0, float(source.get(&"projectile_arc"))) if source.get(&"projectile_arc") != null else 4.0
	if _visible_flights < MAX_VISIBLE_FLIGHTS:
		var effect := fire_pos_mark.fire_projectile.instantiate() as Node3D
		if effect != null:
			flight.visual = effect
			_visible_flights += 1
			if tint != Color.WHITE:
				_tint_projectile_effect(effect, tint)
			add_child(effect)
			effect.global_position = fire_pos
			var animation = CommonUtil.get_first_node_by_node_type(effect, "AnimationPlayer")
			if animation and animation.has_animation(Constants.ANIM_RUN):
				animation.play(Constants.ANIM_RUN)
	else:
		merged_flight_visuals += 1
	_flights.append(flight)
	peak_flights = maxi(peak_flights, _flights.size())
	var generation := _generation
	var completion: Array = await flight.completed
	if not completion[1] or not is_inside_tree() or generation != _generation:
		return []
	var victim: BaseUnit = flight.target.get_ref()
	if not is_instance_valid(victim) or victim.is_queued_for_deletion() or not victim.is_alive():
		return []
	return [completion[0], victim.get_instance_id(), victim]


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
	var cancelled := _flights
	_flights = []
	for flight in cancelled:
		_release_visual(flight)
		flight.completed.emit(flight.position, false)
	_visible_flights = 0
	peak_flights = 0
	merged_flight_visuals = 0
	_active_projectiles.clear()
	for projectile in get_children():
		if projectile.has_method(&"cancel_flight"):
			projectile.cancel_flight()
		else:
			projectile.queue_free()
