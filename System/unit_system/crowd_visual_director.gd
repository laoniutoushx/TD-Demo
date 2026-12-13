class_name CrowdVisualDirector
extends Node3D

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
var _enemy_idx: Dictionary = {} # instance_id -> index in _enemies
var _is_regular: Dictionary = {} # instance_id -> bool
var _shadow_radius: Dictionary = {} # instance_id -> float

var _contact_shadows_active: bool = false
var _loco_lod_step: int = 1
var _frame_idx: int = 0
var _regular_count := 0
var _stagger_control_poses := false
var _deep_walk_lod := false

var _mm_inst: MultiMeshInstance3D = null
var _multimesh: MultiMesh = null


func _ready() -> void:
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


func register_enemy(enemy: Enemy) -> void:
	if not is_instance_valid(enemy):
		return
	var eid := enemy.get_instance_id()
	if _enemy_idx.has(eid):
		return
	var regular := not _is_priority_enemy(enemy)
	_enemy_idx[eid] = _enemies.size()
	_enemies.append(enemy)
	_is_regular[eid] = regular
	_regular_count += int(regular)
	var radius := _compute_shadow_scale(enemy)
	_shadow_radius[eid] = radius

	if regular:
		if _contact_shadows_active:
			enemy.set_cast_shadows_enabled(false)
		if _loco_lod_step > 1:
			enemy.get_animation_controller().set_locomotion_lod_interval(_loco_lod_step, eid % _loco_lod_step)
	_evaluate_hysteresis()
	if regular and _regular_count == LOD2_ENTER_COUNT + 1 and _stagger_control_poses:
		for member in _enemies:
			if is_instance_valid(member):
				member.crowd_defers_control_pose = bool(_is_regular.get(member.get_instance_id(), false))
	else:
		enemy.crowd_defers_control_pose = regular and defers_control_pose()


func unregister_enemy(enemy: Enemy) -> void:
	if enemy == null:
		return
	var eid := enemy.get_instance_id()
	if not _enemy_idx.has(eid):
		return
	var idx: int = int(_enemy_idx[eid])
	var last_idx := _enemies.size() - 1
	if idx != last_idx:
		var swapped := _enemies[last_idx]
		_enemies[idx] = swapped
		if is_instance_valid(swapped):
			_enemy_idx[swapped.get_instance_id()] = idx
	_enemies.pop_back()
	_enemy_idx.erase(eid)
	var regular := bool(_is_regular.get(eid, false))
	_is_regular.erase(eid)
	_regular_count -= int(regular)
	_shadow_radius.erase(eid)

	if is_instance_valid(enemy):
		enemy.crowd_defers_control_pose = false
	if is_instance_valid(enemy) and regular:
		if _contact_shadows_active:
			enemy.set_cast_shadows_enabled(true)
		enemy.set_crowd_control_pose_mode(false)
		enemy.get_animation_controller().set_locomotion_lod_interval(1, 0)
	if _stagger_control_poses and regular and _regular_count == LOD2_ENTER_COUNT:
		for remaining in _enemies:
			if is_instance_valid(remaining) and bool(_is_regular.get(remaining.get_instance_id(), false)):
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
	var count := _enemies.size()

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
		for enemy in _enemies:
			if is_instance_valid(enemy) and bool(_is_regular.get(enemy.get_instance_id(), false)):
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
		for enemy in _enemies:
			if is_instance_valid(enemy):
				var eid := enemy.get_instance_id()
				if bool(_is_regular.get(eid, false)):
					enemy.get_animation_controller().set_locomotion_lod_interval(next_lod, eid % next_lod)


func defers_control_pose() -> bool:
	return _stagger_control_poses and _regular_count > LOD2_ENTER_COUNT


func _process(delta: float) -> void:
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := metrics.process_begin()
	_process_profiled(delta)
	metrics.process_end("crowd_director", started)


func _process_profiled(delta: float) -> void:
	if _enemies.is_empty():
		if _mm_inst.visible:
			_multimesh.visible_instance_count = 0
		return

	_frame_idx += 1
	var tick_lod := _loco_lod_step > 1
	var write_shadows := _contact_shadows_active
	var defer_control_pose := defers_control_pose()
	var shadow_count := 0

	for i in range(_enemies.size() - 1, -1, -1):
		var enemy := _enemies[i]
		if not is_instance_valid(enemy) or not enemy.is_inside_tree() or not enemy.is_alive():
			unregister_enemy(enemy)
			continue
		var eid := enemy.get_instance_id()
		var regular := bool(_is_regular.get(eid, false))
		if not regular:
			continue
		if defer_control_pose and (_frame_idx + eid % 3) % 3 == 0:
			enemy.flush_crowd_control_pose()
		if tick_lod:
			enemy.get_animation_controller().tick_locomotion_lod(delta, _frame_idx)
		var enemy_n3d := (enemy as Variant) as Node3D
		if write_shadows and enemy_n3d != null and enemy_n3d.visible and shadow_count < MAX_BLOB_SHADOWS:
			var pos: Vector3 = enemy_n3d.global_position
			var s := float(_shadow_radius.get(eid, 0.85))
			var xform := Transform3D(Basis.from_scale(Vector3(s, 1.0, s)), Vector3(pos.x, pos.y + 0.04, pos.z))
			_multimesh.set_instance_transform(shadow_count, xform)
			shadow_count += 1

	if write_shadows:
		_multimesh.visible_instance_count = shadow_count
