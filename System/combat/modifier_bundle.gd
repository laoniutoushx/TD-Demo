class_name ModifierBundle
extends Resource

@export var bundle_id: StringName = &""
@export var stat_modifiers: Array[AttributeModifierDef] = []
@export var control_locks: Array[StringName] = []
@export var trigger_rules: Array[TriggerRuleDefinition] = []
@export var aura_buff: BuffDefinition = null
@export var item_slot_unlock_bonus: int = 0
@export var unlock_all_item_slots: bool = false
@export var aura_radius: float = 0.0
@export var aura_selector: TargetSelector = null
@export var cues: Array[PresentationDefinition] = []
