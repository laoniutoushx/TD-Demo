class_name ContentValidator
extends RefCounted

const KNOWN_EVENTS: Array[StringName] = [
	&"on_attack_fired",
	&"on_primary_hit",
	&"on_damage_dealt",
	&"on_shell_broken",
	&"on_unit_killed",
	&"on_kill_streak",
	&"on_wave_start",
	&"on_wave_clear",
	&"on_enemy_leaked",
	&"on_bounce_chain_end",
	&"on_hit",
	&"on_skill_cast",
]

const VALID_SCENE_ROOT_TYPES := {
	"Node3D": true,
	"CharacterBody3D": true,
	"Area3D": true,
	"StaticBody3D": true,
	"RigidBody3D": true,
	"PathFollow3D": true,
}

const TowerFormDefinitionScript = preload("res://System/combat/tower_form_definition.gd")
const CampaignDefinitionScript = preload("res://System/combat/campaign_definition.gd")
const TowerFusionRecipeScript = preload("res://System/combat/tower_fusion_recipe.gd")
const LegendaryItemRecipeScript = preload("res://System/item_system/domain/legendary_item_recipe.gd")
const AttackOrbDefinitionScript = preload("res://System/combat/attack_orb_definition.gd")


static func collect_known_tower_ids(extra_ids: Dictionary = {}) -> Dictionary:
	var ids: Dictionary = {}
	for k in extra_ids.keys():
		var s := str(k)
		if not s.is_empty():
			ids[s] = true
	var paths: Array[String] = []
	_collect_tres("res://Content/towers", paths)
	_collect_tres("res://Unit/turret/resources", paths)
	for path in paths:
		var res := ResourceLoader.load(path)
		if res is BaseUnitResource:
			var cid := String((res as BaseUnitResource).clz_name)
			if not cid.is_empty():
				ids[cid] = true
	return ids


static func scan_project(roots: Array = ["res://System", "res://Unit", "res://Levels", "res://Content"]) -> CombatCompiler.Diagnostics:
	var diag := CombatCompiler.Diagnostics.new()
	var paths: Array[String] = []
	for root_dir in roots:
		_collect_tres(str(root_dir), paths)

	var known_tower_ids := collect_known_tower_ids()
	var seen_abilities: Dictionary = {}
	var seen_cards: Dictionary = {}
	var seen_synergies: Dictionary = {}
	var seen_campaigns: Dictionary = {}
	var seen_stage_ids: Dictionary = {}
	var seen_fusion_recipes: Dictionary = {}
	var seen_legendary_recipes: Dictionary = {}
	var seen_content_towers: Dictionary = {}
	var buff_group_policies: Dictionary = {}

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
			validate_card(res as TacticalCardDefinition, path, seen_cards, buff_group_policies, diag)
		elif res is SynergyDefinition:
			validate_synergy(res as SynergyDefinition, path, diag, seen_synergies, buff_group_policies)
		elif res is ModifierBundle:
			_validate_bundle(res as ModifierBundle, path, buff_group_policies, diag)
		elif res is TriggerRuleDefinition:
			_validate_rule(res as TriggerRuleDefinition, path, diag)
		elif res.get_script() == CampaignDefinitionScript:
			validate_campaign(res, path, diag, seen_campaigns, buff_group_policies, seen_stage_ids)
		elif res.get_script() == TowerFusionRecipeScript:
			validate_tower_fusion_recipe(res, path, diag, seen_fusion_recipes, buff_group_policies, known_tower_ids)
		elif res.get_script() == LegendaryItemRecipeScript:
			validate_legendary_item_recipe(res, path, diag, seen_legendary_recipes, buff_group_policies)
		elif res is TurretResource and path.begins_with("res://Content/"):
			validate_tower(res as TurretResource, path, diag, seen_content_towers)
		elif res is EnemyResource and path.begins_with("res://Content/"):
			validate_enemy_resource(res as EnemyResource, path, diag)
		elif res is WaveResource and path.begins_with("res://Content/"):
			validate_wave(res as WaveResource, path, diag)
		elif res.get_script() == AttackOrbDefinitionScript:
			if StringName(res.get(&"orb_id")) == &"":
				diag.add_error("%s::orb_id" % path, "AttackOrbDefinition.orb_id is required")
			if float(res.get(&"mana_cost")) < 0.0:
				diag.add_error("%s::mana_cost" % path, "AttackOrbDefinition.mana_cost must be >= 0")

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


