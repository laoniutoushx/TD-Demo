extends MultiMeshInstance3D

const PoseStore = preload("res://System/unit_system/enemy_pose_store.gd")
var poses: PoseStore
var _authority := "--pose-authority" in OS.get_cmdline_user_args()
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
	var player := visual.get_node(_player_path) as AnimationPlayer
	var skeleton := visual.get_node(skeleton_path) as Skeleton3D
	var body := skeleton.get_node(body_path) as MeshInstance3D
	var mesh := body.mesh
	var skin := body.skin
	if mesh == null or skin == null or mesh.get_surface_count() != 1 or not (mesh.surface_get_material(0) is StandardMaterial3D):
		return false
	for b in skin.get_bind_count():
		if skeleton.find_bone(skin.get_bind_name(b)) < 0:
			return false
	var arrays := mesh.surface_get_arrays(0)
	for channel in [Mesh.ARRAY_VERTEX, Mesh.ARRAY_NORMAL, Mesh.ARRAY_BONES, Mesh.ARRAY_WEIGHTS]:
		if arrays[channel] == null or arrays[channel].is_empty():
			return false
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var bones: PackedInt32Array = arrays[Mesh.ARRAY_BONES]
	var weights: PackedFloat32Array = arrays[Mesh.ARRAY_WEIGHTS]
	var count := vertices.size()
	var stride := int(bones.size() / count)
	if normals.size() != count or weights.size() != bones.size() or stride * count != bones.size():
		return false
	for bone_index in bones:
		if bone_index < 0 or bone_index >= skin.get_bind_count():
			return false
	var clips: Array[StringName] = [_walk_clip]
	if _control_enabled:
		_control_clip = StringName(units[0].get("anim_idle"))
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
	var elapsed := player.current_animation_position
	for clip_index in clips.size():
		player.play(clips[clip_index])
		var clip_duration := player.current_animation_length
		for f in FRAMES:
			player.seek(clip_duration * f / (FRAMES - 1 if clip_index == 1 and _hold_last else FRAMES), true)
			skeleton.force_update_all_bone_transforms()
			var palette: Array[Transform3D] = []
			for b in skin.get_bind_count():
				var bone := skeleton.find_bone(skin.get_bind_name(b))
				palette.append(skeleton.get_bone_global_pose(bone) * skin.get_bind_pose(b))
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
void fragment() { ALBEDO = mix(texture(diffuse, UV).rgb, vec3(1.2), flash); }
"""
	var material := ShaderMaterial.new()
	material.shader = shader
	material.set_shader_parameter("poses", ImageTexture.create_from_image(atlas))
	material.set_shader_parameter("duration", duration)
	material.set_shader_parameter("hold_last", _hold_last)
	material.set_shader_parameter("diffuse", (mesh.surface_get_material(0) as StandardMaterial3D).albedo_texture)
	arrays[Mesh.ARRAY_BONES] = null
	arrays[Mesh.ARRAY_WEIGHTS] = null
	var geometry := ArrayMesh.new()
	geometry.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	geometry.custom_aabb = bounds
	geometry.surface_set_material(0, material)
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.mesh = geometry
	multimesh.instance_count = units.size()
	_dynamic = player_controller != null
	if _dynamic:
		_camera = camera
		_duration = duration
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
		for actor in units:
			var enemy := (actor as Variant) as Enemy
			enemy.restore_crowd_visual = _restore
			if _control_duration > 0.0 and (native_rows == null or native_rows.has_method(&"set_stunned")):
				enemy.crowd_control_transition = _transition
			if native_rows != null:
				_slots[enemy] = _slots.size()
				enemy.sync_crowd_flash = _sync_row
			enemy.tree_exiting.connect(_leaving.bind(enemy), CONNECT_ONE_SHOT)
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


func _leaving(enemy: Enemy) -> void:
	_detach_pose(enemy)
	if _parked.has(enemy):
		_parked[enemy].queue_free()
		_parked.erase(enemy)
	_rates.erase(enemy)
	_sync_row(enemy)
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


func _update_tiers(initial: bool) -> void:
	if not initial and is_instance_valid(_camera):
		var eye := _camera.global_position
		_last_eye = eye
		var candidates: Array[Node3D] = []
		var scores := {}
		for unit in units:
			if is_instance_valid(unit) and unit.is_inside_tree() and ((unit as Variant) as Enemy).is_alive():
				candidates.append(unit)
				scores[unit] = eye.distance_squared_to(((unit as Variant) as Enemy).get_world_position()) * (0.9 if _large.has(unit) else 1.0)
		candidates.sort_custom(func(a: Node3D, b: Node3D) -> bool:
			return scores[a] < scores[b])
		_large.clear()
		for i in mini(96, candidates.size()):
			_large[candidates[i]] = true
	var budget := units.size() if initial else 16
	for unit in units:
		if not is_instance_valid(unit) or not unit.is_inside_tree():
			continue
		var enemy := (unit as Variant) as Enemy
		if not enemy.is_alive():
			continue
		if _large.has(enemy) or _priority(enemy):
			_restore(enemy)
		elif not _parked.has(enemy) and budget > 0 and enemy._ap != null:
			var visual := enemy.get_node(_visual_path)
			var speed := enemy._ap.speed_scale / _duration
			_rates[enemy] = Vector2(enemy._ap.current_animation_position / _duration - _clock * speed, speed)
			_parked[enemy] = visual
			enemy._ap = null
			enemy.get_animation_controller()
			enemy.remove_child(visual)
			_sync_row(enemy)
			budget -= 1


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
			mover.pose_authority = _authority and enemy._enemy_flags == 0 and enemy._sim_active
			_handles[enemy] = Vector2i(mover.pose_slot, poses.generations[mover.pose_slot])
		native_rows.bind_pose(slot, poses.native, mover.pose_slot, poses.generations[mover.pose_slot])
	if enemy._hit_flash_active:
		_flashing[enemy] = true


func _priority(enemy: Enemy) -> bool:
	return (enemy == _hover or (not _instance_flash and enemy._hit_flash_active) or (enemy.current_state != Enemy.EnemyState.WALKING and not _controlled.has(enemy))
		or (is_instance_valid(enemy._selected_circle_node) and enemy._selected_circle_node.visible)
		or enemy.clazz.is_boss or enemy.clazz.population_weight >= 2)


func _process(delta: float) -> void:
	_clock += delta
	_tick += 1
	if _dynamic and _tick % 15 == 0 and is_instance_valid(_camera) and (
			_tick % 60 == 0 or _camera.global_position.distance_squared_to(_last_eye) > 0.25):
		_update_tiers(false)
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
