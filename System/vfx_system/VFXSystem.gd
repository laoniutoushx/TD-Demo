extends Node3D

class_name VFXSystem

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const WorldPose = preload("res://System/unit_system/world_pose.gd")

signal pressure_vfx_acquired(node: Node3D, key: String, pool_hit: bool)
signal pressure_vfx_recycled(node: Node3D, key: String)

const m_hit_flash: Material = preload("res://Asserts/materials/hit_flash.tres")
const MAX_POOL_CAPACITY: int = 16
const MAX_STAGGERED_CUES_PER_FRAME := 12
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")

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
var _next_recycle := INF
var _recycle_due := PackedFloat64Array()
var _pending_recycles: Array[Dictionary] = []
var _staggered_cues: Dictionary[int, Callable] = {}
class StrikeBatch:
	var play: Callable
	var targets := PackedInt64Array()
	var ground := PackedVector3Array()
	var sky := PackedVector3Array()
	var impact := PackedVector3Array()
	var count := 0
	var frame := -1

# A page reserves complete bursts. Do not reuse a full page until its
# last particle has expired, even if the free clock submits many frames.
class StrikePage:
	var emitter: GPUParticles3D
	var reserved := 0
	var recycle_at := 0.0


const StrikeMeshPage = preload("res://System/vfx_system/domain/strike_mesh_page.gd")
var mesh_strikes := CombatRuntime.has(&"mesh-strikes")
var _strike_meshes := {}
var timed_scorch := CombatRuntime.has(&"timed-scorch")
var _scorch_pages: Array[StrikeMeshPage] = []


func register_strike_mesh(source: MeshInstance3D, channel: bool, initial: Color) -> StrikeMeshPage.Slot:
	var pages: Array = _strike_meshes.get_or_add(source.mesh, [])
	for page: StrikeMeshPage in pages:
		if page.slots.size() < StrikeMeshPage.CAPACITY:
			return page.allocate(source.global_transform, initial)
	var page := StrikeMeshPage.new()
	if timed_scorch and not channel:
		page.timed = true
		page.advance(_recycle_clock)
		_scorch_pages.append(page)
	page.configure(source, channel)
	add_child(page)
	page.global_transform = Transform3D.IDENTITY
	pages.append(page)
	return page.allocate(source.global_transform, initial)


class StrikeBurst:
	var page: StrikePage
	var origin: Transform3D
	var start: float
	var count: int
	var interval: float
	var submitted := 0


const BURSTS_PER_PAGE := 48
var stream_strikes := CombatRuntime.has(&"stream-strikes")
var stream_contacts := CombatRuntime.has(&"stream-strike-contacts")
var _particle_rng := RandomNumberGenerator.new()
var _particle_pages := {}
var _bursts: Array[StrikeBurst] = []
var _native_stream := CombatRuntime.has(&"native-stream")
var _stream_driver: Object
var native_particles := 0
var streamed_bursts := 0
var streamed_particles := 0
var stream_pages := 0


func stream_strike_burst(p: GPUParticles3D) -> bool:
	if (not stream_strikes or not session_active or not p.is_inside_tree() or not p.one_shot
			or p.local_coords or p.amount_ratio != 1.0 or p.speed_scale != 1.0 or p.randomness != 0.0
			or p.draw_passes != 1 or p.draw_pass_1 == null or not p.process_material is ParticleProcessMaterial
			or p.trail_enabled or p.preprocess > 0.0 or p.get_script() != null or p.finished.has_connections()):
		return false
	var material := p.process_material as ParticleProcessMaterial
	if material.emission_shape != ParticleProcessMaterial.EMISSION_SHAPE_POINT and (
			material.emission_shape != ParticleProcessMaterial.EMISSION_SHAPE_SPHERE or not stream_contacts):
		return false
	var pages: Array = _particle_pages.get_or_add(p.process_material, [])
	var batch: StrikePage
	for candidate: StrikePage in pages:
		var emitter := candidate.emitter
		if emitter.draw_pass_1 != p.draw_pass_1 or emitter.amount != p.amount * BURSTS_PER_PAGE or emitter.lifetime != p.lifetime:
			continue
		if candidate.recycle_at < _recycle_clock:
			candidate.reserved = 0
		if candidate.reserved < BURSTS_PER_PAGE:
			batch = candidate
			break
	if batch == null:
		batch = StrikePage.new()
		var emitter := GPUParticles3D.new()
		emitter.emitting = false
		emitter.amount = p.amount * BURSTS_PER_PAGE
		emitter.lifetime = p.lifetime
		emitter.fixed_fps = p.fixed_fps
		emitter.process_material = p.process_material
		emitter.draw_pass_1 = p.draw_pass_1
		emitter.cast_shadow = p.cast_shadow
		emitter.layers = p.layers
		emitter.top_level = true
		add_child(emitter)
		emitter.global_transform = Transform3D.IDENTITY
		batch.emitter = emitter
		pages.append(batch)
		stream_pages += 1
	var bounds := p.global_transform * p.visibility_aabb
	batch.emitter.visibility_aabb = bounds if batch.reserved == 0 else batch.emitter.visibility_aabb.merge(bounds)
	batch.reserved += 1
	var burst := StrikeBurst.new()
	burst.page = batch
	burst.origin = p.global_transform
	burst.start = _recycle_clock
	burst.count = p.amount
	burst.interval = p.lifetime * (1.0 - p.explosiveness) / p.amount
	batch.recycle_at = _recycle_clock + p.lifetime + burst.interval * burst.count + 0.15
	streamed_bursts += 1
	p.set_meta(&"_streamed_strike", true)
	p.visible = false
	p.emitting = false
	if not _submit_burst(burst):
		_bursts.append(burst)
	return true


