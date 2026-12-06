extends RefCounted

const ContentRegistry = preload("res://System/combat/content_registry.gd")
const Support = preload("res://System/combat/effects/deity_support_effect.gd")
const Burst = preload("res://System/combat/effects/aoe_burst_effect.gd")
const MeteorBarrage = preload("res://System/combat/effects/meteor_barrage_effect.gd")
const ELEMENTS := {&"thunder": 1, &"wood": 2, &"frost": 3, &"flame": 4, &"earth": 5}
const EXISTING := {
	&"thunder": ["leizhenzi_chain", "leizhenzi_arc", "", "leizhenzi_crit_arc", "leizhenzi_stun", "leizhenzi_blitz_strike", "leizhenzi_god"],
	&"frost": ["gonggong_chill", "gonggong_erode", "", "gonggong_tide", "gonggong_frost_shatter", "gonggong_wave_rewind", "gonggong_buzhou"],
	&"flame": ["zhurong_ember", "zhurong_melt", "zhurong_spread", "", "zhurong_corpse_blast", "zhurong_inferno", "command_bloodlust_frenzy"],
	&"earth": ["houtu_armor_corrode", "houtu_shell", "houtu_steadfast", "houtu_suppress", "houtu_slot_expand", "houtu_kunyu", "houtu_soul_hitch"],
}
const WOOD_STATS := [
	["qing_teng", "青藤新芽", "damage_dealt_mult", [0.04, 0.07, 0.10]],
	["sheng_xi", "生生不息", "mana_recove_rate_factor", [0.05, 0.08, 0.12]],
	["gen_mai", "根脉敷护", "health_recove_rate_factor", [0.08, 0.12, 0.16]],
	["feng_nian", "丰年", "", [1.0, 2.0, 3.0]],
	["chan_gen", "缠根", "", [0.5, 0.75, 1.0]],
	["hua_yu", "花雨", "", [0.06, 0.09, 0.12]],
	["chun_sheng", "春生", "", [0.06, 0.09, 0.12]],
]


static func cards() -> Array[TacticalCardDefinition]:
	var result: Array[TacticalCardDefinition] = []
	for god in EXISTING:
		var ids: Array = EXISTING[god]
		for index in ids.size():
			var id: String = ids[index]
			var card: TacticalCardDefinition
			if id.is_empty():
				match god:
					&"thunder": card = _attribute("lei_wen", "雷纹破甲", &"armor_pen", [0.02, 0.03, 0.04])
					&"frost": card = _attribute("hui_lan", "回澜", &"cooldown_scale", [-0.03, -0.05, -0.07])
					&"flame": card = _attribute("huo_shi", "火势", &"splash_radius", [0.03, 0.05, 0.07])
			else:
				card = ContentRegistry.get_blessing(StringName(id)).duplicate(true)
			_mark(card, god, index)
			if god == &"thunder" and id == "leizhenzi_chain":
				card.rank_values.assign([0.0, 0.05, 0.10])
			if god == &"thunder" and index >= 4 or id in ["gonggong_frost_shatter", "zhurong_spread", "zhurong_corpse_blast", "houtu_slot_expand"]:
				card.card_scope = TacticalCardDefinition.CardScope.TARGET_UNIT
				card.target_element = 0
			_tune_existing(card, id)
			if card.card_id == &"houtu_slot_expand":
				card.desc = "指定防御塔额外解锁 +1 / +2 / +3 装备栏（不超过该塔上限）。"
			if card.card_id == &"huo_shi":
				card.bundle.stat_modifiers = []
				card.desc = "火系塔范围技能半径 +3% / +5% / +7%。"
			if card.card_id == &"lei_wen":
				card.target_element = 1
				card.rank_values.assign([-2.0, -3.0, -4.0])
				_set_debuff(card, &"armor_amount", -2.0, 3.0)
			_apply_overrides(card)
			result.append(card)
	for index in WOOD_STATS.size():
		var spec: Array = WOOD_STATS[index]
		var card := _attribute(spec[0], spec[1], StringName(spec[2]), spec[3])
		match index:
			0:
				card.desc = "木系塔技能伤害增加 4% / 7% / 10%。"
				card.bundle.stat_modifiers = []
			1:
				card.desc = "木系塔法力回复速率增加 5% / 8% / 12%。"
			2:
				card.desc = "木系塔治疗与护盾支援效果增强 8% / 12% / 16%。"
				card.bundle.stat_modifiers = []
			3:
				card.desc = "每波清场额外获得 1 / 2 / 3 木材。"
				card.bundle = null
				card.global_stat_deltas[&"wave_bonus_wood"] = 1.0
				card.level_scale_per_stack = 1.0
			4:
				card.desc = "每第 5 次主命中缠根，减速 18%。"
				card.card_scope = TacticalCardDefinition.CardScope.TARGET_UNIT
				_set_debuff(card, &"move_speed", -0.18, 0.5, 5)
			5:
				_set_support_command(card, "jumang_flower_rain", 24.0, 0.06)
			6:
				card.desc = "每波首次破壳后为附近两座塔回复法力。"
				card.card_scope = TacticalCardDefinition.CardScope.TARGET_UNIT
				var effect := Support.new()
				effect.mode = &"mana"
				effect.amount = 0.06
				effect.nearby_limit = 2
				var rule := _rule(card, &"on_shell_broken", effect)
				rule.max_triggers_per_wave = 1
				var elite := RuleCondition.new()
				elite.kind = RuleCondition.Kind.TARGET_IS_ELITE_OR_BOSS
				rule.conditions.append(elite)
		_mark(card, &"wood", index)
		_apply_overrides(card)
		result.append(card)
	for legacy in ContentRegistry.get_blessings():
		if legacy.pantheon == &"fate" or legacy.is_duo_boon or legacy.is_chaos_boon:
			var special := legacy.duplicate() as TacticalCardDefinition
			special.min_wave = 6
			special.extra_blessing = true
			special.required_pantheons = {}
			result.append(special)
	return result


