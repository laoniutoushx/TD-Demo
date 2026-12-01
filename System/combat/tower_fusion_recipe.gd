class_name TowerFusionRecipe
extends Resource

@export var recipe_id: StringName = &""
@export var title: String = ""
@export var ability_id: StringName = &""
@export var min_star_level: int = 2
@export var required_tower_types: Array[String] = []
@export var result_attack_element: int = 0
@export var result_tower_tier: int = 4
@export var stat_modifiers: Array[AttributeModifierDef] = []
@export var ability_bundle: ModifierBundle = null
