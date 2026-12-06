extends Node3D
class_name VFXSystem

const m_hit_flash: Material = preload("res://Asserts/materials/hit_flash.tres")
const MAX_POOL_CAPACITY: int = 32

enum VFX_TYPE {
	BURNING,
	RUNNING,
	DESTORY
}

var vfx_res_map: Dictionary = {}
var _pool: Dictionary = {}  # VFX key -> instance IDs
var session_active: bool = true
var _session_generation: int = 1
var _vfx_generations: Dictionary = {}  # instance_id -> int

func _ready() -> void:
	SystemUtil.vfx_system = self
	CommonUtil.load_resources_to_container_from_directory("res://VFX", vfx_res_map)
	if DisplayServer.get_name() != "headless":
		call_deferred("_warmup_vfx_shaders")


func play_electro_shock(target: Node3D, duration: float = 0.4) -> void:
	if not is_instance_valid(target):
		return
	if target.has_meta(&"_electro_shock_vfx"):
		var existing: Variant = target.get_meta(&"_electro_shock_vfx")
		if is_instance_valid(existing) and existing is Node3D and not existing.is_queued_for_deletion() and existing.get_parent() == target and existing.has_method(&"apply_to_unit"):
			existing.call(&"apply_to_unit", target, duration)
			return
	var shock := create_vfx("electro_shock", VFX_TYPE.RUNNING)
	if not is_instance_valid(shock):
		return
	target.add_child(shock)
	target.set_meta(&"_electro_shock_vfx", shock)
	if shock.has_method(&"apply_to_unit"):
		shock.call(&"apply_to_unit", target, duration)


func _warmup_vfx_shaders() -> void:
	if not is_inside_tree():
		return
	# Wait until a 3D camera is active so the warmup nodes are guaranteed inside the camera frustum
	var cam: Camera3D = null
	for _attempt in range(15):
		if not is_inside_tree():
			return
		cam = get_viewport().get_camera_3d() if get_viewport() != null else null
		if is_instance_valid(cam):
			break
		await get_tree().create_timer(0.15).timeout
	if not is_inside_tree():
		return
	# Pre-compile Vulkan/D3D12 pipelines for heavy custom-shader & GPUParticles3D VFX
	# during startup/level entry so the very first skill cast has zero shader-compilation hitch.
	var warmup_specs := [
		["plasma_field", VFX_TYPE.RUNNING],
		["storm_cloud", VFX_TYPE.RUNNING],
		["storm_impact", VFX_TYPE.RUNNING],
		["sky_lightning", VFX_TYPE.RUNNING],
		["electro_shock", VFX_TYPE.RUNNING],
		["chain_lightning", VFX_TYPE.RUNNING],
		["frost_nova", VFX_TYPE.RUNNING],
		["classic_aura", VFX_TYPE.RUNNING],
		["berserk_strength", VFX_TYPE.RUNNING],
		["magnus_shockwave", VFX_TYPE.RUNNING],
		["war_stomp", VFX_TYPE.RUNNING],
		["stun_stars", VFX_TYPE.RUNNING],
		["starfall", VFX_TYPE.RUNNING],
		["moon_starfall_channel", VFX_TYPE.RUNNING],
		["moon_starfall_strike", VFX_TYPE.RUNNING],
		["hit_sparks", null],
	]
	var warmup_root := Node3D.new()
	warmup_root.name = "_VFXShaderWarmup"
	add_child(warmup_root)
	if is_instance_valid(cam):
		warmup_root.global_position = cam.global_position - cam.global_transform.basis.z * 8.0
	else:
		warmup_root.global_position = Vector3(0.0, 2.0, 0.0)
	warmup_root.scale = Vector3(0.001, 0.001, 0.001)

	# Warm up unit body overlay shaders on tiny dummy meshes to avoid first-hit stutter
	for overlay_path in [
		"res://VFX/lightning_arc/vfx_electro_shock_overlay.gdshader",
		"res://VFX/berserk_strength/vfx_berserk_overlay.gdshader",
		"res://VFX/moon_starfall/vfx_moon_hit_flash.gdshader",
	]:
		var overlay_shader: Shader = load(overlay_path)
		if overlay_shader != null:
			var dummy := MeshInstance3D.new()
			dummy.mesh = BoxMesh.new()
			var sm := ShaderMaterial.new()
			sm.shader = overlay_shader
			dummy.material_overlay = sm
			warmup_root.add_child(dummy)

	var spawned: Array[Node3D] = []
	for spec in warmup_specs:
		var inst := create_vfx(str(spec[0]), spec[1])
		if not is_instance_valid(inst):
			continue
		warmup_root.add_child(inst)
		for light in inst.find_children("*", "Light3D", true, false):
			if light is Light3D:
				(light as Light3D).light_energy = 0.0
		if inst.has_method(&"play"):
			inst.call(&"play")
		for p in inst.find_children("*", "GPUParticles3D", true, false):
			if p is GPUParticles3D:
				(p as GPUParticles3D).emitting = true
		spawned.append(inst)

	await get_tree().process_frame
	await get_tree().process_frame

	for inst in spawned:
		if is_instance_valid(inst):
			recycle_vfx(inst)
	if is_instance_valid(warmup_root):
		warmup_root.queue_free()

var _cue_frame := -1
var _cue_counts: Dictionary = {}

