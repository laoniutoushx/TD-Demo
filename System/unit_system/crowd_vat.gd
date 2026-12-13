extends MultiMeshInstance3D

const PoseStore = preload("res://System/unit_system/enemy_pose_store.gd")
var poses: PoseStore
var _authority := "--pose-authority" in OS.get_cmdline_user_args()
var _regen_ranges := "--regen-ranges" in OS.get_cmdline_user_args() and "--range-effects" in OS.get_cmdline_user_args()
var _handles := {}
var _controlled := {}
var _native_clips := false
var _control_duration := 0.0
var _hold_last := false
var _control_clip: StringName
var _control_enabled := "--vat-controls" in OS.get_cmdline_user_args()

## A single MultiMesh can only contain instances of one registered model.
## Register additional compatible single-surface rigs before setup.
static var _models := {
	"res://Unit/enemy/scenes/ghost.tscn": [^"Ghost2", ^"AnimationPlayer",
		^"CharacterArmature/Skeleton3D", ^"Ghost", &"Fast_Flying"]
}
var _visual_path: NodePath
var _player_path: NodePath
var _walk_clip: StringName
var _controller: Node


static func register_model(model: PackedScene, visual: NodePath, player: NodePath,
		skeleton: NodePath, body: NodePath, walk: StringName) -> bool:
	if model == null or model.resource_path.is_empty() or walk == &"":
		return false
	_models[model.resource_path] = [visual, player, skeleton, body, walk]
	return true


## Bake before warmup. Never mutate shared assets.
const FRAMES := 24
var units: Array[Node3D] = []
var buffer := PackedFloat32Array()
var _camera: Camera3D
var _large := {}
var _packed_tiers := "--packed-vat-tiers" in OS.get_cmdline_user_args()
var _tier_diagnostics := "--vat-tier-diagnostics" in OS.get_cmdline_user_args()
var tier_measurements: Array = []
var _native_tiers := "--native-vat-tiers" in OS.get_cmdline_user_args()
var native_scores := 0
var optimized_indices := 0
var _parked := {}
var _hover: Node
var _tick := 0
var _dynamic := false
var _instance_flash := "--legacy-vat-flash" not in OS.get_cmdline_user_args()
var flash_restores := 0
var instance_flashes := 0
var _clock := 0.0
var _duration := 1.0
var _rates := {}
var native_rows: Variant
var _slots := {}
var _flashing := {}
var _last_eye := Vector3.INF


func setup(group: Array[Node3D], camera: Camera3D, player_controller: Node = null) -> bool:
	if group.size() <= 96 or camera == null:
		return false
	var scene: PackedScene
	var skeleton_path: NodePath
	var body_path: NodePath
	var seen := {}
	for actor in group:
		if not is_instance_valid(actor) or not ((actor as Variant) is Enemy) or seen.has(actor):
			return false
		seen[actor] = true
		var unit := (actor as Variant) as Enemy
		if unit.clazz == null or unit.clazz.model_path == null or unit._ap == null:
			return false
		if scene == null:
			scene = unit.clazz.model_path
			var rig: Array = _models.get(scene.resource_path, [])
			if rig.is_empty():
				return false
			_visual_path = rig[0]
			_player_path = rig[1]
			skeleton_path = rig[2]
			body_path = rig[3]
			_walk_clip = rig[4]
		if unit.clazz.model_path != scene:
			return false
		var model := actor.get_node_or_null(_visual_path)
		if model == null:
			return false
		var rig_skeleton := model.get_node_or_null(skeleton_path) as Skeleton3D
		if rig_skeleton == null or not (rig_skeleton.get_node_or_null(body_path) is MeshInstance3D):
			return false
		var animator := model.get_node_or_null(_player_path) as AnimationPlayer
		if animator == null or animator != unit._ap or not animator.has_animation(_walk_clip):
			return false
	_controller = player_controller
	var ordered := group.duplicate()
	var eye := camera.global_position
	ordered.sort_custom(func(a: Node3D, b: Node3D) -> bool:
		return eye.distance_squared_to(a.global_position) < eye.distance_squared_to(b.global_position))
	units.assign(ordered.slice(96))
	var visual := units[0].get_node(_visual_path)
	if not _bake(visual, skeleton_path, body_path, StringName(units[0].get("anim_idle"))):
		return false
	multimesh.instance_count = units.size()
	_dynamic = player_controller != null
	if _dynamic:
		_camera = camera
		units = ordered
		multimesh.instance_count = units.size()
		if _instance_flash and "--native-crowd-buffer" in OS.get_cmdline_user_args() and ClassDB.class_exists(&"TDCrowdBuffer"):
			native_rows = ClassDB.instantiate(&"TDCrowdBuffer")
			native_rows.allocate(units.size())
			_native_clips = native_rows.has_method(&"set_clip")
			if (_authority or "--pose-shadow" in OS.get_cmdline_user_args()) and native_rows.has_method(&"bind_pose"):
				poses = PoseStore.new()
		for i in 96:
			_large[units[i]] = true
		player_controller.connect(&"hovered_target_changed", _on_hover)
		for i in units.size():
			_bind_actor((units[i] as Variant) as Enemy, i)
		buffer.resize(units.size() * 16)
		_update_tiers(true)
		print("GHOST_VAT_READY ", _parked.size())
		return true
	buffer.resize(units.size() * 16)
	for i in units.size():
		var actor: Variant = units[i]
		buffer[i * 16 + 12] = float(i % FRAMES) / FRAMES
		buffer[i * 16 + 13] = actor._ap.speed_scale
		actor._ap = null
		actor.get_animation_controller().bind_unit(actor, null)
		actor.get_node(_visual_path).queue_free()
	print("GHOST_VAT_READY ", units.size())
	return true


