class_name WarehouseTower
extends Node3D

var _outline_meshes: Array[MeshInstance3D] = []


func _ready() -> void:
	add_to_group("selectable_units")
	add_to_group("warehouse_towers")
	_build_visual_model()


func _build_visual_model() -> void:
	if not _outline_meshes.is_empty():
		return

	var base_mat := StandardMaterial3D.new()
	base_mat.albedo_color = Color(0.28, 0.30, 0.34, 1.0)
	base_mat.roughness = 0.75

	var wood_mat := StandardMaterial3D.new()
	wood_mat.albedo_color = Color(0.55, 0.33, 0.16, 1.0)
	wood_mat.roughness = 0.65

	var gold_mat := StandardMaterial3D.new()
	gold_mat.albedo_color = Color(0.92, 0.72, 0.22, 1.0)
	gold_mat.metallic = 0.75
	gold_mat.roughness = 0.3

	var glow_mat := StandardMaterial3D.new()
	glow_mat.albedo_color = Color(1.0, 0.85, 0.35, 1.0)
	glow_mat.emission_enabled = true
	glow_mat.emission = Color(1.0, 0.75, 0.2, 1.0)
	glow_mat.emission_energy_multiplier = 1.8

	# 1. Stone pedestal
	var base_mesh := BoxMesh.new()
	base_mesh.size = Vector3(2.4, 0.45, 2.4)
	var base_inst := MeshInstance3D.new()
	base_inst.mesh = base_mesh
	base_inst.material_override = base_mat
	base_inst.position = Vector3(0.0, 0.225, 0.0)
	add_child(base_inst)
	_outline_meshes.append(base_inst)

	# 2. Vault body
	var body_mesh := BoxMesh.new()
	body_mesh.size = Vector3(1.8, 1.6, 1.8)
	var body_inst := MeshInstance3D.new()
	body_inst.mesh = body_mesh
	body_inst.material_override = wood_mat
	body_inst.position = Vector3(0.0, 1.25, 0.0)
	add_child(body_inst)
	_outline_meshes.append(body_inst)

	# 3. Golden pagoda roof
	var roof_mesh := CylinderMesh.new()
	roof_mesh.top_radius = 0.25
	roof_mesh.bottom_radius = 1.65
	roof_mesh.height = 0.9
	roof_mesh.radial_segments = 4
	var roof_inst := MeshInstance3D.new()
	roof_inst.mesh = roof_mesh
	roof_inst.material_override = gold_mat
	roof_inst.position = Vector3(0.0, 2.48, 0.0)
	roof_inst.rotation_degrees.y = 45.0
	add_child(roof_inst)
	_outline_meshes.append(roof_inst)

	# 4. Glowing lantern orb
	var orb_mesh := SphereMesh.new()
	orb_mesh.radius = 0.28
	orb_mesh.height = 0.56
	var orb_inst := MeshInstance3D.new()
	orb_inst.mesh = orb_mesh
	orb_inst.material_override = glow_mat
	orb_inst.position = Vector3(0.0, 3.12, 0.0)
	add_child(orb_inst)

	# 5. Floating 3D label
	var lbl := Label3D.new()
	lbl.text = "神匠仓库塔"
	lbl.font_size = 44
	lbl.pixel_size = 0.012
	lbl.modulate = Color(1.0, 0.90, 0.55, 1.0)
	lbl.outline_modulate = Color(0.05, 0.05, 0.08, 1.0)
	lbl.outline_size = 8
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, 3.85, 0.0)
	add_child(lbl)


func get_selection_aabb() -> AABB:
	return AABB(global_position + Vector3(-1.4, 0.0, -1.4), Vector3(2.8, 3.6, 2.8))


func get_outline_meshes() -> Array[MeshInstance3D]:
	return _outline_meshes
