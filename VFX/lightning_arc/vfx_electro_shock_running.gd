extends Node3D

const OVERLAY_SHADER: Shader = preload("res://VFX/lightning_arc/vfx_electro_shock_overlay.gdshader")

@onready var shock_sparks: GPUParticles3D = $ShockSparks
@onready var ozone_mist: GPUParticles3D = $OzoneMist
@onready var shock_light: OmniLight3D = $ShockLight

var _target_ref: WeakRef = null
var _duration: float = 0.4
var _elapsed: float = 0.0
var _active: bool = false
var _overlay_mat: ShaderMaterial = null
var _saved_overlays: Array[Dictionary] = [] # [{mesh: WeakRef, prev: Material}]
var _anim_player_ref: WeakRef = null
var _saved_anim_speed: float = 1.0
var _shake_node_ref: WeakRef = null
var _saved_shake_pos: Vector3 = Vector3.ZERO


func _ready() -> void:
	_overlay_mat = ShaderMaterial.new()
	_overlay_mat.shader = OVERLAY_SHADER
	_overlay_mat.set_shader_parameter(&"intensity", 0.0)


func apply_to_unit(target: Node3D, duration: float = 0.4) -> void:
	if not is_instance_valid(target):
		return
	_duration = maxf(0.15, duration)
	_elapsed = 0.0
	_active = true

	var already_bound: bool = _target_ref != null and _target_ref.get_ref() == target
	if not already_bound:
		_restore_target()
		_target_ref = weakref(target)
		_bind_target_effects(target)

	var h: float = 1.6
	if "_height" in target:
		h = maxf(0.8, float(target.get(&"_height")))
	position = Vector3(0.0, h * 0.5, 0.0)
	if is_instance_valid(shock_sparks) and shock_sparks.process_material is ParticleProcessMaterial:
		var mat := shock_sparks.process_material as ParticleProcessMaterial
		mat.emission_box_extents = Vector3(0.55, h * 0.45, 0.55)
		shock_sparks.restart()
		shock_sparks.emitting = true
	if is_instance_valid(ozone_mist):
		ozone_mist.restart()
		ozone_mist.emitting = true
	if is_instance_valid(shock_light):
		if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.vfx_system):
			SystemUtil.vfx_system.request_light_slot(shock_light, 2.4)
		else:
			shock_light.visible = true
			shock_light.light_energy = 2.4
	if _overlay_mat != null:
		_overlay_mat.set_shader_parameter(&"intensity", 0.95)
		_overlay_mat.set_shader_parameter(&"skeleton_flash", 1.0)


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


func _bind_target_effects(target: Node3D) -> void:
	_saved_overlays.clear()
	if _overlay_mat == null:
		_overlay_mat = ShaderMaterial.new()
		_overlay_mat.shader = OVERLAY_SHADER

	var body_meshes: Array = target.call(&"get_body_meshes") if target.has_method(&"get_body_meshes") else []
	if not body_meshes.is_empty():
		for mi_v in body_meshes:
			if is_instance_valid(mi_v) and mi_v is MeshInstance3D:
				var mi := mi_v as MeshInstance3D
				_saved_overlays.append({"mesh": weakref(mi), "prev": mi.material_overlay})
				mi.material_overlay = _overlay_mat
	else:
		for node in target.find_children("*", "MeshInstance3D", true, false):
			if not (node is MeshInstance3D):
				continue
			var mi := node as MeshInstance3D
			if not _is_unit_body_mesh(target, mi):
				continue
			_saved_overlays.append({
				"mesh": weakref(mi),
				"prev": mi.material_overlay,
			})
			mi.material_overlay = _overlay_mat

	# Brief neuromuscular stiffening: almost freeze animation for the shock instant
	var ap: AnimationPlayer = CommonUtil.get_first_node_by_node_type(target, "AnimationPlayer") as AnimationPlayer
	if is_instance_valid(ap):
		_anim_player_ref = weakref(ap)
		_saved_anim_speed = ap.speed_scale
		ap.speed_scale = 0.06
	else:
		_anim_player_ref = null

	# Pick the first visual Node3D child (model root) for high-frequency convulsion tremor
	_shake_node_ref = null
	if target.has_meta(&"_cached_shake_node"):
		var cached_s: Variant = target.get_meta(&"_cached_shake_node")
		if is_instance_valid(cached_s) and cached_s is Node3D:
			_shake_node_ref = weakref(cached_s)
			_saved_shake_pos = (cached_s as Node3D).position
	else:
		for child in target.get_children():
			if child is Node3D and child != self and not (child is CollisionShape3D) and not (child is Area3D):
				if child.find_children("*", "MeshInstance3D", true, false).size() > 0:
					target.set_meta(&"_cached_shake_node", child)
					_shake_node_ref = weakref(child)
					_saved_shake_pos = (child as Node3D).position
					break


