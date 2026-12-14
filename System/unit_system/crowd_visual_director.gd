class_name CrowdVisualDirector
extends Node3D

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

## Manages high-density visual budgets with hysteresis:
## - Contact blob shadows for regular mobs (> 60 enter, < 50 exit); Bosses, elites, and towers keep real-time shadows.
## - Pure-locomotion animation LOD for regular mobs (30 Hz: >60/<50; 20 Hz: >120/<105); actions immediately restore full rate.

const SHADOW_ENTER_COUNT := 60
const SHADOW_EXIT_COUNT := 50
const LOD1_ENTER_COUNT := 60
const LOD1_EXIT_COUNT := 50
const LOD2_ENTER_COUNT := 120
const LOD2_EXIT_COUNT := 105
const LOD3_ENTER_COUNT := 300
const LOD3_EXIT_COUNT := 275
const MAX_BLOB_SHADOWS := 1024

const BLOB_SHADER_CODE := """
shader_type spatial;
render_mode unshaded, depth_draw_never, cull_disabled;

void fragment() {
	vec2 centered = UV * 2.0 - vec2(1.0);
	float dist2 = dot(centered, centered);
	float alpha = smoothstep(1.0, 0.12, dist2) * 0.44;
	ALBEDO = vec3(0.02, 0.025, 0.035);
	ALPHA = alpha;
}
"""

var _enemies: Array[Enemy] = []
var live_count := 0
var roster_growths := 0

var _contact_shadows_active: bool = false
var _loco_lod_step: int = 1
var _frame_idx: int = 0
var _regular_count := 0
var _stagger_control_poses := false
var _deep_walk_lod := false

var _mm_inst: MultiMeshInstance3D = null
var _multimesh: MultiMesh = null
var _shadow_rows: Variant
var _native_shadows := CombatRuntime.has(&"native-shadows")
var _shadow_used := 0
var _shadow_top := 0
var _free_shadow_slots: Array[int] = []


const CrowdBatch = preload("res://System/unit_system/crowd_vat.gd")
var _follow_counts := {}
var _follow_enabled := CombatRuntime.has(&"pose-authority")
var _batches := {}
var _assigned := {}
var _handle_batches := {}
var _handle_shadows := {}
var _near := {}
var _scores := {}
var _tier_queue: Array[Enemy] = []
var _pending_models := {}
var vat_fallbacks: Array[String] = []


func prepare_campaign(waves: Array[WaveResource], controller: Node, capacity: int,
		minions: Array[EnemyResource] = []) -> void:
	if not CombatRuntime.has(&"campaign-vat"):
		return
	var models: Array[EnemyResource] = []
	for wave in waves:
		for spawn in wave.enemy_spawner_resource:
			var definition := spawn.enemy_resource
			if definition == null or definition.is_boss or definition.population_weight >= 2:
				continue
			models.append(definition)
	# A summon may use a boss-only rig. Its parent remains a full actor.
	models.append_array(minions)
	for definition in models:
		var scene := definition.model_path
		if scene == null or _batches.has(scene) or scene.resource_path in vat_fallbacks:
			continue
		var batch := CrowdBatch.new()
		add_child(batch)
		batch.top_level = true
		batch.global_transform = Transform3D.IDENTITY
		batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		if batch.prepare_model(definition, controller, capacity):
			_batches[scene] = batch
		else:
			vat_fallbacks.append(scene.resource_path)
			batch.free()
	print("M4_VAT_MODELS ", _batches.size(), " fallback ", vat_fallbacks)


func _contains_actor(enemy: Enemy) -> bool:
	var row := enemy._visual_row
	return row >= 0 and row < live_count and _enemies[row] == enemy


func track_visual(enemy: Enemy, visual: Node) -> void:
	if not _follow_enabled or not _contains_actor(enemy):
		return
	enemy.sync_actor_pose()
	_follow_counts[enemy] = int(_follow_counts.get(enemy, 0)) + 1
	visual.tree_exiting.connect(_untrack_visual.bind(enemy), CONNECT_ONE_SHOT)


