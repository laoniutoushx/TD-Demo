extends Node3D

@onready var stars_pivot: Node3D = $StarsPivot

var _elapsed: float = 0.0
var _duration: float = 2.0
var _active: bool = false


func _estimate_unit_top_y(target: Node3D) -> float:
	if is_instance_valid(target) and target.has_method(&"get_head_anchor_offset_y"):
		return float(target.call(&"get_head_anchor_offset_y"))
	var best_y := 1.75
	if is_instance_valid(target):
		if "_height" in target:
			best_y = maxf(best_y, float(target.get(&"_height")))
		var base_y := target.global_position.y if target.is_inside_tree() else 0.0
		for node in target.find_children("*", "MeshInstance3D", true, false):
			if node is MeshInstance3D:
				var mi := node as MeshInstance3D
				if mi.mesh == null or mi.mesh is QuadMesh or mi.mesh is PlaneMesh or is_ancestor_of(mi):
					continue
				var aabb := mi.get_aabb()
				var top_local := aabb.position.y + aabb.size.y
				if mi.is_inside_tree():
					best_y = maxf(best_y, (mi.global_transform * Vector3(0.0, top_local, 0.0)).y - base_y)
				else:
					best_y = maxf(best_y, top_local)
	return clampf(best_y, 1.5, 4.4)


func attach_above_unit(target: Node3D, duration: float = 2.0) -> void:
	position = Vector3(0.0, _estimate_unit_top_y(target) + 0.55, 0.0)
	play_for(duration)


func play_for(duration: float = 2.0) -> void:
	_duration = maxf(0.25, duration)
	_elapsed = 0.0
	_active = true
	visible = true


func _process(delta: float) -> void:
	if not _active:
		return
	_elapsed += delta
	if is_instance_valid(stars_pivot):
		stars_pivot.rotate_y(delta * 4.4)
	if _elapsed >= _duration:
		_active = false
		if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.vfx_system):
			SystemUtil.vfx_system.recycle_vfx(self)
		else:
			queue_free()
