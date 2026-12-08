extends Node3D

const OVERLAY_SHADER := preload("res://VFX/berserk_strength/vfx_berserk_overlay.gdshader")

@onready var chest_core: MeshInstance3D = $ChestCoreFlare
@onready var ground_rune: MeshInstance3D = $GroundRuneMesh
@onready var flame_aura: GPUParticles3D = $FlameAura
@onready var embers: GPUParticles3D = $EmberSparks
@onready var berserk_light: OmniLight3D = $BerserkLight

var _target_ref: WeakRef = null
var _saved_overlays: Array[Dictionary] = []
var _overlay_mat: ShaderMaterial = null
var _core_mat: ShaderMaterial = null
var _ground_mat: ShaderMaterial = null


func _ready() -> void:
	_init_mats()


func _init_mats() -> void:
	if _overlay_mat == null:
		_overlay_mat = ShaderMaterial.new()
		_overlay_mat.shader = OVERLAY_SHADER
		_overlay_mat.set_shader_parameter(&"intensity", 0.0)
	if is_instance_valid(chest_core) and _core_mat == null:
		var m: Material = chest_core.get_active_material(0)
		if m is ShaderMaterial:
			_core_mat = m.duplicate() as ShaderMaterial
			chest_core.set_surface_override_material(0, _core_mat)
	if is_instance_valid(ground_rune) and _ground_mat == null:
		var m: Material = ground_rune.get_active_material(0)
		if m is ShaderMaterial:
			_ground_mat = m.duplicate() as ShaderMaterial
			ground_rune.set_surface_override_material(0, _ground_mat)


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


func bind_unit(target: Node3D) -> void:
	_init_mats()
	_restore_overlays()
	if not is_instance_valid(target):
		return
	_target_ref = weakref(target)
	var body_meshes: Array = target.call(&"get_body_meshes") if target.has_method(&"get_body_meshes") else []
	if not body_meshes.is_empty():
		for mi_v in body_meshes:
			if is_instance_valid(mi_v) and mi_v is MeshInstance3D:
				var mi := mi_v as MeshInstance3D
				_saved_overlays.append({"mesh": weakref(mi), "prev": mi.material_overlay})
				mi.material_overlay = _overlay_mat
		return
	for node in target.find_children("*", "MeshInstance3D", true, false):
		if not (node is MeshInstance3D):
			continue
		var mi := node as MeshInstance3D
		if not _is_unit_body_mesh(target, mi):
			continue
		_saved_overlays.append({"mesh": weakref(mi), "prev": mi.material_overlay})
		mi.material_overlay = _overlay_mat