func _submit_burst(burst: StrikeBurst) -> bool:
	var emitter := burst.page.emitter
	if _native_stream and _stream_driver == null and ClassDB.class_exists(&"TDStrikeStream"):
		_stream_driver = ClassDB.instantiate(&"TDStrikeStream")
	if _stream_driver != null:
		var config := emitter.process_material as ParticleProcessMaterial
		var sphere := config.emission_sphere_radius if config.emission_shape == ParticleProcessMaterial.EMISSION_SHAPE_SPHERE else -1.0
		var end: int = _stream_driver.submit(emitter, burst.origin, _particle_rng, sphere,
			burst.start, burst.interval, _recycle_clock, burst.submitted, burst.count)
		streamed_particles += end - burst.submitted
		native_particles += end - burst.submitted
		burst.submitted = end
	while burst.submitted < burst.count and burst.start + burst.submitted * burst.interval <= _recycle_clock + 1e-7:
		var origin := burst.origin
		# Explicit position bypasses the process material's spawn volume.
		var material := emitter.process_material as ParticleProcessMaterial
		if material.emission_shape == ParticleProcessMaterial.EMISSION_SHAPE_SPHERE:
			var z := _particle_rng.randf_range(-1.0, 1.0)
			var angle := _particle_rng.randf() * TAU
			var xy := sqrt(1.0 - z * z)
			var radius := material.emission_sphere_radius * pow(_particle_rng.randf(), 1.0 / 3.0)
			origin = origin.translated_local(Vector3(xy * cos(angle), xy * sin(angle), z) * radius)
		emitter.emit_particle(origin, Vector3.ZERO, Color.WHITE, Color.TRANSPARENT,
				GPUParticles3D.EMIT_FLAG_POSITION | GPUParticles3D.EMIT_FLAG_ROTATION_SCALE)
		burst.submitted += 1
		streamed_particles += 1
	if burst.submitted == burst.count:
		burst.page.recycle_at = maxf(burst.page.recycle_at, _recycle_clock + emitter.lifetime + 0.15)
		return true
	return false


var _strike_batches: Dictionary[int, StrikeBatch] = {}
var _strike_read: StrikeBatch
var _strike_write: StrikeBatch
var _strike_offset := 0
var _cue_read_index := 0
var _cue_write_index := 0
var _cue_enqueued_frames: Dictionary[int, int] = {}
var _recycle_clock: float = 0.0
var _leased_lights: Dictionary = {}  # light_id -> WeakRef
var _active_vfx_counts: Dictionary = {}  # vfx_key -> int
var _scorch_mm: MultiMeshInstance3D = null
var _scorch_slots: Array[Dictionary] = []
var _scorch_cursor: int = 0
var _scorch_active_count := 0
const MAX_SCORCH_SLOTS := 96

func _ready() -> void:
	SystemUtil.vfx_system = self
	CommonUtil.load_resources_to_container_from_directory("res://VFX", vfx_res_map)
	if DisplayServer.get_name() != "headless":
		call_deferred("_warmup_vfx_shaders")


func _process(delta: float) -> void:
	var started := Pressure.process_begin()
	_drain_and_recycle(delta)
	Pressure.process_end(&"vfx", started)


