extends Node3D

const TAIL_SHADER := preload("res://VFX/moon_starfall/vfx_moon_meteor_tail.gdshader")
const HIT_FLASH_SHADER := preload("res://VFX/moon_starfall/vfx_moon_hit_flash.gdshader")

static var _shared_comet_mesh: ArrayMesh = null

@onready var lock_star: MeshInstance3D = $LockStarFlare
@onready var sky_star: MeshInstance3D = $SkyStarFlare
@onready var meteor_body: MeshInstance3D = $MeteorBodyMesh
@onready var impact_flash: MeshInstance3D = $ImpactFlashFlare
@onready var impact_ring: MeshInstance3D = $ImpactRingMesh
@onready var trail_particles: GPUParticles3D = $TrailParticles
@onready var shard_particles: GPUParticles3D = $ShardBurstParticles
@onready var impact_light: OmniLight3D = $ImpactLight

var _target_ref: WeakRef = null
var _impact_world: Vector3 = Vector3.ZERO
var _sky_offset: Vector3 = Vector3(-4.2, 16.5, -2.0)
var _target_height: float = 1.65

var _lock_mat: ShaderMaterial = null
var _sky_mat: ShaderMaterial = null
var _tail_mat: ShaderMaterial = null
var _flash_mat: ShaderMaterial = null
var _ring_mat: ShaderMaterial = null
var _hit_flash_mat: ShaderMaterial = null
var _saved_overlays: Array[Dictionary] = []
var _shards_fired: bool = false
var _hit_flash_bound: bool = false


static func _get_comet_mesh() -> ArrayMesh:
	if _shared_comet_mesh != null:
		return _shared_comet_mesh
	# 3-plane star-crossed volumetric ribbon along local +Y (0 = meteor head -> 7.2 = tail tip)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var half_w := 0.82
	var length := 7.6
	for k in range(3):
		var ang := (float(k) / 3.0) * PI
		var right := Vector3(cos(ang) * half_w, 0.0, sin(ang) * half_w)
		var a := -right
		var b := right
		var c := right + Vector3(0.0, length, 0.0)
		var d := -right + Vector3(0.0, length, 0.0)
		st.set_uv(Vector2(0.0, 0.0)); st.add_vertex(a)
		st.set_uv(Vector2(1.0, 0.0)); st.add_vertex(b)
		st.set_uv(Vector2(1.0, 1.0)); st.add_vertex(c)
		st.set_uv(Vector2(0.0, 0.0)); st.add_vertex(a)
		st.set_uv(Vector2(1.0, 1.0)); st.add_vertex(c)
		st.set_uv(Vector2(0.0, 1.0)); st.add_vertex(d)
	_shared_comet_mesh = st.commit()
	return _shared_comet_mesh


func _ready() -> void:
	_init_mats()


func _init_mats() -> void:
	if is_instance_valid(lock_star) and _lock_mat == null:
		var m: Material = lock_star.get_active_material(0)
		if m is ShaderMaterial:
			_lock_mat = m.duplicate() as ShaderMaterial
			lock_star.set_surface_override_material(0, _lock_mat)
	if is_instance_valid(sky_star) and _sky_mat == null:
		var m: Material = sky_star.get_active_material(0)
		if m is ShaderMaterial:
			_sky_mat = m.duplicate() as ShaderMaterial
			sky_star.set_surface_override_material(0, _sky_mat)
	if is_instance_valid(meteor_body) and _tail_mat == null:
		_tail_mat = ShaderMaterial.new()
		_tail_mat.shader = TAIL_SHADER
		meteor_body.mesh = _get_comet_mesh()
		meteor_body.material_override = _tail_mat
	if is_instance_valid(impact_flash) and _flash_mat == null:
		var m: Material = impact_flash.get_active_material(0)
		if m is ShaderMaterial:
			_flash_mat = m.duplicate() as ShaderMaterial
			impact_flash.set_surface_override_material(0, _flash_mat)
	if is_instance_valid(impact_ring) and _ring_mat == null:
		var m: Material = impact_ring.get_active_material(0)
		if m is ShaderMaterial:
			_ring_mat = m.duplicate() as ShaderMaterial
			impact_ring.set_surface_override_material(0, _ring_mat)
	if _hit_flash_mat == null:
		_hit_flash_mat = ShaderMaterial.new()
		_hit_flash_mat.shader = HIT_FLASH_SHADER
		_hit_flash_mat.set_shader_parameter(&"intensity", 0.0)


