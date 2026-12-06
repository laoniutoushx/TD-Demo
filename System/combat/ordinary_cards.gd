extends RefCounted

static func is_ordinary(card: TacticalCardDefinition) -> bool:
	return String(card.card_id).begins_with("ordinary_")


static func build() -> Array[TacticalCardDefinition]:
	var cards: Array[TacticalCardDefinition] = []
	for spec in [
		["bounce_times", "弹跳攻击", "弹跳次数 +1", 1.0, false, 3, true],
		["attack_num", "多重攻击", "攻击目标数 +1", 1.0, false, 2, true],
		["attack_value", "强击", "攻击力 +8%", 0.08, true, 5, false],
		["attack_rate", "疾射", "攻速 +8%", 0.08, true, 5, false],
		["attack_range", "远射", "射程 +1 米", 1.0, false, 4, true],
		["crit_chance", "精准", "暴击率 +5 个百分点", 0.05, false, 4, false],
		["armor_amount", "铁壁", "护甲 +4", 4.0, false, 5, true],
		["constitution", "根骨培元", "根骨 +3", 3.0, false, 5, true],
		["spirit", "灵性通明", "灵性 +3", 3.0, false, 5, true],
		["agility", "身法敏捷", "敏捷 +3", 3.0, false, 5, true],
		["element_power", "五行纳灵", "五行增幅 +10%", 0.10, false, 4, false],
		["cast_range_bonus", "广域施法", "施法范围 +2 米", 2.0, false, 4, true],
		["exp_gain_mult", "悟道求真", "经验倍率 +35%", 0.35, false, 4, false],
	]:
		var card := _make_card(spec[0], spec[1], spec[2])
		card.max_stacks = int(spec[5])
		var modifier := AttributeModifierDef.new()
		modifier.attribute = StringName(spec[0])
		modifier.value = float(spec[3])
		modifier.op = CombatTypes.ModOp.PERCENT_ADD if bool(spec[4]) else CombatTypes.ModOp.FLAT_ADD
		modifier.affects_base = bool(spec[6])
		card.bundle.stat_modifiers.append(modifier)
		if spec[0] == "element_power":
			card.element_affinity_deltas = {0: 8.0}
		cards.append(card)
	var instant_lvl := _make_card("instant_level", "顿悟飞升", "立即提升目标可升级防御塔 +2 级（按成长率提升四维[白字]）")
	instant_lvl.bundle = null
	instant_lvl.immediate_level_ups = 2
	instant_lvl.max_stacks = 5
	cards.append(instant_lvl)
	var cleave := _make_card("cleave", "扇形分裂", "普攻对扇形范围内其他敌人造成 25% 攻击力的分裂伤害")
	var skill := preload("res://System/skill_system/resources/effect/cleave_attack.tres") as SkillMetaResource
	var rule := skill.modifier_bundle.trigger_rules[0].duplicate() as TriggerRuleDefinition
	var effect := rule.effects[0].duplicate() as FanCleaveEffect
	effect.cleave_damage_ratio = 0.25
	rule.effects.assign([effect])
	rule.ignore_secondary_events = true
	cleave.max_stacks = 3
	cleave.bundle.trigger_rules.append(rule)
	cards.append(cleave)
	var config := preload("res://System/combat/balance_profile.gd").section("ordinary")
	for card in cards:
		var data: Dictionary = config.get(String(card.card_id).trim_prefix("ordinary_"), {})
		card.max_stacks = int(data.get("max_level", card.max_stacks))
		if card.immediate_level_ups > 0:
			card.immediate_level_ups = int(data.get("step", card.immediate_level_ups))
			card.desc = "立即提升目标可升级防御塔 +%d 级（按成长率提升四维[白字]） · 同塔最多 %d 次" % [card.immediate_level_ups, card.max_stacks]
		elif card.bundle != null and not card.bundle.stat_modifiers.is_empty():
			var modifier := card.bundle.stat_modifiers[0]
			modifier.value = float(data.get("step", modifier.value))
			var layer_tag := "[白字]" if modifier.affects_base else "[绿字]"
			var is_pct_flat := modifier.attribute in [&"crit_chance", &"element_power", &"exp_gain_mult"]
			var tooltip_value := "+%.1f%%" % (modifier.value * 100.0) if (modifier.op == CombatTypes.ModOp.PERCENT_ADD or is_pct_flat) else "+%.1f" % modifier.value
			var extra := "，同时提升对应五行亲和 +8" if modifier.attribute == &"element_power" else ""
			card.desc = "%s%s 每级 %s%s · 同塔最多 %d 级" % [layer_tag, card.title, tooltip_value, extra, card.max_stacks]
	return cards


static func bundle_at_level(card: TacticalCardDefinition, level: int) -> ModifierBundle:
	if card == null or card.bundle == null:
		return null
	var bundle := card.bundle.duplicate() as ModifierBundle
	bundle.stat_modifiers = []
	for base_mod in card.bundle.stat_modifiers:
		var modifier := base_mod.duplicate() as AttributeModifierDef
		modifier.value *= level
		modifier.affects_base = base_mod.affects_base
		bundle.stat_modifiers.append(modifier)
	if card.card_id == &"ordinary_cleave":
		var rule := card.bundle.trigger_rules[0].duplicate() as TriggerRuleDefinition
		var effect := rule.effects[0].duplicate() as FanCleaveEffect
		effect.cleave_damage_ratio += float(preload("res://System/combat/balance_profile.gd").section("ordinary").get("cleave", {}).get("step", 0.10)) * (level - 1)
		rule.effects.assign([effect])
		bundle.trigger_rules.assign([rule])
	return bundle


static func _make_card(id: String, title: String, detail: String) -> TacticalCardDefinition:
	var card := TacticalCardDefinition.new()
	card.card_id = StringName("ordinary_" + id)
	card.title = title
	card.desc = detail + "。可重复强化同一座塔。"
	card.card_scope = TacticalCardDefinition.CardScope.TARGET_UNIT
	card.unique_per_run = false
	card.bundle = ModifierBundle.new()
	card.bundle.bundle_id = card.card_id
	return card
