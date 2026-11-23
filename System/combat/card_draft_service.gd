class_name CardDraftService
extends RefCounted

signal offer_generated(cards: Array)
signal card_applied(card: TacticalCardDefinition, target: Object)

var rng: RandomNumberGenerator = null
var pool: Array[TacticalCardDefinition] = []
var taken_card_ids: Dictionary[StringName, bool] = {}
var current_offer: Array[TacticalCardDefinition] = []
var rerolls_remaining: int = 1
var fallback_feathers := 0


func _init(p_rng: RandomNumberGenerator = null) -> void:
	rng = p_rng if p_rng != null else RandomNumberGenerator.new()


func register_cards(cards: Array) -> void:
	for c in cards:
		if c is TacticalCardDefinition and not pool.has(c):
			pool.append(c)


func is_card_eligible(card: TacticalCardDefinition, deployed_tower_types: Dictionary = {}) -> bool:
	if card == null or card.card_id == &"":
		return false
	if card.unique_per_run and taken_card_ids.has(card.card_id):
		return false
	if card.required_tower_type != &"":
		if not deployed_tower_types.has(card.required_tower_type):
			return false
	return true


func roll_offer(count: int = 3, deployed_tower_types: Dictionary = {}, exclude_ids: Dictionary = {}) -> Array[TacticalCardDefinition]:
	var candidates: Array[TacticalCardDefinition] = []
	for card in pool:
		if not is_card_eligible(card, deployed_tower_types):
			continue
		if exclude_ids.has(card.card_id):
			continue
		candidates.append(card)

	var picked: Array[TacticalCardDefinition] = []
	var used_scopes: Dictionary[int, bool] = {}
	while picked.size() < count and not candidates.is_empty():
		var idx: int = _pick_index(candidates, used_scopes, picked.size() == 1 and used_scopes.size() == 1)
		var chosen: TacticalCardDefinition = candidates[idx]
		candidates.remove_at(idx)
		picked.append(chosen)
		used_scopes[int(chosen.card_scope)] = true

	if fallback_feathers > 0:
		while picked.size() < count:
			var fallback := TacticalCardDefinition.new()
			fallback.card_id = StringName("field_supply_%d" % picked.size())
			fallback.title = "战地补给"
			fallback.desc = "立即获得 %d 羽灵。" % fallback_feathers
			fallback.unique_per_run = false
			fallback.immediate_feathers = fallback_feathers
			picked.append(fallback)
	current_offer = picked
	offer_generated.emit(picked)
	return picked


func reroll(count: int = 3, deployed_tower_types: Dictionary = {}) -> Array[TacticalCardDefinition]:
	if rerolls_remaining <= 0:
		return []
	var exclude: Dictionary = {}
	for c in current_offer:
		exclude[c.card_id] = true
	var has_alternative := false
	for card in pool:
		if not exclude.has(card.card_id) and is_card_eligible(card, deployed_tower_types):
			has_alternative = true
			break
	if not has_alternative or count <= 0:
		return []
	var next_offer := roll_offer(count, deployed_tower_types, exclude)
	if next_offer.is_empty():
		return []
	rerolls_remaining -= 1
	return next_offer


func _collect_deployed_tower_types(battle_ctx) -> Dictionary:
	var types: Dictionary = {}
	if battle_ctx != null and battle_ctx.has_method(&"get_active_allies"):
		for u in battle_ctx.call(&"get_active_allies"):
			if is_instance_valid(u):
				var clz: Variant = u.get(&"clazz")
				if clz != null and clz.get(&"clz_name") != null:
					types[StringName(str(clz.get(&"clz_name")))] = true
	return types


func _is_valid_ally_target(unit: Object) -> bool:
	if not is_instance_valid(unit):
		return false
	if unit.has_method(&"is_alive") and not unit.call(&"is_alive"):
		return false
	var pg: Variant = unit.get(&"player_group")
	if pg != null and int(pg) != 0:
		return false
	return true


func _get_sos() -> Object:
	var loop := Engine.get_main_loop()
	return (loop as SceneTree).root.get_node_or_null(^"SOS") if loop is SceneTree else null