func _drain_and_recycle(delta: float) -> void:
	_recycle_clock += delta
	for page in _scorch_pages:
		page.advance(_recycle_clock)
	if not _bursts.is_empty():
		var write := 0
		for burst in _bursts:
			if not _submit_burst(burst):
				_bursts[write] = burst
				write += 1
		_bursts.resize(write)
	var end_index := mini(_cue_write_index, _cue_read_index + MAX_STAGGERED_CUES_PER_FRAME)
	var generation := _session_generation
	while _cue_read_index < end_index and generation == _session_generation:
		var index := _cue_read_index
		_cue_read_index += 1
		if _strike_batches.has(index):
			_strike_read = _strike_batches[index]
			_strike_batches.erase(index)
			_strike_offset = 0
		if _cue_enqueued_frames.has(index):
			var queued_frame: int = _cue_enqueued_frames[index]
			_cue_enqueued_frames.erase(index)
			Pressure.peak("staggered_cue_wait_frames", Engine.get_process_frames() - queued_frame)
		if _strike_read != null:
			var batch := _strike_read
			var row := _strike_offset
			_strike_offset += 1
			if batch.frame >= 0:
				Pressure.peak("staggered_cue_wait_frames", Engine.get_process_frames() - batch.frame)
			if _strike_offset == batch.count:
				_strike_read = null
				if _strike_write == batch:
					_strike_write = null
			var emit_start := Pressure.process_begin() if Pressure.profile_phase2 else -1
			batch.play.call(batch.targets[row], batch.ground[row], batch.sky[row], batch.impact[row])
			if emit_start >= 0:
				Pressure.process_end(&"strike_emit", emit_start)
			Pressure.count("staggered_cues_started")
		else:
			var cue: Callable = _staggered_cues[index]
			_staggered_cues.erase(index)
			if cue.is_valid():
				cue.call()
				Pressure.count("staggered_cues_started")
	if _cue_read_index == _cue_write_index:
		_cue_read_index = 0
		_cue_write_index = 0
	_update_scorch_batch(delta)
	if _next_recycle > _recycle_clock:
		return
	# Preserve swap-removal and reverse callback order. Callbacks may enqueue or reset.
	_next_recycle = INF
	var draining := _session_generation
	for i in range(_pending_recycles.size() - 1, -1, -1):
		if draining != _session_generation:
			return
		var due := _recycle_due[i]
		if due > _recycle_clock:
			_next_recycle = minf(_next_recycle, due)
			continue
		var item: Dictionary = _pending_recycles[i]
		var last := _pending_recycles.size() - 1
		if i != last:
			_pending_recycles[i] = _pending_recycles[last]
			_recycle_due[i] = _recycle_due[last]
		_recycle_due.resize(last)
		_pending_recycles.pop_back()
		if not session_active or _session_generation != int(item["sess"]):
			continue
		var n_raw: Variant = (item["ref"] as WeakRef).get_ref()
		if is_instance_valid(n_raw) and n_raw is Node3D and int(_vfx_generations.get(int(item["id"]), -1)) == int(item["gen"]):
			recycle_vfx(n_raw as Node3D)


func enqueue_staggered_cue(cue: Callable) -> void:
	if not is_inside_tree() or is_queued_for_deletion():
		return
	session_active = true
	_strike_write = null
	_staggered_cues[_cue_write_index] = cue
	_record_cue_enqueue()


# Reserve one cast, but publish one row at a time. A reentrant enqueue
# seals this page. The interrupted cast then acquires another page.
func reserve_strike_cues(play: Callable, capacity: int) -> StrikeBatch:
	var page := StrikeBatch.new()
	page.play = play
	page.targets.resize(capacity)
	page.ground.resize(capacity)
	page.sky.resize(capacity)
	page.impact.resize(capacity)
	if Pressure.enabled:
		page.frame = Engine.get_process_frames()
	_strike_write = page
	_strike_batches[_cue_write_index] = page
	session_active = true
	return page


func enqueue_staggered_strike(play: Callable, target_id: int, ground: Vector3, sky: Vector3, impact: Vector3) -> void:
	if not is_inside_tree() or is_queued_for_deletion():
		return
	session_active = true
	if _strike_write == null or _strike_write.play != play or _strike_write.targets.size() != _strike_write.count:
		_strike_write = StrikeBatch.new()
		_strike_write.play = play
		_strike_batches[_cue_write_index] = _strike_write
	_strike_write.count += 1
	_strike_write.targets.append(target_id)
	_strike_write.ground.append(ground)
	_strike_write.sky.append(sky)
	_strike_write.impact.append(impact)
	_record_cue_enqueue()


func _record_cue_enqueue() -> void:
	if Pressure.enabled:
		_cue_enqueued_frames[_cue_write_index] = Engine.get_process_frames()
		Pressure.count("staggered_cues_requested")
		Pressure.peak("staggered_cue_backlog", _cue_write_index - _cue_read_index + 1)
	_cue_write_index += 1


