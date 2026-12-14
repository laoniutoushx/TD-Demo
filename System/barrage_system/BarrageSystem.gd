class_name BarrageSystem extends Node3D

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")


const MAX_VISIBLE_FLIGHTS := 128
const BATCHED_MISSILE := "res://VFX/projectiles/missile/vfx_missile_07_running.tscn"
const MISSILE_BODY := ^"SM_Bullet_07_Bullets_M_0"
const MISSILE_CELL_SIZE := 32.0
const TRANSFORM_STRIDE := 12
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")

class MissileBatch:
	var node: MultiMeshInstance3D
	var buffer := PackedFloat32Array()
	var count := 0
	var bounds := AABB()

class SkillProjectilePhase extends Node:
	var active: Dictionary[int, Node3D] = {}
	var registered_in_physics: Dictionary[int, int] = {}
	var step_ids: Array[int] = []

	func _physics_process(delta: float) -> void:
		var started := Pressure.begin()
		Pressure.peak("skill_projectile_phase_size", active.size())
		var frame := Engine.get_physics_frames()
		step_ids.assign(active.keys())
		for id in step_ids:
			if registered_in_physics.get(id, -1) == frame:
				continue
			registered_in_physics.erase(id)
			var projectile: Node3D = active.get(id)
			if is_instance_valid(projectile) and not projectile.is_queued_for_deletion() and projectile.can_process():
				projectile.step_flight(delta)
		Pressure.end("skill_projectile_advance", started)

	func cancel_all() -> void:
		for projectile: Node3D in active.values():
			if is_instance_valid(projectile):
				projectile.cancel_flight()
		active.clear()
		registered_in_physics.clear()

class Flight extends RefCounted:
	signal completed(position: Vector3, arrived: bool)
	var source: WeakRef
	var target: WeakRef
	var independent := false
	var origin: Vector3
	var speed: float
	var arc_factor := 4.0
	var elapsed := 0.0
	var progress := 0.0
	var position: Vector3
	var visual: Node3D
	var batch_body: MeshInstance3D
	var scene_path: String = ""
	var arrived := false
	var generation: int
	var sequence: int
	var on_complete: Callable
	# Attack flights carry their launch snapshot directly. No bound Callable
	# per missile, and cancellation still drains the completion token.
	var attack_system: Node
	var attack: DamageCtx
	var on_hit: BuffDefinition
	var mark_ref: WeakRef
	var session: int
	var rolled_attack: float
	var finished: Callable

var _flights: Array[Flight] = []
var _flight_origins := PackedVector3Array()
var _flight_speeds := PackedFloat64Array()
var _flight_arcs := PackedFloat64Array()
var _flight_elapsed := PackedFloat64Array()
var _flight_progress := PackedFloat64Array()
var _completed_flights: Array[Flight] = []
var _next_flight_sequence := 0
var _visible_flights := 0
var peak_flights := 0
var merged_flight_visuals := 0
var _generation := 0
var _active_projectiles: Array[Node3D] = []
var _visual_pools: Dictionary = {} # scene_path -> Array[Node3D]
var missile_multimesh_enabled := false
var managed_skill_projectiles_enabled := false
var _native_flight: RefCounted
var _use_packed_flights := false
var _native_targets := PackedVector3Array()
var _missile_batches: Dictionary = {}
var _skill_projectile_phases: Dictionary[int, SkillProjectilePhase] = {}
var _next_skill_projectile_ticket := 0
static var _tinted_mat_cache: Dictionary = {} # "rid:rgba32" -> StandardMaterial3D


func _ready() -> void:
	SystemUtil.barrage_system = self
	var args := OS.get_cmdline_user_args()
	missile_multimesh_enabled = CombatRuntime.has(&"missile-multimesh") and DisplayServer.get_name() != "headless"
	managed_skill_projectiles_enabled = CombatRuntime.has(&"managed-skill-projectiles")
	if CombatRuntime.has(&"native-flight-step") and CombatRuntime.ensure_native() and ClassDB.class_exists(&"TDNativeFlightStep"):
		_native_flight = ClassDB.instantiate(&"TDNativeFlightStep") as RefCounted
	_use_packed_flights = _native_flight != null or "--no-packed-flight-step" not in args
	set_process(missile_multimesh_enabled)
	child_entered_tree.connect(_on_child_entered)
	child_exiting_tree.connect(_on_child_exiting)


func _on_child_entered(node: Node) -> void:
	if node is Node3D and node.has_method(&"step_flight"):
		node.set_physics_process(false)
		_active_projectiles.append(node)


func _on_child_exiting(node: Node) -> void:
	if node is Node3D:
		_active_projectiles.erase(node)


