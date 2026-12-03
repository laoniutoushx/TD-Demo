class_name TurretResource extends BaseUnitResource

enum TargetingMode { LEGACY, FIRST, NEAREST }

@export var targeting_mode: TargetingMode = TargetingMode.LEGACY
@export_enum("PHYSICAL", "MAGICAL", "PURE") var attack_damage_category: int = 0
@export_range(0.001, 10.0, 0.001, "or_greater") var shell_damage_multiplier := 1.0


@export var on_primary_hit_buff: BuffDefinition
@export var attack_orb: Resource = null

@export_group("Green Circle & Evolution")
@export_enum("MAIN", "SUPPORT") var tower_tier: int = 0
@export var archetype: StringName = &""
@export var max_instance_count: int = 0
@export var unlocked_by_default: bool = true
@export var stage_names: Array[String] = []
@export var can_branch_element_at_star2: bool = false
## Optional typed TowerFormDefinition entries for multi-form towers.
@export var magic_forms: Array[Resource] = []
@export_group("Wave Economy")
@export var wave_clear_gold_base: int = 0
@export var wave_clear_gold_per_star: int = 0

@export_group("Item Slots")
@export_range(0, 3) var initial_item_slots: int = 1
@export_range(0, 3) var max_item_slots: int = 3
@export var slot_unlock_stars: Array[int] = [2, 3]