func apply_card(
	card: TacticalCardDefinition,
	battle_ctx,
	target_unit: Object = null,
	builder_unit: Object = null,
	allow_unoffered: bool = false
) -> bool:
	if card == null or battle_ctx == null:
		return false
	if not allow_unoffered and not current_offer.has(card):
		return false
	if not is_card_eligible(card, _collect_deployed_tower_types(battle_ctx)):
		return false

	if card.immediate_feathers > 0:
		var sos := _get_sos()
		var main_node: Object = sos.get(&"main") if is_instance_valid(sos) else null
		var player: Object = main_node.get(&"player_controller") if is_instance_valid(main_node) else null
		if not current_offer.has(card) or not is_instance_valid(player):
			return false
		current_offer.clear()
		player.call(&"set_money", player, int(player.get(&"money")) + card.immediate_feathers)
		card_applied.emit(card, null)
		return true

	var ok := false
	match card.card_scope:
		TacticalCardDefinition.CardScope.GRANT_TOWER:
			var builder: Object = builder_unit if is_instance_valid(builder_unit) else target_unit
			if _is_valid_ally_target(builder) and card.grant_tower_resource != null:
				var skill_sys := _get_skill_system()
				if skill_sys != null and skill_sys.has_method(&"grant_build_tower"):
					ok = skill_sys.call(&"grant_build_tower", builder, card.grant_tower_resource) != null
		TacticalCardDefinition.CardScope.COMMAND_SKILL:
			var holder: Object = target_unit if is_instance_valid(target_unit) else builder_unit
			if _is_valid_ally_target(holder) and card.grant_skill_meta != null:
				var skill_sys := _get_skill_system()
				if skill_sys != null and skill_sys.has_method(&"grant_skill"):
					ok = skill_sys.call(&"grant_skill", holder, card.grant_skill_meta) != null
		TacticalCardDefinition.CardScope.TARGET_UNIT:
			if _is_valid_ally_target(target_unit) and card.bundle != null:
				if battle_ctx.has_method(&"apply_unit_bundle"):
					battle_ctx.call(&"apply_unit_bundle", card.bundle, target_unit, "card:%s" % String(card.card_id))
				else:
					var scope: CombatTypes.LeaseScope = battle_ctx.apply_bundle(
						card.bundle, target_unit, "card:%s:%d" % [String(card.card_id), target_unit.get_instance_id()]
					)
					battle_ctx.track_persistent_scope(scope)
				ok = true
		TacticalCardDefinition.CardScope.EQUIPMENT:
			if _is_valid_ally_target(target_unit) and target_unit is BaseUnit and (target_unit as Node).is_inside_tree():
				var item_res: ItemResource = card.grant_item_resource as ItemResource
				if item_res == null and card.bundle != null:
					item_res = ItemResource.new()
					item_res.code = String(card.card_id)
					item_res.title = card.title
					item_res.desc = card.desc
					item_res.icon_path = card.icon_path
					item_res.modifier_bundle = card.bundle
				var item_sys := _get_item_system()
				if item_res != null and item_sys != null:
					ok = item_sys.call(&"grant_item", target_unit, item_res) != null
		TacticalCardDefinition.CardScope.TOWER_TYPE, TacticalCardDefinition.CardScope.GLOBAL_RULE:
			var tower_type := card.affected_tower_type
			if card.card_scope == TacticalCardDefinition.CardScope.GLOBAL_RULE or tower_type != &"":
				ok = battle_ctx.install_scoped_bundle(card.bundle, "card:%s" % String(card.card_id), tower_type)
		TacticalCardDefinition.CardScope.SYNERGY_BOOST:
			if card.synergy_id != &"":
				battle_ctx.synergies.add_count_bonus(card.synergy_id, card.synergy_count_delta)
				battle_ctx.recompute_synergies()
				ok = true
			if card.bundle != null:
				var s_scope: CombatTypes.LeaseScope = battle_ctx.apply_bundle(
					card.bundle, null, "synergy_card:%s" % String(card.card_id)
				)
				battle_ctx.track_persistent_scope(s_scope)
				ok = true

	if ok:
		if card.unique_per_run:
			taken_card_ids[card.card_id] = true
		current_offer.clear()
		card_applied.emit(card, target_unit if is_instance_valid(target_unit) else builder_unit)
	return ok


func _pick_index(candidates: Array[TacticalCardDefinition], used_scopes: Dictionary, prefer_new_scope: bool) -> int:
	if prefer_new_scope:
		var diverse_indices: Array[int] = []
		for i in candidates.size():
			if not used_scopes.has(int(candidates[i].card_scope)):
				diverse_indices.append(i)
		if not diverse_indices.is_empty():
			return diverse_indices[rng.randi_range(0, diverse_indices.size() - 1)]
	return rng.randi_range(0, candidates.size() - 1)


func _get_skill_system() -> Object:
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(sys_util):
			return sys_util.get(&"skill_system")
	return null


func _get_item_system() -> Object:
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(sys_util):
			return sys_util.get(&"item_system")
	return null


func clear() -> void:
	pool.clear()
	taken_card_ids.clear()
	current_offer.clear()
	rerolls_remaining = 1
