extends RefCounted

## Also used by standalone combat runners before scene autoloads exist.
static func position_of(node: Object) -> Vector3:
	if node.has_method(&"get_world_position"):
		return node.call(&"get_world_position")
	return (node as Node3D).global_position


## Unit-local VFX need the live transform even when the visual rig is parked.
static func attach_visual(target: Node, visual: Node) -> void:
	if target.has_method(&"track_attached_visual"):
		target.call(&"track_attached_visual", visual)
	target.add_child(visual)
