class_name DamageTypeMatrix
extends RefCounted

enum AttackElementType {
	NORMAL = 0,
	METAL = 1,
	WOOD = 2,
	WATER = 3,
	FIRE = 4,
	EARTH = 5,
	DIVINE = 6,
}

enum DefenseElementType {
	NORMAL = 0,
	METAL = 1,
	WOOD = 2,
	WATER = 3,
	FIRE = 4,
	EARTH = 5,
	HERO = 6,
}

const ELEMENT_COUNT := 7
static var _matrix := PackedFloat64Array([
	1.00, 0.90, 0.90, 0.90, 0.90, 0.90, 0.65, # NORMAL
	1.00, 1.00, 1.35, 1.00, 0.75, 1.00, 0.75, # METAL
	1.00, 0.75, 1.00, 1.00, 1.00, 1.35, 0.75, # WOOD
	1.00, 1.00, 1.00, 1.00, 1.35, 0.75, 0.75, # WATER
	1.00, 1.35, 1.00, 0.75, 1.00, 1.00, 0.75, # FIRE
	1.00, 1.00, 0.75, 1.35, 1.00, 1.00, 0.75, # EARTH
	1.25, 1.25, 1.25, 1.25, 1.25, 1.25, 1.00, # DIVINE
])


static func emission_matrix() -> PackedFloat64Array:
	return _matrix


static func get_multiplier(attack_type: int, defense_type: int) -> float:
	if attack_type < 0 or attack_type >= ELEMENT_COUNT or defense_type < 0 or defense_type >= ELEMENT_COUNT:
		return 1.0
	return _matrix[attack_type * ELEMENT_COUNT + defense_type]
