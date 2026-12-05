extends Node3D

func _ready() -> void:
	add_to_group("selectable_units")
	add_to_group("challenge_gates")
	var stone := StandardMaterial3D.new()
	stone.albedo_color = Color(0.23, 0.32, 0.34)
	stone.roughness = 0.85
	for x in [-0.85, 0.85]:
		_add_stone(Vector3(x, 1.2, 0.0), Vector3(0.45, 2.4, 0.6), stone)
	_add_stone(Vector3(0.0, 2.5, 0.0), Vector3(2.2, 0.55, 0.7), stone)
	var sign := Label3D.new()
	sign.text = "副本"
	sign.position = Vector3(0.0, 3.15, 0.0)
	sign.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	sign.font_size = 40
	sign.pixel_size = 0.012
	add_child(sign)


func _add_stone(at: Vector3, size: Vector3, material: Material) -> void:
	var block := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	block.mesh = mesh
	block.material_override = material
	block.position = at
	add_child(block)


func get_selection_aabb() -> AABB:
	return AABB(global_position + Vector3(-1.1, 0.0, -0.5), Vector3(2.2, 3.2, 1.0))