static func _validate_packed_scene_root(scene: PackedScene, expected_script_suffix: String, path: String, field: String, diag: CombatCompiler.Diagnostics) -> void:
	if scene == null:
		diag.add_error("%s::%s" % [path, field], "PackedScene reference is null")
		return
	var state := scene.get_state()
	if state == null or state.get_node_count() <= 0:
		diag.add_error("%s::%s" % [path, field], "PackedScene has no root node (%s)" % scene.resource_path)
		return
	var root_type := str(state.get_node_type(0))
	if not root_type.is_empty() and not VALID_SCENE_ROOT_TYPES.has(root_type):
		diag.add_error("%s::%s" % [path, field], "Invalid scene root type '%s' in %s" % [root_type, scene.resource_path])
	if not expected_script_suffix.is_empty():
		var found_script := false
		for p_idx in state.get_node_property_count(0):
			if state.get_node_property_name(0, p_idx) == &"script":
				var sc: Variant = state.get_node_property_value(0, p_idx)
				if sc is Script:
					var spath: String = (sc as Script).resource_path
					if spath.ends_with(expected_script_suffix) or _script_inherits_suffix(sc as Script, expected_script_suffix):
						found_script = true
				break
		if not found_script and state.get_node_instance(0) != null:
			_validate_packed_scene_root(state.get_node_instance(0), expected_script_suffix, path, field, diag)
			return
		if not found_script:
			diag.add_error("%s::%s" % [path, field], "Scene root script in %s does not inherit %s" % [scene.resource_path, expected_script_suffix])


static func _script_inherits_suffix(sc: Script, suffix: String) -> bool:
	var cur := sc
	while cur != null:
		if cur.resource_path.ends_with(suffix):
			return true
		cur = cur.get_base_script()
	return false


static func validate_tower_form(form: Resource, path: String, seen_forms: Dictionary, diag: CombatCompiler.Diagnostics) -> void:
	if form == null:
		diag.add_error(path, "TowerFormDefinition is null")
		return
	if form.get_script() != TowerFormDefinitionScript:
		diag.add_error(path, "magic_forms entry must be a TowerFormDefinition")
		return
	var fid := StringName(str(form.get(&"form_id")))
	if fid == &"":
		diag.add_error("%s::form_id" % path, "form_id is required")
	elif seen_forms.has(fid):
		diag.add_error("%s::form_id" % path, "Duplicate form_id '%s'" % String(fid))
	else:
		seen_forms[fid] = true
	var min_star := int(form.get(&"min_star_level"))
	if min_star < 1:
		diag.add_error("%s::min_star_level" % path, "min_star_level must be >= 1")
	var elem := int(form.get(&"attack_element_type"))
	if elem < 0 or elem > 6:
		diag.add_error("%s::attack_element_type" % path, "attack_element_type must be in 0..6")
	var mods: Variant = form.get(&"stat_modifiers")
	if mods is Array:
		for i in (mods as Array).size():
			var m: Variant = (mods as Array)[i]
			if not (m is AttributeModifierDef) or (m as AttributeModifierDef).attribute == &"":
				diag.add_error("%s::stat_modifiers[%d]" % [path, i], "Invalid AttributeModifierDef or empty attribute")


static func validate_tower(tower: TurretResource, path: String, diag: CombatCompiler.Diagnostics, seen_towers: Dictionary = {}) -> void:
	if tower == null:
		diag.add_error(path, "TurretResource is null")
		return
	var tid := String(tower.clz_name)
	if tid.is_empty():
		diag.add_error("%s::clz_name" % path, "clz_name is required")
	elif seen_towers.has(tid):
		diag.add_error("%s::clz_name" % path, "Duplicate tower clz_name '%s' (already in %s)" % [tid, str(seen_towers[tid])])
	else:
		seen_towers[tid] = path
	if tower.title.is_empty():
		diag.add_error("%s::title" % path, "title is required")
	if tower.attack_element_type < 0 or tower.attack_element_type > 6:
		diag.add_error("%s::attack_element_type" % path, "attack_element_type must be in 0..6")
	_validate_packed_scene_root(tower.model_path, "turret.gd", path, "model_path", diag)
	preload("res://System/combat/unit_contract_validator.gd").validate_packed_scene_contract(tower.model_path, tower, path, diag)
	if tower.wave_clear_gold_base < 0 or tower.wave_clear_gold_per_star < 0:
		diag.add_error("%s::wave_clear_gold" % path, "wave_clear_gold values must be >= 0")
	var seen_forms: Dictionary = {}
	for i in tower.magic_forms.size():
		validate_tower_form(tower.magic_forms[i], "%s::magic_forms[%d]" % [path, i], seen_forms, diag)
	for i in tower.skill_metas.size():
		if tower.skill_metas[i] == null:
			diag.add_error("%s::skill_metas[%d]" % [path, i], "SkillMetaResource reference is null")


