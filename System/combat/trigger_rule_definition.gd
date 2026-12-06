class_name TriggerRuleDefinition
extends Resource

enum RuleScope {
	UNIT,
	TOWER_TYPE,
	GLOBAL,
}

@export var rule_id: StringName = &""
@export var event_name: StringName = &""
@export var scope: RuleScope = RuleScope.UNIT
@export_enum("ANY", "SOURCE_ONLY", "TARGET_ONLY") var match_owner_role: int = 0
@export var tower_type_filter: StringName = &""
@export var ignore_secondary_events: bool = true
@export var cooldown_per_target := false
@export var cooldown: float = 0.0
@export var max_triggers_per_wave: int = 0
@export var every_n_events: int = 0
@export var merge_group: StringName = &""
@export var conditions: Array[RuleCondition] = []
@export var effects: Array[EffectDefinition] = []
@export var cues: Array[PresentationDefinition] = []
