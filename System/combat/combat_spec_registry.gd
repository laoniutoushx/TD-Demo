extends RefCounted
## Per-session static input to TDCombatWorld. Only run this at load time.
## IDs are local to one compiled catalog. 0 means unregistered. Row offsets
## are zero-based. Values precede all affix, wave, resistance and rule edits.
const SCHEMA := 1
const ENEMY_STRIDE := 20
const BUFF_STRIDE := 10
const MODIFIER_STRIDE := 4
const EFFECT_ROOT := "res://System/combat/effects/"

enum BuffFlags {
	EXPIRE_FIRST = 1, REFRESH_ALL = 2, CONSUME_MAX = 4, PIERCE_IMMUNE = 8,
	SCRIPT_REQUIRED = 16, CUES = 32,
	MOVE_SLOW = 64, BURN = 128, FIVE_DEITY_BURN = 256, CURSE = 512,
}

# Append-only ABI. The audit compares the set with AttributeService.
const ATTRIBUTES: Array[StringName] = [
	&"move_speed", &"attack_value", &"attack_rate", &"attack_range", &"max_health",
	&"max_mana", &"damage_dealt_mult", &"damage_taken_mult", &"shell_damage_mult",
	&"crit_chance", &"crit_multiplier", &"spell_crit_chance", &"spell_crit_multiplier",
	&"hit_chance", &"evasion_chance", &"splash_radius", &"attack_num", &"pierce_count",
	&"bounce_times", &"bounce_distance", &"cooldown_scale", &"boss_dmg", &"armor_pen",
	&"armor_amount", &"magic_resistance", &"magic_pen", &"crit_chance_resist",
	&"crit_damage_reduction", &"percent_hp_damage_resist", &"max_hit_hp_ratio",
	&"health_recove_rate_factor", &"health_regen_pct", &"mana_recove_rate_factor",
	&"strength", &"agility", &"spirit", &"constitution", &"element_power", &"exp_gain_mult",
	&"cast_range_bonus", &"cast_range_scale",
]

# The command family describes execution intent only. Declaring a family
# does not prove native runtime coverage, which must be measured separately.
const FAMILIES := {
	"hit": ["damage_effect", "aoe_burst_effect", "fan_cleave_effect", "line_pierce_spill_effect",
		"custom_formula_random_strike_effect", "frost_nova_effect", "war_stomp_effect",
		"sky_lightning_strike_effect", "splash_area_effect", "thunderclap_effect",
		"scream_pain_effect", "scream_wave_effect", "storm_hammer_effect", "time_lock_effect"],
	"pulse": ["meteor_barrage_effect", "blade_storm_spin_effect", "eye_of_the_storm_effect",
		"moon_starfall_effect", "starfall_effect", "plasma_field_effect", "tornado_fox_i_effect"],
	"sequence": ["forked_lightning_effect", "thunder_chain_effect", "extra_attack_effect",
		"omnislash_effect", "multicast_effect"],
	"status": ["acquire_buff_effect", "dispel_group_effect", "spread_buff_effect",
		"force_field_effect", "berserk_strength_effect", "modify_unit_pool_effect"],
	"area": ["area_effect_emitter", "classic_aura_effect", "spawn_zone_effect"],
	"motion": ["analytic_growth_effect", "analytic_mover_effect", "impale_line_effect",
		"ghost_ship_effect", "magnus_shockwave_effect", "projectile_mover", "path_pull_effect"],
	"script": ["build_tower_effect", "upgrade_tower_effect", "wave_clear_gold_effect",
		"modify_resource_effect", "reset_population_grace_effect", "cooldown_accelerate_effect",
		"reset_cooldowns_effect", "deity_support_effect", "mirror_image_effect",
		"critical_hit_effect", "evasion_effect"],
}

var enemy_rows := PackedFloat64Array()
var buff_rows := PackedFloat64Array()
var modifier_rows := PackedFloat64Array()
var errors := PackedStringArray()
var script_buffs := PackedStringArray()
var legacy_shields := PackedStringArray()
var effects_by_script := {}
var dynamic_paths := PackedStringArray()
var _enemies := {}
var _enemy_resources: Array[EnemyResource] = []
var _buffs := {}
var _ordered := {}
var _slow_specs := {}
var _groups := {}
var _policies := {}
var _seen := {}
var _effect_families := {}


func _init() -> void:
	for family in FAMILIES:
		for script_name in FAMILIES[family]:
			_effect_families[EFFECT_ROOT + script_name + ".gd"] = family