static func validate_enemy_resource(enemy_res: EnemyResource, path: String, diag: CombatCompiler.Diagnostics) -> void:
	if enemy_res == null:
		diag.add_error(path, "EnemyResource is null")
		return
	if String(enemy_res.clz_name).is_empty():
		diag.add_error("%s::clz_name" % path, "clz_name is required")
	if enemy_res.max_health <= 0.0:
		diag.add_error("%s::max_health" % path, "max_health must be > 0")
	if enemy_res.move_speed <= 0.0:
		diag.add_error("%s::move_speed" % path, "move_speed must be > 0")
	if enemy_res.population_weight < 1:
		diag.add_error("%s::population_weight" % path, "population_weight must be >= 1")
	_validate_packed_scene_root(enemy_res.model_path, "enemy.gd", path, "model_path", diag)
	preload("res://System/combat/unit_contract_validator.gd").validate_packed_scene_contract(enemy_res.model_path, enemy_res, path, diag)


static func validate_wave(wave: WaveResource, path: String, diag: CombatCompiler.Diagnostics) -> void:
	if wave == null:
		diag.add_error(path, "WaveResource is null")
		return
	if wave.level_code.is_empty():
		diag.add_error("%s::level_code" % path, "level_code is required")
	if wave.enemy_spawner_resource.is_empty():
		diag.add_error("%s::enemy_spawner_resource" % path, "Wave must define at least one EnemySpawnerResource")
		return
	for i in wave.enemy_spawner_resource.size():
		var sp: EnemySpawnerResource = wave.enemy_spawner_resource[i]
		var sp_path := "%s::enemy_spawner_resource[%d]" % [path, i]
		if sp == null:
			diag.add_error(sp_path, "EnemySpawnerResource is null")
			continue
		if sp.enemy_amount <= 0:
			diag.add_error("%s.enemy_amount" % sp_path, "enemy_amount must be > 0")
		if sp.enemy_resource == null:
			diag.add_error("%s.enemy_resource" % sp_path, "enemy_resource is required for spawn")
		else:
			validate_enemy_resource(sp.enemy_resource, "%s.enemy_resource" % sp_path, diag)


static func validate_campaign(
	campaign: Resource,
	path: String,
	diag: CombatCompiler.Diagnostics,
	seen_campaigns: Dictionary = {},
	_buff_group_policies: Dictionary = {},
	seen_stage_ids: Dictionary = {}
) -> void:
	if campaign == null or campaign.get_script() != CampaignDefinitionScript:
		diag.add_error(path, "Invalid CampaignDefinition resource")
		return
	var cid := StringName(str(campaign.get(&"campaign_id")))
	if cid == &"":
		diag.add_error("%s::campaign_id" % path, "campaign_id is required")
	elif seen_campaigns.has(cid):
		diag.add_error("%s::campaign_id" % path, "Duplicate campaign_id '%s' (already in %s)" % [String(cid), str(seen_campaigns[cid])])
	else:
		seen_campaigns[cid] = path
	var stage_id := int(campaign.get(&"stage_id"))
	if stage_id < 1:
		diag.add_error("%s::stage_id" % path, "stage_id must be >= 1 (got %d)" % stage_id)
	elif seen_stage_ids.has(stage_id):
		diag.add_error("%s::stage_id" % path, "Duplicate stage_id %d (already in %s)" % [stage_id, str(seen_stage_ids[stage_id])])
	else:
		seen_stage_ids[stage_id] = path
	if str(campaign.get(&"level_code")).is_empty():
		diag.add_error("%s::level_code" % path, "level_code cannot be empty")
	if int(campaign.get(&"max_population")) < 1:
		diag.add_error("%s::max_population" % path, "max_population must be >= 1")
	if float(campaign.get(&"grace_seconds")) <= 0.0:
		diag.add_error("%s::grace_seconds" % path, "grace_seconds must be > 0")
	var unlock_stages: Variant = campaign.get(&"unlock_stage_ids")
	if unlock_stages is Array:
		for i in (unlock_stages as Array).size():
			if int((unlock_stages as Array)[i]) < 1:
				diag.add_error("%s::unlock_stage_ids[%d]" % [path, i], "unlock stage_id must be >= 1")
	var towers: Array = campaign.get(&"towers")
	var seen_t: Dictionary = {}
	if towers.is_empty():
		diag.add_error("%s::towers" % path, "CampaignDefinition.towers cannot be empty")
	for i in towers.size():
		validate_tower(towers[i] as TurretResource, "%s::towers[%d]" % [path, i], diag, seen_t)
	var unlock_towers: Variant = campaign.get(&"first_clear_unlock_towers")
	if unlock_towers is Array and not (unlock_towers as Array).is_empty():
		var known_tids := collect_known_tower_ids(seen_t)
		for i in (unlock_towers as Array).size():
			var utid := String((unlock_towers as Array)[i])
			if utid.is_empty() or not known_tids.has(utid):
				diag.add_error("%s::first_clear_unlock_towers[%d]" % [path, i], "Unknown unlock tower '%s'" % utid)
	var bosses: Array = campaign.get(&"bosses")
	var seen_b: Dictionary = {}
	for i in bosses.size():
		var b: EnemyResource = bosses[i] as EnemyResource
		validate_enemy_resource(b, "%s::bosses[%d]" % [path, i], diag)
		if b != null and not String(b.clz_name).is_empty():
			if seen_b.has(b.clz_name):
				diag.add_error("%s::bosses[%d].clz_name" % [path, i], "Duplicate boss clz_name '%s'" % b.clz_name)
			seen_b[b.clz_name] = true
	var waves: Array = campaign.get(&"waves")
	if waves.is_empty():
		diag.add_error("%s::waves" % path, "CampaignDefinition.waves cannot be empty")
	for i in waves.size():
		validate_wave(waves[i] as WaveResource, "%s::waves[%d]" % [path, i], diag)


