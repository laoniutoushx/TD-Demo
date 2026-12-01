class_name SynergyDefinition
extends Resource

@export var synergy_id: StringName = &""
@export var title: String = ""
@export var required_tag: StringName = &""
@export var count_unique_types: bool = true
@export var apply_to_all_allies: bool = false
## Each entry: {"required_count": int, "bundle": ModifierBundle}
@export var tiers: Array[Dictionary] = []
## Declarative global_stats set/added while any tier of this synergy is active.
@export var global_stat_deltas: Dictionary = {}
