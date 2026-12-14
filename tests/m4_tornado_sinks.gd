extends RefCounted

const UnitReference = preload("res://System/combat/unit_reference.gd")


class Damage extends DamageSystem:
	var hits := []
	var batches := 0
	var raw_handles := 0

	func skill_damage_batch(skill: Skill, source: BaseUnit, targets: Array) -> void:
		batches += 1
		for raw in targets:
			if raw is int:
				raw_handles += 1
			var unit: BaseUnit = SystemUtil.skill_system.spatial_index.resolve_member(raw)
			if unit != null and unit.is_alive():
				skill_damage(skill, source, unit)

	func skill_damage(_skill: Variant, _source: BaseUnit, target: BaseUnit) -> bool:
		hits.append(UnitReference.hit_key(target))
		return true


class Visuals extends VFXSystem:
	var recycled := 0

	func create_vfx(_vfx_name: String, _vfx_type: Variant, _world_space := false, _use_burst_limit := true) -> Node3D:
		var visual := Node3D.new()
		visual.set_meta(&"vfx_key", &"funnel_tornado")
		return visual

	func recycle_vfx(vfx_node: Node3D) -> void:
		recycled += 1
		vfx_node.free()