func register_skill_projectile(projectile: Node3D) -> int:
	if not managed_skill_projectiles_enabled or not projectile.is_inside_tree():
		return 0
	var parent := projectile.get_parent()
	var parent_id := parent.get_instance_id()
	var phase: SkillProjectilePhase = _skill_projectile_phases.get(parent_id)
	if not is_instance_valid(phase) or phase.is_queued_for_deletion():
		phase = SkillProjectilePhase.new()
		phase.name = "SkillProjectilePhase"
		parent.add_child(phase)
		parent.move_child(phase, projectile.get_index())
		_skill_projectile_phases[parent_id] = phase
		phase.tree_exited.connect(func() -> void: _skill_projectile_phases.erase(parent_id), CONNECT_ONE_SHOT)
	_next_skill_projectile_ticket += 1
	phase.active[_next_skill_projectile_ticket] = projectile
	# SceneTree snapshots its physics callbacks before stepping them.
	if Engine.is_in_physics_frame():
		phase.registered_in_physics[_next_skill_projectile_ticket] = Engine.get_physics_frames()
	return _next_skill_projectile_ticket


func unregister_skill_projectile(projectile: Node3D, ticket: int) -> void:
	if ticket == 0 or projectile.get_parent() == null:
		return
	var phase: SkillProjectilePhase = _skill_projectile_phases.get(projectile.get_parent().get_instance_id())
	if is_instance_valid(phase):
		phase.active.erase(ticket)
		phase.registered_in_physics.erase(ticket)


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


func _process(_delta: float) -> void:
	var started := Pressure.begin()
	for batch: MissileBatch in _missile_batches.values():
		batch.count = 0
	for flight in _flights:
		var body := flight.batch_body
		if not is_instance_valid(body) or not body.is_inside_tree():
			continue
		var transform := body.global_transform
		var origin := transform.origin
		var cell := Vector3i(floori(origin.x / MISSILE_CELL_SIZE), floori(origin.y / MISSILE_CELL_SIZE), floori(origin.z / MISSILE_CELL_SIZE))
		var batch: MissileBatch = _missile_batches.get(cell)
		if batch == null:
			batch = _create_missile_batch(body)
			_missile_batches[cell] = batch
		var offset := batch.count * TRANSFORM_STRIDE
		var basis := transform.basis
		batch.buffer[offset] = basis.x.x
		batch.buffer[offset + 1] = basis.y.x
		batch.buffer[offset + 2] = basis.z.x
		batch.buffer[offset + 3] = origin.x
		batch.buffer[offset + 4] = basis.x.y
		batch.buffer[offset + 5] = basis.y.y
		batch.buffer[offset + 6] = basis.z.y
		batch.buffer[offset + 7] = origin.y
		batch.buffer[offset + 8] = basis.x.z
		batch.buffer[offset + 9] = basis.y.z
		batch.buffer[offset + 10] = basis.z.z
		batch.buffer[offset + 11] = origin.z
		var bounds := transform * body.mesh.get_aabb()
		batch.bounds = bounds if batch.count == 0 else batch.bounds.merge(bounds)
		batch.count += 1
	for batch: MissileBatch in _missile_batches.values():
		var multimesh := batch.node.multimesh
		if batch.count > 0:
			multimesh.custom_aabb = batch.bounds
			multimesh.buffer = batch.buffer
		multimesh.visible_instance_count = batch.count
		Pressure.peak("missile_instances_per_bucket", batch.count)
	Pressure.end("missile_visual_submit", started)


func _create_missile_batch(body: MeshInstance3D) -> MissileBatch:
	var batch := MissileBatch.new()
	batch.node = MultiMeshInstance3D.new()
	batch.node.multimesh = MultiMesh.new()
	batch.node.multimesh.transform_format = MultiMesh.TRANSFORM_3D
	batch.node.multimesh.mesh = body.mesh
	batch.node.multimesh.instance_count = MAX_VISIBLE_FLIGHTS
	batch.node.multimesh.visible_instance_count = 0
	batch.node.material_override = body.material_override
	batch.node.layers = body.layers
	batch.node.cast_shadow = body.cast_shadow
	batch.node.top_level = true
	add_child(batch.node)
	batch.node.global_transform = Transform3D.IDENTITY
	batch.buffer.resize(MAX_VISIBLE_FLIGHTS * TRANSFORM_STRIDE)
	return batch