func admit_repeated_cue(cue: StringName, limit: int) -> bool:
	var frame := Engine.get_physics_frames()
	if frame != _cue_frame:
		_cue_frame = frame
		_cue_counts.clear()
	var count := int(_cue_counts.get(cue, 0))
	if count >= limit:
		return false
	_cue_counts[cue] = count + 1
	return true


func create_vfx(vfx_name: String, vfx_type: Variant) -> Node3D:
	session_active = true
	var path := ""
	if vfx_type == null or (vfx_type is String and vfx_type.is_empty()):
		path = "vfx_%s" % vfx_name
	else:
		var type_str := ""
		if vfx_type is int and vfx_type in VFX_TYPE.values():
			type_str = str(VFX_TYPE.keys()[vfx_type]).to_lower()
		else:
			type_str = str(vfx_type).to_lower()
		path = "vfx_%s_%s" % [vfx_name, type_str]

	# 1. Check object pool
	var pool_list: Array = _pool.get(path, [])
	while not pool_list.is_empty():
		var recycled := instance_from_id(pool_list.pop_back()) as Node3D
		if is_instance_valid(recycled) and not recycled.is_queued_for_deletion():
			recycled.remove_meta(&"vfx_pooled")
			if recycled.get_parent():
				recycled.get_parent().remove_child(recycled)
			_prepare_vfx_for_reuse(recycled)
			return recycled

	# 2. Instantiate from cached resources
	var vfx_scene: PackedScene = vfx_res_map.get(path)
	if vfx_scene == null:
		vfx_scene = vfx_res_map.get(path.to_lower())
	if vfx_scene == null and vfx_type != null:
		vfx_scene = vfx_res_map.get("vfx_%s" % vfx_name)
	if vfx_scene == null:
		return null

	var inst: Node3D = vfx_scene.instantiate()
	if inst:
		inst.set_meta(&"vfx_key", path)
		_bump_vfx_generation(inst)
	return inst


func _bump_vfx_generation(vfx_node: Node3D) -> int:
	var id := vfx_node.get_instance_id()
	var next_gen := int(_vfx_generations.get(id, 0)) + 1
	_vfx_generations[id] = next_gen
	return next_gen


func schedule_recycle(vfx_node: Node3D, delay: float) -> void:
	if not is_instance_valid(vfx_node):
		return
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return
	var expected_sess: int = _session_generation
	var node_id: int = vfx_node.get_instance_id()
	var expected_gen: int = int(_vfx_generations.get(node_id, 0))
	var n_ref: WeakRef = weakref(vfx_node)
	(loop as SceneTree).create_timer(maxf(0.01, delay)).timeout.connect(func() -> void:
		if not session_active or _session_generation != expected_sess:
			return
		var n: Node3D = n_ref.get_ref() as Node3D
		if is_instance_valid(n) and int(_vfx_generations.get(node_id, -1)) == expected_gen:
			recycle_vfx(n)
	)

func recycle_vfx(vfx_node: Node3D) -> void:
	if not is_instance_valid(vfx_node) or vfx_node.is_queued_for_deletion():
		return
	if vfx_node.has_meta(&"vfx_pooled"):
		return
	if not session_active:
		vfx_node.queue_free()
		return
	if vfx_node.has_meta(&"vfx_key"):
		var key: String = vfx_node.get_meta(&"vfx_key")
		var pool_list: Array = _pool.get_or_add(key, [])
		if pool_list.size() < MAX_POOL_CAPACITY:
			vfx_node.set_meta(&"vfx_pooled", true)
			_bump_vfx_generation(vfx_node)
			vfx_node.set_process(false)
			vfx_node.set_physics_process(false)
			vfx_node.visible = false
			for p in vfx_node.find_children("*", "GPUParticles3D", true, false):
				if p is GPUParticles3D: p.emitting = false
			for p in vfx_node.find_children("*", "CPUParticles3D", true, false):
				if p is CPUParticles3D: p.emitting = false
			if vfx_node.get_parent() != self:
				if vfx_node.get_parent():
					vfx_node.get_parent().remove_child(vfx_node)
				add_child(vfx_node)
			pool_list.push_back(vfx_node.get_instance_id())
			return

	vfx_node.queue_free()

func _prepare_vfx_for_reuse(inst: Node3D) -> void:
	_bump_vfx_generation(inst)
	inst.visible = true
	inst.transform = Transform3D.IDENTITY
	inst.set_process(true)
	inst.set_physics_process(true)
	if inst.has_method(&"reset_effect"):
		inst.call(&"reset_effect")
	if "transparency" in inst:
		inst.transparency = 0.0
	for p in inst.find_children("*", "GPUParticles3D", true, false):
		if p is GPUParticles3D:
			p.restart()
			p.emitting = true
	for p in inst.find_children("*", "CPUParticles3D", true, false):
		if p is CPUParticles3D:
			p.restart()
			p.emitting = true
	var ap = CommonUtil.get_first_node_by_node_type(inst, "AnimationPlayer")
	if ap:
		if ap.has_animation(Constants.ANIM_RUN):
			ap.play(Constants.ANIM_RUN)
		elif ap.has_animation("burning"):
			ap.play("burning")

func reset_session() -> void:
	session_active = false
	_session_generation += 1
	_vfx_generations.clear()
	_pool.clear()
	for effect in get_children():
		effect.queue_free()

func _exit_tree() -> void:
	reset_session()
