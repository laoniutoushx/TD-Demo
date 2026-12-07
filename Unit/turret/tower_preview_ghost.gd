extends Node3D

const HOLOGRAM_VALID_MAT: Material = preload("res://Asserts/shared/shader/3d/building/hologram_valid_mat.tres")
const HOLOGRAM_INVALID_MAT: Material = preload("res://Asserts/shared/shader/3d/building/hologram_invalid_mat.tres")
const RANGE_INDICATOR_SCENE: PackedScene = preload("res://Components/range_indicator/range_indicator.tscn")

const SKIP_NODE_NAMES := {
	"Hud": true,
	"DebugDraw": true,
	"RangeIndicator": true,
	"FadedCircle3D": true,
	"AttackingScope": true,
	"AttackedScope": true,
	"LevelComp": true,
	"FoundationBase": true,
	"FirePosCmp": true,
	"HealthAnchor": true,
}

var attack_range: float = 0.0
var definition: BaseUnitResource = null
var _visual_meshes: Array[MeshInstance3D] = []
var _range_indicator: Node = null


static func build_from_resource(def: BaseUnitResource) -> Node3D:
	var ghost := preload("res://Unit/turret/tower_preview_ghost.gd").new()
	ghost.name = "TowerPreviewGhost"
	ghost.definition = def
	if def != null:
		ghost.attack_range = float(def.attack_range)
		if def.model_path != null:
			var raw: Node = def.model_path.instantiate()
			if raw is Node3D:
				_copy_visual_children(raw as Node3D, ghost, ghost._visual_meshes)
			if is_instance_valid(raw):
				raw.free()
	var indicator := RANGE_INDICATOR_SCENE.instantiate()
	if is_instance_valid(indicator):
		indicator.name = "RangeIndicator"
		ghost.add_child(indicator)
		ghost._range_indicator = indicator
	return ghost


static func _copy_visual_children(src: Node3D, dst: Node3D, meshes_out: Array[MeshInstance3D]) -> void:
	for child in src.get_children():
		if SKIP_NODE_NAMES.has(str(child.name)):
			continue
		if child is Area3D or child is CollisionShape3D or child is Camera3D or child is AnimationPlayer or child is AnimationTree:
			continue
		if child is MeshInstance3D:
			var src_mesh := child as MeshInstance3D
			var copy_mesh := MeshInstance3D.new()
			copy_mesh.name = src_mesh.name
			copy_mesh.transform = src_mesh.transform
			copy_mesh.mesh = src_mesh.mesh
			copy_mesh.visible = src_mesh.visible
			copy_mesh.material_override = src_mesh.material_override
			dst.add_child(copy_mesh)
			if copy_mesh.name != "mesh_standing" and copy_mesh.name != "ProjectionVolume":
				meshes_out.append(copy_mesh)
			_copy_visual_children(src_mesh, copy_mesh, meshes_out)
		elif child is Node3D:
			var src_n3d := child as Node3D
			var copy_n3d := Node3D.new()
			copy_n3d.name = src_n3d.name
			copy_n3d.transform = src_n3d.transform
			copy_n3d.visible = src_n3d.visible
			dst.add_child(copy_n3d)
			_copy_visual_children(src_n3d, copy_n3d, meshes_out)


func set_hologram_valid(is_valid: bool) -> void:
	var target_mat: Material = HOLOGRAM_VALID_MAT if is_valid else HOLOGRAM_INVALID_MAT
	for mesh in _visual_meshes:
		if is_instance_valid(mesh):
			mesh.material_override = target_mat


func set_range_visible(show: bool, is_valid: bool) -> void:
	if not is_instance_valid(_range_indicator):
		return
	if show:
		if _range_indicator.has_method(&"set_radius"):
			_range_indicator.call(&"set_radius", attack_range)
		if _range_indicator.has_method(&"set_preview_valid"):
			_range_indicator.call(&"set_preview_valid", is_valid)
		if _range_indicator.has_method(&"show_indicator"):
			_range_indicator.call(&"show_indicator")
		elif _range_indicator.has_method(&"show"):
			_range_indicator.call(&"show")
	else:
		if _range_indicator.has_method(&"hide_indicator"):
			_range_indicator.call(&"hide_indicator")
		elif _range_indicator.has_method(&"hide"):
			_range_indicator.call(&"hide")
