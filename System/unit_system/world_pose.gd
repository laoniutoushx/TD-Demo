extends RefCounted

## Also used by standalone combat runners before scene autoloads exist.
static func position_of(node: Object) -> Vector3:
	if node.has_method(&"get_world_position"):
		return node.call(&"get_world_position")
	return (node as Node3D).global_position