func play_electro_shock(target: Node3D, duration: float = 0.4, use_admission_limit := true) -> void:
	if not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_inside_tree():
		return
	if target.has_meta(&"_electro_shock_vfx"):
		var existing: Variant = target.get_meta(&"_electro_shock_vfx")
		if is_instance_valid(existing) and existing is Node3D and not existing.is_queued_for_deletion() and existing.get_parent() == target and existing.has_method(&"apply_to_unit"):
			existing.call(&"apply_to_unit", target, duration)
			return
	if use_admission_limit and not admit_repeated_cue(&"electro_shock", 10):
		return
	var shock := create_vfx("electro_shock", VFX_TYPE.RUNNING)
	if not is_instance_valid(shock):
		return
	WorldPose.attach_visual(target, shock)
	if not shock.is_inside_tree():
		recycle_vfx(shock)
		return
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
		["tornado", null],
		["funnel_tornado", VFX_TYPE.RUNNING],
		["burn_decal", null],
		["scream_wave_dota2", VFX_TYPE.RUNNING],
		["ice_storm_area", null],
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


func _ensure_scorch_batcher() -> void:
	if is_instance_valid(_scorch_mm):
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_custom_data = true
	mm.instance_count = MAX_SCORCH_SLOTS
	var qm := QuadMesh.new()
	qm.size = Vector2(1.0, 1.0)
	qm.orientation = PlaneMesh.FACE_Y
	mm.mesh = qm
	for i in range(MAX_SCORCH_SLOTS):
		mm.set_instance_transform(i, Transform3D(Basis.IDENTITY.scaled(Vector3.ZERO), Vector3.ZERO))
		mm.set_instance_custom_data(i, Color(0.0, 0.0, 0.0, 0.0))

	var sh := Shader.new()
	sh.code = """shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, unshaded;
varying float v_fade;
varying float v_seed;
void vertex() {
	v_fade = INSTANCE_CUSTOM.r;
	v_seed = INSTANCE_CUSTOM.g;
}
void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float r = length(p);
	float ang = atan(p.y, p.x);
	float jag = sin(ang * 7.0 + v_seed * 6.28) * 0.08 + cos(ang * 13.0 - v_seed * 11.0) * 0.05;
	float edge = smoothstep(0.95, 0.25, r + jag);
	float ember = smoothstep(0.55, 0.0, r) * max(0.0, v_fade * 2.0 - 1.0);
	ALBEDO = mix(vec3(0.04, 0.03, 0.03), vec3(1.1, 0.35, 0.06), ember * 0.85);
	ALPHA = edge * clamp(v_fade, 0.0, 1.0) * 0.72;
}
"""
	var sm := ShaderMaterial.new()
	sm.shader = sh
	_scorch_mm = MultiMeshInstance3D.new()
	_scorch_mm.name = "_ScorchDecalBatcher"
	_scorch_mm.multimesh = mm
	_scorch_mm.material_override = sm
	_scorch_mm.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_scorch_mm.extra_cull_margin = 500.0
	add_child(_scorch_mm)
	_scorch_slots.resize(MAX_SCORCH_SLOTS)
	for i in range(MAX_SCORCH_SLOTS):
		_scorch_slots[i] = {"active": false, "age": 0.0, "dur": 1.0, "seed": 0.0}


func spawn_burn_scorch(world_pos: Vector3, radius: float = 2.6, duration: float = 4.5) -> void:
	if not session_active or not is_inside_tree():
		return
	_ensure_scorch_batcher()
	var idx := _scorch_cursor
	_scorch_cursor = (_scorch_cursor + 1) % MAX_SCORCH_SLOTS
	var sd := randf()
	var s := radius * 2.0
	var b := Basis(Vector3.UP, sd * TAU).scaled(Vector3(s, 1.0, s))
	_scorch_mm.multimesh.set_instance_transform(idx, Transform3D(b, world_pos + Vector3(0.0, 0.04, 0.0)))
	_scorch_mm.multimesh.set_instance_custom_data(idx, Color(1.0, sd, 0.0, 1.0))
	if not bool(_scorch_slots[idx]["active"]):
		_scorch_active_count += 1
	_scorch_slots[idx] = {"active": true, "age": 0.0, "dur": maxf(0.5, duration), "seed": sd}