static func _mark(card: TacticalCardDefinition, god: StringName, index: int) -> void:
	card.pantheon = god
	card.core_blessing = true
	card.unique_per_run = false
	card.max_stacks = 3
	card.min_wave = 0 if index < 4 else 6
	if card.card_scope == TacticalCardDefinition.CardScope.GLOBAL_RULE and card.bundle != null and not card.bundle.stat_modifiers.is_empty():
		card.target_element = int(ELEMENTS[god])


static func _apply_overrides(card: TacticalCardDefinition) -> void:
	var overrides: Dictionary = ItemSystem.Balance.section("deities").get("card_overrides", {}).get(String(card.card_id), {})
	if overrides.get("rank_values") is Array:
		card.rank_values.assign(overrides.rank_values)
	if card.grant_skill_meta != null and card.grant_skill_meta.has_meta(&"five_deity_rank_property"):
		var skill := card.grant_skill_meta as SkillMetaResource
		var property: StringName = skill.get_meta(&"five_deity_rank_property")
		skill.set_meta(&"five_deity_amounts", card.rank_values.duplicate())
		var phase0: PhaseDefinition = skill.ability_definition.phases[0]
		var target_eff: EffectDefinition = phase0.on_enter[0] if not phase0.on_enter.is_empty() else (phase0.sustained[0] if not phase0.sustained.is_empty() else null)
		if target_eff != null:
			target_eff.set(property, card.rank_values[0])
	card.min_wave = int(overrides.get("min_wave", card.min_wave))


static func _attribute(id: String, title: String, attribute: StringName, ranks: Array) -> TacticalCardDefinition:
	var card := TacticalCardDefinition.new()
	card.card_id = StringName(id)
	card.title = title
	card.desc = "%s · Lv.1–3：%s" % [title, str(ranks)]
	card.rank_values.assign(ranks)
	card.bundle = ModifierBundle.new()
	card.bundle.bundle_id = card.card_id
	if attribute != &"":
		var modifier := AttributeModifierDef.new()
		modifier.attribute = attribute
		modifier.op = CombatTypes.ModOp.PERCENT_ADD
		modifier.value = float(ranks[0])
		card.bundle.stat_modifiers.append(modifier)
	return card