func _advance_flights(delta: float) -> void:
	if _flights.is_empty():
		return
	if not _use_packed_flights:
		_advance_object_flights(delta)
		return
	var started := Pressure.begin()
	var native_rows := PackedInt32Array()
	var native_positions := PackedVector3Array()
	var native_progress := PackedFloat64Array()
	var native_arrivals := PackedByteArray()
	if _native_flight != null:
		var result: Array = _run_native_flight_step(delta)
		if result.size() == 3:
			native_positions = result[0]
			native_progress = result[1]
			native_arrivals = result[2]
			native_rows.resize(_flights.size())
			for i in native_rows.size():
				native_rows[i] = i
	var slot := 0
	while slot < _flights.size():
		var flight := _flights[slot]
		_flight_elapsed[slot] += delta
		var target: BaseUnit = flight.target.get_ref()
		if not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_inside_tree() or not target.is_alive() or _flight_speeds[slot] <= 0.0 or _flight_elapsed[slot] >= 15.0 or (not flight.independent and not is_instance_valid(flight.source.get_ref())):
			_completed_flights.append(flight)
			if not native_rows.is_empty():
				native_rows[slot] = native_rows[_flights.size() - 1]
			_remove_flight_slot(slot)
			continue
		var target_world: Vector3 = target.get_world_position()
		var target_pos := Vector3(target_world.x, target._height * 0.5, target_world.z)
		var progress: float
		if native_rows.is_empty():
			var origin := _flight_origins[slot]
			progress = minf(1.0, _flight_progress[slot] + delta * _flight_speeds[slot] / maxf(origin.distance_to(target_pos), 0.001))
			flight.position = origin.lerp(target_pos, progress) + Vector3.UP * _flight_arcs[slot] * progress * (1.0 - progress)
		else:
			progress = native_progress[native_rows[slot]]
			flight.position = native_positions[native_rows[slot]]
		_flight_progress[slot] = progress
		var distance_squared := target_pos.distance_squared_to(flight.position)
		if is_instance_valid(flight.visual) and flight.visual.is_inside_tree():
			var visual_started := Pressure.begin() if flight.scene_path == BATCHED_MISSILE else -1
			if distance_squared > 0.0025:
				_set_visual_transform(flight.visual, flight.position, target_pos)
			else:
				flight.visual.global_position = flight.position
			Pressure.end("missile_visual_submit", visual_started)
		var arrived := progress >= 1.0 or distance_squared < 1.0
		if not native_rows.is_empty():
			arrived = native_arrivals[native_rows[slot]] == 1
		if arrived:
			flight.arrived = true
			_completed_flights.append(flight)
			if not native_rows.is_empty():
				native_rows[slot] = native_rows[_flights.size() - 1]
			_remove_flight_slot(slot)
			continue
		slot += 1
	if _completed_flights.size() > 1:
		_completed_flights.sort_custom(func(a: Flight, b: Flight) -> bool: return a.sequence < b.sequence)
	Pressure.end("projectile_advance", started)
	for flight in _completed_flights:
		_release_visual(flight)
		_complete_flight(flight, flight.arrived)
	_completed_flights.clear()


func _advance_object_flights(delta: float) -> void:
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
		var target_pos := target.get_world_position()
		target_pos.y = target._height * 0.5
		flight.progress = minf(1.0, flight.progress + delta * flight.speed / maxf(flight.origin.distance_to(target_pos), 0.001))
		flight.position = flight.origin.lerp(target_pos, flight.progress) + Vector3.UP * flight.arc_factor * flight.progress * (1.0 - flight.progress)
		if is_instance_valid(flight.visual) and flight.visual.is_inside_tree():
			var visual_started := Pressure.begin() if flight.scene_path == BATCHED_MISSILE else -1
			if target_pos.distance_squared_to(flight.position) > 0.0025:
				_set_visual_transform(flight.visual, flight.position, target_pos)
			else:
				flight.visual.global_position = flight.position
			Pressure.end("missile_visual_submit", visual_started)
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


func _run_native_flight_step(delta: float) -> Array:
	_native_targets.resize(_flights.size())
	for i in _flights.size():
		var target: BaseUnit = _flights[i].target.get_ref()
		if is_instance_valid(target) and target.is_inside_tree():
			var world: Vector3 = target.get_world_position()
			_native_targets[i] = Vector3(world.x, target._height * 0.5, world.z)
	return _native_flight.call(&"step", _flight_origins, _native_targets, _flight_progress, _flight_speeds, _flight_arcs, delta)


func native_flight_step_enabled() -> bool:
	return _native_flight != null


func _remove_flight_slot(slot: int) -> void:
	var last := _flights.size() - 1
	if slot != last:
		_flights[slot] = _flights[last]
		_flight_origins[slot] = _flight_origins[last]
		_flight_speeds[slot] = _flight_speeds[last]
		_flight_arcs[slot] = _flight_arcs[last]
		_flight_elapsed[slot] = _flight_elapsed[last]
		_flight_progress[slot] = _flight_progress[last]
	_flights.pop_back()
	_flight_origins.resize(last)
	_flight_speeds.resize(last)
	_flight_arcs.resize(last)
	_flight_elapsed.resize(last)
	_flight_progress.resize(last)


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
	if is_instance_valid(flight.batch_body):
		flight.batch_body.visible = true
	flight.batch_body = null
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


