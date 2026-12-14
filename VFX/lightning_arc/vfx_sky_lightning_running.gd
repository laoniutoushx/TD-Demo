extends Node3D

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

@onready var bolt_mesh: MeshInstance3D = $BoltMesh
@onready var ground_scorch: MeshInstance3D = $GroundScorch
@onready var impact_sparks: GPUParticles3D = $ImpactSparks
@onready var impact_smoke: GPUParticles3D = $ImpactSmoke

const LEADER_DURATION: float = 0.14
const ULTIMATE_MESH_VARIANT_COUNT := 6

static var _ultimate_shape := Vector3.ZERO
static var _ultimate_variants: Array[ArrayMesh] = []
static var _ultimate_variant_cursor := 0

var _sky_height: float = 30.0
var _bolt_width: float = 0.48
var _jitter: float = 0.48
var _is_ultimate: bool = false
var _use_custom_start: bool = false
var _local_start: Vector3 = Vector3(0.0, 30.0, 0.0)
var _elapsed: float = 0.0
var _total_duration: float = 1.40
static var _sleep_cold := CombatRuntime.has(&"sleep-cold-bolts")
var _cooled := false
var _playing: bool = false
var _attached: bool = false
var _geometry_rng := RandomNumberGenerator.new()


func configure(sky_height: float, bolt_width: float, jitter: float, is_ultimate: bool) -> void:
	_sky_height = maxf(8.0, sky_height)
	_bolt_width = maxf(0.18, bolt_width)
	_jitter = maxf(0.12, jitter)
	_is_ultimate = is_ultimate
	_use_custom_start = false


func configure_endpoints(start_world: Vector3, end_world: Vector3, bolt_width: float = 0.36, jitter: float = 0.38) -> void:
	global_position = end_world
	_local_start = start_world - end_world
	_sky_height = maxf(4.0, _local_start.length())
	_bolt_width = maxf(0.16, bolt_width)
	_jitter = maxf(0.10, jitter)
	_is_ultimate = false
	_use_custom_start = true


func get_total_duration() -> float:
	return _total_duration


const MeshPage = preload("res://System/vfx_system/domain/strike_mesh_page.gd")
var _channel: MeshPage.Slot
var _scorch: MeshPage.Slot
var _batched := false


func reset_for_pool() -> void:
	if _channel != null:
		_channel.release()
		_channel = null
	if _scorch != null:
		_scorch.release()
		_scorch = null
	_batched = false
	_playing = false


func _exit_tree() -> void:
	reset_for_pool()


func play() -> void:
	reset_for_pool()
	set_process(true)
	_elapsed = 0.0
	_playing = true
	_cooled = false
	_attached = false
	_rebuild_bolt_mesh()

	# Stage 1: Stepped Leader begins descending from sky (circuit NOT attached yet)
	if is_instance_valid(bolt_mesh):
		if _is_ultimate:
			bolt_mesh.set_instance_shader_parameter(&"core_color", Color(5.2, 6.4, 9.8, 1.0))
			bolt_mesh.set_instance_shader_parameter(&"glow_color", Color(0.38, 1.05, 4.2, 1.0))
		else:
			bolt_mesh.set_instance_shader_parameter(&"core_color", Color(4.2, 5.8, 9.2, 1.0))
			bolt_mesh.set_instance_shader_parameter(&"glow_color", Color(0.24, 0.82, 3.4, 1.0))
		bolt_mesh.set_instance_shader_parameter(&"head_progress", 0.02)
		bolt_mesh.set_instance_shader_parameter(&"channel_thickness", 0.42)
		bolt_mesh.set_instance_shader_parameter(&"intensity", 0.95)

	if is_instance_valid(bolt_mesh):
		var system := SystemUtil.vfx_system
		_batched = _is_ultimate and is_instance_valid(system) and system.mesh_strikes and system.session_active
		if _batched:
			_channel = system.register_strike_mesh(bolt_mesh, true, Color(0.02, 0.42, 0.95))
		bolt_mesh.visible = not _batched
	if is_instance_valid(ground_scorch):
		var scorch_scale := 6.8 if _is_ultimate else 4.4
		ground_scorch.scale = Vector3(scorch_scale, 1.0, scorch_scale)
		ground_scorch.visible = false
	if is_instance_valid(ground_scorch):
		ground_scorch.set_instance_shader_parameter(&"progress", 0.0)

	_flash(1.2)

	for p in [impact_sparks, impact_smoke]:
		if is_instance_valid(p):
			p.emitting = false