func enemy_id(resource: EnemyResource) -> int:
	return _enemies.get(resource, 0)


func enemy_resource(id: int) -> EnemyResource:
	return _enemy_resources[id - 1] if id > 0 and id <= _enemy_resources.size() else null


func buff_id(resource: BuffDefinition) -> int:
	return _buffs.get(resource, 0)


func ordered_id(definition: BuffDefinition, original: BuffDefinition = null) -> int:
	if definition.group_id == &"move_slow" and definition.modifiers.size() == 1 and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
		var variants: Dictionary = _slow_specs.get(original if original != null else definition, {})
		return variants.get(definition.modifiers[0].value, 0)
	return _ordered.get(definition, 0)


func group_id(key: StringName) -> int:
	return _groups.get(key, 0)


func _reset() -> void:
	enemy_rows.clear()
	buff_rows.clear()
	modifier_rows.clear()
	script_buffs.clear()
	legacy_shields.clear()
	dynamic_paths.clear()
	effects_by_script.clear()
	_groups.clear()
	_policies.clear()
	_enemies.clear()
	_enemy_resources.clear()
	_buffs.clear()
	_ordered.clear()
	_slow_specs.clear()
	_seen.clear()


func compile_waves(waves: Array, extra_roots: Array = []) -> bool:
	# Anonymous campaign clones have no resource_path. Keep authored wave and
	# spawner order. Legacy spawners use the same name lookup as EnemySpawner.
	errors.clear()
	_reset()
	for i in waves.size():
		if not waves[i] is WaveResource:
			errors.append("waves[%d] expected WaveResource" % i)
			continue
		_visit(waves[i], "waves[%d]" % i)
	# Runtime-selected bundles (e.g. enemy auras) follow the complete
	# wave graph so changing the optional pool never renumbers wave rows.
	for i in extra_roots.size():
		_visit(extra_roots[i] as Resource, "extra_roots[%d]" % i)
	# A script expiry action cannot be submitted to the autonomous timer.
	# Give its numeric layer a distinct ID only for ordered settlement.
	for b: BuffDefinition in _buffs:
		if b.group_id == &"move_slow" and b.stacking == CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE and (
				b.modifiers.size() == 1 and b.modifiers[0].attribute == &"move_speed"
				and b.modifiers[0].op in [CombatTypes.ModOp.MULTIPLY, CombatTypes.ModOp.PERCENT_ADD]
				and not b.modifiers[0].affects_base and b.controls.is_empty()
				and (int(buff_rows[(buff_id(b) - 1) * BUFF_STRIDE + 7]) & ~BuffFlags.CURSE) == BuffFlags.MOVE_SLOW):
			var start := (buff_id(b) - 1) * BUFF_STRIDE
			var row := buff_rows.slice(start, start + BUFF_STRIDE)
			# All resisted variants participate in one strongest-wins group.
			row[0] = _groups.size() + group_id(b.group_id)
			if b.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
				buff_rows.append_array(row)
				_ordered[b] = int(buff_rows.size() / BUFF_STRIDE)
			elif b.lifetime_mode == CombatTypes.LifetimeMode.TIMED:
				var variants: Dictionary = _slow_specs.get(b, {})
				_slow_specs[b] = variants
				for enemy in _enemy_resources:
					var tier := 2 if enemy.is_boss else int(enemy.population_weight >= 2)
					var resist: float = clampf(enemy.slow_resist, 0.0, 0.95) if enemy.slow_resist >= 0 else BuffService.ENEMY_RESISTANCE[tier]
					var value := b.modifiers[0].value
					if b.modifiers[0].op == CombatTypes.ModOp.MULTIPLY and value < 1.0:
						value = lerpf(value, 1.0, resist)
					if variants.has(value):
						continue
					var orig := int(row[8]) * MODIFIER_STRIDE
					var mod := modifier_rows.slice(orig, orig + MODIFIER_STRIDE)
					mod[2] = value
					row[8] = int(modifier_rows.size() / MODIFIER_STRIDE)
					modifier_rows.append_array(mod)
					buff_rows.append_array(row)
					variants[value] = int(buff_rows.size() / BUFF_STRIDE)
			continue
		var freeze := b.group_id == &"frost_stun" and b.stacking == CombatTypes.StackingPolicy.LONGEST_REMAINING and (
			b.controls.has(&"CanMove") and b.modifiers.is_empty())
		if ((not freeze and b.group_id not in [&"doom_mark", &"chrono_slow", &"faerie_fire", &"weak_curse"])
				or b.get_script() != BuffDefinition or b.lifetime_mode != CombatTypes.LifetimeMode.TIMED
				or (not freeze and (b.stacking != CombatTypes.StackingPolicy.REFRESH or b.modifiers.is_empty()
					or not b.controls.is_empty())) or b.duration <= 0.0 or not b.cues.is_empty()
				or not b.periodic_effects.is_empty() or not b.on_owner_death_effects.is_empty()
				or not b.max_stack_effects.is_empty() or not b.detonate_effects.is_empty()
				or b.status_meta_flag != &"" or b.hitch_share_ratio != 0.0
				or b.mana_shield_absorb_ratio != 0.0 or b.damage_threshold_to_detonate != 0.0):
			continue
		var offset := (buff_id(b) - 1) * BUFF_STRIDE
		var numeric := buff_rows.slice(offset, offset + BUFF_STRIDE)
		numeric[0] = _groups.size() + group_id(b.group_id)
		numeric[7] = int(numeric[7]) & ~BuffFlags.SCRIPT_REQUIRED
		buff_rows.append_array(numeric)
		_ordered[b] = int(buff_rows.size() / BUFF_STRIDE)
	return _finish()