func _untrack_visual(enemy: Enemy) -> void:
	var count: int = _follow_counts.get(enemy, 0)
	if count <= 1:
		_follow_counts.erase(enemy)
	else:
		_follow_counts[enemy] = count - 1


func _update_campaign_tiers() -> void:
	if _batches.is_empty():
		return
	var camera := get_viewport().get_camera_3d()
	if camera == null:
		return
	for enemy: Enemy in _pending_models:
		if not is_instance_valid(enemy) or not enemy.is_alive() or not enemy.is_inside_tree():
			continue
		var batch: CrowdBatch = _pending_models[enemy]
		if batch.attach_actor(enemy):
			_assigned[enemy] = batch
			if _near.size() < 96:
				_near[enemy] = true
			else:
				batch.park_actor(enemy)
	_pending_models.clear()
	# Spread distance sampling over 15 frames and share the near budget across models.
	var eye := camera.global_position
	for i in range(_frame_idx % 15, live_count, 15):
		var enemy := _enemies[i]
		if is_instance_valid(enemy) and _assigned.has(enemy) and enemy.is_alive():
			_scores[enemy] = eye.distance_squared_to(enemy.get_world_position()) * (0.9 if _near.has(enemy) else 1.0)
	if _frame_idx % 15 == 14 and _tier_queue.is_empty():
		var distances := PackedFloat64Array(_scores.values())
		distances.sort()
		var threshold := distances[mini(95, distances.size() - 1)] if distances.size() > 0 else INF
		_near.clear()
		for enemy: Enemy in _scores:
			if _scores[enemy] <= threshold and _near.size() < 96:
				_near[enemy] = true
		_tier_queue.assign(_assigned.keys())
	var changes := 0
	var scanned := 0
	while not _tier_queue.is_empty() and changes < 16 and scanned < 128:
		scanned += 1
		var queued: Variant = _tier_queue.pop_back()
		if not is_instance_valid(queued):
			continue
		var enemy := queued as Enemy
		if not _assigned.has(enemy) or not enemy.is_alive():
			continue
		var batch: CrowdBatch = _assigned[enemy]
		if _near.has(enemy) or batch._priority(enemy):
			if batch._parked.has(enemy):
				batch._restore(enemy)
				changes += 1
		elif batch.park_actor(enemy):
			changes += 1


func _ready() -> void:
	if CombatRuntime.has(&"unit-pool"):
		_enemies.resize(2048)
	add_to_group("crowd_visual_director")
	_stagger_control_poses = "--stagger-crowd-control-poses" in OS.get_cmdline_user_args()
	_deep_walk_lod = "--legacy-crowd-walk-lod" not in OS.get_cmdline_user_args()
	_setup_multimesh()


func _setup_multimesh() -> void:
	var plane := PlaneMesh.new()
	plane.size = Vector2(1.4, 1.4)
	var shader := Shader.new()
	shader.code = BLOB_SHADER_CODE
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.render_priority = -1
	plane.material = mat

	_multimesh = MultiMesh.new()
	_multimesh.transform_format = MultiMesh.TRANSFORM_3D
	_multimesh.mesh = plane
	_multimesh.instance_count = MAX_BLOB_SHADOWS
	_multimesh.visible_instance_count = 0

	_mm_inst = MultiMeshInstance3D.new()
	_mm_inst.name = "CrowdContactShadows"
	_mm_inst.multimesh = _multimesh
	_mm_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_mm_inst.visible = false
	add_child(_mm_inst)


