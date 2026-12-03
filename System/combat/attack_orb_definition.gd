class_name AttackOrbDefinition
extends Resource

@export var orb_id: StringName = &""
@export var title: String = ""
@export var desc: String = ""
@export var priority: int = 0
@export var mana_cost: float = 0.0
@export var consume_per_projectile: bool = false
@export var bonus_flat_damage: float = 0.0
@export var bonus_atk_ratio: float = 0.0
@export var bonus_spirit_ratio: float = 0.0
@export var bonus_current_mana_ratio: float = 0.0
@export_enum("KEEP", "PHYSICAL", "MAGICAL", "PURE") var damage_category_override: int = 0
@export_enum("INHERIT", "METAL", "WOOD", "WATER", "FIRE", "EARTH", "DIVINE") var attack_element_override: int = 0
@export var extra_damage_as_secondary: bool = true
@export var on_hit_buff: BuffDefinition = null
@export var pierces_magic_immune: bool = false
@export var target_mana_burn: float = 0.0
@export var target_max_mana_burn_ratio: float = 0.0
@export var mana_burn_damage_ratio: float = 0.8
@export var projectile_tint: Color = Color.WHITE
