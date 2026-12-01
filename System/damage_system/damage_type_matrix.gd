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

const MATRIX: Dictionary = {
	AttackElementType.NORMAL: {
		DefenseElementType.NORMAL: 1.00,
		DefenseElementType.METAL: 0.90,
		DefenseElementType.WOOD: 0.90,
		DefenseElementType.WATER: 0.90,
		DefenseElementType.FIRE: 0.90,
		DefenseElementType.EARTH: 0.90,
		DefenseElementType.HERO: 0.65,
	},
	AttackElementType.METAL: {
		DefenseElementType.NORMAL: 1.00,
		DefenseElementType.METAL: 1.00,
		DefenseElementType.WOOD: 1.35,
		DefenseElementType.WATER: 1.00,
		DefenseElementType.FIRE: 0.75,
		DefenseElementType.EARTH: 1.00,
		DefenseElementType.HERO: 0.75,
	},
	AttackElementType.WOOD: {
		DefenseElementType.NORMAL: 1.00,
		DefenseElementType.METAL: 0.75,
		DefenseElementType.WOOD: 1.00,
		DefenseElementType.WATER: 1.00,
		DefenseElementType.FIRE: 1.00,
		DefenseElementType.EARTH: 1.35,
		DefenseElementType.HERO: 0.75,
	},
	AttackElementType.WATER: {
		DefenseElementType.NORMAL: 1.00,
		DefenseElementType.METAL: 1.00,
		DefenseElementType.WOOD: 1.00,
		DefenseElementType.WATER: 1.00,
		DefenseElementType.FIRE: 1.35,
		DefenseElementType.EARTH: 0.75,
		DefenseElementType.HERO: 0.75,
	},
	AttackElementType.FIRE: {
		DefenseElementType.NORMAL: 1.00,
		DefenseElementType.METAL: 1.35,
		DefenseElementType.WOOD: 1.00,
		DefenseElementType.WATER: 0.75,
		DefenseElementType.FIRE: 1.00,
		DefenseElementType.EARTH: 1.00,
		DefenseElementType.HERO: 0.75,
	},
	AttackElementType.EARTH: {
		DefenseElementType.NORMAL: 1.00,
		DefenseElementType.METAL: 1.00,
		DefenseElementType.WOOD: 0.75,
		DefenseElementType.WATER: 1.35,
		DefenseElementType.FIRE: 1.00,
		DefenseElementType.EARTH: 1.00,
		DefenseElementType.HERO: 0.75,
	},
	AttackElementType.DIVINE: {
		DefenseElementType.NORMAL: 1.25,
		DefenseElementType.METAL: 1.25,
		DefenseElementType.WOOD: 1.25,
		DefenseElementType.WATER: 1.25,
		DefenseElementType.FIRE: 1.25,
		DefenseElementType.EARTH: 1.25,
		DefenseElementType.HERO: 1.00,
	},
}


static func get_multiplier(attack_type: int, defense_type: int) -> float:
	var row: Dictionary = MATRIX.get(attack_type, {})
	return float(row.get(defense_type, 1.0))