func compile_resources(roots: Array) -> bool:
	# Traverse named roots in lexical path order, anonymous roots in caller
	# order. No ObjectID, runtime hash or random stream participates in IDs.
	errors.clear()
	_reset()
	var named := {}
	var anonymous := []
	for i in roots.size():
		var root := roots[i] as Resource
		if root == null:
			errors.append("roots[%d] expected Resource" % i)
		elif root.resource_path.is_empty():
			anonymous.append(root)
		elif named.has(root.resource_path) and named[root.resource_path] != root:
			errors.append(root.resource_path + " multiple definitions with same resource path")
		else:
			named[root.resource_path] = root
	var paths := named.keys()
	paths.sort()
	for path in paths:
		_visit(named[path], path)
	for i in anonymous.size():
		_visit(anonymous[i], "anonymous[%d]" % i)
	return _finish()


func _finish() -> bool:
	_seen.clear()
	if not errors.is_empty():
		# Never expose partially valid offsets after rejecting a catalog.
		_reset()
		return false
	return true


func _visit(resource: Resource, path: String) -> void:
	if resource == null:
		errors.append(path + " missing resource")
		return
	if resource.get_script() == null or _seen.has(resource):
		return
	_seen[resource] = true
	if not resource.resource_path.is_empty():
		path = resource.resource_path
	if resource is WaveResource:
		for i in resource.enemy_spawner_resource.size():
			_visit(resource.enemy_spawner_resource[i], "%s.spawner[%d]" % [path, i])
		return
	if resource is EnemySpawnerResource:
		var enemy: EnemyResource = resource.enemy_resource
		if enemy == null and not resource.enemy_res_name.is_empty():
			var uri := "res://Unit/enemy/resources/%s.tres" % resource.enemy_res_name
			if ResourceLoader.exists(uri):
				enemy = load(uri) as EnemyResource
				dynamic_paths.append(uri)
		_visit(enemy, path + ".enemy_resource")
		return
	if resource is EnemyResource:
		_compile_enemy(resource, path)
	elif resource is BuffDefinition:
		_compile_buff(resource, path)
	elif resource is EffectDefinition:
		_check_effect(resource, path)
	# Follow exported Resource properties, including inline phases and
	# embedded buffs. Do not walk model nodes, imported meshes or animations.
	for prop: Dictionary in resource.get_property_list():
		if (prop.usage & PROPERTY_USAGE_STORAGE) == 0 or (prop.usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		if prop.type in [TYPE_OBJECT, TYPE_ARRAY, TYPE_DICTIONARY]:
			_visit_value(resource.get(prop.name), path + "." + String(prop.name))


func _visit_value(value: Variant, path: String) -> void:
	if value is Resource:
		_visit(value, path)
	elif value is Array:
		for i in value.size():
			if value[i] is Resource:
				_visit(value[i], "%s[%d]" % [path, i])
	elif value is Dictionary:
		# Resource-keyed drop tables are serialized in insertion order.
		for key in value:
			if key is Resource:
				_visit(key, path + ".key")
			if value[key] is Resource:
				_visit(value[key], path + ".value")


func _compile_enemy(e: EnemyResource, path: String) -> void:
	var row := PackedFloat64Array([
		e.max_health, e.max_mana, e.move_speed, e.armor_amount, e.magic_resistance,
		e.armor_shell, e.shield, e.health_recove_rate_factor, e.health_regen_pct,
		e.mana_recove_rate_factor, e.crit_chance_resist, e.crit_damage_reduction,
		e.percent_hp_damage_resist, e.max_hit_hp_ratio, e.defense_element_type,
		e.population_weight, int(e.use_layered_defense), int(e.is_boss), e.tree_damage, e.turn_speed,
	])
	for i in row.size():
		if not is_finite(row[i]):
			errors.append("%s non-finite enemy field %d" % [path, i])
	if e.max_health <= 0 or e.max_mana < 0 or e.move_speed < 0 or e.armor_shell < 0 or e.shield < 0 or e.population_weight <= 0:
		errors.append(path + " invalid health, mana, speed, shell, shield or population weight")
	_enemies[e] = _enemies.size() + 1
	_enemy_resources.append(e)
	enemy_rows.append_array(row)


func _compile_buff(b: BuffDefinition, path: String) -> void:
	if b.modifiers.has(null):
		errors.append(path + " missing attribute modifier")
		return
	for error in CombatCompiler.validate_buff(b).errors:
		errors.append("%s.%s %s" % [path, error.path, error.message])
	var key := b.group_id if b.group_id != &"" else b.buff_id
	if not _groups.has(key):
		_groups[key] = _groups.size() + 1
		_policies[key] = b.stacking
	elif _policies[key] != b.stacking:
		errors.append("%s incompatible stacking policy in group %s" % [path, key])
	# Shipped mana shields serialize 2 (owner lifetime), which predates
	# CombatTypes.LifetimeMode. Preserve its existing script-owned behavior.
	var persistent_shield := int(b.lifetime_mode) == 2 and key == &"mana_shield" and b.mana_shield_absorb_ratio > 0.0
	if persistent_shield:
		legacy_shields.append(path)
	if (not is_finite(b.duration) or b.duration < 0.0 or not is_finite(b.period) or b.period < 0.0
			or (not b.periodic_effects.is_empty() and b.period <= 0.0) or b.max_stacks <= 0
			or b.max_stacks >= 4294967295
			or (b.lifetime_mode not in CombatTypes.LifetimeMode.values() and not persistent_shield)
			or b.stacking not in CombatTypes.StackingPolicy.values()):
		errors.append(path + " invalid buff timer, lifetime or stacking policy")
	if (not is_finite(b.mana_shield_absorb_ratio) or b.mana_shield_absorb_ratio < 0.0 or b.mana_shield_absorb_ratio > 1.0
			or not is_finite(b.mana_shield_mana_cost) or not is_finite(b.mana_shield_damage_blocked)
			or (b.mana_shield_absorb_ratio > 0 and (b.mana_shield_mana_cost < 0 or b.mana_shield_damage_blocked <= 0))
			or not is_finite(b.damage_threshold_to_detonate) or not is_finite(b.hitch_share_ratio)):
		errors.append(path + " invalid shield, detonation or sharing ratio")
	var flags := 0
	if b.expire_before_periodic_tick:
		flags |= BuffFlags.EXPIRE_FIRST
	if b.refresh_all_stacks_on_apply:
		flags |= BuffFlags.REFRESH_ALL
	if b.consume_on_max_stacks:
		flags |= BuffFlags.CONSUME_MAX
	if b.pierces_magic_immune:
		flags |= BuffFlags.PIERCE_IMMUNE
	if not b.cues.is_empty():
		flags |= BuffFlags.CUES
	if key == &"move_slow":
		flags |= BuffFlags.MOVE_SLOW
	if "burn" in String(key).to_lower() or "burn" in String(b.buff_id).to_lower():
		flags |= BuffFlags.BURN
	if key == &"five_deity_burn":
		flags |= BuffFlags.FIVE_DEITY_BURN
	if &"curse" in b.tags:
		flags |= BuffFlags.CURSE
	if (b.get_script() != BuffDefinition or not b.periodic_effects.is_empty() or not b.max_stack_effects.is_empty()
			or not b.on_owner_death_effects.is_empty() or not b.on_expire_effects.is_empty()
			or not b.detonate_effects.is_empty() or b.status_meta_flag != &"" or b.mana_shield_absorb_ratio != 0.0
			or b.hitch_share_ratio != 0.0 or b.damage_threshold_to_detonate != 0.0 or key == &"item_affix"):
		flags |= BuffFlags.SCRIPT_REQUIRED
	var mask := 0
	for capability in b.controls:
		var bit := ControlService.KNOWN_CAPABILITIES.find(capability)
		if bit < 0 or mask & (1 << bit):
			flags |= BuffFlags.SCRIPT_REQUIRED
		else:
			mask |= 1 << bit
	var first := int(modifier_rows.size() / MODIFIER_STRIDE)
	for m in b.modifiers:
		var attr := ATTRIBUTES.find(m.attribute) + 1
		if attr == 0 or m.get_script() != AttributeModifierDef:
			flags |= BuffFlags.SCRIPT_REQUIRED
		if m.attribute == &"" or not is_finite(m.value) or m.op not in CombatTypes.ModOp.values():
			errors.append(path + " invalid modifier " + String(m.attribute))
		var base := m.affects_base or AttributeService.BASE_GROUP_IDS.has(key)
		modifier_rows.append_array(PackedFloat64Array([attr, m.op, m.value, int(base)]))
	if flags & BuffFlags.SCRIPT_REQUIRED:
		script_buffs.append(path)
	_buffs[b] = _buffs.size() + 1
	buff_rows.append_array(PackedFloat64Array([
		_groups[key], b.lifetime_mode, b.duration, b.period, b.stacking, b.max_stacks,
		mask, flags, first, b.modifiers.size(),
	]))


func _check_effect(effect: EffectDefinition, path: String) -> void:
	var script_path: String = effect.get_script().resource_path
	if not _effect_families.has(script_path):
		errors.append(path + " unclassified combat effect " + script_path)
		return
	effects_by_script[script_path] = int(effects_by_script.get(script_path, 0)) + 1
	for prop: Dictionary in effect.get_property_list():
		if (prop.usage & PROPERTY_USAGE_STORAGE) == 0 or (prop.usage & PROPERTY_USAGE_SCRIPT_VARIABLE) == 0:
			continue
		if prop.type not in [TYPE_INT, TYPE_FLOAT]:
			continue
		var value := float(effect.get(prop.name))
		if not is_finite(value):
			errors.append("%s.%s non-finite numeric field" % [path, prop.name])
		if prop.name in [&"wave_interval", &"strike_interval", &"tick_interval", &"base_interval", &"repeat_interval"] and value <= 0.0:
			errors.append("%s.%s expected a positive interval" % [path, prop.name])
		if prop.name in [&"radius", &"max_targets", &"max_active_per_owner", &"period", &"reconcile_interval"] and value < 0.0:
			errors.append("%s.%s expected a non-negative bound" % [path, prop.name])
	if script_path == EFFECT_ROOT + "spawn_zone_effect.gd":
		if effect.duration <= 0.0 or (not effect.periodic_effects.is_empty() and effect.period <= 0.0):
			errors.append(path + " invalid zone lifetime or periodic interval")
	elif script_path == EFFECT_ROOT + "splash_area_effect.gd":
		_check_immediate_chain(effect, {}, path)
	elif script_path == EFFECT_ROOT + "spread_buff_effect.gd" and effect.buff_definition == null:
		var uri := String(effect.buff_resource_path)
		var source := load(uri) as BuffDefinition if not uri.is_empty() and ResourceLoader.exists(uri) else null
		if source == null:
			errors.append(path + " unresolved spread buff " + uri)
		else:
			dynamic_paths.append(uri)
			_visit(source, uri)


func _check_immediate_chain(effect: EffectDefinition, active: Dictionary, path: String) -> void:
	# Splash invokes each child synchronously. Owner-death spread, by contrast,
	# is bounded by live units and must not be mistaken for this recursion.
	if active.has(effect):
		errors.append(path + " recursive synchronous splash effect")
		return
	active[effect] = true
	for child in effect.sub_effects:
		if child == null:
			errors.append(path + " missing splash effect")
		elif child.get_script().resource_path == EFFECT_ROOT + "splash_area_effect.gd":
			_check_immediate_chain(child, active, path)
	active.erase(effect)


func inventory() -> Dictionary:
	return {
		"schema": SCHEMA, "enemies": _enemies.size(), "buffs": _buffs.size(),
		"groups": _groups.size(), "modifiers": int(modifier_rows.size() / MODIFIER_STRIDE),
		"script_buffs": Array(script_buffs), "legacy_shields": Array(legacy_shields),
		"effect_families": _effect_families,
		"effect_instances": effects_by_script, "dynamic_paths": Array(dynamic_paths),
	}
