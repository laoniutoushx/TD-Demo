extends RefCounted

const ContentValidatorScript = preload("res://System/combat/content_validator.gd")
const CampaignDefinitionScript = preload("res://System/combat/campaign_definition.gd")
const TowerFusionRecipeScript = preload("res://System/combat/tower_fusion_recipe.gd")
const LegendaryItemRecipeScript = preload("res://System/item_system/domain/legendary_item_recipe.gd")

const CAMPAIGNS_DIR := "res://Content/campaigns"
const TOWERS_DIR := "res://Content/towers"
const BOSSES_DIR := "res://Content/bosses"
const TOWER_FUSIONS_DIR := "res://Content/recipes/tower_fusions"
const LEGENDARY_ITEMS_DIR := "res://Content/recipes/legendary_items"
const BLESSINGS_DIR := "res://Content/blessings"
const RESONANCES_DIR := "res://Content/resonances"
const ENEMY_AURAS_DIR := "res://Content/buffs/enemy_auras"

static var _loaded: bool = false
static var _campaigns: Dictionary = {}          # StringName -> CampaignDefinition
static var _towers: Dictionary = {}             # StringName -> TurretResource
static var _bosses: Dictionary = {}             # StringName -> EnemyResource
static var _tower_fusions: Dictionary = {}      # StringName -> TowerFusionRecipe
static var _legendary_items: Dictionary = {}    # StringName -> LegendaryItemRecipe
static var _blessings: Dictionary = {}          # StringName -> TacticalCardDefinition
static var _resonances: Dictionary = {}         # StringName -> SynergyDefinition
static var _enemy_auras: Dictionary = {}        # StringName -> ModifierBundle
static var _last_errors: Array[Dictionary] = []


static func ensure_loaded() -> void:
	if _loaded:
		return
	reload()


static func reload() -> CombatCompiler.Diagnostics:
	_campaigns.clear()
	_towers.clear()
	_bosses.clear()
	_tower_fusions.clear()
	_legendary_items.clear()
	_blessings.clear()
	_resonances.clear()
	_enemy_auras.clear()
	_last_errors.clear()

	var diag := CombatCompiler.Diagnostics.new()
	var seen_towers: Dictionary = {}
	var seen_campaigns: Dictionary = {}
	var seen_stage_ids: Dictionary = {}
	var seen_fusions: Dictionary = {}
	var seen_legendaries: Dictionary = {}
	var seen_blessings: Dictionary = {}
	var seen_resonances: Dictionary = {}
	var buff_policies: Dictionary = {}

	for path in _list_tres(TOWERS_DIR):
		var res := ResourceLoader.load(path)
		if res is TurretResource:
			var t_diag := CombatCompiler.Diagnostics.new()
			ContentValidatorScript.validate_tower(res as TurretResource, path, t_diag, seen_towers)
			if t_diag.is_ok():
				_towers[StringName((res as TurretResource).clz_name)] = res
			else:
				_append_errors(diag, t_diag)
		else:
			diag.add_error(path, "Expected TurretResource")

	var known_tower_ids: Dictionary = ContentValidatorScript.collect_known_tower_ids(_towers)

	for path in _list_tres(BOSSES_DIR):
		var res := ResourceLoader.load(path)
		if res is EnemyResource:
			var b_diag := CombatCompiler.Diagnostics.new()
			ContentValidatorScript.validate_enemy_resource(res as EnemyResource, path, b_diag)
			var bid := StringName((res as EnemyResource).clz_name)
			if _bosses.has(bid):
				b_diag.add_error("%s::clz_name" % path, "Duplicate boss clz_name '%s'" % String(bid))
			if b_diag.is_ok():
				_bosses[bid] = res
			else:
				_append_errors(diag, b_diag)
		else:
			diag.add_error(path, "Expected EnemyResource")

	for path in _list_tres(TOWER_FUSIONS_DIR):
		var res := ResourceLoader.load(path)
		var f_diag := CombatCompiler.Diagnostics.new()
		ContentValidatorScript.validate_tower_fusion_recipe(res, path, f_diag, seen_fusions, buff_policies, known_tower_ids)
		if f_diag.is_ok():
			_tower_fusions[StringName(str(res.get(&"recipe_id")))] = res
		else:
			_append_errors(diag, f_diag)

	for path in _list_tres(LEGENDARY_ITEMS_DIR):
		var res := ResourceLoader.load(path)
		var l_diag := CombatCompiler.Diagnostics.new()
		ContentValidatorScript.validate_legendary_item_recipe(res, path, l_diag, seen_legendaries, buff_policies)
		if l_diag.is_ok():
			_legendary_items[StringName(str(res.get(&"recipe_id")))] = res
		else:
			_append_errors(diag, l_diag)

	for path in _list_tres(BLESSINGS_DIR):
		var res := ResourceLoader.load(path)
		if res is TacticalCardDefinition:
			var bl_diag := CombatCompiler.Diagnostics.new()
			ContentValidatorScript.validate_card(res as TacticalCardDefinition, path, seen_blessings, buff_policies, bl_diag)
			if bl_diag.is_ok():
				_blessings[(res as TacticalCardDefinition).card_id] = res
			else:
				_append_errors(diag, bl_diag)
		else:
			diag.add_error(path, "Expected TacticalCardDefinition")

	for path in _list_tres(RESONANCES_DIR):
		var res := ResourceLoader.load(path)
		if res is SynergyDefinition:
			var r_diag := CombatCompiler.Diagnostics.new()
			ContentValidatorScript.validate_synergy(res as SynergyDefinition, path, r_diag, seen_resonances, buff_policies)
			if r_diag.is_ok():
				_resonances[(res as SynergyDefinition).synergy_id] = res
			else:
				_append_errors(diag, r_diag)
		else:
			diag.add_error(path, "Expected SynergyDefinition")

	for path in _list_tres(ENEMY_AURAS_DIR):
		var res := ResourceLoader.load(path)
		if res is ModifierBundle:
			var bundle := res as ModifierBundle
			if bundle.aura_buff != null:
				var a_diag := CombatCompiler.Diagnostics.new()
				ContentValidatorScript._validate_bundle(bundle, path, buff_policies, a_diag)
				if a_diag.is_ok():
					_enemy_auras[bundle.bundle_id] = bundle
				else:
					_append_errors(diag, a_diag)

	for path in _list_tres(CAMPAIGNS_DIR):
		var res := ResourceLoader.load(path)
		var c_diag := CombatCompiler.Diagnostics.new()
		ContentValidatorScript.validate_campaign(res, path, c_diag, seen_campaigns, buff_policies, seen_stage_ids)
		if c_diag.is_ok():
			_campaigns[StringName(str(res.get(&"campaign_id")))] = res
		else:
			_append_errors(diag, c_diag)

	_last_errors = diag.errors.duplicate()
	_loaded = true
	return diag