func _take_shadow_slot() -> int:
	if not _native_shadows or not ClassDB.class_exists(&"TDCrowdBuffer"):
		return -1
	if _shadow_rows == null:
		_shadow_rows = ClassDB.instantiate(&"TDCrowdBuffer")
		if not _shadow_rows.has_method(&"pack_shadows"):
			_shadow_rows = null
			_native_shadows = false
			return -1
		_shadow_rows.allocate(_multimesh.instance_count)
		_free_shadow_slots.resize(_multimesh.instance_count)
	if _shadow_top == 0 and _shadow_used == _multimesh.instance_count:
		if not _shadow_rows.grow(_multimesh.instance_count * 2, 0):
			return -1
		roster_growths += 1
		_multimesh.instance_count *= 2
		_multimesh.visible_instance_count = 0
		_free_shadow_slots.resize(_multimesh.instance_count)
	if _shadow_top == 0:
		_shadow_used += 1
		return _shadow_used - 1
	_shadow_top -= 1
	return _free_shadow_slots[_shadow_top]


func _free_shadow_slot(slot: int) -> void:
	_free_shadow_slots[_shadow_top] = slot
	_shadow_top += 1


func _register_shadow(enemy: Enemy) -> void:
	enemy._shadow_row = _take_shadow_slot()
	if enemy._shadow_row < 0:
		return
	enemy.visibility_changed.connect(refresh_shadow.bind(enemy))
	refresh_shadow(enemy)


func can_render_handle(definition: EnemyResource) -> bool:
	if definition == null or not _native_shadows:
		return false
	var batch: CrowdBatch = _batches.get(definition.model_path)
	return batch != null and batch.can_render_handle(definition)


func register_handle(world: RefCounted, handle: int, definition: EnemyResource, scale_multiplier := 1.0) -> bool:
	if _handle_batches.has(handle) or not can_render_handle(definition):
		return false
	var batch: CrowdBatch = _batches[definition.model_path]
	var shadow := _take_shadow_slot()
	if shadow < 0:
		return false
	if not batch.register_handle(world, handle, definition, scale_multiplier):
		_free_shadow_slot(shadow)
		return false
	var bounds := batch.multimesh.mesh.get_aabb().size * batch._root_scale * scale_multiplier
	var radius := clampf(maxf(absf(bounds.x), absf(bounds.z)) * .72, .55, 2.4)
	if not _shadow_rows.register_handle(shadow, world, handle, Vector3.ONE, 0.0, radius):
		batch.retire_handle(handle, false)
		_free_shadow_slot(shadow)
		return false
	_handle_batches[handle] = batch
	_handle_shadows[handle] = shadow
	_regular_count += 1
	_evaluate_hysteresis()
	if batch.handle_count == 1:
		batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if _contact_shadows_active else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	return true


# Call after logical death and before the world releases its slot. The
# death animation keeps a snapshot and never owns a simulation lifetime.
func retire_handle(handle: int, play_death := true, facade: Enemy = null) -> bool:
	var batch: CrowdBatch = _handle_batches.get(handle)
	if batch == null:
		return false
	var retired := batch.retire_handle(handle, play_death, facade)
	var shadow: int = _handle_shadows[handle]
	if _shadow_rows.retire_handle(shadow, handle):
		_free_shadow_slot(shadow)
	_handle_shadows.erase(handle)
	_handle_batches.erase(handle)
	_regular_count -= 1
	if batch.handle_count == 0:
		batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_evaluate_hysteresis()
	return retired


func refresh_shadow(enemy: Enemy) -> void:
	if enemy._shadow_row < 0 or not _contains_actor(enemy):
		return
	var slot: int = enemy._shadow_row
	var id := enemy.get_instance_id()
	_shadow_rows.update(slot, id if enemy.visible else 0, 0.0, enemy._contact_radius, false)
	var mover := enemy._mover
	if mover.pose_authority:
		var poses := mover.pose_store
		_shadow_rows.bind_pose(slot, poses.native, mover.pose_slot, poses.generations[mover.pose_slot])