func _trigger_attachment() -> void:
	_attached = true
	if is_instance_valid(ground_scorch):
		if _batched:
			_scorch = SystemUtil.vfx_system.register_strike_mesh(ground_scorch, false, Color.BLACK)
			if SystemUtil.vfx_system.timed_scorch:
				_scorch.page.start_scorch(_scorch, _elapsed - LEADER_DURATION)
		else:
			ground_scorch.visible = true
	for p in [impact_sparks, impact_smoke]:
		if is_instance_valid(p):
			if _is_ultimate and is_instance_valid(SystemUtil.vfx_system) and SystemUtil.vfx_system.stream_strike_burst(p):
				continue
			p.visible = true
			p.restart()
			p.emitting = true


const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")


func _process(delta: float) -> void:
	if Pressure.profile_phase2:
		var started := Pressure.process_begin()
		_step_effect(delta)
		Pressure.process_end(&"bolt", started)
	else:
		_step_effect(delta)


func _step_effect(delta: float) -> void:
	if not _playing:
		return
	_elapsed += delta

	# Stage 1 (0.00 -> LEADER_DURATION): Stepped Leader descends from sky to target
	if _elapsed < LEADER_DURATION:
		var lead_t := clampf(_elapsed / LEADER_DURATION, 0.0, 1.0)
		# Slight acceleration as the leader approaches ground potential
		var head_p := pow(lead_t, 0.85)
		if _batched:
			_channel.update(Color(head_p, lerpf(0.35, 0.55, lead_t), 0.85 + 0.35 * sin(_elapsed * 110.0)))
		elif is_instance_valid(bolt_mesh):
			bolt_mesh.set_instance_shader_parameter(&"head_progress", head_p)
			bolt_mesh.set_instance_shader_parameter(&"channel_thickness", lerpf(0.35, 0.55, lead_t))
			bolt_mesh.set_instance_shader_parameter(&"intensity", 0.85 + 0.35 * sin(_elapsed * 110.0))
		_flash(lerpf(0.8, 3.2, lead_t))
		return

	# Stage 2 -> 4: Circuit attached! Instant blinding Return Stroke -> Restrike -> Cooling
	if not _attached:
		_trigger_attachment()

	var post_t := _elapsed - LEADER_DURATION
	if not _cooled:
		_step_channel(post_t)
		_cooled = _sleep_cold and post_t >= 0.48

	# Ground shockwave & cooling Lichtenberg scorch starts strictly AFTER attachment
	var scorch_t := clampf(post_t / 1.15, 0.0, 1.0)
	if _batched:
		if _scorch != null:
			if scorch_t >= 1.0:
				_scorch.release()
				_scorch = null
			elif _scorch.until < INF:
				if _cooled and has_meta(&"vfx_world_pool"):
					set_process(false)
			else:
				_scorch.update(Color(scorch_t, 0.0, 0.0))
	elif is_instance_valid(ground_scorch):
		ground_scorch.set_instance_shader_parameter(&"progress", scorch_t)
		if scorch_t >= 1.0:
			ground_scorch.visible = false

	if _elapsed >= _total_duration:
		_playing = false


func _step_channel(post_t: float) -> void:
	var bolt_intensity := 0.0
	var thickness := 1.0
	if post_t < 0.07:
		# Instant blinding return stroke on circuit attachment
		bolt_intensity = 3.2
		thickness = 1.38
	elif post_t < 0.11:
		# Brief natural dark gap before secondary dart leader
		bolt_intensity = 0.55
		thickness = 0.72
	elif post_t < 0.17:
		# Crisp secondary restrike flicker along the ionized channel
		bolt_intensity = 2.25
		thickness = 1.08
	elif post_t < 0.48:
		# Superheated plasma channel thins and cools
		var decay := (post_t - 0.17) / 0.31
		bolt_intensity = pow(maxf(0.0, 1.0 - decay), 2.2) * 1.15
		thickness = lerpf(0.95, 0.25, decay)
	else:
		bolt_intensity = 0.0

	if _batched:
		if _channel != null:
			if bolt_intensity <= 0.01:
				_channel.release()
				_channel = null
			else:
				_channel.update(Color(1.05, thickness, bolt_intensity))
	elif is_instance_valid(bolt_mesh):
		bolt_mesh.set_instance_shader_parameter(&"head_progress", 1.05)
		bolt_mesh.set_instance_shader_parameter(&"channel_thickness", thickness)
		bolt_mesh.set_instance_shader_parameter(&"intensity", bolt_intensity)
	if not _batched and is_instance_valid(bolt_mesh):
		bolt_mesh.visible = bolt_intensity > 0.01

	var peak := 19.0 if _is_ultimate else 13.5
	_flash(peak * clampf(bolt_intensity / 2.8, 0.0, 1.15))