func _update_scorch_batch(delta: float) -> void:
	if _scorch_active_count == 0 or not is_instance_valid(_scorch_mm) or _scorch_mm.multimesh == null:
		return
	var mm := _scorch_mm.multimesh
	for i in range(MAX_SCORCH_SLOTS):
		var slot: Dictionary = _scorch_slots[i]
		if not bool(slot["active"]):
			continue
		var age: float = float(slot["age"]) + delta
		var dur: float = float(slot["dur"])
		slot["age"] = age
		if age >= dur:
			slot["active"] = false
			_scorch_active_count -= 1
			mm.set_instance_transform(i, Transform3D(Basis.IDENTITY.scaled(Vector3.ZERO), Vector3.ZERO))
			mm.set_instance_custom_data(i, Color(0.0, 0.0, 0.0, 0.0))
		else:
			var fade := clampf(1.0 - (age / dur), 0.0, 1.0)
			mm.set_instance_custom_data(i, Color(fade, float(slot["seed"]), 0.0, 1.0))


var _particle_quality_ratio := 1.0
# Scripted effects borrow nodes from a shared pool. The existing lease
# budget also accounts for authored lights embedded in packed scenes.
var _free_lights: Array[OmniLight3D] = []
var _effect_lights := {}
var _light_priorities := {}
var _light_budget := 4


static func effect_light(host: Node3D, offset: Vector3, tint: Color, radius: float, energy: float, priority: int, attenuation := 1.0) -> bool:
	if not host.is_inside_tree():
		return false
	var system := SystemUtil.vfx_system
	if not is_instance_valid(system) or system.get_viewport() != host.get_viewport():
		# Standalone asset preview has no combat manager.
		var preview := host.get_node_or_null(^"_PreviewLight") as OmniLight3D
		if preview == null:
			if energy <= 0.0:
				return false
			preview = OmniLight3D.new()
			preview.name = "_PreviewLight"
			host.add_child(preview)
		preview.position = offset
		preview.light_color = tint
		preview.omni_range = radius
		preview.omni_attenuation = attenuation
		preview.light_energy = energy
		preview.visible = energy > 0.0
		return preview.visible
	return system._show_light(host, offset, tint, radius, energy, priority, attenuation)


func _return_light(host: Node3D) -> void:
	var lamp: OmniLight3D = _effect_lights.get(host)
	if lamp == null:
		return
	_effect_lights.erase(host)
	_light_priorities.erase(host)
	var release := _return_light.bind(host)
	host.tree_exiting.disconnect(release)
	host.visibility_changed.disconnect(release)
	release_light_slot(lamp)
	_free_lights.append(lamp)


func _show_light(host: Node3D, offset: Vector3, tint: Color, radius: float, energy: float, priority: int, attenuation := 1.0) -> bool:
	if energy <= 0.0 or _light_budget == 0 or not host.is_visible_in_tree():
		_return_light(host)
		return false
	var lamp: OmniLight3D = _effect_lights.get(host)
	if lamp == null:
		if _effect_lights.size() >= _light_budget:
			var victim: Node3D
			var lowest := priority
			for other in _light_priorities:
				if _light_priorities[other] < lowest:
					lowest = _light_priorities[other]
					victim = other
			if victim == null:
				return false
			_return_light(victim)
		if _free_lights.is_empty():
			lamp = OmniLight3D.new()
			lamp.visible = false
			lamp.top_level = true
			add_child(lamp)
		else:
			lamp = _free_lights.pop_back()
		if not request_light_slot(lamp, energy):
			_free_lights.append(lamp)
			return false
		_effect_lights[host] = lamp
		_light_priorities[host] = priority
		var release := _return_light.bind(host)
		host.tree_exiting.connect(release)
		host.visibility_changed.connect(release)
	lamp.global_position = host.to_global(offset)
	lamp.light_color = tint
	lamp.omni_range = radius
	lamp.omni_attenuation = attenuation
	lamp.light_energy = energy
	return true


func _clear_effect_lights() -> void:
	for host in _effect_lights.keys():
		_return_light(host)


var _watch_lights := CombatRuntime.has(&"watch-vfx-lights")
var _lights_dirty := true
var _light_check_frame := -1


func _invalidate_light(id: int) -> void:
	if _leased_lights.has(id):
		_lights_dirty = true


func _watch_light(light: Light3D, id: int) -> void:
	var invalidate := _invalidate_light.bind(id)
	if not light.visibility_changed.is_connected(invalidate):
		light.visibility_changed.connect(invalidate)
	if not light.tree_exiting.is_connected(invalidate):
		light.tree_exiting.connect(invalidate)
	_lights_dirty = true