static func validate_tower_fusion_recipe(
	recipe: Resource,
	path: String,
	diag: CombatCompiler.Diagnostics,
	seen_recipes: Dictionary = {},
	buff_group_policies: Dictionary = {},
	known_tower_ids: Dictionary = {}
) -> void:
	if recipe == null or recipe.get_script() != TowerFusionRecipeScript:
		diag.add_error(path, "Invalid TowerFusionRecipe resource")
		return
	var rid := StringName(str(recipe.get(&"recipe_id")))
	if rid == &"":
		diag.add_error("%s::recipe_id" % path, "recipe_id is required")
	elif seen_recipes.has(rid):
		diag.add_error("%s::recipe_id" % path, "Duplicate recipe_id '%s' (already in %s)" % [String(rid), str(seen_recipes[rid])])
	else:
		seen_recipes[rid] = path
	if str(recipe.get(&"title")).is_empty():
		diag.add_error("%s::title" % path, "title is required")
	var resolved_tower_ids := known_tower_ids if not known_tower_ids.is_empty() else collect_known_tower_ids()
	var req_types: Array = recipe.get(&"required_tower_types")
	if req_types.size() < 2:
		diag.add_error("%s::required_tower_types" % path, "At least 2 required_tower_types are required")
	else:
		var unique_req: Dictionary = {}
		for i in req_types.size():
			var rt := str(req_types[i])
			if rt.is_empty():
				diag.add_error("%s::required_tower_types[%d]" % [path, i], "Tower type ID cannot be empty")
			elif not resolved_tower_ids.has(rt):
				diag.add_error("%s::required_tower_types[%d]" % [path, i], "Unknown tower type '%s'" % rt)
			unique_req[rt] = true
		if unique_req.size() < 2:
			diag.add_error("%s::required_tower_types" % path, "At least 2 distinct required_tower_types are required")
	if int(recipe.get(&"min_star_level")) < 1:
		diag.add_error("%s::min_star_level" % path, "min_star_level must be >= 1")
	var elem := int(recipe.get(&"result_attack_element"))
	if elem < 0 or elem > 6:
		diag.add_error("%s::result_attack_element" % path, "result_attack_element must be in 0..6")
	var mods: Array = recipe.get(&"stat_modifiers")
	for i in mods.size():
		if not (mods[i] is AttributeModifierDef) or (mods[i] as AttributeModifierDef).attribute == &"":
			diag.add_error("%s::stat_modifiers[%d]" % [path, i], "Invalid AttributeModifierDef")
	var bundle: ModifierBundle = recipe.get(&"ability_bundle") as ModifierBundle
	if bundle == null:
		diag.add_error("%s::ability_bundle" % path, "ability_bundle is required")
	else:
		_validate_bundle(bundle, "%s::ability_bundle" % path, buff_group_policies, diag)