static func _rule(card: TacticalCardDefinition, event: StringName, effect: EffectDefinition) -> TriggerRuleDefinition:
	var rule := TriggerRuleDefinition.new()
	rule.rule_id = card.card_id
	rule.event_name = event
	rule.match_owner_role = 1
	rule.ignore_secondary_events = true
	rule.effects.assign([effect])
	card.bundle.trigger_rules.append(rule)
	return rule


static func _slow_multiplier(value: float) -> float:
	return clampf(1.0 + value if value <= 0.0 else value, 0.1, 1.0)


static func _set_debuff(card: TacticalCardDefinition, attribute: StringName, amount: float, seconds: float, every: int = 0) -> void:
	card.bundle = ModifierBundle.new()
	card.bundle.bundle_id = card.card_id
	var buff := BuffDefinition.new()
	buff.buff_id = card.card_id
	buff.group_id = &"move_slow" if attribute == &"move_speed" else card.card_id
	buff.duration = seconds
	if attribute == &"move_speed":
		buff.stacking = CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE
		buff.tags.assign([&"slow"])
	var modifier := AttributeModifierDef.new()
	modifier.attribute = attribute
	modifier.op = CombatTypes.ModOp.MULTIPLY if attribute == &"move_speed" else CombatTypes.ModOp.FLAT_ADD
	modifier.value = _slow_multiplier(amount) if attribute == &"move_speed" else amount
	buff.modifiers.append(modifier)
	var effect := AcquireBuffEffect.new()
	effect.buff_definition = buff
	effect.persist_after_phase = true
	_rule(card, &"on_primary_hit", effect).every_n_events = every


static func _set_support_command(card: TacticalCardDefinition, id: String, cooldown: float, fraction: float) -> void:
	card.card_scope = TacticalCardDefinition.CardScope.COMMAND_SKILL
	card.bundle = null
	var effect := Support.new()
	effect.mode = &"shield"
	effect.amount = fraction
	_set_command(card, id, "effect/force_field.tres", cooldown, effect, &"amount")
	card.desc = "为附近友塔施加持续 4 秒的生命比例护盾。"


static func _set_command(card: TacticalCardDefinition, id: String, template: String, cooldown: float, effect: EffectDefinition, rank_property: StringName, sustained: bool = false, phase_duration: float = 0.05) -> void:
	card.card_scope = TacticalCardDefinition.CardScope.COMMAND_SKILL
	card.bundle = null
	var skill := load("res://System/skill_system/resources/" + template).duplicate() as SkillMetaResource
	skill.code = id
	skill.title = card.title
	skill.desc = card.desc
	skill.cooldown = cooldown
	skill.mana_cost = -1.0
	skill.wood_cost = -1.0
	skill.money_cost = -1.0
	skill.level = 1
	skill.set_meta(&"five_deity_amounts", card.rank_values.duplicate())
	skill.set_meta(&"five_deity_rank_property", rank_property)
	var ability := skill.ability_definition.duplicate() as AbilityDefinition
	ability.ability_id = StringName(id)
	var phase := ability.phases[0].duplicate() as PhaseDefinition
	if sustained:
		phase.on_enter = []
		phase.sustained = [effect]
		phase.max_duration = maxf(0.1, phase_duration)
	else:
		phase.on_enter = [effect]
		phase.sustained = []
		phase.max_duration = 0.05
	phase.timeout_target = &"end"
	phase.transitions = []
	ability.phases = [phase]
	skill.ability_definition = ability
	card.grant_skill_meta = skill