func register_enemy(enemy: Enemy) -> void:
	if not is_instance_valid(enemy):
		return
	var eid := enemy.get_instance_id()
	if _contains_actor(enemy):
		return
	var regular := not _is_priority_enemy(enemy)
	if regular and not _batches.is_empty() and enemy.clazz != null and _batches.has(enemy.clazz.model_path):
		_pending_models[enemy] = _batches[enemy.clazz.model_path]
	if live_count == _enemies.size():
		_enemies.resize(maxi(64, live_count * 2))
		roster_growths += 1
	enemy._visual_row = live_count
	enemy._shadow_row = -1
	_enemies[live_count] = enemy
	live_count += 1
	enemy._regular_visual = regular
	_regular_count += int(regular)
	var radius := _compute_shadow_scale(enemy)
	enemy._contact_radius = radius
	if regular:
		_register_shadow(enemy)

	if regular:
		if _contact_shadows_active:
			enemy.set_cast_shadows_enabled(false)
		if _loco_lod_step > 1:
			enemy.get_animation_controller().set_locomotion_lod_interval(_loco_lod_step, eid % _loco_lod_step)
	_evaluate_hysteresis()
	if regular and _regular_count == LOD2_ENTER_COUNT + 1 and _stagger_control_poses:
		for i in live_count:
			var member := _enemies[i]
			if is_instance_valid(member):
				member.crowd_defers_control_pose = member._regular_visual
	else:
		enemy.crowd_defers_control_pose = regular and defers_control_pose()


func unregister_enemy(enemy: Enemy) -> void:
	if enemy == null:
		return
	if not _contains_actor(enemy):
		return
	_follow_counts.erase(enemy)
	_pending_models.erase(enemy)
	_near.erase(enemy)
	_scores.erase(enemy)
	if _assigned.has(enemy):
		_assigned[enemy].release_actor(enemy)
		_assigned.erase(enemy)
	var idx := enemy._visual_row
	var last_idx := live_count - 1
	if idx != last_idx:
		var swapped := _enemies[last_idx]
		_enemies[idx] = swapped
		if is_instance_valid(swapped):
			swapped._visual_row = idx
	_enemies[last_idx] = null
	live_count = last_idx
	enemy._visual_row = -1
	var regular := enemy._regular_visual
	enemy._regular_visual = false
	_regular_count -= int(regular)
	if enemy._shadow_row >= 0:
		var slot: int = enemy._shadow_row
		_shadow_rows.update(slot, 0, 0.0, 0.0, false)
		_free_shadow_slot(slot)
		enemy._shadow_row = -1
		enemy.visibility_changed.disconnect(refresh_shadow.bind(enemy))

	if is_instance_valid(enemy):
		enemy.crowd_defers_control_pose = false
	if is_instance_valid(enemy) and regular:
		if _contact_shadows_active:
			enemy.set_cast_shadows_enabled(true)
		enemy.set_crowd_control_pose_mode(false)
		enemy.get_animation_controller().set_locomotion_lod_interval(1, 0)
	if _stagger_control_poses and regular and _regular_count == LOD2_ENTER_COUNT:
		for i in live_count:
			var remaining := _enemies[i]
			if is_instance_valid(remaining) and remaining._regular_visual:
				remaining.crowd_defers_control_pose = false
				remaining.set_crowd_control_pose_mode(false)
	_evaluate_hysteresis()


func _is_priority_enemy(enemy: Enemy) -> bool:
	var er := enemy.clazz as EnemyResource
	if er != null:
		return er.is_boss or er.population_weight >= 2
	return false


func _compute_shadow_scale(enemy: Enemy) -> float:
	var rad := 0.85
	var aabb := enemy._transformed_aabb
	if aabb.size.length_squared() > 0.001:
		rad = clampf(maxf(aabb.size.x, aabb.size.z) * 0.72, 0.55, 2.4)
	return rad


