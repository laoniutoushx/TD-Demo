class_name BarrageSystem extends Node3D

const PROJECTILE_SCENE = preload("res://System/barrage_system/projectile.tscn")

const MAX_VISIBLE_FLIGHTS := 128
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")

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
	var scene_path: String = ""
	var arrived := false
	var generation: int
	var on_complete: Callable

var _flights: Array[Flight] = []
var _visible_flights := 0
var peak_flights := 0
var merged_flight_visuals := 0
var _generation := 0
var _active_projectiles: Array[Node3D] = []
var _visual_pools: Dictionary = {} # scene_path -> Array[Node3D]
static var _tinted_mat_cache: Dictionary = {} # "rid:rgba32" -> StandardMaterial3D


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
	var started := Pressure.begin()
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
		if is_instance_valid(flight.visual) and flight.visual.is_inside_tree():
			if target_pos.distance_squared_to(flight.position) > 0.0025:
				_set_visual_transform(flight.visual, flight.position, target_pos)
			else:
				flight.visual.global_position = flight.position
		if flight.progress >= 1.0 or target_pos.distance_squared_to(flight.position) < 1.0:
			flight.arrived = true
			completed.append(flight)
			continue
		_flights[write] = flight
		write += 1
	_flights.resize(write)
	Pressure.end("projectile_advance", started)
	for flight in completed:
		_release_visual(flight)
		_complete_flight(flight, flight.arrived)


func _set_visual_transform(visual: Node3D, from_pos: Vector3, to_pos: Vector3) -> void:
	var dir := (to_pos - from_pos).normalized()
	var up := Vector3.UP if absf(dir.dot(Vector3.UP)) < 0.99 else Vector3.FORWARD
	var s := visual.scale
	var basis := Basis.looking_at(dir, up).scaled(s)
	visual.global_transform = Transform3D(basis, from_pos)


func _prepare_visual_metadata(root: Node3D) -> void:
	var gi_list: Array = []
	var orig_mats: Array = []
	var gpu_parts: Array = []
	var cpu_parts: Array = []
	var lights: Array[Light3D] = []
	var light_energies: Array[float] = []
	var ap: AnimationPlayer = null
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is GeometryInstance3D:
			var gi := node as GeometryInstance3D
			gi_list.append(gi)
			orig_mats.append(gi.material_override)
		if node is GPUParticles3D:
			gpu_parts.append(node)
		elif node is CPUParticles3D:
			cpu_parts.append(node)
		elif node is Light3D and not node is DirectionalLight3D and node.visible:
			lights.append(node)
			light_energies.append(node.light_energy)
		elif node is AnimationPlayer and ap == null:
			ap = node as AnimationPlayer
		elif node is AudioStreamPlayer3D:
			var asp := node as AudioStreamPlayer3D
			asp.autoplay = false
			asp.stop()
		for ch in node.get_children():
			stack.append(ch)
	root.set_meta(&"_proj_gi", gi_list)
	root.set_meta(&"_proj_orig_mats", orig_mats)
	root.set_meta(&"_proj_gpu_parts", gpu_parts)
	root.set_meta(&"_proj_cpu_parts", cpu_parts)
	root.set_meta(&"_proj_lights", lights)
	root.set_meta(&"_proj_light_energies", light_energies)
	root.set_meta(&"_proj_ap", ap)


func _acquire_visual(packed: PackedScene, tint: Color, fire_pos: Vector3) -> Node3D:
	var key: String = packed.resource_path
	var pool: Array = _visual_pools.get(key, [])
	var effect: Node3D = null
	while not pool.is_empty():
		var cand: Variant = pool.pop_back()
		if is_instance_valid(cand) and not (cand as Node).is_queued_for_deletion():
			effect = cand as Node3D
			break
	if effect == null:
		effect = packed.instantiate() as Node3D
		if effect == null:
			return null
		_prepare_visual_metadata(effect)
		add_child(effect)

	if not effect.is_inside_tree() or effect.is_queued_for_deletion():
		effect.queue_free()
		return null
	effect.global_position = fire_pos
	effect.visible = true
	effect.set_process(true)
	effect.set_physics_process(true)
	_apply_visual_tint(effect, tint)
	var lights: Array[Light3D] = effect.get_meta(&"_proj_lights")
	var energies: Array[float] = effect.get_meta(&"_proj_light_energies")
	for index in lights.size():
		VFXSystem.update_effect_light(lights[index], energies[index])
	for p in effect.get_meta(&"_proj_gpu_parts", []):
		if is_instance_valid(p):
			(p as GPUParticles3D).restart()
			(p as GPUParticles3D).emitting = true
	for p in effect.get_meta(&"_proj_cpu_parts", []):
		if is_instance_valid(p):
			(p as CPUParticles3D).restart()
			(p as CPUParticles3D).emitting = true
	var ap: Variant = effect.get_meta(&"_proj_ap") if effect.has_meta(&"_proj_ap") else null
	if is_instance_valid(ap) and (ap as AnimationPlayer).has_animation(Constants.ANIM_RUN):
		(ap as AnimationPlayer).play(Constants.ANIM_RUN)
	return effect