static func _tune_existing(card: TacticalCardDefinition, id: String) -> void:
	match id:
		"leizhenzi_arc":
			card.bundle.stat_modifiers.clear()
			var mod := AttributeModifierDef.new()
			mod.attribute = &"bounce_distance"
			mod.op = CombatTypes.ModOp.FLAT_ADD
			mod.value = 0.5
			card.bundle.stat_modifiers.append(mod)
			card.rank_values.assign([0.5, 1.0, 1.5])
			card.title = "电弧延展"
			card.desc = "金系塔弹跳距离增加 0.5 / 1 / 1.5 米。"
		"leizhenzi_crit_arc":
			var plain := _attribute("lei_crit", "惊雷聚势", &"crit_chance", [0.03, 0.05, 0.07])
			plain.bundle.stat_modifiers[0].op = CombatTypes.ModOp.FLAT_ADD
			card.bundle = plain.bundle
			card.rank_values = plain.rank_values
			card.title = plain.title
			card.desc = "金系塔普攻暴击率增加 3 / 5 / 7 个百分点。"
			card.target_element = 1
		"gonggong_chill":
			card.title = "寒潮"
			card.desc = "水系主命中使目标减速 8% / 11% / 14%，持续 2 秒。"
			card.target_element = 3
			card.rank_values.assign([-0.08, -0.11, -0.14])
			_set_debuff(card, &"move_speed", -0.08, 2.0)
		"gonggong_erode":
			card.title = "弱水侵蚀"
			card.desc = "水伤命中受减速目标时削甲 2 / 3 / 4。"
			card.global_stat_deltas = {}
			card.target_element = 3
			card.rank_values.assign([-2.0, -3.0, -4.0])
			_set_debuff(card, &"armor_amount", -2.0, 2.0)
			var slowed := RuleCondition.new()
			slowed.kind = RuleCondition.Kind.TARGET_IS_SLOWED
			card.bundle.trigger_rules[0].conditions.append(slowed)
		"gonggong_tide":
			card.title = "冻脉"
			card.desc = "水伤命中受减速目标时额外造成 4% / 7% / 10% 伤害。"
			card.bundle = ModifierBundle.new()
			card.rank_values.assign([0.04, 0.07, 0.10])
		"leizhenzi_chain":
			card.desc = "金系塔普攻额外弹跳一次，弹跳伤害保留率增加 0 / 5 / 10 个百分点。"
		"leizhenzi_stun":
			card.title = "雷霆镇击"
			card.rank_values.assign([5.0, 4.0, 3.0])
			card.desc = "指定塔每 5 / 4 / 3 次主命中附带短控。"
		"leizhenzi_blitz_strike":
			card.title = "奔雷突袭"
			card.desc = "指定塔主命中附加雷击，对同一目标有 6 秒间隔。"
			card.bundle = ModifierBundle.new()
			var hit := DamageEffect.new()
			hit.attack_element_override = 1
			hit.damage_multiplier = 0.20
			hit.is_secondary = true
			card.rank_values.assign([0.20, 0.30, 0.40])
			var rule := _rule(card, &"on_primary_hit", hit)
			rule.cooldown = 6.0
			rule.cooldown_per_target = true
		"gonggong_frost_shatter":
			card.title = "霜裂"
			card.desc = "指定塔命中处于减速的敌人时触发范围水伤，冷却 5 秒。"
			_set_burst(card, &"on_primary_hit", 3, [0.20, 0.30, 0.40], 5.0)
			var slow := RuleCondition.new()
			slow.kind = RuleCondition.Kind.TARGET_IS_SLOWED
			card.bundle.trigger_rules[0].conditions.append(slow)
		"gonggong_wave_rewind":
			card.title = "不周之势"
			card.desc = "指挥技将路径上的敌人推回 1 / 1.5 / 2 米。"
			var pull := PathPullEffect.new()
			pull.mode = PathPullEffect.Mode.PUSH_BACK
			pull.boss_immune = false
			pull.boss_distance_scale = 0.25
			pull.distance_m = 1.0
			pull.aoe_radius = 5.0
			card.rank_values.assign([1.0, 1.5, 2.0])
			_set_command(card, "gonggong_rewind", "damage/fire_rain.tres", 25.0, pull, &"distance_m")
		"gonggong_buzhou":
			card.title = "冰封断流"
			card.desc = "指定塔每波首次击破护壳时，使周围普通敌人定身。"
			card.card_scope = TacticalCardDefinition.CardScope.TARGET_UNIT
			card.rank_values.assign([0.5, 0.75, 1.0])
			_set_burst(card, &"on_shell_broken", 3, [0.0, 0.0, 0.0], 0.0)
			var root := BuffDefinition.new()
			root.buff_id = &"winter_root"
			root.group_id = &"winter_root"
			root.duration = 0.5
			root.controls.assign([&"CanMove"])
			card.bundle.trigger_rules[0].max_triggers_per_wave = 1
			card.bundle.trigger_rules[0].effects[0].set(&"on_hit_buff", root)
			card.bundle.trigger_rules[0].effects[0].set(&"exclude_bosses", true)
		"zhurong_ember":
			card.title = "余烬"
			card.desc = "火系主命中附加 2 秒灼烧，总伤害为 12% / 18% / 24% 攻击力。"
			card.target_element = 4
			card.rank_values.assign([0.12, 0.18, 0.24])
			card.bundle = ModifierBundle.new()
			var effect := AcquireBuffEffect.new()
			effect.buff_definition = _burn_definition(0.12)
			effect.persist_after_phase = true
			_rule(card, &"on_primary_hit", effect)
		"zhurong_melt":
			card.title = "熔甲"
			card.desc = "灼烧目标额外承受 3% / 5% / 7% 火伤。"
			card.rank_values.assign([0.03, 0.05, 0.07])
			card.bundle = ModifierBundle.new()
		"zhurong_spread":
			card.title = "燎原"
			card.rank_values.assign([1.0, 2.0, 3.0])
			card.desc = "指定塔击杀后把灼烧传给附近 1 / 2 / 3 个敌人，冷却 3 秒。"
			card.bundle = ModifierBundle.new()
			var spread := SpreadBuffEffect.new()
			spread.buff_definition = _burn_definition(0.12)
			spread.max_targets = 1
			var rule := _rule(card, &"on_unit_killed", spread)
			rule.cooldown = 3.0
			var burned := RuleCondition.new()
			burned.kind = RuleCondition.Kind.TARGET_HAS_BUFF_GROUP
			burned.tag_value = &"five_deity_burn"
			rule.conditions.append(burned)
		"zhurong_corpse_blast":
			card.title = "尸焰"
			card.desc = "指定塔可引爆击杀的敌人，造成 25% / 35% / 45% 范围火伤，冷却 4 秒。"
			_set_burst(card, &"on_unit_killed", 4, [0.25, 0.35, 0.45], 4.0)
		"zhurong_inferno":
			card.title = "焚生"
			card.rank_values.assign([0.10, 0.20, 0.30])
			card.desc = "灼烧敌人的治疗抑制 10% / 20% / 30%。"
			card.bundle = null
			card.global_stat_deltas = {&"burn_healing_reduction": 0.10}
			card.level_scale_per_stack = 1.0
		"command_bloodlust_frenzy":
			card.title = "天火"
			card.desc = "指挥技在目标区域召唤持续 4 波天火陨落，造成范围火伤。"
			var barrage := MeteorBarrage.new()
			barrage.attack_element_override = 4
			barrage.damage_multiplier = 1.0
			barrage.fall_duration = 0.55
			barrage.stagger_max_delay = 0.15
			barrage.impact_only_first_audio = true
			card.rank_values.assign([1.0, 1.25, 1.50])
			_set_command(card, "zhurong_sky_fire", "damage/fire_rain.tres", 25.0, barrage, &"damage_multiplier", true, 3.2)
			var sky_skill := card.grant_skill_meta as SkillMetaResource
			sky_skill.wave = 4
			sky_skill.internal_time = 0.45
			sky_skill.init_num = 6
			sky_skill.range = 5.0
			sky_skill.damage_range = 2.4
			sky_skill.value = 35.0
		"houtu_shell":
			card.title = "破壳"
			card.desc = "土系塔对护壳伤害增加 8% / 14% / 20%。"
			card.rank_values.assign([0.08, 0.14, 0.20])
			card.target_element = 5
		"houtu_steadfast":
			card.title = "地脉坚守"
			card.rank_values.assign([0.5, 0.75, 1.0])
			card.desc = "人口超限宽限增加 0.5 / 0.75 / 1 秒。"
			card.global_stat_deltas = {&"population_grace_delta": 0.5}
			card.level_scale_per_stack = 0.5
		"houtu_suppress":
			card.title = "镇岳"
			card.desc = "土系塔的承伤降低 3% / 5% / 7%。"
			card.global_stat_deltas = {}
			var plain := _attribute("zhen_yue", card.title, &"damage_taken_mult", [-0.03, -0.05, -0.07])
			card.bundle = plain.bundle
			card.rank_values = plain.rank_values
			card.target_element = 5
		"leizhenzi_god":
			card.bundle = ModifierBundle.new()
			var effect := Burst.new()
			effect.damage_multiplier = 0.35
			effect.attack_element_override = 1
			_rule(card, &"on_bounce_chain_end", effect).cooldown = 6.0
			card.rank_values.assign([0.35, 0.50, 0.65])
			card.desc = "指定塔雷链末段触发范围雷击，冷却 6 秒。"
		"houtu_armor_corrode":
			var plain := _attribute("kun_armor", "坤甲", &"armor_amount", [3.0, 5.0, 7.0])
			plain.bundle.stat_modifiers[0].op = CombatTypes.ModOp.FLAT_ADD
			card.bundle = plain.bundle
			card.rank_values = plain.rank_values
			card.target_element = 5
			card.title = plain.title
			card.desc = "土系塔护甲 +3 / +5 / +7。"
		"houtu_kunyu":
			card.title = "坤舆结界"
			card.rank_values.assign([0.08, 0.12, 0.16])
			_set_support_command(card, "houtu_shield", 25.0, 0.08)
		"houtu_soul_hitch":
			card.title = "地脉回响"
			card.rank_values.assign([6.0, 5.0, 4.0])
			card.desc = "指定塔每 6 / 5 / 4 次主命中造成 30% 范围土伤。"
			card.card_scope = TacticalCardDefinition.CardScope.TARGET_UNIT
			card.bundle = ModifierBundle.new()
			var effect := Burst.new()
			effect.damage_multiplier = 0.30
			effect.attack_element_override = 5
			_rule(card, &"on_primary_hit", effect).every_n_events = 6