func set_graphics_quality(quality: String) -> void:
	match quality:
		"low":
			_particle_quality_ratio = 0.35
			_light_budget = 0
		"medium":
			_particle_quality_ratio = 0.65
			_light_budget = 3
		"high":
			_particle_quality_ratio = 1.0
			_light_budget = 6
	_clear_effect_lights()
	for id in _leased_lights.keys().slice(_light_budget):
		var light: Light3D = _leased_lights[id].get_ref()
		_leased_lights.erase(id)
		if is_instance_valid(light):
			light.hide()
			light.light_energy = 0.0


func request_light_slot(light: Light3D, base_energy: float) -> bool:
	if not is_instance_valid(light):
		return false
	var lid := light.get_instance_id()
	# Only rejected requests need a sweep. Visibility and tree transitions
	# invalidate the snapshot synchronously, including inside one frame.
	if (not _leased_lights.has(lid) and _leased_lights.size() >= _light_budget and _light_budget > 0
			and (not _watch_lights or _lights_dirty or _light_check_frame != Engine.get_process_frames())):
		_lights_dirty = false
		_light_check_frame = Engine.get_process_frames()
		var probe := Pressure.process_begin() if Pressure.profile_phase2 else -1
		# Prune stale/invisible leases first
		for k in _leased_lights.keys():
			var l_raw: Variant = (_leased_lights[k] as WeakRef).get_ref()
			if not is_instance_valid(l_raw) or not (l_raw is Light3D) or not (l_raw as Light3D).visible or not (l_raw as Light3D).is_inside_tree():
				_leased_lights.erase(k)
		if probe >= 0:
			Pressure.process_end(&"strike_lights", probe)
	var budget := _light_budget
	if _leased_lights.has(lid) or _leased_lights.size() < budget:
		if not _leased_lights.has(lid):
			_leased_lights[lid] = weakref(light)
			if _watch_lights:
				_watch_light(light, lid)
		light.visible = true
		light.light_energy = base_energy
		return true
	light.visible = false
	light.light_energy = 0.0
	return false


static func update_effect_light(light: Light3D, energy: float) -> void:
	if not is_instance_valid(light):
		return
	var system := SystemUtil.vfx_system
	if not light.has_meta(&"_vfx_scripted_light"):
		light.set_meta(&"_vfx_scripted_light", true)
	if not is_instance_valid(system):
		light.light_energy = energy
		light.visible = energy > 0.0
	elif energy <= 0.0:
		system.release_light_slot(light)
	elif light.is_inside_tree():
		system.request_light_slot(light, energy)


func release_light_slot(light: Light3D) -> void:
	if is_instance_valid(light):
		_leased_lights.erase(light.get_instance_id())
		light.light_energy = 0.0
		light.visible = false


func active_vfx_light_count() -> int:
	return _leased_lights.size()


func _cache_vfx_children(inst: Node3D) -> void:
	if not is_instance_valid(inst) or inst.has_meta(&"_vfx_cached"):
		return
	var gpu_parts: Array = []
	var cpu_parts: Array = []
	var lights: Array = []
	var ap: AnimationPlayer = null
	for ch in inst.find_children("*", "", true, false):
		if ch is GPUParticles3D:
			var gp := ch as GPUParticles3D
			gp.set_meta(&"_orig_amount_ratio", gp.amount_ratio)
			gp.amount_ratio = minf(gp.amount_ratio, _particle_quality_ratio)
			gpu_parts.append(gp)
		elif ch is CPUParticles3D:
			cpu_parts.append(ch)
		elif ch is Light3D and not (ch is DirectionalLight3D):
			var l := ch as Light3D
			lights.append({"light": l, "energy": l.light_energy})
		elif ap == null and ch is AnimationPlayer:
			ap = ch as AnimationPlayer
	inst.set_meta(&"_vfx_gpu_parts", gpu_parts)
	inst.set_meta(&"_vfx_cpu_parts", cpu_parts)
	inst.set_meta(&"_vfx_lights", lights)
	inst.set_meta(&"_vfx_ap", ap)
	inst.set_meta(&"_vfx_cached", true)


func _lease_vfx_lights(inst: Node3D) -> void:
	if not inst.has_meta(&"_vfx_lights"):
		return
	for item in inst.get_meta(&"_vfx_lights"):
		var l: Light3D = item["light"] as Light3D
		if is_instance_valid(l) and not l.has_meta(&"_vfx_scripted_light"):
			request_light_slot(l, float(item["energy"]))


func _release_vfx_lights(inst: Node3D) -> void:
	if not inst.has_meta(&"_vfx_lights"):
		return
	for item in inst.get_meta(&"_vfx_lights"):
		var l: Light3D = item["light"] as Light3D
		if is_instance_valid(l):
			release_light_slot(l)