func _release_visual(flight: Flight) -> void:
	var effect := flight.visual
	flight.visual = null
	if not is_instance_valid(effect):
		return
	_visible_flights = maxi(0, _visible_flights - 1)
	for light in effect.get_meta(&"_proj_lights"):
		VFXSystem.update_effect_light(light, 0.0)
	if not is_inside_tree() or flight.scene_path.is_empty():
		effect.queue_free()
		return
	var pool: Array = _visual_pools.get_or_add(flight.scene_path, [])
	if pool.size() >= MAX_VISIBLE_FLIGHTS:
		effect.queue_free()
		return
	effect.visible = false
	effect.set_process(false)
	effect.set_physics_process(false)
	var ap: Variant = effect.get_meta(&"_proj_ap") if effect.has_meta(&"_proj_ap") else null
	if is_instance_valid(ap):
		(ap as AnimationPlayer).stop()
	for p in effect.get_meta(&"_proj_gpu_parts", []):
		if is_instance_valid(p):
			(p as GPUParticles3D).emitting = false
	for p in effect.get_meta(&"_proj_cpu_parts", []):
		if is_instance_valid(p):
			(p as CPUParticles3D).emitting = false
	pool.append(effect)


func action(source, fire_pos: Vector3, target, fire_pos_mark: Marker3D, _attack_uid := "", independent := false, tint: Color = Color.WHITE) -> Array:
	var flight := _launch_flight(source, fire_pos, target, fire_pos_mark, independent, tint, Callable())
	if flight == null:
		return []
	var completion: Array = await flight.completed
	var victim: BaseUnit = flight.target.get_ref()
	if not completion[1] or flight.generation != _generation or not is_instance_valid(victim):
		return []
	return [completion[0], victim.get_instance_id(), victim]


func launch_flight(source: BaseUnit, fire_pos: Vector3, target: BaseUnit, mark: Marker3D, on_complete: Callable, independent := false, tint := Color.WHITE) -> bool:
	return _launch_flight(source, fire_pos, target, mark, independent, tint, on_complete) != null


func _launch_flight(source, fire_pos: Vector3, target, fire_pos_mark: Marker3D, independent: bool, tint: Color, on_complete: Callable) -> Flight:
	if not is_inside_tree() or not is_instance_valid(source) or not is_instance_valid(target) or not is_instance_valid(fire_pos_mark) or fire_pos_mark.fire_projectile == null:
		return null
	var flight := Flight.new()
	flight.generation = _generation
	flight.on_complete = on_complete
	flight.source = weakref(source)
	flight.target = weakref(target)
	flight.independent = independent
	flight.origin = fire_pos
	flight.position = fire_pos
	flight.speed = source.projectile_speed
	flight.arc_factor = maxf(0.0, float(source.get(&"projectile_arc"))) if source.get(&"projectile_arc") != null else 4.0
	flight.scene_path = fire_pos_mark.fire_projectile.resource_path
	if _visible_flights < MAX_VISIBLE_FLIGHTS:
		var effect := _acquire_visual(fire_pos_mark.fire_projectile, tint, fire_pos)
		if effect != null:
			flight.visual = effect
			_visible_flights += 1
	else:
		merged_flight_visuals += 1
	_flights.append(flight)
	peak_flights = maxi(peak_flights, _flights.size())
	return flight


func _complete_flight(flight: Flight, arrived: bool) -> void:
	var victim: BaseUnit = flight.target.get_ref()
	var hit := arrived and is_inside_tree() and flight.generation == _generation and is_instance_valid(victim) and not victim.is_queued_for_deletion() and victim.is_inside_tree() and victim.is_alive()
	if flight.on_complete.is_valid():
		flight.on_complete.call(flight.position, victim if hit else null)
	else:
		flight.completed.emit(flight.position, hit)


func _apply_visual_tint(effect: Node3D, tint: Color) -> void:
	var gi_list: Array = effect.get_meta(&"_proj_gi", [])
	var orig_mats: Array = effect.get_meta(&"_proj_orig_mats", [])
	var is_white := tint == Color.WHITE
	var tint_rgba := tint.to_rgba32()
	for i in gi_list.size():
		var gi := gi_list[i] as GeometryInstance3D
		if not is_instance_valid(gi):
			continue
		var orig: Material = orig_mats[i] if i < orig_mats.size() else null
		if is_white:
			gi.material_override = orig
		elif orig is StandardMaterial3D:
			var cache_key := "%d:%d" % [orig.get_rid().get_id(), tint_rgba]
			var cached_mat: StandardMaterial3D = _tinted_mat_cache.get(cache_key)
			if cached_mat == null:
				cached_mat = (orig as StandardMaterial3D).duplicate() as StandardMaterial3D
				cached_mat.albedo_color = tint
				cached_mat.emission = tint
				_tinted_mat_cache[cache_key] = cached_mat
			gi.material_override = cached_mat


func reset_session() -> void:
	_generation += 1
	var cancelled := _flights
	_flights = []
	for flight in cancelled:
		flight.scene_path = ""
		_release_visual(flight)
		_complete_flight(flight, false)
	for pool in _visual_pools.values():
		for v in pool:
			if is_instance_valid(v):
				(v as Node).queue_free()
	_visual_pools.clear()
	_visible_flights = 0
	peak_flights = 0
	merged_flight_visuals = 0
	_active_projectiles.clear()
	for projectile in get_children():
		if projectile.has_method(&"cancel_flight"):
			projectile.cancel_flight()
		else:
			projectile.queue_free()