static func validate_legendary_item_recipe(
	recipe: Resource,
	path: String,
	diag: CombatCompiler.Diagnostics,
	seen_recipes: Dictionary = {},
	buff_group_policies: Dictionary = {}
) -> void:
	if recipe == null or recipe.get_script() != LegendaryItemRecipeScript:
		diag.add_error(path, "Invalid LegendaryItemRecipe resource")
		return
	var rid := StringName(str(recipe.get(&"recipe_id")))
	if rid == &"":
		diag.add_error("%s::recipe_id" % path, "recipe_id is required")
	elif seen_recipes.has(rid):
		diag.add_error("%s::recipe_id" % path, "Duplicate recipe_id '%s' (already in %s)" % [String(rid), str(seen_recipes[rid])])
	else:
		seen_recipes[rid] = path
	if str(recipe.get(&"title")).is_empty():
		diag.add_error("%s::title" % path, "title is required")
	if int(recipe.get(&"dust_cost")) < 0:
		diag.add_error("%s::dust_cost" % path, "dust_cost must be >= 0")
	if int(recipe.get(&"guaranteed_crit_interval")) < 0:
		diag.add_error("%s::guaranteed_crit_interval" % path, "guaranteed_crit_interval must be >= 0")
	var umods: Array = recipe.get(&"unique_modifiers")
	for i in umods.size():
		if not (umods[i] is AttributeModifierDef) or (umods[i] as AttributeModifierDef).attribute == &"":
			diag.add_error("%s::unique_modifiers[%d]" % [path, i], "Invalid AttributeModifierDef")
	var bundle: ModifierBundle = recipe.get(&"modifier_bundle") as ModifierBundle
	if bundle != null:
		_validate_bundle(bundle, "%s::modifier_bundle" % path, buff_group_policies, diag)


static func validate_synergy(
	syn: SynergyDefinition,
	path: String,
	diag: CombatCompiler.Diagnostics,
	seen_synergies: Dictionary = {},
	buff_group_policies: Dictionary = {}
) -> void:
	if syn == null:
		diag.add_error(path, "SynergyDefinition is null")
		return
	if syn.synergy_id == &"":
		diag.add_error("%s::synergy_id" % path, "synergy_id is required")
	elif seen_synergies.has(syn.synergy_id):
		diag.add_error("%s::synergy_id" % path, "Duplicate synergy_id '%s' (already in %s)" % [String(syn.synergy_id), str(seen_synergies[syn.synergy_id])])
	else:
		seen_synergies[syn.synergy_id] = path
	if syn.required_tag == &"":
		diag.add_error("%s::required_tag" % path, "required_tag is required")
	if syn.tiers.is_empty():
		diag.add_error("%s::tiers" % path, "SynergyDefinition.tiers cannot be empty")
	for i in syn.tiers.size():
		var t: Variant = syn.tiers[i]
		if not (t is Dictionary):
			diag.add_error("%s::tiers[%d]" % [path, i], "Tier entry must be a Dictionary")
			continue
		var td := t as Dictionary
		if int(td.get("required_count", 0)) < 1:
			diag.add_error("%s::tiers[%d].required_count" % [path, i], "required_count must be >= 1")
		var tb: Variant = td.get("bundle")
		if tb is ModifierBundle:
			_validate_bundle(tb as ModifierBundle, "%s::tiers[%d].bundle" % [path, i], buff_group_policies, diag)
		elif syn.global_stat_deltas.is_empty():
			diag.add_error("%s::tiers[%d].bundle" % [path, i], "Tier requires a ModifierBundle or SynergyDefinition.global_stat_deltas")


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
				for prop_name in [&"impact_buff", &"stun_buff", &"shield_buff", &"buff_definition", &"on_enter_buff", &"on_hit_buff"]:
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
	if buff.get(&"mana_shield_absorb_ratio") != null and float(buff.get(&"mana_shield_absorb_ratio")) > 0.0:
		if float(buff.get(&"mana_shield_mana_cost")) <= 0.0 or float(buff.get(&"mana_shield_damage_blocked")) <= 0.0:
			diag.add_error(path, "Mana Shield requires mana_shield_mana_cost > 0 and mana_shield_damage_blocked > 0")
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
	for arr_name in [&"periodic_effects", &"max_stack_effects", &"on_owner_death_effects", &"on_expire_effects", &"detonate_effects"]:
		var arr: Variant = buff.get(arr_name)
		if arr is Array:
			for i in arr.size():
				var sub_eff: Variant = arr[i]
				if sub_eff is Object:
					for p_name in [&"buff_definition", &"on_hit_buff", &"stun_buff"]:
						var nb: Variant = sub_eff.get(p_name)
						if nb is BuffDefinition:
							_validate_buff_res(nb as BuffDefinition, "%s::%s[%d].%s" % [path, String(arr_name), i, String(p_name)], buff_group_policies, diag)