func _is_burst_capped(key: String) -> bool:
	if key.ends_with("_destory") or key == "vfx_hit_sparks":
		return int(_active_vfx_counts.get(key, 0)) >= 16
	return false


func acquire_scene_vfx(scene: PackedScene, world_space := false) -> Node3D:
	if scene == null:
		return null
	var key := scene.resource_path if not scene.resource_path.is_empty() else "scene_%d" % scene.get_instance_id()
	return _acquire_vfx(scene, key, world_space)


func _acquire_vfx(scene: PackedScene, key: String, world_space: bool, use_burst_limit := true) -> Node3D:
	if world_space and (not is_inside_tree() or is_queued_for_deletion()):
		return null
	session_active = true
	if use_burst_limit and _is_burst_capped(key):
		return null
	var pool_list: Array = _pool.get(key, [])
	while not pool_list.is_empty():
		var raw_rec: Variant = instance_from_id(pool_list.pop_back())
		if is_instance_valid(raw_rec) and raw_rec is Node3D and not (raw_rec as Node3D).is_queued_for_deletion():
			var recycled := raw_rec as Node3D
			recycled.remove_meta(&"vfx_pooled")
			if recycled.get_parent() and (not world_space or recycled.get_parent() != self):
				recycled.get_parent().remove_child(recycled)
			recycled.set_meta(&"vfx_world_pool", world_space)
			if world_space and recycled.get_parent() == null:
				add_child(recycled)
				if not recycled.is_inside_tree():
					recycled.queue_free()
					return null
			_prepare_vfx_for_reuse(recycled)
			_active_vfx_counts[key] = int(_active_vfx_counts.get(key, 0)) + 1
			pressure_vfx_acquired.emit(recycled, key, true)
			return recycled
	var inst: Node3D = scene.instantiate() as Node3D
	if inst != null:
		inst.set_meta(&"vfx_key", key)
		inst.set_meta(&"vfx_world_pool", world_space)
		_cache_vfx_children(inst)
		_bump_vfx_generation(inst)
		if world_space:
			add_child(inst)
			if not inst.is_inside_tree():
				inst.queue_free()
				return null
		_lease_vfx_lights(inst)
		_active_vfx_counts[key] = int(_active_vfx_counts.get(key, 0)) + 1
		pressure_vfx_acquired.emit(inst, key, false)
	return inst


func create_vfx(vfx_name: String, vfx_type: Variant, world_space := false, use_burst_limit := true) -> Node3D:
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

	var scene: PackedScene = vfx_res_map.get(path)
	if scene == null:
		scene = vfx_res_map.get(path.to_lower())
	if scene == null and vfx_type != null:
		scene = vfx_res_map.get("vfx_%s" % vfx_name)
	return _acquire_vfx(scene, path, world_space, use_burst_limit) if scene != null else null


func _bump_vfx_generation(vfx_node: Node3D) -> int:
	var id := vfx_node.get_instance_id()
	var next_gen := int(_vfx_generations.get(id, 0)) + 1
	_vfx_generations[id] = next_gen
	return next_gen


func vfx_generation(vfx_node: Node3D) -> int:
	return int(_vfx_generations.get(vfx_node.get_instance_id(), -1))


func schedule_recycle(vfx_node: Node3D, delay: float) -> void:
	if not is_instance_valid(vfx_node):
		return
	var node_id: int = vfx_node.get_instance_id()
	var expected_gen: int = int(_vfx_generations.get(node_id, 0))
	var due := _recycle_clock + maxf(0.01, delay)
	_next_recycle = minf(_next_recycle, due)
	_recycle_due.append(due)
	_pending_recycles.append({
		"ref": weakref(vfx_node),
		"id": node_id,
		"gen": expected_gen,
		"sess": _session_generation,
	})

