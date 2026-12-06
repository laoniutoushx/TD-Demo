class_name TacticalCardDefinition
extends Resource

enum CardScope {
	GRANT_TOWER,
	TARGET_UNIT,
	TOWER_TYPE,
	SYNERGY_BOOST,
	GLOBAL_RULE,
	COMMAND_SKILL,
	EQUIPMENT,
}

@export var card_id: StringName = &""
@export var title: String = ""
@export_multiline var desc: String = ""
@export var icon_path: String = ""
@export var card_scope: CardScope = CardScope.GLOBAL_RULE
@export var unique_per_run: bool = true
@export var affected_tower_type: StringName = &""
@export var required_tower_type: StringName = &""
@export var shop_cost: int = 55
@export var immediate_feathers := 0
@export var immediate_level_ups: int = 0
@export var element_affinity_deltas: Dictionary = {}
@export var bundle: ModifierBundle = null
@export var grant_tower_resource: Resource = null
@export var grant_skill_meta: Resource = null
@export var grant_item_resource: Resource = null
@export var synergy_id: StringName = &""
@export var synergy_count_delta: int = 1

@export_group("Pantheon Blessing")
@export var core_blessing := false
@export var extra_blessing := false
@export var min_wave := 0
@export var target_element := 0
@export var rank_values: Array[float] = []
@export var pantheon: StringName = &""
@export_enum("COMMON", "RARE", "EPIC", "LEGENDARY") var rarity: int = 0
@export var max_stacks: int = 1
@export var global_stat_deltas: Dictionary = {}
@export var reroll_bonus: int = 0
@export var required_pantheons: Dictionary = {}
@export var is_duo_boon: bool = false
@export var is_chaos_boon: bool = false
@export var level_scale_per_stack: float = 0.5