func launch_attack(system: Node, source: BaseUnit, target: BaseUnit, fire_pos: Vector3, mark: Marker3D, tint: Color, snapshot: DamageCtx,
		on_hit: BuffDefinition, session: int, rolled: float, finished: Callable) -> bool:
	var flight := _launch_flight(source, fire_pos, target, mark, true, tint, Callable())
	if flight == null:
		return false
	flight.attack_system = system
	flight.attack = snapshot
	flight.on_hit = on_hit
	flight.mark_ref = weakref(mark)
	flight.session = session
	flight.rolled_attack = rolled
	flight.finished = finished
	return true


func launch_flight(source: BaseUnit, fire_pos: Vector3, target: BaseUnit, mark: Marker3D, on_complete: Callable, independent := false, tint := Color.WHITE) -> bool:
	return _launch_flight(source, fire_pos, target, mark, independent, tint, on_complete) != null


func _launch_flight(source, fire_pos: Vector3, target, fire_pos_mark: Marker3D, independent: bool, tint: Color, on_complete: Callable) -> Flight:
	if not is_inside_tree() or not is_instance_valid(source) or not is_instance_valid(target) or not is_instance_valid(fire_pos_mark) or fire_pos_mark.fire_projectile == null:
		return null
	var flight := Flight.new()
	flight.generation = _generation
	flight.on_complete = on_complete
	flight.source = weakref(source)
	flight.target = preload("res://System/combat/unit_reference.gd").retain(target)
	flight.independent = independent
	flight.position = fire_pos
	_next_flight_sequence += 1
	flight.sequence = _next_flight_sequence
	flight.scene_path = fire_pos_mark.fire_projectile.resource_path
	if _visible_flights < MAX_VISIBLE_FLIGHTS:
		var effect := _acquire_visual(fire_pos_mark.fire_projectile, tint, fire_pos)
		if effect != null:
			flight.visual = effect
			_visible_flights += 1
			if flight.scene_path == BATCHED_MISSILE:
				Pressure.count("missile_visual_launches")
			if missile_multimesh_enabled and flight.scene_path == BATCHED_MISSILE:
				var body := effect.get_node_or_null(MISSILE_BODY) as MeshInstance3D
				if body != null and body.mesh != null and body.material_override == null:
					flight.batch_body = body
					body.visible = false
	else:
		merged_flight_visuals += 1
	_flights.append(flight)
	var arc: Variant = source.get(&"projectile_arc")
	var arc_factor := maxf(0.0, float(arc)) if arc != null else 4.0
	if _use_packed_flights:
		_flight_origins.append(fire_pos)
		_flight_speeds.append(source.projectile_speed)
		_flight_arcs.append(arc_factor)
		_flight_elapsed.append(0.0)
		_flight_progress.append(0.0)
	else:
		flight.origin = fire_pos
		flight.speed = source.projectile_speed
		flight.arc_factor = arc_factor
	peak_flights = maxi(peak_flights, _flights.size())
	return flight


func _complete_flight(flight: Flight, arrived: bool) -> void:
	var started := Pressure.begin()
	var victim: BaseUnit = flight.target.get_ref()
	var hit := arrived and is_inside_tree() and flight.generation == _generation and is_instance_valid(victim) and not victim.is_queued_for_deletion() and victim.is_inside_tree() and victim.is_alive()
	if flight.attack != null:
		if is_instance_valid(flight.attack_system):
			flight.attack_system._on_attack_arrived(flight.position, victim if hit else null, flight.attack,
				flight.on_hit, flight.mark_ref, flight.session, flight.rolled_attack, flight.finished)
		flight.attack = null
		flight.finished = Callable()
	elif flight.on_complete.is_valid():
		flight.on_complete.call(flight.position, victim if hit else null)
	else:
		flight.completed.emit(flight.position, hit)
	Pressure.end("projectile_resolution", started)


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
	_flight_origins.clear()
	_flight_speeds.clear()
	_flight_arcs.clear()
	_flight_elapsed.clear()
	_flight_progress.clear()
	if cancelled.size() > 1:
		cancelled.sort_custom(func(a: Flight, b: Flight) -> bool: return a.sequence < b.sequence)
	for flight in cancelled:
		flight.scene_path = ""
		_release_visual(flight)
		_complete_flight(flight, false)
	for pool in _visual_pools.values():
		for v in pool:
			if is_instance_valid(v):
				(v as Node).queue_free()
	_visual_pools.clear()
	_missile_batches.clear()
	_visible_flights = 0
	peak_flights = 0
	merged_flight_visuals = 0
	_active_projectiles.clear()
	for phase: SkillProjectilePhase in _skill_projectile_phases.values():
		if is_instance_valid(phase):
			phase.cancel_all()
	for projectile in get_children():
		if projectile.has_method(&"cancel_flight"):
			projectile.cancel_flight()
		else:
			projectile.queue_free()