const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")


func _process(delta: float) -> void:
	if Pressure.profile_phase2:
		var started := Pressure.process_begin()
		_step_effect(delta)
		Pressure.process_end(&"shock", started)
	else:
		_step_effect(delta)


func _step_effect(delta: float) -> void:
	if not _active:
		return
	var target: Node3D = _target_ref.get_ref() as Node3D if _target_ref != null else null
	if not is_instance_valid(target):
		_finish_and_cleanup()
		return

	_elapsed += delta
	var t := clampf(_elapsed / maxf(0.05, _duration), 0.0, 1.0)

	# Phase 1 (0..0.22): Brief crisp skeletal X-ray flash; Phase 2 (0.22..1.0): Subtle crawling body micro-arcs
	var skel_env := 0.0
	if t < 0.22:
		skel_env = pow(maxf(0.0, 1.0 - t / 0.22), 1.6)
	var arc_env := 0.92
	if t < 0.65:
		arc_env = 0.78 + 0.18 * sin(t * 42.0)
	else:
		arc_env = pow(maxf(0.0, 1.0 - (t - 0.65) / 0.35), 1.6) * 0.85

	if _overlay_mat != null:
		_overlay_mat.set_shader_parameter(&"skeleton_flash", skel_env)
		_overlay_mat.set_shader_parameter(&"intensity", arc_env)

	if is_instance_valid(shock_light):
		shock_light.light_energy = 2.4 * maxf(skel_env, arc_env * 0.45)

	# High-frequency horizontal neuromuscular tremor during stiffening window
	if _shake_node_ref != null:
		var sn: Node3D = _shake_node_ref.get_ref() as Node3D
		if is_instance_valid(sn):
			var amp := 0.055 * (1.0 - t)
			sn.position = _saved_shake_pos + Vector3(randf_range(-amp, amp), randf_range(-amp * 0.25, amp * 0.25), randf_range(-amp, amp))

	# Release animation stiffness smoothly in final 25%
	if t >= 0.72 and _anim_player_ref != null:
		var ap: AnimationPlayer = _anim_player_ref.get_ref() as AnimationPlayer
		if is_instance_valid(ap):
			ap.speed_scale = _saved_anim_speed
		_anim_player_ref = null

	if _elapsed >= _duration:
		_finish_and_cleanup()


func _restore_target() -> void:
	for item in _saved_overlays:
		var ref: WeakRef = item.get("mesh")
		var mi: MeshInstance3D = ref.get_ref() as MeshInstance3D if ref != null else null
		if is_instance_valid(mi) and mi.material_overlay == _overlay_mat:
			mi.material_overlay = item.get("prev")
	_saved_overlays.clear()

	if _anim_player_ref != null:
		var ap: AnimationPlayer = _anim_player_ref.get_ref() as AnimationPlayer
		if is_instance_valid(ap):
			ap.speed_scale = _saved_anim_speed
		_anim_player_ref = null

	if _shake_node_ref != null:
		var sn: Node3D = _shake_node_ref.get_ref() as Node3D
		if is_instance_valid(sn):
			sn.position = _saved_shake_pos
		_shake_node_ref = null

	if _target_ref != null:
		var target: Node3D = _target_ref.get_ref() as Node3D
		if is_instance_valid(target) and target.has_meta(&"_electro_shock_vfx"):
			if target.get_meta(&"_electro_shock_vfx") == self:
				target.remove_meta(&"_electro_shock_vfx")
	_target_ref = null


func _finish_and_cleanup() -> void:
	_active = false
	_restore_target()
	if is_instance_valid(shock_sparks):
		shock_sparks.emitting = false
	if is_instance_valid(ozone_mist):
		ozone_mist.emitting = false
	if is_instance_valid(shock_light):
		shock_light.light_energy = 0.0
		shock_light.visible = false
	if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.vfx_system):
		SystemUtil.vfx_system.recycle_vfx(self)
	else:
		queue_free()


func _exit_tree() -> void:
	_active = false
	_restore_target()