func _bake(visual: Node, skeleton_path: NodePath, body_path: NodePath, idle: StringName, merged: Array = []) -> bool:
	var player := visual.get_node(_player_path) as AnimationPlayer
	var skeleton := visual.get_node(skeleton_path) as Skeleton3D
	var body := skeleton.get_node(body_path) as MeshInstance3D
	var relative := Transform3D.IDENTITY
	var parent: Node = skeleton
	while parent != visual.get_parent():
		if not parent is Node3D:
			return false
		relative = parent.transform * relative
		parent = parent.get_parent()
	var mesh := body.mesh
	var skin := body.skin
	if mesh == null or skin == null or (merged.is_empty() and mesh.get_surface_count() != 1) or not (mesh.surface_get_material(0) is StandardMaterial3D):
		return false
	for b in skin.get_bind_count():
		if skeleton.find_bone(skin.get_bind_name(b)) < 0:
			return false
	var arrays := mesh.surface_get_arrays(0) if merged.is_empty() else merged
	for channel in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_BONES, Mesh.ARRAY_WEIGHTS]:
		if arrays[channel] == null or arrays[channel].is_empty():
			return false
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
	var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
	var count := vertices.size()
	if count <= 0 or count > 16384:
		return false
	var stride := int(bones.size() / count)
	if normals.size() != count or weights.size() != bones.size() or stride * count != bones.size():
		return false
	for bone_index in bones:
		if bone_index < 0 or bone_index >= skin.get_bind_count():
			return false
	var clips: Array[StringName] = [_walk_clip]
	if _control_enabled:
		_control_clip = idle
		if _control_clip != &"" and player.has_animation(_control_clip):
			var animation := player.get_animation(_control_clip)
			_hold_last = animation.loop_mode == Animation.LOOP_NONE
			var safe := animation.length > 0.0 and animation.loop_mode != Animation.LOOP_PINGPONG
			for track in animation.get_track_count():
				if animation.track_get_type(track) not in [Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D]:
					safe = false
			if safe:
				clips.append(_control_clip)
				_control_duration = animation.length
	var atlas := Image.create(count, FRAMES * 2 * clips.size(), false, Image.FORMAT_RGBAF)
	var bounds := mesh.get_aabb()
	var duration := player.get_animation(clips[0]).length
	if duration <= 0.0:
		return false
	var previous := player.current_animation
	var elapsed := player.current_animation_position if not previous.is_empty() else 0.0
	for clip_index in clips.size():
		player.play(clips[clip_index])
		var clip_duration := player.current_animation_length
		for f in FRAMES:
			player.seek(clip_duration * f / (FRAMES - 1 if clip_index == 1 and _hold_last else FRAMES), true)
			skeleton.force_update_all_bone_transforms()
			var palette: Array[Transform3D] = []
			for b in skin.get_bind_count():
				var bone := skeleton.find_bone(skin.get_bind_name(b))
				palette.append(relative * skeleton.get_bone_global_pose(bone) * skin.get_bind_pose(b))
			for v in count:
				var p := Vector3.ZERO
				var n := Vector3.ZERO
				for j in stride:
					var k := v * stride + j
					if weights[k] > 0.0:
						var xf := palette[bones[k]]
						p += (xf * vertices[v]) * weights[k]
						n += (xf.basis * normals[v]) * weights[k]
				bounds = bounds.expand(p)
				atlas.set_pixel(v, clip_index * FRAMES * 2 + f, Color(p.x, p.y, p.z))
				atlas.set_pixel(v, clip_index * FRAMES * 2 + f + FRAMES, Color(n.x, n.y, n.z))
	if not previous.is_empty():
		player.play(previous)
		player.seek(elapsed, true)
	else:
		player.stop()
	var shader := Shader.new()
	shader.code = """
shader_type spatial;
render_mode cull_disabled;
uniform sampler2D poses : filter_nearest, repeat_disable;
uniform sampler2D diffuse : source_color;
uniform float duration;
uniform bool hold_last;
uniform bool palette;
uniform float roughness;
varying float flash;
void vertex() {
	flash = INSTANCE_CUSTOM.w;
	int frames = 24;
	float t = fract(TIME / duration * INSTANCE_CUSTOM.y + INSTANCE_CUSTOM.x) * float(frames);
	if (hold_last && INSTANCE_CUSTOM.z > 0.5) t = clamp(INSTANCE_CUSTOM.x, 0.0, 1.0) * float(frames - 1);
	int a = int(t);
	int b = (a + 1) % frames;
	int base = int(INSTANCE_CUSTOM.z) * frames * 2;
	a += base;
	b += base;
	VERTEX = mix(texelFetch(poses, ivec2(VERTEX_ID,a),0).xyz,texelFetch(poses,ivec2(VERTEX_ID,b),0).xyz,fract(t));
	NORMAL = normalize(mix(texelFetch(poses,ivec2(VERTEX_ID,a+frames),0).xyz,texelFetch(poses,ivec2(VERTEX_ID,b+frames),0).xyz,fract(t)));
}
void fragment() {
	vec3 base = palette ? vec3(UV, UV2.x) : texture(diffuse, UV).rgb;
	ALBEDO = mix(base, vec3(1.2), flash);
	ROUGHNESS = roughness;
}
"""
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("poses", ImageTexture.create_from_image(atlas))
	material.set_shader_parameter("duration", duration)
	material.set_shader_parameter("hold_last", _hold_last)
	var surface := mesh.surface_get_material(0) as StandardMaterial3D
	material.set_shader_parameter("palette", not merged.is_empty() and surface.albedo_texture == null)
	material.set_shader_parameter("roughness", surface.roughness if not merged.is_empty() else 1.0)
	material.set_shader_parameter("diffuse", surface.albedo_texture)
	arrays[Mesh.ARRAY_BONES] = null
	arrays[Mesh.ARRAY_WEIGHTS] = null
	if "--vat-cache-order" in OS.get_cmdline_user_args() and arrays[Mesh.ARRAY_INDEX] != null:
		# Reorder whole triangles only. VAT columns are addressed by VERTEX_ID.
		var surface_tool := SurfaceTool.new()
		surface_tool.create_from_arrays(arrays, Mesh.PRIMITIVE_TRIANGLES)
		surface_tool.optimize_indices_for_cache()
		var reordered: PackedInt32Array = surface_tool.commit_to_arrays()[Mesh.ARRAY_INDEX]
		if reordered.size() == arrays[Mesh.ARRAY_INDEX].size():
			arrays[Mesh.ARRAY_INDEX] = reordered
			optimized_indices = reordered.size()
	var geometry := ArrayMesh.new()
	geometry.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	geometry.custom_aabb = bounds
	geometry.surface_set_material(0, material)
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.mesh = geometry
	_duration = duration
	return true


