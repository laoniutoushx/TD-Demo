extends RefCounted
## A reusable transition record. Never retain fields across calls. Read before
## creating a proxy or applying the elected aura (which may buff its owner).
## A rejected roll consumes no state from any of the three random streams.
const RandomStream = preload("res://System/combat/combat_rng.gd")
const UUID = preload("res://Scripts/utils/uuid.gd")
const GROWTH_KEYS := ["str", "agi", "spi", "con"]

var fields := PackedFloat64Array()
var base_speed := 0.0
var base_armor := 0.0
var base_magic_resistance := 0.0
var base_health_regen_pct := 0.0
var evasion_chance := 0.0
var strength := 0.0
var agility := 0.0
var spirit := 0.0
var constitution := 0.0
var unit_uid := ""
var money_reward := 0
var wood_reward := 0
var score_reward := 0
var aura: ModifierBundle
var regen_affix := false
var splitter := false
var wave_jammer := false
var rejected: StringName = &""
var _models := {}


func _init() -> void:
	fields.resize(20)


func _has_standard_root(scene: PackedScene) -> bool:
	if _models.has(scene):
		return _models[scene]
	var state := scene.get_state()
	var valid := false
	if state != null and state.get_node_count() > 0 and state.get_node_type(0) == &"Node3D":
		for i in state.get_node_property_count(0):
			if state.get_node_property_name(0, i) == &"script":
				valid = state.get_node_property_value(0, i) == Enemy
				break
	_models[scene] = valid
	return valid


func reason(enemy: EnemyResource, wave: int, threat: String, campaign := true,
		template: EnemyResource = null) -> StringName:
	if enemy == null or enemy.get_script() != EnemyResource:
		return &"resource_script"
	if enemy.is_boss:
		return &"boss"
	if wave < 0 or &"trial_healing" in enemy.tags or &"trial_jam" in enemy.tags:
		return &"trial_or_resource_wave"
	# Both kinds are created on a live path by WaveManager. A split child
	# skips threat and aura draws and retains the parent's current lane.
	if template != null:
		if (enemy.clz_name not in ["boss_summon_add", "splitter_child"]
				or enemy.clz_name != template.clz_name or enemy.model_path != template.model_path
				or enemy.population_weight != 1 or not enemy.affixes.is_empty()):
			return &"minion_template"
	elif enemy.clz_name in ["boss_summon_add", "splitter_child"]:
		return &"summon"
	if not enemy.initial_buffs.is_empty():
		return &"initial_buffs"
	if not enemy.item_metas.is_empty():
		return &"items"
	# A custom drop table uses the chest script and its own RNG. It must
	# never enter the ordinary roll_drop_at branch on a handle.
	if not enemy.drop_item_metas.is_empty():
		return &"custom_drops"
	if not enemy.skill_metas.is_empty():
		return &"skills"
	if enemy.model_path == null or not _has_standard_root(enemy.model_path):
		return &"model_script"
	for affix in enemy.affixes:
		if affix not in [&"swift", &"haste", &"armored", &"regen", &"splitter"]:
			return &"affix"
	if campaign and threat not in ["", "冲锋", "重甲", "破阵", "再生", "护卫", "魔抗"]:
		return &"threat"
	return &""


func _valid_aura(bundle: ModifierBundle) -> bool:
	# The adapter only chooses the emitter. Its caller must own the
	# associated presentation and reconcile the passive zone immediately.
	if (bundle == null or bundle.get_script() != ModifierBundle or bundle.aura_buff == null
			or not bundle.stat_modifiers.is_empty() or not bundle.control_locks.is_empty()
			or not bundle.trigger_rules.is_empty() or bundle.item_slot_unlock_bonus != 0
			or bundle.unlock_all_item_slots or not is_finite(bundle.aura_radius)):
		return false
	var selector := bundle.aura_selector
	return (selector != null and selector.get_script() == TargetSelector
		and selector.team == CombatTypes.TeamFilter.ALLY and not selector.exclude_source
		and selector.require_alive and selector.required_tags.is_empty() and selector.max_targets == 0
		and bundle.aura_buff.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT)


## Generated minions never elect an aura. Only a boss summon receives
## this wave's threat. The scripted split path still rolls the four stats.
func roll_minion(template: EnemyResource, enemy: EnemyResource, wave: int, threat: String, suppress: float) -> bool:
	return roll(enemy, wave, "" if enemy.clz_name == &"splitter_child" else threat,
		true, suppress, 0.0, 0, [], null, template)