static func validate_card(
	card: TacticalCardDefinition,
	path: String,
	seen_cards: Dictionary,
	buff_group_policies: Dictionary,
	diag: CombatCompiler.Diagnostics
) -> void:
	if card == null:
		diag.add_error(path, "TacticalCardDefinition is null")
		return
	if card.card_id == &"":
		diag.add_error("%s::card_id" % path, "card_id is required")
	elif seen_cards.has(card.card_id):
		diag.add_error("%s::card_id" % path, "Duplicate card_id '%s' (already defined in %s)" % [String(card.card_id), str(seen_cards[card.card_id])])
	else:
		seen_cards[card.card_id] = path
	if card.title.is_empty():
		diag.add_error("%s::title" % path, "title is required")
	if card.rarity < 0 or card.rarity > 3:
		diag.add_error("%s::rarity" % path, "rarity must be in 0..3")
	if card.max_stacks < 1:
		diag.add_error("%s::max_stacks" % path, "max_stacks must be >= 1")

	if card.immediate_feathers <= 0:
		match card.card_scope:
			TacticalCardDefinition.CardScope.GRANT_TOWER:
				if card.grant_tower_resource == null:
					diag.add_error(path, "GRANT_TOWER card requires grant_tower_resource")
			TacticalCardDefinition.CardScope.COMMAND_SKILL:
				if card.grant_skill_meta == null:
					diag.add_error(path, "COMMAND_SKILL card requires grant_skill_meta")
			TacticalCardDefinition.CardScope.TARGET_UNIT:
				if card.bundle == null and card.immediate_level_ups <= 0 and card.element_affinity_deltas.is_empty():
					diag.add_error(path, "TARGET_UNIT card requires bundle, immediate_level_ups, or element_affinity_deltas")
			TacticalCardDefinition.CardScope.EQUIPMENT:
				if card.grant_item_resource == null and card.bundle == null:
					diag.add_error(path, "EQUIPMENT card requires grant_item_resource or bundle")
			TacticalCardDefinition.CardScope.TOWER_TYPE:
				if card.affected_tower_type == &"" or card.bundle == null:
					diag.add_error(path, "TOWER_TYPE card requires affected_tower_type and bundle")
			TacticalCardDefinition.CardScope.GLOBAL_RULE:
				if card.bundle == null and card.global_stat_deltas.is_empty() and card.element_affinity_deltas.is_empty() and card.reroll_bonus <= 0:
					diag.add_error(path, "GLOBAL_RULE card requires bundle, global_stat_deltas, element_affinity_deltas, or reroll_bonus")
			TacticalCardDefinition.CardScope.SYNERGY_BOOST:
				if card.synergy_id == &"" and card.bundle == null:
					diag.add_error(path, "SYNERGY_BOOST card requires synergy_id or bundle")

	if card.bundle != null:
		_validate_bundle(card.bundle, "%s::bundle" % path, buff_group_policies, diag)


static func _validate_card(
	card: TacticalCardDefinition,
	path: String,
	seen_cards: Dictionary,
	buff_group_policies: Dictionary,
	diag: CombatCompiler.Diagnostics
) -> void:
	validate_card(card, path, seen_cards, buff_group_policies, diag)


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
			for eff in rule.effects:
				if eff == null:
					continue
				for prop_name in [&"buff_definition", &"on_hit_buff"]:
					var b: Variant = eff.get(prop_name)
					if b is BuffDefinition:
						_validate_buff_res(b as BuffDefinition, "%s::trigger_rules[%d].%s" % [path, i, String(prop_name)], buff_group_policies, diag)


static func _validate_rule(rule: TriggerRuleDefinition, path: String, diag: CombatCompiler.Diagnostics) -> void:
	if rule.event_name == &"":
		diag.add_error(path, "TriggerRuleDefinition.event_name is required")
	elif not (rule.event_name in KNOWN_EVENTS):
		diag.add_error(path, "Unknown TriggerRuleDefinition.event_name '%s'" % String(rule.event_name))
