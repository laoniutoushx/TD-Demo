class_name EnemyResource extends BaseUnitResource

@export var use_layered_defense := false
@export_range(0.0, 10000.0, 0.1, "or_greater") var armor_shell := 0.0
@export_range(0.0, 10000.0, 0.1, "or_greater") var shield := 0.0
@export_range(0, 100, 1, "or_greater") var tree_damage := 1
@export_range(1, 20, 1) var population_weight: int = 1
@export var affixes: Array[StringName] = []
@export var tags: Array[StringName] = []
@export var initial_buffs: Array[BuffDefinition] = []

@export_group("Debuff Resistance")
@export_range(-1.0, 0.95, 0.01) var hard_control_resist := -1.0
@export_range(-1.0, 0.95, 0.01) var slow_resist := -1.0
@export_range(-1.0, 0.95, 0.01) var periodic_debuff_resist := -1.0

@export_group("Boss Mechanics")
@export var is_boss: bool = false
@export var enrage_seconds: float = 80.0
@export var summon_interval: float = 15.0
@export var summon_count: int = 3
@export var shield_interval: float = 20.0
@export var shield_hp_pct: float = 0.15
@export var jam_interval: float = 18.0
@export var jam_count: int = 1
@export var jam_duration: float = 4.0
@export var half_hp_buff: BuffDefinition = null
@export var half_hp_shield_ratio: float = 0.0


func _init() -> void:
	can_level_up = false