func _is_unit_body_mesh(target: Node3D, mi: MeshInstance3D) -> bool:
	if not is_instance_valid(mi) or mi.mesh == null:
		return false
	if mi.is_ancestor_of(self) or is_ancestor_of(mi):
		return false
	if mi.mesh is QuadMesh or mi.mesh is PlaneMesh:
		return false
	if mi.is_in_group("range_indicator") or mi.is_in_group("vfx"):
		return false
	var cur: Node = mi
	while is_instance_valid(cur) and cur != target:
		var scr: Variant = cur.get_script()
		if scr is Script:
			var spath: String = (scr as Script).resource_path
			if spath.begins_with("res://VFX/") or spath.begins_with("res://Components/") or spath.begins_with("res://generic-scenes-and-nodes/"):
				return false
		var lower := cur.name.to_lower()
		for bad_kw in [
			"rangeindicator", "projectionvolume", "fadedcircle", "foundationbase",
			"skirtmesh", "debugdraw", "hud", "healthbar", "indicator", "selection",
			"aura", "berserk", "electro", "shock", "stun", "vfx", "firepos",
		]:
			if lower.contains(bad_kw):
				return false
		cur = cur.get_parent()
	var aabb := mi.get_aabb()
	var gs := mi.global_basis.get_scale()
	var sx := absf(aabb.size.x * gs.x)
	var sy := absf(aabb.size.y * gs.y)
	var sz := absf(aabb.size.z * gs.z)
	if maxf(sx, maxf(sy, sz)) > 12.0:
		return false
	if sy < 0.05 and maxf(sx, sz) > 2.0:
		return false
	return true


func _bind_hit_flash() -> void:
	if _hit_flash_bound:
		return
	_hit_flash_bound = true
	var target: Node3D = _target_ref.get_ref() as Node3D if _target_ref != null else null
	if not is_instance_valid(target):
		return
	for node in target.find_children("*", "MeshInstance3D", true, false):
		if not (node is MeshInstance3D):
			continue
		var mi := node as MeshInstance3D
		if not _is_unit_body_mesh(target, mi):
			continue
		_saved_overlays.append({"mesh": weakref(mi), "prev": mi.material_overlay})
		mi.material_overlay = _hit_flash_mat


func _restore_hit_flash() -> void:
	for item in _saved_overlays:
		var ref: WeakRef = item.get("mesh")
		var mi: MeshInstance3D = ref.get_ref() as MeshInstance3D if ref != null else null
		if is_instance_valid(mi) and mi.material_overlay == _hit_flash_mat:
			mi.material_overlay = item.get("prev")
	_saved_overlays.clear()
	_hit_flash_bound = false


func _estimate_target_top_y(target_unit: Node3D) -> float:
	var best_y := 1.8
	if is_instance_valid(target_unit):
		if "_height" in target_unit:
			best_y = maxf(best_y, float(target_unit.get(&"_height")))
		var base_y := target_unit.global_position.y if target_unit.is_inside_tree() else 0.0
		for node in target_unit.find_children("*", "MeshInstance3D", true, false):
			if node is MeshInstance3D and _is_unit_body_mesh(target_unit, node as MeshInstance3D):
				var mi := node as MeshInstance3D
				var aabb := mi.get_aabb()
				var top_local := aabb.position.y + aabb.size.y
				if mi.is_inside_tree():
					var top_world := (mi.global_transform * Vector3(0.0, top_local, 0.0)).y
					best_y = maxf(best_y, top_world - base_y)
				else:
					best_y = maxf(best_y, top_local)
	return clampf(best_y, 1.5, 4.5)


func configure(target_unit: Node3D, fallback_world: Vector3, sky_offset: Vector3 = Vector3(-4.2, 16.5, -2.0)) -> void:
	_init_mats()
	_restore_hit_flash()
	_shards_fired = false
	_sky_offset = sky_offset
	if is_instance_valid(target_unit):
		_target_ref = weakref(target_unit)
		_impact_world = target_unit.global_position
		_target_height = _estimate_target_top_y(target_unit)
	else:
		_target_ref = null
		_impact_world = fallback_world
		_target_height = 1.85
	if is_inside_tree():
		global_position = _impact_world
	set_strike_time(0.0)