func recycle_vfx(vfx_node: Node3D) -> void:
	if not is_instance_valid(vfx_node) or vfx_node.is_queued_for_deletion():
		return
	if vfx_node.has_meta(&"vfx_pooled"):
		return
	if vfx_node.has_method(&"reset_for_pool"):
		vfx_node.call(&"reset_for_pool")
	_release_vfx_lights(vfx_node)
	if vfx_node.has_meta(&"vfx_key"):
		var dec_key: String = str(vfx_node.get_meta(&"vfx_key"))
		_active_vfx_counts[dec_key] = maxi(0, int(_active_vfx_counts.get(dec_key, 0)) - 1)
		pressure_vfx_recycled.emit(vfx_node, dec_key)
	if not session_active:
		vfx_node.queue_free()
		return
	if vfx_node.has_meta(&"vfx_key"):
		var key: String = vfx_node.get_meta(&"vfx_key")
		var pool_list: Array = _pool.get_or_add(key, [])
		if pool_list.size() < MAX_POOL_CAPACITY:
			vfx_node.set_meta(&"vfx_pooled", true)
			_bump_vfx_generation(vfx_node)
			vfx_node.process_mode = Node.PROCESS_MODE_DISABLED
			vfx_node.set_process(false)
			vfx_node.set_physics_process(false)
			vfx_node.visible = false
			if vfx_node.has_meta(&"_vfx_gpu_parts"):
				for p in vfx_node.get_meta(&"_vfx_gpu_parts"):
					if is_instance_valid(p):
						(p as GPUParticles3D).emitting = false
			if vfx_node.has_meta(&"_vfx_cpu_parts"):
				for p in vfx_node.get_meta(&"_vfx_cpu_parts"):
					if is_instance_valid(p):
						(p as CPUParticles3D).emitting = false
			if vfx_node.get_parent() and not bool(vfx_node.get_meta(&"vfx_world_pool", false)):
				vfx_node.get_parent().remove_child(vfx_node)
			pool_list.push_back(vfx_node.get_instance_id())
			return

	vfx_node.queue_free()

func _prepare_vfx_for_reuse(inst: Node3D) -> void:
	_bump_vfx_generation(inst)
	inst.process_mode = Node.PROCESS_MODE_INHERIT
	inst.visible = true
	inst.transform = Transform3D.IDENTITY
	inst.set_process(true)
	inst.set_physics_process(true)
	_lease_vfx_lights(inst)
	if inst.has_method(&"reset_effect"):
		inst.call(&"reset_effect")
	if "transparency" in inst:
		inst.transparency = 0.0
	if inst.has_meta(&"_vfx_gpu_parts"):
		var q_ratio := _particle_quality_ratio
		for p in inst.get_meta(&"_vfx_gpu_parts"):
			if is_instance_valid(p):
				var gp := p as GPUParticles3D
				var orig_r: float = float(gp.get_meta(&"_orig_amount_ratio")) if gp.has_meta(&"_orig_amount_ratio") else 1.0
				gp.amount_ratio = minf(orig_r, q_ratio)
				if gp.has_meta(&"_streamed_strike"):
					gp.remove_meta(&"_streamed_strike")
					gp.visible = true
					continue # Explicitly restarted by play() or the bolt impact.
				gp.restart()
				gp.emitting = true
	if inst.has_meta(&"_vfx_cpu_parts"):
		for p in inst.get_meta(&"_vfx_cpu_parts"):
			if is_instance_valid(p):
				(p as CPUParticles3D).restart()
				(p as CPUParticles3D).emitting = true
	var ap: Variant = inst.get_meta(&"_vfx_ap") if inst.has_meta(&"_vfx_ap") else null
	if is_instance_valid(ap):
		var anim_p := ap as AnimationPlayer
		if anim_p.has_animation(Constants.ANIM_RUN):
			anim_p.play(Constants.ANIM_RUN)
		elif anim_p.has_animation("burning"):
			anim_p.play("burning")

func reset_session() -> void:
	session_active = false
	_staggered_cues.clear()
	_strike_batches.clear()
	_particle_pages.clear()
	_strike_meshes.clear()
	_scorch_pages.clear()
	_bursts.clear()
	streamed_bursts = 0
	streamed_particles = 0
	native_particles = 0
	stream_pages = 0
	_strike_read = null
	_strike_write = null
	_strike_offset = 0
	_cue_enqueued_frames.clear()
	_cue_read_index = 0
	_cue_write_index = 0
	_session_generation += 1
	_vfx_generations.clear()
	_pending_recycles.clear()
	_recycle_due.clear()
	_next_recycle = INF
	_clear_effect_lights()
	_free_lights.clear()
	_leased_lights.clear()
	_lights_dirty = true
	_active_vfx_counts.clear()
	_scorch_slots.clear()
	_scorch_cursor = 0
	_scorch_active_count = 0
	_scorch_mm = null
	for pool_list in _pool.values():
		for id in pool_list:
			var raw_n: Variant = instance_from_id(id)
			if is_instance_valid(raw_n) and raw_n is Node and not (raw_n as Node).is_queued_for_deletion():
				(raw_n as Node).queue_free()
	_pool.clear()
	for effect in get_children():
		effect.queue_free()

func _exit_tree() -> void:
	reset_session()
