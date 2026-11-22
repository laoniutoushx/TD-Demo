class_name EnemyResource extends BaseUnitResource

@export var use_layered_defense := false
@export_range(0.0, 10000.0, 0.1, "or_greater") var armor_shell := 0.0
@export_range(0.0, 10000.0, 0.1, "or_greater") var shield := 0.0
@export_range(0, 100, 1, "or_greater") var tree_damage := 1

@export var tags: Array[StringName] = []
