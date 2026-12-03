class_name BuffDefinition
extends Resource

@export var buff_id: StringName
@export var group_id: StringName
@export var title: String = ""
@export var desc: String = ""
@export var icon_path: String = ""
@export var modifiers: Array[AttributeModifierDef] = []
@export var controls: Array[StringName] = []
@export var lifetime_mode: CombatTypes.LifetimeMode = CombatTypes.LifetimeMode.TIMED
@export var duration: float = 0.0
@export var period: float = 0.0
@export var expire_before_periodic_tick := false
@export var stacking: CombatTypes.StackingPolicy = CombatTypes.StackingPolicy.REFRESH
@export var max_stacks: int = 1
@export var tags: Array[StringName] = []
@export var periodic_effects: Array[Resource] = []
@export var cues: Array[Resource] = []
@export var status_meta_flag: StringName = &""
@export var refresh_all_stacks_on_apply: bool = false
@export var max_stack_effects: Array[Resource] = []
@export var consume_on_max_stacks: bool = false
@export var on_owner_death_effects: Array[Resource] = []
@export var on_expire_effects: Array[Resource] = []
@export var damage_threshold_to_detonate: float = 0.0
@export var detonate_effects: Array[Resource] = []
@export var hitch_share_ratio: float = 0.0
@export var pierces_magic_immune: bool = false

@export_group("Mana Shield")
@export_range(0.0, 1.0, 0.01) var mana_shield_absorb_ratio: float = 0.0
@export var mana_shield_mana_cost: float = 1.0
@export var mana_shield_damage_blocked: float = 2.0
@export var mana_shield_before_defense: bool = false