func roll(enemy: EnemyResource, wave: int, threat: String, campaign: bool, suppress: float,
		aura_chance: float, aura_min_wave: int, auras: Array, battle_rng: RandomNumberGenerator,
		template: EnemyResource = null) -> bool:
	rejected = reason(enemy, wave, threat, campaign, template)
	aura = null
	if rejected != &"":
		return false
	var combat_rng := RandomStream.current
	var choose := aura_chance > 0.0 and wave >= aura_min_wave and not auras.is_empty()
	if combat_rng == null or (choose and battle_rng == null):
		rejected = &"missing_rng"
		return false
	if not is_finite(suppress) or not is_finite(aura_chance):
		rejected = &"invalid_wave_stats"
		return false
	if choose:
		# Reject the whole pool before drawing. Never change probability by
		# removing unrepresentable options or falling back after a draw.
		for candidate in auras:
			if not (candidate is ModifierBundle) or not _valid_aura(candidate):
				rejected = &"aura_bundle"
				return false

	# BaseUnit._ready / clazz_init. Keep UUID generation on its own stream.
	unit_uid = UUID.v4_rng(BaseUnit._uid_rng)
	strength = _roll_stat(combat_rng, enemy.strength_range)
	agility = _roll_stat(combat_rng, enemy.agility_range)
	spirit = _roll_stat(combat_rng, enemy.spirit_range)
	constitution = _roll_stat(combat_rng, enemy.constitution_range)
	# UnitRuntime rolls growth before BaseUnit turns leveling off for enemies.
	# Preserve these calls even though the values won't survive that step.
	if enemy.can_level_up:
		for key in GROWTH_KEYS:
			var limits: Variant = enemy.growth_rate_ranges.get(key)
			if limits is Vector2:
				combat_rng.randf_range(limits.x, limits.y)

	# UnitSystem's factory initializes remaining shell and shield separately.
	# Enemies do not mount the ally-only four-stat modifiers.
	fields[0] = enemy.max_health
	fields[1] = enemy.max_mana
	fields[2] = enemy.move_speed
	fields[3] = enemy.armor_amount
	fields[4] = enemy.magic_resistance
	fields[5] = maxf(0.0, enemy.armor_shell)
	fields[6] = maxf(0.0, enemy.shield)
	fields[7] = enemy.health_recove_rate_factor
	fields[8] = enemy.health_regen_pct
	fields[9] = enemy.mana_recove_rate_factor
	fields[10] = enemy.crit_chance_resist
	fields[11] = enemy.crit_damage_reduction
	fields[12] = enemy.percent_hp_damage_resist
	fields[13] = enemy.max_hit_hp_ratio
	fields[14] = enemy.defense_element_type
	fields[15] = enemy.population_weight
	fields[16] = int(enemy.use_layered_defense)
	fields[17] = int(enemy.is_boss)
	fields[18] = enemy.tree_damage
	fields[19] = enemy.turn_speed
	base_speed = enemy.move_speed
	base_armor = enemy.armor_amount
	base_magic_resistance = enemy.magic_resistance
	base_health_regen_pct = enemy.health_regen_pct
	evasion_chance = 0.0
	regen_affix = &"regen" in enemy.affixes
	splitter = &"splitter" in enemy.affixes
	wave_jammer = false
	money_reward = enemy.money_reward
	wood_reward = enemy.wood_reward
	score_reward = enemy.score_reward

	# Enemy._apply_initial_affixes uses this order even if the resource
	# lists its affixes in a different order or repeats a tag.
	if &"swift" in enemy.affixes:
		fields[2] *= 1.35
		base_speed *= 1.35
		evasion_chance = 0.15
	if &"haste" in enemy.affixes:
		fields[2] *= 1.25
		base_speed *= 1.25
	if &"armored" in enemy.affixes:
		fields[3] += 20.0

	# WaveManager.register_enemy modifies current values only. In particular,
	# the next AttributeService recalculation still starts from base_speed.
	if campaign:
		match threat:
			"冲锋":
				fields[2] *= 1.15
			"重甲":
				fields[3] += 8.0
			"破阵":
				wave_jammer = enemy.population_weight >= 2
			"再生":
				fields[8] += 0.01
			"护卫":
				if enemy.population_weight >= 2:
					fields[6] += fields[0] * 0.10
			"魔抗":
				fields[4] += 0.10
		wood_reward = int(enemy.population_weight >= 2)
	var suppression := clampf(suppress, 0.0, 0.75)
	if suppression > 0.0 and fields[5] > 0.0:
		fields[5] *= 1.0 - suppression
	if choose:
		var chance := clampf(aura_chance + float(maxi(0, wave - aura_min_wave)) * 0.002, 0.0, 0.22)
		if battle_rng.randf() < chance:
			aura = auras[battle_rng.randi_range(0, auras.size() - 1)]
			if money_reward > 0:
				money_reward = maxi(money_reward + 2, roundi(float(money_reward) * 1.25))
	return true


static func _roll_stat(rng: RandomNumberGenerator, limits: Vector2) -> float:
	return snappedf(rng.randf_range(limits.x, limits.y), 0.1)
