class_name ItemResource extends Resource

const UUIDUtil = preload("res://Scripts/utils/uuid.gd")

# Class Template


enum NATURE_STR{
    可消耗,
    不可用,
    可用
}

# basic properity
@export_group("Item Meta Steup")
@export var id: String = UUIDUtil.v4()
@export var code: String
@export var sort: int


@export var title: String
@export var desc: String
@export var icon_path: String
@export var model: PackedScene


@export_group("Item Inner Steup")
# status
# 冷却时间
@export var cooldown: float = 1.0
# 魔法消耗
@export var mana_cost: float = 10.0
# 木材消耗
@export var wood_cost: float = 10.0
# 金钱消耗
@export var money_cost: float = 10.0
@export var level: int = 1
@export var max_level: int = 3
@export var stock: int = 1
@export var value: float


# release skill

enum ITEM_RELEASE_TYPE{
	TARGETED,	
	SELF_CAST,
	NO_TARGET,
	DIRECTION,
	CIRCLE_RANGE,
	PASSIVE
}
@export_flags("TARGETED", "SELF_CAST", "NO_TARGET", "DIRECTION", "CIRCLE_RANGE", "PASSIVE") var release_type: int = 32



# 分类
@export_flags("WEAPON", "CLOTHING", "SHOES", "JEWELRY", "OTHER") var category
# 特性
@export_flags("EXPENDABLE", "UNUSED", "USED") var nature  
# 起始位置
@export var borning_position: Vector3

# Item Script Template( 用于 动态 处理 Item 逻辑 )
@export var item_script: Script

# item level config
# Avoid Godot's self-referential exported-array script retention; validate entries at load.
@export var item_level_config: Array[Resource] = []

# item buff config
@export var item_buff_config: Array[BuffResource] = []
@export var modifier_bundle: ModifierBundle = null

@export_group("Six-Tier & Growth Equipment")
@export_enum("WHITE", "GREEN", "BLUE", "RED", "PURPLE", "ORANGE") var rarity_tier: int = 0
@export var random_affixes: Dictionary = {}
@export var equip_level := 1
@export var equip_exp := 0.0
@export var equip_kills := 0
@export var is_growth_equip: bool = false
@export var equip_max_level: int = 10
@export var stat_per_level: Dictionary = {}
@export var guaranteed_crit_interval: int = 0
@export var unique_modifiers: Array[AttributeModifierDef] = []
@export var is_enemy_gear: bool = false
@export var attack_orb: Resource = null
@export var consumable_level_up_amount: int = 0
@export var element_affinity_bonuses: Dictionary = {}


func has_runtime_effect() -> bool:
	return (item_script != null or modifier_bundle != null or not random_affixes.is_empty()
		or is_growth_equip or not unique_modifiers.is_empty() or attack_orb != null
		or guaranteed_crit_interval > 0 or not element_affinity_bonuses.is_empty()
		or consumable_level_up_amount > 0 or (code == "healing_potion" and value > 0.0))