func _evaluate_hysteresis() -> void:
	var count := live_count + _handle_batches.size()

	# 1. Contact shadows hysteresis (>60 enter, <50 exit)
	var next_shadows := _contact_shadows_active
	if not _contact_shadows_active and count > SHADOW_ENTER_COUNT:
		next_shadows = true
	elif _contact_shadows_active and count < SHADOW_EXIT_COUNT:
		next_shadows = false

	if next_shadows != _contact_shadows_active:
		_contact_shadows_active = next_shadows
		_mm_inst.visible = next_shadows
		if not next_shadows:
			_multimesh.visible_instance_count = 0
		for batch: CrowdBatch in _batches.values():
			if batch.handle_count > 0:
				batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF if next_shadows else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		for i in live_count:
			var enemy := _enemies[i]
			if is_instance_valid(enemy) and enemy._regular_visual:
				enemy.set_cast_shadows_enabled(not next_shadows)

	# 2. Pure-locomotion animation LOD hysteresis (30Hz: >60/<50, 20Hz: >120/<105)
	var next_lod := mini(_loco_lod_step, 3)
	if _loco_lod_step == 1:
		if count > LOD2_ENTER_COUNT:
			next_lod = 3
		elif count > LOD1_ENTER_COUNT:
			next_lod = 2
	elif _loco_lod_step == 2:
		if count > LOD2_ENTER_COUNT:
			next_lod = 3
		elif count < LOD1_EXIT_COUNT:
			next_lod = 1
	else:
		if count < LOD1_EXIT_COUNT:
			next_lod = 1
		elif count < LOD2_EXIT_COUNT:
			next_lod = 2

	if _deep_walk_lod and (_regular_count > LOD3_ENTER_COUNT or (_loco_lod_step == 5 and _regular_count >= LOD3_EXIT_COUNT)):
		next_lod = 5

	if next_lod != _loco_lod_step:
		_loco_lod_step = next_lod
		for i in live_count:
			var enemy := _enemies[i]
			if is_instance_valid(enemy):
				var eid := enemy.get_instance_id()
				if enemy._regular_visual:
					enemy.get_animation_controller().set_locomotion_lod_interval(next_lod, eid % next_lod)


func defers_control_pose() -> bool:
	return _stagger_control_poses and _regular_count > LOD2_ENTER_COUNT


func _process(delta: float) -> void:
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := metrics.process_begin()
	_process_profiled(delta)
	metrics.process_end("crowd_director", started)


func _process_profiled(delta: float) -> void:
	_update_campaign_tiers()
	for enemy: Enemy in _follow_counts:
		if is_instance_valid(enemy):
			enemy.sync_actor_pose()
	if live_count == 0 and _handle_batches.is_empty():
		if _mm_inst.visible:
			_multimesh.visible_instance_count = 0
		return

	_frame_idx += 1
	var tick_lod := _loco_lod_step > 1
	var write_shadows := _contact_shadows_active
	var defer_control_pose := defers_control_pose()
	var shadow_count := 0

	for i in range(live_count - 1, -1, -1):
		var enemy := _enemies[i]
		if not is_instance_valid(enemy) or not enemy.is_inside_tree() or not enemy.is_alive():
			unregister_enemy(enemy)
			continue
		var eid := enemy.get_instance_id()
		var regular := enemy._regular_visual
		if not regular:
			continue
		if defer_control_pose and (_frame_idx + eid % 3) % 3 == 0:
			enemy.flush_crowd_control_pose()
		if tick_lod and enemy._ap != null:
			enemy.get_animation_controller().tick_locomotion_lod(delta, _frame_idx)
		var enemy_n3d := (enemy as Variant) as Node3D
		if write_shadows and _shadow_rows == null and enemy_n3d != null and enemy_n3d.visible and shadow_count < MAX_BLOB_SHADOWS:
			var pos: Vector3 = enemy.get_world_position()
			var s := enemy._contact_radius
			var xform := Transform3D(Basis.from_scale(Vector3(s, 1.0, s)), Vector3(pos.x, pos.y + 0.04, pos.z))
			_multimesh.set_instance_transform(shadow_count, xform)
			shadow_count += 1

	if write_shadows:
		if _shadow_rows != null:
			RenderingServer.multimesh_set_buffer(_multimesh.get_rid(), _shadow_rows.pack_shadows())
			shadow_count = _shadow_rows.count()
		_multimesh.visible_instance_count = shadow_count