func set_strike_time(t: float) -> void:
	_init_mats()
	# Gently home onto moving target until impact (t = 0.80s)
	if t <= 0.82 and _target_ref != null:
		var tgt: Node3D = _target_ref.get_ref() as Node3D
		if is_instance_valid(tgt) and tgt.is_inside_tree():
			_impact_world = tgt.global_position
			if is_inside_tree():
				global_position = _impact_world

	var head_target := Vector3(0.0, _target_height * 0.65, 0.0)
	var start_local := _sky_offset
	var tail_dir := (start_local - head_target).normalized()
	var up_ref := Vector3.FORWARD if absf(tail_dir.dot(Vector3.FORWARD)) < 0.95 else Vector3.RIGHT
	var x_axis := up_ref.cross(tail_dir).normalized()
	var z_axis := x_axis.cross(tail_dir).normalized()
	var comet_basis := Basis(x_axis, tail_dir, z_axis)

	# 1. Target Lock Starlight Gather (t = 0.0s -> 0.80s, hovering crisply above enemy's head!)
	if is_instance_valid(lock_star):
		var show_lock := t >= 0.0 and t < 0.80
		lock_star.visible = show_lock
		if show_lock:
			lock_star.position = Vector3(0.0, _target_height + 0.85, 0.0)
			var lock_env := clampf((t + 0.08) / 0.16, 0.0, 1.0) * (1.0 - smoothstep(0.62, 0.80, t))
			var pulse := 0.88 + 0.14 * sin(t * 14.0)
			var sc := lerpf(1.85, 2.85, clampf(t / 0.35, 0.0, 1.0)) * pulse
			lock_star.scale = Vector3.ONE * sc
			if _lock_mat != null:
				_lock_mat.set_shader_parameter(&"mode", 0.0)
				_lock_mat.set_shader_parameter(&"intensity", lock_env * 1.25)
				_lock_mat.set_shader_parameter(&"clock", t)

	# 2. Sky Star Formation (t = 0.14s -> 0.38s) & Blazing Meteor Descent (t = 0.36s -> 0.86s)
	var descent_start := 0.36
	var impact_t := 0.80
	if t < 0.14:
		if is_instance_valid(sky_star): sky_star.visible = false
		if is_instance_valid(meteor_body): meteor_body.visible = false
		if is_instance_valid(trail_particles): trail_particles.emitting = false
	elif t < descent_start:
		# t = 0.2s: Star ignites in upper sky
		var g := clampf((t - 0.14) / (descent_start - 0.14), 0.0, 1.0)
		if is_instance_valid(sky_star):
			sky_star.visible = true
			sky_star.position = start_local
			sky_star.scale = Vector3.ONE * lerpf(0.75, 2.65, g)
			if _sky_mat != null:
				_sky_mat.set_shader_parameter(&"mode", 0.0)
				_sky_mat.set_shader_parameter(&"intensity", lerpf(0.45, 1.35, g))
				_sky_mat.set_shader_parameter(&"clock", t)
		if is_instance_valid(meteor_body):
			meteor_body.visible = false
		if is_instance_valid(trail_particles):
			trail_particles.emitting = false
	elif t <= impact_t + 0.14:
		# t = 0.4s -> 0.8s: Steep homing meteor descent with stretching blue-violet fiery tail!
		var dt := clampf((t - descent_start) / (impact_t - descent_start), 0.0, 1.0)
		# Accelerate smoothly under gravity into the target
		var eased := pow(dt, 1.55)
		var cur_pos := start_local.lerp(head_target, eased)
		var post_fade := 1.0 if t <= impact_t else clampf(1.0 - (t - impact_t) / 0.14, 0.0, 1.0)

		if is_instance_valid(sky_star):
			sky_star.visible = t <= impact_t + 0.04
			sky_star.position = cur_pos
			sky_star.scale = Vector3.ONE * lerpf(2.35, 3.15, dt)
			if _sky_mat != null:
				_sky_mat.set_shader_parameter(&"mode", 0.0)
				_sky_mat.set_shader_parameter(&"intensity", lerpf(1.25, 1.55, dt) * post_fade)
				_sky_mat.set_shader_parameter(&"clock", t)

		if is_instance_valid(meteor_body):
			meteor_body.visible = true
			meteor_body.position = cur_pos
			meteor_body.basis = comet_basis
			var tail_len_scale := lerpf(0.28, 1.42, clampf(dt * 1.15, 0.0, 1.0))
			meteor_body.scale = Vector3(lerpf(0.85, 1.18, dt), tail_len_scale, lerpf(0.85, 1.18, dt))
		if _tail_mat != null:
			_tail_mat.set_shader_parameter(&"tail_progress", clampf(lerpf(0.32, 1.0, dt * 1.35), 0.05, 1.0))
			_tail_mat.set_shader_parameter(&"intensity", lerpf(0.95, 1.35, dt) * post_fade)

		if is_instance_valid(trail_particles):
			trail_particles.position = cur_pos + tail_dir * 1.2
			trail_particles.emitting = t <= impact_t
	else:
		if is_instance_valid(sky_star): sky_star.visible = false
		if is_instance_valid(meteor_body): meteor_body.visible = false
		if is_instance_valid(trail_particles): trail_particles.emitting = false

	# 3. Impact 5-Layer Composite (t = 0.78s -> 1.22s): Starburst Flash + Expanding Moonlight Ring + Shards + Hit Flash
	var imp_start := 0.78
	var imp_end := 1.24
	if t >= imp_start and t <= imp_end:
		var it := clampf((t - imp_start) / (imp_end - imp_start), 0.0, 1.0)

		# 3a. Impact Starburst Flash (peaks sharply at t = 0.80s, fades by 1.10s)
		if is_instance_valid(impact_flash):
			var flash_env := clampf(it / 0.08, 0.0, 1.0) * pow(maxf(0.0, 1.0 - smoothstep(0.08, 0.80, it)), 1.45)
			impact_flash.visible = flash_env > 0.01
			impact_flash.position = Vector3(0.0, _target_height * 0.72, 0.0)
			impact_flash.scale = Vector3.ONE * lerpf(4.4, 6.4, clampf(it * 2.2, 0.0, 1.0))
			if _flash_mat != null:
				_flash_mat.set_shader_parameter(&"mode", 1.0)
				_flash_mat.set_shader_parameter(&"intensity", flash_env * 1.25)
				_flash_mat.set_shader_parameter(&"clock", t)

		# 3b. Expanding Moonlight Ground Halo Ring (环形光晕)
		if is_instance_valid(impact_ring):
			impact_ring.visible = true
			impact_ring.position = Vector3(0.0, 0.18, 0.0)
			impact_ring.scale = Vector3(6.4, 1.0, 6.4)
		if _ring_mat != null:
			_ring_mat.set_shader_parameter(&"progress", it)
			_ring_mat.set_shader_parameter(&"opacity", clampf(1.0 - smoothstep(0.45, 1.0, it), 0.0, 1.0) * 0.96)

		# 3c. Stardust / Star Shards Scatter (碎屑粒子)
		if not _shards_fired and t >= impact_t - 0.01:
			_shards_fired = true
			if is_instance_valid(shard_particles):
				shard_particles.position = Vector3(0.0, _target_height * 0.55, 0.0)
				shard_particles.restart()
				shard_particles.emitting = true

		# 3d. Crisp Silver-White Target Hit Flash (0.16s: t = 0.79s -> 0.96s, readable 3D rim without washout!)
		if t >= 0.79 and t <= 0.96:
			_bind_hit_flash()
			var hf := pow(maxf(0.0, 1.0 - (t - 0.79) / 0.17), 1.45)
			if _hit_flash_mat != null:
				_hit_flash_mat.set_shader_parameter(&"intensity", hf * 0.58)
		else:
			_restore_hit_flash()

		if is_instance_valid(impact_light):
			impact_light.position = Vector3(0.0, _target_height + 0.8, 0.0)
			VFXSystem.update_effect_light(impact_light, 6.2 * pow(maxf(0.0, 1.0 - it), 1.7))
	else:
		if is_instance_valid(impact_flash): impact_flash.visible = false
		if is_instance_valid(impact_ring): impact_ring.visible = false
		_restore_hit_flash()
		if is_instance_valid(impact_light):
			if t >= 0.0 and t < imp_start:
				impact_light.position = Vector3(0.0, _target_height + 0.8, 0.0)
				VFXSystem.update_effect_light(impact_light, lerpf(1.2, 2.6, clampf(t / imp_start, 0.0, 1.0)))
			else:
				VFXSystem.update_effect_light(impact_light, 0.0)


func seek_preview(t: float) -> void:
	_shards_fired = false
	set_strike_time(t)


func reset_effect() -> void:
	_init_mats()
	_restore_hit_flash()
	_shards_fired = false
	for p: GPUParticles3D in [trail_particles, shard_particles]:
		if is_instance_valid(p):
			p.emitting = false
	set_strike_time(0.0)


func stop_and_fade() -> void:
	_restore_hit_flash()
	for p: GPUParticles3D in [trail_particles, shard_particles]:
		if is_instance_valid(p):
			p.emitting = false
	for m: MeshInstance3D in [lock_star, sky_star, meteor_body, impact_flash, impact_ring]:
		if is_instance_valid(m):
			m.visible = false
	if is_instance_valid(impact_light):
		VFXSystem.update_effect_light(impact_light, 0.0)


func _exit_tree() -> void:
	_restore_hit_flash()