func set_stage_state(elapsed: float, total_duration: float = 6.0) -> void:
	_init_mats()
	var s1_end := 0.40
	var s2_end := 1.00
	var s3_end := maxf(s2_end + 0.5, total_duration - 1.0)

	if elapsed < s1_end:
		# Stage 1 (0.0 - 0.4s): Chest ignition + ground rune awakening
		var t := clampf(elapsed / s1_end, 0.0, 1.0)
		if is_instance_valid(chest_core):
			chest_core.visible = true
			chest_core.scale = Vector3.ONE * lerpf(0.35, 1.65, t)
		if _core_mat != null:
			_core_mat.set_shader_parameter(&"intensity", lerpf(0.5, 1.4, t))
			_core_mat.set_shader_parameter(&"clock", elapsed)
		if is_instance_valid(ground_rune):
			ground_rune.visible = true
			var gs := lerpf(3.4, 4.6, t)
			ground_rune.scale = Vector3(gs, 1.0, gs)
		if _ground_mat != null:
			_ground_mat.set_shader_parameter(&"pulse_t", 0.0)
			_ground_mat.set_shader_parameter(&"burst_t", t * 0.35)
			_ground_mat.set_shader_parameter(&"opacity", clampf(t * 1.6, 0.25, 0.95))
		if _overlay_mat != null:
			_overlay_mat.set_shader_parameter(&"intensity", t * 0.45)
		if is_instance_valid(flame_aura):
			flame_aura.emitting = false
		if is_instance_valid(embers):
			embers.emitting = true
		if is_instance_valid(berserk_light):
			VFXSystem.update_effect_light(berserk_light, lerpf(1.5, 3.2, t))
	elif elapsed < s2_end:
		# Stage 2 (0.4 - 1.0s): Power infusion + fiery radial pressure burst + full body wrap
		var t := clampf((elapsed - s1_end) / (s2_end - s1_end), 0.0, 1.0)
		if is_instance_valid(chest_core):
			chest_core.visible = true
			chest_core.scale = Vector3.ONE * lerpf(1.65, 2.35, sin(t * PI))
		if _core_mat != null:
			_core_mat.set_shader_parameter(&"intensity", lerpf(1.4, 0.65, t))
			_core_mat.set_shader_parameter(&"clock", elapsed)
		if is_instance_valid(ground_rune):
			ground_rune.visible = true
			var gs := lerpf(4.8, 7.6, pow(t, 0.65))
			ground_rune.scale = Vector3(gs, 1.0, gs)
		if _ground_mat != null:
			_ground_mat.set_shader_parameter(&"pulse_t", t)
			_ground_mat.set_shader_parameter(&"burst_t", sin(t * PI))
			_ground_mat.set_shader_parameter(&"opacity", 0.98)
		if _overlay_mat != null:
			_overlay_mat.set_shader_parameter(&"intensity", lerpf(0.45, 1.15, t))
		if is_instance_valid(flame_aura):
			flame_aura.emitting = true
		if is_instance_valid(embers):
			embers.emitting = true
		if is_instance_valid(berserk_light):
			VFXSystem.update_effect_light(berserk_light, lerpf(3.2, 5.2, sin(t * PI)))
	elif elapsed < s3_end:
		# Stage 3 (1.0 - 5.0s): Sustained berserk flame wrap + rhythmic ground pulse rings
		if is_instance_valid(chest_core):
			chest_core.visible = false
		var pulse_cycle := fposmod(elapsed - s2_end, 1.15) / 1.15
		if is_instance_valid(ground_rune):
			ground_rune.visible = true
			ground_rune.scale = Vector3(5.6, 1.0, 5.6)
		if _ground_mat != null:
			_ground_mat.set_shader_parameter(&"pulse_t", pulse_cycle)
			_ground_mat.set_shader_parameter(&"burst_t", 0.32)
			_ground_mat.set_shader_parameter(&"opacity", 0.90)
		if _overlay_mat != null:
			_overlay_mat.set_shader_parameter(&"intensity", 0.95 + 0.15 * sin(elapsed * 8.0))
		if is_instance_valid(flame_aura):
			flame_aura.emitting = true
		if is_instance_valid(embers):
			embers.emitting = true
		if is_instance_valid(berserk_light):
			VFXSystem.update_effect_light(berserk_light, 3.6 + 0.6 * sin(elapsed * 9.0))
	else:
		# Stage 4 (5.0 - 6.0s): Power decay, flames subside, drifting embers
		var t := clampf((elapsed - s3_end) / maxf(0.1, total_duration - s3_end), 0.0, 1.0)
		if is_instance_valid(chest_core):
			chest_core.visible = false
		if _ground_mat != null:
			_ground_mat.set_shader_parameter(&"pulse_t", 0.0)
			_ground_mat.set_shader_parameter(&"burst_t", 0.0)
			_ground_mat.set_shader_parameter(&"opacity", clampf(0.85 * (1.0 - t), 0.0, 1.0))
		if _overlay_mat != null:
			_overlay_mat.set_shader_parameter(&"intensity", clampf(0.95 * (1.0 - t), 0.0, 1.0))
		if is_instance_valid(flame_aura):
			flame_aura.emitting = false
		if is_instance_valid(embers):
			embers.emitting = t < 0.45
		if is_instance_valid(berserk_light):
			VFXSystem.update_effect_light(berserk_light, lerpf(3.4, 0.0, t))


func seek_preview(elapsed: float, total_duration: float = 6.0) -> void:
	set_stage_state(elapsed, total_duration)


func _restore_overlays() -> void:
	for item in _saved_overlays:
		var ref: WeakRef = item.get("mesh")
		var mi: MeshInstance3D = ref.get_ref() as MeshInstance3D if ref != null else null
		if is_instance_valid(mi) and mi.material_overlay == _overlay_mat:
			mi.material_overlay = item.get("prev")
	_saved_overlays.clear()


func stop_and_fade() -> void:
	_restore_overlays()
	for p: GPUParticles3D in [flame_aura, embers]:
		if is_instance_valid(p):
			p.emitting = false
	for m: MeshInstance3D in [chest_core, ground_rune]:
		if is_instance_valid(m):
			m.visible = false
	if is_instance_valid(berserk_light):
		VFXSystem.update_effect_light(berserk_light, 0.0)


func _exit_tree() -> void:
	_restore_overlays()