static func _set_burst(card: TacticalCardDefinition, event: StringName, element: int, ranks: Array, cooldown: float) -> void:
	card.bundle = ModifierBundle.new()
	card.rank_values.assign(ranks)
	var effect := Burst.new()
	effect.attack_element_override = element
	effect.damage_multiplier = float(ranks[0])
	_rule(card, event, effect).cooldown = cooldown


static func _burn_definition(ratio: float) -> BuffDefinition:
	var buff := BuffDefinition.new()
	buff.buff_id = &"five_deity_burn"
	buff.group_id = &"five_deity_burn"
	buff.tags.assign([&"burn"])
	buff.duration = 2.0
	buff.period = 1.0
	var tick := DamageEffect.new()
	tick.attack_element_override = 4
	tick.damage_multiplier = ratio * 0.5
	tick.damage_category = 2
	tick.force_skill_source = true
	tick.is_secondary = true
	buff.periodic_effects.append(tick)
	return buff


static func wood_resonance() -> SynergyDefinition:
	var syn := SynergyDefinition.new()
	syn.synergy_id = &"jumang_resonance"
	syn.required_tag = &"wood"
	syn.apply_to_all_allies = true
	var bundle := ModifierBundle.new()
	bundle.bundle_id = &"synergy_jumang_resonance"
	var mod := AttributeModifierDef.new()
	mod.attribute = &"mana_recove_rate_factor"
	mod.op = CombatTypes.ModOp.PERCENT_ADD
	mod.value = 0.15
	bundle.stat_modifiers.append(mod)
	syn.tiers = [{"required_count": 3, "bundle": bundle}]
	syn.global_stat_deltas = {&"wave_bonus_wood": 1.0}
	return syn
