class_name LegendaryItemRecipe
extends Resource

@export var recipe_id: StringName = &""
@export var title: String = ""
@export var desc: String = ""
@export var required_material_rarity: int = 4
@export var dust_cost: int = 80
@export var guaranteed_crit_interval: int = 0
@export var equip_max_level: int = 10
@export var affixes: Dictionary = {}
@export var stat_per_level: Dictionary = {}
@export var element_affinity_bonuses: Dictionary = {}
@export var unique_modifiers: Array[AttributeModifierDef] = []
@export var modifier_bundle: ModifierBundle = null