static func _append_errors(dst: CombatCompiler.Diagnostics, src: CombatCompiler.Diagnostics) -> void:
	for err in src.errors:
		dst.add_error(str(err.get("path", "")), str(err.get("message", "")))


static func _list_tres(dir_path: String) -> Array[String]:
	var result: Array[String] = []
	# Enumerate logical resource names, including remapped files in exported packs.
	for entry in ResourceLoader.list_directory(dir_path):
		if not entry.begins_with(".") and entry.ends_with(".tres"):
			result.append(dir_path.path_join(entry))
	result.sort()
	return result


static func get_last_errors() -> Array[Dictionary]:
	return _last_errors.duplicate()


static func get_campaigns() -> Dictionary:
	ensure_loaded()
	return _campaigns.duplicate()


static func get_campaigns_sorted() -> Array[Resource]:
	ensure_loaded()
	var list: Array[Resource] = []
	for c in _campaigns.values():
		if c is Resource:
			list.append(c as Resource)
	list.sort_custom(func(a: Resource, b: Resource) -> bool:
		var sa := int(a.get(&"stage_id"))
		var sb := int(b.get(&"stage_id"))
		if sa != sb:
			return sa < sb
		return String(a.get(&"campaign_id")) < String(b.get(&"campaign_id"))
	)
	return list


static func get_campaign(campaign_id: StringName) -> Resource:
	ensure_loaded()
	return _campaigns.get(campaign_id)


static func get_campaign_by_stage(stage_id: int) -> Resource:
	ensure_loaded()
	for c in get_campaigns_sorted():
		if int(c.get(&"stage_id")) == stage_id:
			return c
	return null


static func get_towers() -> Dictionary:
	ensure_loaded()
	return _towers.duplicate()


## Stable registration order keeps the wave and aura prefixes intact.
## Include inline ability and orb definitions before the first cast.
static func combat_tower_roots() -> Array:
	ensure_loaded()
	var ids := _towers.keys()
	ids.sort()
	var roots := []
	for id in ids:
		roots.append(_towers[id])
	return roots


static func get_tower(tower_id: StringName) -> TurretResource:
	ensure_loaded()
	return _towers.get(tower_id) as TurretResource


static func get_bosses() -> Dictionary:
	ensure_loaded()
	return _bosses.duplicate()


static func get_tower_fusion_recipes() -> Dictionary:
	ensure_loaded()
	return _tower_fusions.duplicate()


static func get_tower_fusion_recipe(recipe_id: StringName) -> Resource:
	ensure_loaded()
	return _tower_fusions.get(recipe_id)


static func get_legendary_item_recipes() -> Dictionary:
	ensure_loaded()
	return _legendary_items.duplicate()


static func get_legendary_item_recipe(recipe_id: StringName) -> Resource:
	ensure_loaded()
	return _legendary_items.get(recipe_id)