# Session groups bake once before gameplay. Each live enemy keeps its original
# animation subtree for priority restoration, death and selection.
var _available: Array[int] = []
var _session := false
var _capacity := 0


func prepare_model(definition: EnemyResource, controller: Node, capacity: int) -> bool:
	if not _authority or not ClassDB.class_exists(&"TDCrowdBuffer") or capacity <= 0:
		return false
	var actor := definition.model_path.instantiate()
	if actor == null:
		return false
	var ok := _prepare_visual(actor, definition)
	actor.free()
	if not ok:
		return false
	_controller = controller
	_controller.connect(&"hovered_target_changed", _on_hover)
	_session = true
	_dynamic = true
	_capacity = capacity
	poses = PoseStore.new()
	native_rows = ClassDB.instantiate(&"TDCrowdBuffer")
	native_rows.allocate(capacity)
	_native_clips = native_rows.has_method(&"set_clip")
	multimesh.instance_count = capacity
	multimesh.visible_instance_count = 0
	return true


# Pre-bake only. Preserve vertex order and remap each local index once.
# Solid surfaces carry linear RGB in UV/UV2 so no atlas or palette filtering is needed.
static func _merge_surfaces(parts: Array, body: MeshInstance3D, first: StandardMaterial3D) -> Array:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var bones := PackedInt32Array()
	var weights := PackedFloat32Array()
	var uv := PackedVector2Array()
	var uv2 := PackedVector2Array()
	var indices := PackedInt32Array()
	var solid := first.albedo_texture == null
	var stride := 0
	for part: MeshInstance3D in parts:
		if (part.get_parent() != body.get_parent() or part.skin != body.skin or part.skin == null
				or not part.visible or part.mesh == null or part.material_override != null
				or part.material_overlay != null or part.transform != Transform3D.IDENTITY
				or part.mesh.get_blend_shape_count() != 0 or part.skeleton != body.skeleton):
			return []
		for surface in part.mesh.get_surface_count():
			var mat := part.get_active_material(surface) as StandardMaterial3D
			if (mat == null or mat != part.mesh.surface_get_material(surface)
					or mat.transparency != BaseMaterial3D.TRANSPARENCY_DISABLED
					or mat.next_pass != null or mat.normal_enabled or mat.emission_enabled
					or mat.metallic != 0.0 or mat.roughness != first.roughness
					or mat.albedo_texture != first.albedo_texture or mat.vertex_color_use_as_albedo
					or (not solid and (mat != first or mat.albedo_color != Color.WHITE))
					or not part.mesh is ArrayMesh
					or (part.mesh as ArrayMesh).surface_get_primitive_type(surface) != Mesh.PRIMITIVE_TRIANGLES):
				return []
			var a := part.mesh.surface_get_arrays(surface)
			for channel in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_BONES, Mesh.ARRAY_WEIGHTS]:
				if a[channel] == null or a[channel].is_empty():
					return []
			var count: int = a[Mesh.ARRAY_VERTEX].size()
			if stride == 0:
				stride = int(a[Mesh.ARRAY_BONES].size() / count)
			if (stride not in [4, 8] or a[Mesh.ARRAY_NORMAL].size() != count
					or a[Mesh.ARRAY_BONES].size() != count * stride or a[Mesh.ARRAY_WEIGHTS].size() != count * stride
					or vertices.size() + count > 16384):
				return []
			var offset := vertices.size()
			var local: PackedInt32Array = a[Mesh.ARRAY_INDEX] if a[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
			if local.is_empty():
				for i in count:
					indices.append(offset + i)
			else:
				for i in local:
					if i < 0 or i >= count:
						return []
					indices.append(offset + i)
			if indices.size() % 3 != 0:
				return []
			vertices.append_array(a[Mesh.ARRAY_VERTEX])
			normals.append_array(a[Mesh.ARRAY_NORMAL])
			bones.append_array(a[Mesh.ARRAY_BONES])
			weights.append_array(a[Mesh.ARRAY_WEIGHTS])
			if solid:
				var color := mat.albedo_color.srgb_to_linear()
				for i in count:
					uv.append(Vector2(color.r, color.g))
					uv2.append(Vector2(color.b, 0.0))
			elif a[Mesh.ARRAY_TEX_UV] != null and a[Mesh.ARRAY_TEX_UV].size() == count:
				uv.append_array(a[Mesh.ARRAY_TEX_UV])
			else:
				return []
	var out := []
	out.resize(Mesh.ARRAY_MAX)
	out[Mesh.ARRAY_VERTEX] = vertices
	out[Mesh.ARRAY_NORMAL] = normals
	out[Mesh.ARRAY_BONES] = bones
	out[Mesh.ARRAY_WEIGHTS] = weights
	out[Mesh.ARRAY_TEX_UV] = uv
	if solid:
		out[Mesh.ARRAY_TEX_UV2] = uv2
	out[Mesh.ARRAY_INDEX] = indices
	return out


func _prepare_visual(actor: Node, definition: EnemyResource) -> bool:
	var meshes := actor.find_children("*", "MeshInstance3D", true, false)
	var players := actor.find_children("*", "AnimationPlayer", true, false)
	if meshes.is_empty() or players.size() != 1:
		return false
	var body := meshes[0] as MeshInstance3D
	var player := players[0] as AnimationPlayer
	var skeleton := body.get_parent() as Skeleton3D
	if skeleton == null or body.material_override != null or body.mesh == null or body.mesh.get_surface_count() < 1:
		return false
	var material := body.get_active_material(0) as StandardMaterial3D
	if material == null or material != body.mesh.surface_get_material(0):
		return false
	var merged := []
	if meshes.size() != 1 or body.mesh.get_surface_count() != 1 or material.albedo_texture == null:
		if "--merge-vat-surfaces" not in OS.get_cmdline_user_args():
			return false
		merged = _merge_surfaces(meshes, body, material)
		if merged.is_empty():
			return false
	_walk_clip = StringName(definition.anim_walk)
	if not player.has_animation(_walk_clip):
		return false
	var animation := player.get_animation(_walk_clip)
	for track in animation.get_track_count():
		if animation.track_get_type(track) not in [Animation.TYPE_POSITION_3D, Animation.TYPE_ROTATION_3D, Animation.TYPE_SCALE_3D]:
			return false
	var visual := player.get_parent()
	if visual.get_parent() != actor or not visual.is_ancestor_of(skeleton):
		return false
	_visual_path = actor.get_path_to(visual)
	_player_path = visual.get_path_to(player)
	visual.owner = null
	actor.remove_child(visual)
	add_child(visual)
	var ready := _bake(visual, visual.get_path_to(skeleton), skeleton.get_path_to(body), StringName(definition.anim_idle), merged)
	visual.free()
	return ready


func attach_actor(enemy: Enemy) -> bool:
	if _slots.has(enemy):
		return true
	if not _session or enemy._ap == null or not enemy.has_node(_visual_path) or enemy.anim_walk != _walk_clip:
		return false
	if enemy.get_node(_visual_path).get_node_or_null(_player_path) != enemy._ap:
		return false
	var index := units.size()
	if not _available.is_empty():
		index = _available.pop_back()
	elif index < _capacity:
		units.append(null)
	else:
		return false
	units[index] = (enemy as Variant) as Node3D
	_bind_actor(enemy, index)
	return true


func release_actor(enemy: Enemy) -> void:
	if not _slots.has(enemy):
		return
	if enemy.tree_exiting.is_connected(_leaving.bind(enemy)):
		enemy.tree_exiting.disconnect(_leaving.bind(enemy))
	_restore(enemy)
	_leaving(enemy)


func park_actor(enemy: Enemy) -> bool:
	if _parked.has(enemy) or _priority(enemy) or enemy._ap == null:
		return false
	var visual := enemy.get_node(_visual_path)
	if _session and enemy._ap.current_animation.is_empty():
		return false
	var speed := enemy._ap.speed_scale / _duration
	_rates[enemy] = Vector2(enemy._ap.current_animation_position / _duration - _clock * speed, speed)
	_parked[enemy] = visual
	enemy._ap = null
	enemy.get_animation_controller()
	enemy.remove_child(visual)
	_sync_row(enemy)
	return true


func _bind_actor(enemy: Enemy, slot: int) -> void:
	enemy.restore_crowd_visual = _restore
	if _control_duration > 0.0 and (native_rows == null or native_rows.has_method(&"set_stunned")):
		enemy.crowd_control_transition = _transition
	if native_rows != null:
		_slots[enemy] = slot
		enemy.sync_crowd_flash = _sync_row
	enemy.tree_exiting.connect(_leaving.bind(enemy), CONNECT_ONE_SHOT)


## Reuse a retired actor's render slot independently of its simulation row.
func replace_actor(retired: Enemy, replacement: Enemy) -> bool:
	if not _dynamic or not _slots.has(retired) or _slots.has(replacement):
		return false
	if retired.is_alive() or not replacement.is_alive() or replacement._ap == null:
		return false
	if replacement.clazz.model_path != retired.clazz.model_path or not replacement.has_node(_visual_path):
		return false
	var slot: int = _slots[retired]
	_restore(retired)
	retired.tree_exiting.disconnect(_leaving.bind(retired))
	_leaving(retired)
	units[slot] = (replacement as Variant) as Node3D
	_bind_actor(replacement, slot)
	return true


func _on_hover(target: Node) -> void:
	_hover = target
	if target is Enemy:
		_restore(target)


func _transition(enemy: Enemy, stunned: bool) -> bool:
	if not _parked.has(enemy) or StringName(enemy.anim_idle) != _control_clip:
		return false
	if stunned and not _controlled.has(enemy):
		_controlled[enemy] = _rates[enemy]
		_rates[enemy] = Vector2(-_clock / _control_duration, 1.0 / _control_duration)
	elif not stunned and _controlled.has(enemy):
		_rates[enemy] = _controlled[enemy]
		_controlled.erase(enemy)
	if _native_clips:
		var rate: Vector2 = _rates[enemy]
		var clip := (2 if _hold_last else 1) if stunned else 0
		native_rows.set_clip(_slots[enemy], clip, rate.x, rate.y)
	else:
		_sync_row(enemy)
	return true


func _restore(enemy: Enemy) -> void:
	if not _parked.has(enemy):
		return
	var visual: Node3D = _parked[enemy]
	_detach_pose(enemy)
	_parked.erase(enemy)
	_sync_row(enemy)
	enemy.add_child(visual)
	enemy._ap = visual.get_node(_player_path)
	var controller := enemy.get_animation_controller()
	if enemy.current_state == Enemy.EnemyState.WALKING:
		controller.set_locomotion_intent(enemy._mover._smoothed_speed, enemy.move_speed, true, true)
	controller.refresh_locomotion()
	if _controlled.has(enemy):
		_controlled.erase(enemy)
		enemy._crowd_control_pose_pending = true
		enemy.flush_crowd_control_pose()
		if enemy._ap.current_animation == _control_clip:
			var phase: Vector2 = _rates[enemy]
			var t := phase.x + _clock * phase.y
			enemy._ap.seek((clampf(t, 0.0, 1.0) if _hold_last else fposmod(t, 1.0)) * _control_duration, true)
	if enemy._ap.current_animation == _walk_clip:
		var rate: Vector2 = _rates[enemy]
		enemy._ap.seek(fposmod(rate.x + _clock * rate.y, 1.0) * _duration, true)
	_rates.erase(enemy)


func _detach_pose(enemy: Enemy) -> void:
	if not _handles.has(enemy):
		return
	var handle: Vector2i = _handles[enemy]
	enemy.sync_actor_pose()
	enemy._mover.restore_motion()
	enemy._mover.pose_authority = false
	poses.release(handle.x, handle.y)
	_handles.erase(enemy)
	enemy._mover.pose_store = null
	enemy._mover.pose_slot = -1
	_refresh_pose_consumers(enemy)


func _refresh_pose_consumers(enemy: Enemy) -> void:
	if is_instance_valid(SystemUtil.skill_system):
		SystemUtil.skill_system.spatial_index.refresh_pose_binding(enemy)
	if enemy._crowd_director_ref != null:
		var director: Object = enemy._crowd_director_ref.get_ref()
		if director != null and director.has_method(&"refresh_shadow"):
			director.refresh_shadow(enemy)


func _leaving(enemy: Enemy) -> void:
	_detach_pose(enemy)
	if _parked.has(enemy):
		_parked[enemy].queue_free()
		_parked.erase(enemy)
	_rates.erase(enemy)
	_sync_row(enemy)
	if _session and _slots.has(enemy):
		var slot: int = _slots[enemy]
		units[slot] = null
		_available.append(slot)
	_slots.erase(enemy)
	_controlled.erase(enemy)
	enemy.crowd_control_transition = Callable()
	enemy.sync_crowd_flash = Callable()
	_large.erase(enemy)
	enemy.restore_crowd_visual = Callable()


func _exit_tree() -> void:
	if is_instance_valid(_controller) and _controller.is_connected(&"hovered_target_changed", _on_hover):
		_controller.disconnect(&"hovered_target_changed", _on_hover)
	if not _dynamic:
		return
	for actor in units:
		if not is_instance_valid(actor) or not actor.is_inside_tree():
			continue
		var enemy := (actor as Variant) as Enemy
		if enemy.restore_crowd_visual != _restore:
			continue
		if enemy.tree_exiting.is_connected(_leaving.bind(enemy)):
			enemy.tree_exiting.disconnect(_leaving.bind(enemy))
		if enemy.is_queued_for_deletion() or enemy.get_parent().is_queued_for_deletion():
			_leaving(enemy)
		else:
			_restore(enemy)
			_leaving(enemy)
	for visual in _parked.values():
		if is_instance_valid(visual):
			visual.queue_free()
	_parked.clear()


func _select_near(candidates: Array[Node3D], scores: Dictionary) -> void:
	const NEAR_COUNT := 96
	_large.clear()
	# The old comparator is not stable for equal distances. Only cut by
	# threshold when the boundary separates two strictly different scores.
	if _packed_tiers and candidates.size() > NEAR_COUNT and scores.size() == candidates.size():
		var sorted := PackedFloat64Array(scores.values())
		sorted.sort()
		var cutoff := sorted[NEAR_COUNT - 1]
		if cutoff < sorted[NEAR_COUNT]:
			for unit in candidates:
				if scores[unit] <= cutoff:
					_large[unit] = true
			if _large.size() == NEAR_COUNT:
				return
			_large.clear()
	candidates.sort_custom(func(a: Node3D, b: Node3D) -> bool:
		return scores[a] < scores[b])
	for i in mini(NEAR_COUNT, candidates.size()):
		_large[candidates[i]] = true


func _update_tiers(initial: bool) -> void:
	var probe := _tier_diagnostics and not initial
	var started := Time.get_ticks_usec() if probe else 0
	var scored := 0
	var selected := 0
	if not initial and is_instance_valid(_camera):
		var eye := _camera.global_position
		_last_eye = eye
		var candidates: Array[Node3D] = []
		var scores := {}
		var distances := PackedFloat64Array()
		if _native_tiers and native_rows != null and native_rows.has_method(&"distance_scores"):
			distances = native_rows.distance_scores(eye, units)
		for i in units.size():
			var unit := units[i]
			if not is_instance_valid(unit) or not unit.is_inside_tree():
				continue
			var actor := (unit as Variant) as Enemy
			if not actor.is_alive():
				continue
			candidates.append(unit)
			var distance := distances[i] if not distances.is_empty() else -1.0
			if distance < 0.0 or actor.get_script() != Enemy or not actor._mover.pose_authority:
				distance = eye.distance_squared_to(actor.get_world_position())
			else:
				native_scores += 1
			scores[unit] = distance * (0.9 if _large.has(unit) else 1.0)
		if probe:
			scored = Time.get_ticks_usec()
		_select_near(candidates, scores)
		if probe:
			selected = Time.get_ticks_usec()
	var budget := units.size() if initial else 16
	for unit in units:
		if not is_instance_valid(unit) or not unit.is_inside_tree():
			continue
		var enemy := (unit as Variant) as Enemy
		if not enemy.is_alive():
			continue
		if _large.has(enemy) or _priority(enemy):
			_restore(enemy)
		elif budget > 0 and not _parked.has(enemy) and park_actor(enemy):
			budget -= 1
	if probe and selected > 0:
		tier_measurements.append([Engine.get_process_frames(), scored - started,
			selected - scored, Time.get_ticks_usec() - selected, 16 - budget])


func _sync_row(enemy: Enemy) -> void:
	if native_rows == null or not _slots.has(enemy):
		return
	var slot: int = _slots[enemy]
	_flashing.erase(enemy)
	if not _parked.has(enemy):
		native_rows.update(slot, 0, 0.0, 0.0, false)
		return
	var rate: Vector2 = _rates[enemy]
	native_rows.update(slot, enemy.get_instance_id(), rate.x, rate.y, enemy._hit_flash_active)
	if _controlled.has(enemy):
		native_rows.set_stunned(slot, 2 if _hold_last else 1)
	if poses != null:
		var mover := enemy._mover
		if not _handles.has(enemy):
			mover.pose_slot = poses.attach((enemy as Variant) as Node3D, mover.progress)
			mover.pose_store = poses
			mover.pose_authority = _authority and enemy._sim_active and (enemy._enemy_flags == 0
				or (_regen_ranges and enemy._enemy_flags == Enemy.FLAG_REGEN_AFFIX and enemy.get_script() == Enemy))
			_handles[enemy] = Vector2i(mover.pose_slot, poses.generations[mover.pose_slot])
			_refresh_pose_consumers(enemy)
		native_rows.bind_pose(slot, poses.native, mover.pose_slot, poses.generations[mover.pose_slot])
	if enemy._hit_flash_active:
		_flashing[enemy] = true


func _priority(enemy: Enemy) -> bool:
	return (enemy == _hover or (not _instance_flash and enemy._hit_flash_active) or (enemy.current_state != Enemy.EnemyState.WALKING and not _controlled.has(enemy))
		or (is_instance_valid(enemy._selected_circle_node) and enemy._selected_circle_node.visible)
		or enemy.clazz.is_boss or enemy.clazz.population_weight >= 2)


func _process(delta: float) -> void:
	const Metrics = preload("res://System/combat/combat_pressure_metrics.gd")
	var started := Metrics.process_begin()
	_update_instances(delta)
	Metrics.process_end(&"crowd_vat", started)


func _update_instances(delta: float) -> void:
	_clock += delta
	_tick += 1
	if _dynamic and _tick % 15 == 0 and is_instance_valid(_camera) and (
			_tick % 60 == 0 or _camera.global_position.distance_squared_to(_last_eye) > 0.25):
		_update_tiers(false)
	if _session and _parked.is_empty():
		multimesh.visible_instance_count = 0
		return
	if native_rows != null:
		instance_flashes += _flashing.size()
		RenderingServer.multimesh_set_buffer(multimesh.get_rid(), native_rows.pack(_clock))
		multimesh.visible_instance_count = native_rows.count()
		return
	var written := 0
	for i in units.size():
		if not is_instance_valid(units[i]) or not units[i].is_inside_tree():
			continue
		var offset := written * 16
		if _dynamic:
			var enemy := (units[i] as Variant) as Enemy
			if not _parked.has(enemy):
				continue
			if _priority(enemy):
				if not _instance_flash and enemy._hit_flash_active:
					flash_restores += 1
				_restore(enemy)
				continue
			buffer[offset + 14] = float(_controlled.has(enemy))
			buffer[offset + 15] = float(enemy._hit_flash_active)
			if enemy._hit_flash_active:
				instance_flashes += 1
			var rate: Vector2 = _rates[enemy]
			var phase := rate.x + _clock * rate.y
			buffer[offset + 12] = clampf(phase, 0.0, 1.0) if _hold_last and _controlled.has(enemy) else fposmod(phase, 1.0)
			buffer[offset + 13] = 0.0
		var t := units[i].global_transform
		written += 1
		for row in 3:
			buffer[offset] = t.basis.x[row]
			buffer[offset + 1] = t.basis.y[row]
			buffer[offset + 2] = t.basis.z[row]
			buffer[offset + 3] = t.origin[row]
			offset += 4
	RenderingServer.multimesh_set_buffer(multimesh.get_rid(), buffer)
	multimesh.visible_instance_count = written