func _rebuild_bolt_mesh() -> void:
	if not is_instance_valid(bolt_mesh):
		return
	if not _is_ultimate or _use_custom_start:
		bolt_mesh.mesh = _build_bolt_mesh()
		return

	var shape := Vector3(_sky_height, _bolt_width, _jitter)
	if _ultimate_shape != shape:
		_ultimate_shape = shape
		_ultimate_variants.clear()
		_ultimate_variant_cursor = 0
	if _ultimate_variants.size() < ULTIMATE_MESH_VARIANT_COUNT:
		_ultimate_variants.append(_build_bolt_mesh())
	bolt_mesh.mesh = _ultimate_variants[_ultimate_variant_cursor]
	_ultimate_variant_cursor = (_ultimate_variant_cursor + 1) % ULTIMATE_MESH_VARIANT_COUNT


func _build_bolt_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)

	# 1. Main stepped-leader bolt from sky/cloud (UV.y = 0) to ground target (UV.y = 1)
	var segs := 20 if _use_custom_start else 24
	var start_pt := _local_start if _use_custom_start else Vector3(0.0, _sky_height, 0.0)
	var main_pts: Array[Vector3] = []
	for i in range(segs + 1):
		var t := float(i) / float(segs)
		var base_p := start_pt.lerp(Vector3.ZERO, t)
		var taper := sin(t * PI)
		base_p.x += _geometry_rng.randf_range(-_jitter, _jitter) * 2.0 * taper
		base_p.z += _geometry_rng.randf_range(-_jitter, _jitter) * 2.0 * taper
		main_pts.append(base_p)
	var next_vertex := _add_crossed_ribbon(st, main_pts, _bolt_width, 0.0, 1.0, 0)

	# 2. Secondary jagged branching forks whose UV.y matches their parent's descent depth
	var fork_count := 4 if _is_ultimate else 3
	for f in range(fork_count):
		var start_idx := _geometry_rng.randi_range(4, segs - 7)
		var start_v := float(start_idx) / float(segs)
		var origin := main_pts[start_idx]
		var fork_dir := Vector3(_geometry_rng.randf_range(-1.0, 1.0), -_geometry_rng.randf_range(0.85, 1.5), _geometry_rng.randf_range(-1.0, 1.0)).normalized()
		var fork_len := _geometry_rng.randf_range(5.0, 10.0)
		var f_segs := 7
		var fork_pts: Array[Vector3] = [origin]
		for k in range(1, f_segs + 1):
			var ft := float(k) / float(f_segs)
			var base_p := origin + fork_dir * (fork_len * ft)
			base_p.x += _geometry_rng.randf_range(-_jitter, _jitter) * 1.35
			base_p.z += _geometry_rng.randf_range(-_jitter, _jitter) * 1.35
			base_p.y = maxf(0.2, base_p.y)
			fork_pts.append(base_p)
		var end_v := clampf(start_v + (fork_len / _sky_height) * 0.9, start_v + 0.08, 0.96)
		next_vertex = _add_crossed_ribbon(st, fork_pts, _bolt_width * 0.42, start_v, end_v, next_vertex)

	return st.commit()


func _add_crossed_ribbon(st: SurfaceTool, pts: Array[Vector3], base_width: float, v_start: float, v_end: float, next_vertex: int) -> int:
	if pts.size() < 2:
		return next_vertex
	var axes := [Vector3(1.0, 0.0, 0.0), Vector3(0.0, 0.0, 1.0)]
	for axis in axes:
		for i in range(pts.size() - 1):
			var p0 := pts[i]
			var p1 := pts[i + 1]
			var t0 := float(i) / float(pts.size() - 1)
			var t1 := float(i + 1) / float(pts.size() - 1)
			var v0 := lerpf(v_start, v_end, t0)
			var v1 := lerpf(v_start, v_end, t1)
			var w0 := base_width * lerpf(1.12, 0.68, t0)
			var w1 := base_width * lerpf(1.12, 0.68, t1)
			var seg_dir := (p1 - p0).normalized()
			var side := seg_dir.cross(axis)
			if side.length_squared() < 0.001:
				side = Vector3(1.0, 0.0, 0.0)
			else:
				side = side.normalized()

			var a := p0 - side * w0
			var b := p0 + side * w0
			var c := p1 + side * w1
			var d := p1 - side * w1

			st.set_uv(Vector2(0.0, v0))
			st.add_vertex(a)
			st.set_uv(Vector2(1.0, v0))
			st.add_vertex(b)
			st.set_uv(Vector2(1.0, v1))
			st.add_vertex(c)

			st.set_uv(Vector2(0.0, v1))
			st.add_vertex(d)
			st.add_index(next_vertex)
			st.add_index(next_vertex + 1)
			st.add_index(next_vertex + 2)
			st.add_index(next_vertex)
			st.add_index(next_vertex + 2)
			st.add_index(next_vertex + 3)
			next_vertex += 4
	return next_vertex


func _flash(energy: float) -> void:
	VFXSystem.effect_light(self, Vector3.UP * 2.4, Color(0.55, 0.85, 1.0),
		20.0 if _is_ultimate else 15.0, energy if energy >= 0.05 else 0.0, 2, 1.25)
