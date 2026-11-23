class_name ContentValidator
extends RefCounted

const KNOWN_EVENTS: Array[StringName] = [
	&"on_attack_fired",
	&"on_damage_dealt",
	&"on_shell_broken",
	&"on_unit_killed",
	&"on_kill_streak",
	&"on_wave_start",
	&"on_hit",
]


static func scan_project(roots: Array = ["res://System", "res://Unit", "res://Levels"]) -> CombatCompiler.Diagnostics:
	var diag := CombatCompiler.Diagnostics.new()
	var paths: Array[String] = []
	for root_dir in roots:
		_collect_tres(str(root_dir), paths)

	var seen_abilities: Dictionary = {}   # ability_id -> path
	var seen_cards: Dictionary = {}       # card_id -> path
	var buff_group_policies: Dictionary = {} # group_key -> {policy, path}

	for path in paths:
		var res := ResourceLoader.load(path)
		if res == null:
			diag.add_error(path, "Failed to load resource")
			continue
		if res is AbilityDefinition:
			_validate_ability(res as AbilityDefinition, path, seen_abilities, buff_group_policies, diag)
		elif res is BuffDefinition:
			_validate_buff_res(res as BuffDefinition, path, buff_group_policies, diag)
		elif res is TacticalCardDefinition:
			_validate_card(res as TacticalCardDefinition, path, seen_cards, buff_group_policies, diag)
		elif res is ModifierBundle:
			_validate_bundle(res as ModifierBundle, path, buff_group_policies, diag)
		elif res is TriggerRuleDefinition:
			_validate_rule(res as TriggerRuleDefinition, path, diag)

	return diag


static func _collect_tres(dir_path: String, out: Array[String]) -> void:
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var entry := dir.get_next()
	while entry != "":
		if not entry.begins_with("."):
			var full := dir_path.path_join(entry)
			if dir.current_is_dir():
				_collect_tres(full, out)
			elif entry.ends_with(".tres"):
				out.append(full)
		entry = dir.get_next()
	dir.list_dir_end()


static func _validate_ability(
	ab: AbilityDefinition,
	path: String,
	seen_abilities: Dictionary,
	buff_group_policies: Dictionary,
	diag: CombatCompiler.Diagnostics
) -> void:
	if ab.ability_id != &"":
		if seen_abilities.has(ab.ability_id):
			diag.add_error(path, "Duplicate ability_id '%s' (already defined in %s)" % [String(ab.ability_id), str(seen_abilities[ab.ability_id])])
		else:
			seen_abilities[ab.ability_id] = path
	var ab_diag := CombatCompiler.validate(ab)
	for err in ab_diag.errors:
		diag.add_error("%s::%s" % [path, str(err.get("path", ""))], str(err.get("message", "")))
	for p in ab.phases:
		if p == null:
			continue
		for eff_list in [p.on_enter, p.sustained, p.on_exit, p.on_cancel]:
			for eff in eff_list:
				if eff == null:
					continue
				for prop_name in [&"impact_buff", &"stun_buff", &"shield_buff", &"buff_definition", &"on_enter_buff"]:
					var b: Variant = eff.get(prop_name)
					if b is BuffDefinition:
						_validate_buff_res(b as BuffDefinition, "%s::%s.%s" % [path, String(p.phase_id), String(prop_name)], buff_group_policies, diag)


static func _validate_buff_res(
	buff: BuffDefinition,
	path: String,
	buff_group_policies: Dictionary,
	diag: CombatCompiler.Diagnostics
) -> void:
	var b_diag := CombatCompiler.validate_buff(buff)
	for err in b_diag.errors:
		diag.add_error("%s::%s" % [path, str(err.get("path", ""))], str(err.get("message", "")))
	var gkey: StringName = buff.group_id if buff.group_id != &"" else buff.buff_id
	if gkey != &"":
		if buff_group_policies.has(gkey):
			var prev: Dictionary = buff_group_policies[gkey]
			if int(prev["policy"]) != int(buff.stacking):
				diag.add_error(path, "Conflicting StackingPolicy on Buff group '%s': %s vs %s (%s)" % [
					String(gkey), str(prev["policy"]), str(buff.stacking), str(prev["path"])
				])
		else:
			buff_group_policies[gkey] = {"policy": int(buff.stacking), "path": path}


static func _validate_card(
	card: TacticalCardDefinition,
	path: String,
	seen_cards: Dictionary,
	buff_group_policies: Dictionary,
	diag: CombatCompiler.Diagnostics
) -> void:
	if card.card_id == &"":
		diag.add_error(path, "card_id is required")
	elif seen_cards.has(card.card_id):
		diag.add_error(path, "Duplicate card_id '%s' (already defined in %s)" % [String(card.card_id), str(seen_cards[card.card_id])])
	else:
		seen_cards[card.card_id] = path

	if card.immediate_feathers <= 0:
		match card.card_scope:
			TacticalCardDefinition.CardScope.GRANT_TOWER:
				if card.grant_tower_resource == null:
					diag.add_error(path, "GRANT_TOWER card requires grant_tower_resource")
			TacticalCardDefinition.CardScope.COMMAND_SKILL:
				if card.grant_skill_meta == null:
					diag.add_error(path, "COMMAND_SKILL card requires grant_skill_meta")
			TacticalCardDefinition.CardScope.TARGET_UNIT:
				if card.bundle == null:
					diag.add_error(path, "TARGET_UNIT card requires bundle")
			TacticalCardDefinition.CardScope.EQUIPMENT:
				if card.grant_item_resource == null and card.bundle == null:
					diag.add_error(path, "EQUIPMENT card requires grant_item_resource or bundle")
			TacticalCardDefinition.CardScope.TOWER_TYPE:
				if card.affected_tower_type == &"" or card.bundle == null:
					diag.add_error(path, "TOWER_TYPE card requires affected_tower_type and bundle")
			TacticalCardDefinition.CardScope.GLOBAL_RULE:
				if card.bundle == null:
					diag.add_error(path, "GLOBAL_RULE card requires bundle")
			TacticalCardDefinition.CardScope.SYNERGY_BOOST:
				if card.synergy_id == &"" and card.bundle == null:
					diag.add_error(path, "SYNERGY_BOOST card requires synergy_id or bundle")

	if card.bundle != null:
		_validate_bundle(card.bundle, "%s::bundle" % path, buff_group_policies, diag)


static func _validate_bundle(
	bundle: ModifierBundle,
	path: String,
	buff_group_policies: Dictionary,
	diag: CombatCompiler.Diagnostics
) -> void:
	if bundle.aura_buff != null:
		_validate_buff_res(bundle.aura_buff, "%s::aura_buff" % path, buff_group_policies, diag)
	for i in bundle.trigger_rules.size():
		var rule: TriggerRuleDefinition = bundle.trigger_rules[i]
		if rule != null:
			_validate_rule(rule, "%s::trigger_rules[%d]" % [path, i], diag)


static func _validate_rule(rule: TriggerRuleDefinition, path: String, diag: CombatCompiler.Diagnostics) -> void:
	if rule.event_name == &"":
		diag.add_error(path, "TriggerRuleDefinition.event_name is required")
	elif not (rule.event_name in KNOWN_EVENTS):
		diag.add_error(path, "Unknown TriggerRuleDefinition.event_name '%s'" % String(rule.event_name))