static func get_blessings() -> Array[TacticalCardDefinition]:
	ensure_loaded()
	var list: Array[TacticalCardDefinition] = []
	var keys: Array = _blessings.keys()
	keys.sort_custom(func(a, b) -> bool: return String(a) < String(b))
	for k in keys:
		var c: Variant = _blessings[k]
		if c is TacticalCardDefinition:
			list.append(c as TacticalCardDefinition)
	return list


static func get_blessing(card_id: StringName) -> TacticalCardDefinition:
	ensure_loaded()
	return _blessings.get(card_id) as TacticalCardDefinition


static func get_resonances() -> Array[SynergyDefinition]:
	ensure_loaded()
	var list: Array[SynergyDefinition] = []
	var keys: Array = _resonances.keys()
	keys.sort_custom(func(a, b) -> bool: return String(a) < String(b))
	for k in keys:
		var s: Variant = _resonances[k]
		if s is SynergyDefinition:
			list.append(s as SynergyDefinition)
	return list


static func get_resonance(synergy_id: StringName) -> SynergyDefinition:
	ensure_loaded()
	return _resonances.get(synergy_id) as SynergyDefinition


static func get_enemy_auras() -> Array[ModifierBundle]:
	ensure_loaded()
	var list: Array[ModifierBundle] = []
	var keys: Array = _enemy_auras.keys()
	keys.sort_custom(func(a, b) -> bool: return String(a) < String(b))
	for k in keys:
		var b: Variant = _enemy_auras[k]
		if b is ModifierBundle:
			list.append(b as ModifierBundle)
	return list


static func get_enemy_aura(aura_id: StringName) -> ModifierBundle:
	ensure_loaded()
	return _enemy_auras.get(aura_id) as ModifierBundle


static func register_campaign(campaign: Resource, source_path: String = "<runtime>") -> CombatCompiler.Diagnostics:
	ensure_loaded()
	var seen_campaigns: Dictionary = {}
	var seen_stage_ids: Dictionary = {}
	for existing_id in _campaigns.keys():
		var existing: Resource = _campaigns[existing_id]
		var existing_path: String = existing.resource_path if (existing != null and not existing.resource_path.is_empty()) else "<registry:%s>" % String(existing_id)
		seen_campaigns[existing_id] = existing_path
		if existing != null:
			seen_stage_ids[int(existing.get(&"stage_id"))] = existing_path
	var diag := CombatCompiler.Diagnostics.new()
	ContentValidatorScript.validate_campaign(campaign, source_path, diag, seen_campaigns, {}, seen_stage_ids)
	if diag.is_ok():
		_campaigns[StringName(str(campaign.get(&"campaign_id")))] = campaign
	return diag


static func register_tower(tower: TurretResource, source_path: String = "<runtime>") -> CombatCompiler.Diagnostics:
	ensure_loaded()
	var diag := CombatCompiler.Diagnostics.new()
	ContentValidatorScript.validate_tower(tower, source_path, diag)
	if diag.is_ok():
		_towers[StringName(tower.clz_name)] = tower
	return diag


static func register_tower_fusion_recipe(recipe: Resource, source_path: String = "<runtime>") -> CombatCompiler.Diagnostics:
	ensure_loaded()
	var diag := CombatCompiler.Diagnostics.new()
	var known_ids: Dictionary = ContentValidatorScript.collect_known_tower_ids(_towers)
	ContentValidatorScript.validate_tower_fusion_recipe(recipe, source_path, diag, {}, {}, known_ids)
	if diag.is_ok():
		_tower_fusions[StringName(str(recipe.get(&"recipe_id")))] = recipe
	return diag


static func register_legendary_item_recipe(recipe: Resource, source_path: String = "<runtime>") -> CombatCompiler.Diagnostics:
	ensure_loaded()
	var diag := CombatCompiler.Diagnostics.new()
	ContentValidatorScript.validate_legendary_item_recipe(recipe, source_path, diag)
	if diag.is_ok():
		_legendary_items[StringName(str(recipe.get(&"recipe_id")))] = recipe
	return diag


static func register_blessing(card: TacticalCardDefinition, source_path: String = "<runtime>") -> CombatCompiler.Diagnostics:
	ensure_loaded()
	var diag := CombatCompiler.Diagnostics.new()
	ContentValidatorScript.validate_card(card, source_path, {}, {}, diag)
	if diag.is_ok():
		_blessings[card.card_id] = card
	return diag


static func register_resonance(syn: SynergyDefinition, source_path: String = "<runtime>") -> CombatCompiler.Diagnostics:
	ensure_loaded()
	var diag := CombatCompiler.Diagnostics.new()
	ContentValidatorScript.validate_synergy(syn, source_path, diag)
	if diag.is_ok():
		_resonances[syn.synergy_id] = syn
	return diag


static func clear_cache() -> void:
	_campaigns.clear()
	_towers.clear()
	_bosses.clear()
	_tower_fusions.clear()
	_legendary_items.clear()
	_blessings.clear()
	_resonances.clear()
	_enemy_auras.clear()
	_last_errors.clear()
	_loaded = false
