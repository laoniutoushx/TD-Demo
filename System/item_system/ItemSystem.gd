class_name ItemSystem extends Node3D

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

signal loot_recorded(action: StringName, item_resource: ItemResource)

const Balance = preload("res://System/combat/balance_profile.gd")


const TerrainSampler = preload("res://render_v10/terrain.gd")
const ItemMergeServiceScript = preload("res://System/item_system/item_merge_service.gd")

# Own the packed scene for this system lifetime. Its script also uses CommonUtil.
var _chest: PackedScene = load("res://System/item_system/resources/treasure_chest.tscn")
var dust_balance: int = 0
var backpack_items: Array[ItemResource] = []
var pity_misses: int = 0
var _drop_rng := RandomNumberGenerator.new()

func _ready() -> void:
	SystemUtil.item_system = self
	# 在系统启动时，初始化所有 item template resource，将起保存在 container 当中
	CommonUtil.load_resources_to_container_from_directory("res://System/item_system/resources/", ItemManager.container())


func _sample_ground_y(pos: Vector3) -> float:
	if pos.y != 0.0:
		return pos.y
	return TerrainSampler.sample_ground_height(pos.x, pos.z)


func _compute_ejection_position(chest_pos: Vector3, blocker_center: Vector3, clearance_radius: float, seed_idx: int = 0) -> Vector3:
	var offset := chest_pos - blocker_center
	offset.y = 0.0
	if offset.length_squared() < 0.04:
		var angle := float(seed_idx) * 1.15 + 0.65
		offset = Vector3(cos(angle), 0.0, sin(angle))
	var target := blocker_center + offset.normalized() * clearance_radius
	target.y = _sample_ground_y(target)
	return target


## 当建造防御塔压住地面宝箱时，将范围内的宝箱自动挤出至建筑占地外缘
func eject_chests_from_footprint(center: Vector3, clearance_radius: float = 2.8, tree: SceneTree = null) -> void:
	var active_tree := tree if tree != null else get_tree()
	if active_tree == null:
		return
	var chests := active_tree.get_nodes_in_group("treasure_chests")
	var inner_radius_sq := (clearance_radius * 0.85) * (clearance_radius * 0.85)
	var idx := 0
	for node in chests:
		if not is_instance_valid(node) or node.is_queued_for_deletion():
			continue
		if not (node is Node3D):
			continue
		var chest := node as Node3D
		var delta := chest.global_position - center
		delta.y = 0.0
		if delta.length_squared() < inner_radius_sq:
			var target := _compute_ejection_position(chest.global_position, center, clearance_radius, idx)
			if chest.has_method("eject_to"):
				chest.call("eject_to", target)
			else:
				chest.global_position = target
			idx += 1


var _indexed_loot := CombatRuntime.has(&"indexed-loot")


## 掉落装备时若落在已有防御塔占地内部，自动偏移到建筑外缘避免模型掩埋
func resolve_drop_position(origin: Vector3, tree: SceneTree = null) -> Vector3:
	var active_tree := tree if tree != null else get_tree()
	if active_tree == null:
		return origin
	var resolved := origin
	var idx := 0
	# SceneTree keeps the same relative tree order for both groups. Mirror
	# images can leave selectable_units after ready, so membership stays live.
	var group := &"drop_blocking_turrets" if _indexed_loot else &"selectable_units"
	for node in active_tree.get_nodes_in_group(group):
		if not is_instance_valid(node) or not (node is Turret) or not (node is Node3D):
			continue
		var turret := node as Turret
		if _indexed_loot and not turret.is_in_group(&"selectable_units"):
			continue
		if not turret.is_alive() or not turret.is_inside_tree():
			continue
		var turret_pos: Vector3 = (node as Node3D).global_position
		var delta: Vector3 = resolved - turret_pos
		delta.y = 0.0
		if delta.length_squared() < 2.2 * 2.2:
			resolved = _compute_ejection_position(resolved, turret_pos, 2.75, idx)
			idx += 1
	return resolved


# drop_item 
func drop_item(unit: BaseUnit) -> void:
	var drop_item_metas = unit.drop_item_metas
	if drop_item_metas and drop_item_metas.size() > 0:
		
		for drop_item_key in drop_item_metas.keys():
			var drop_item: DropItem = drop_item_metas[drop_item_key]
			if SOS.main.prob.chance_fast(drop_item.chance):
				# 创建装备模型
				var chest_model: Node3D = drop_item.scene.instantiate()
				chest_model.steup(drop_item)
				chest_model.set_meta(&"monster_loot", true)
				SOS.main.item_system.add_child(chest_model)
				chest_model.global_position = resolve_drop_position(unit.global_position, get_tree())


# generate chest
func generate_chest(item: Item, position: Vector3) -> TreasureChest:
	var chest: TreasureChest = item.chest
	
	# add to item system
	if chest.get_parent(): chest.reparent(self)
	else: add_child(chest)
	chest.process_mode = Node.PROCESS_MODE_INHERIT
	chest.show()

	chest.global_position = position
	
	return chest



func try_use_consumable(item: Item, attr_svc_override: AttributeService = null) -> bool:
	if not is_instance_valid(item) or item.item_res == null:
		return false
	var unit := item.unit
	if not is_instance_valid(unit) or not unit.is_alive() or unit.item_map.get(item.code) != item:
		return false
	if item.item_res.code == "healing_potion":
		if unit.health >= unit.max_health:
			return false
		unit.health += unit.max_health * item.item_res.value
		if is_instance_valid(item) and is_instance_valid(unit) and unit.item_map.get(item.code) == item:
			remove_item_from_inventory(item)
		return true
	if item.item_res.consumable_level_up_amount > 0:
		if unit.get(&"can_level_up") == false or unit.get(&"runtime") == null or not unit.runtime.can_level_up:
			if is_instance_valid(SOS) and is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
				SOS.main.message_bar.set_message("该防御塔不可升级，无法使用经验丹")
			return false
		if unit.runtime.unit_level >= unit.runtime.max_level:
			if is_instance_valid(SOS) and is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
				SOS.main.message_bar.set_message("该防御塔已达等级上限")
			return false
		var gained: int = unit.runtime.force_level_up(item.item_res.consumable_level_up_amount)
		if gained <= 0:
			return false
		var attr_svc: AttributeService = attr_svc_override
		if attr_svc == null and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.buff_system):
			attr_svc = SystemUtil.buff_system.attribute_service
		if attr_svc != null:
			unit.runtime.sync_attribute_leases(unit, attr_svc)
		else:
			unit.runtime.sync_base_four_stats_to_unit(unit)
		if unit.has_signal(&"level_up"):
			unit.level_up.emit(unit, unit.runtime.unit_level)
		if is_instance_valid(SignalBus):
			SignalBus.unit_level_up.emit(unit.get_instance_id(), unit, unit.runtime.unit_level)
		if unit.has_signal(&"level_changed"):
			unit.level_changed.emit(unit, unit.runtime.unit_level)
		if unit.has_method(&"notify_hud_state_changed"):
			unit.call(&"notify_hud_state_changed")
		elif unit.has_signal(&"hud_state_changed"):
			unit.hud_state_changed.emit(unit)
		if is_instance_valid(item) and is_instance_valid(unit) and unit.item_map.get(item.code) == item:
			remove_item_from_inventory(item)
		return true
	return false


func remove_item_from_inventory(reference: Item):

	# 从背包中删除 item
	if reference != null and reference.unit != null:
		var unit: BaseUnit = reference.unit
		if unit.item_map.has(reference.code):
			remove_effects(reference, unit)
			unit.item_map.erase(reference.code)
			SignalBus.unit_item_removed.emit(unit, reference)

			# res 中也清除
			# unit.item_metas.erase(reference.item_res)

			reference.queue_free()
			print("Item %s removed from inventory." % reference.code)
		else:
			printerr("ERROR: Item %s not found in inventory." % reference.code)
	else:
		printerr("ERROR: Invalid item reference.")





	
# 实例化 技能
func initialize_items(source_unit: BaseUnit, item_metas: Array[ItemResource]) -> Dictionary:
	var item_map: Dictionary = {}
	for idx in range(item_metas.size()):
		var item: Item = _initialize_item(source_unit, item_metas[idx], idx)

		if item != null:
			_apply_bundle_effects(item, source_unit)

			item.unit = source_unit
			item_map[item.code] = item

			# add to unit tree
			item.name = item.code
			source_unit.add_child(item)
			if is_instance_valid(item.item_script_instance):
				item.add_child(item.item_script_instance)

	return item_map


const MAX_ITEM_SLOTS: int = 3


func get_max_slots_for_unit(source: BaseUnit) -> int:
	if is_instance_valid(source) and source.get(&"is_illusion") == true:
		return 0
	if is_instance_valid(source) and source.get(&"runtime") != null:
		return clampi(int(source.runtime.equip_slots_unlocked), 0, MAX_ITEM_SLOTS)
	return MAX_ITEM_SLOTS


func can_grant_item(source: BaseUnit, item_res: ItemResource) -> bool:
	if not is_instance_valid(source) or item_res == null or source.get(&"is_illusion") == true:
		return false
	if not source.is_alive() or source.player_group != 0:
		return false
	if source.item_map.size() >= get_max_slots_for_unit(source):
		return false
	if item_res.code != null and item_res.code != "" and source.item_map.has(item_res.code):
		return false
	return true


func grant_item(source: BaseUnit, item_res: ItemResource) -> Item:
	if not can_grant_item(source, item_res):
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			if is_instance_valid(source) and source.item_map.size() >= MAX_ITEM_SLOTS:
				SOS.main.message_bar.set_message("无法装备：背包已满")
			elif is_instance_valid(source) and item_res != null and source.item_map.has(item_res.code):
				SOS.main.message_bar.set_message("已拥有同类物品")
		return null
	var new_item: Item = _initialize_item(source, item_res, source.item_map.size())
	if new_item == null:
		return null
	if new_item.code == null or new_item.code == "":
		new_item.code = new_item.id
	var key := new_item.code
	_apply_bundle_effects(new_item, source)
	new_item.unit = source
	source.item_map[key] = new_item
	new_item.name = key
	source.add_child(new_item)
	if is_instance_valid(new_item.item_script_instance):
		new_item.add_child(new_item.item_script_instance)
	SignalBus.unit_item_added.emit(source, new_item)
	return new_item
	
 # 实例化
func _initialize_item(source_unit: BaseUnit, item_meta_res: ItemResource, idx: int = 0) -> Item:
	if item_meta_res != null:
		for level_definition in item_meta_res.item_level_config:
			if level_definition != null and not level_definition is ItemResource:
				push_error("Invalid item level resource: " + item_meta_res.resource_path)
				return null
		var item: Item = Item.new()
		item.unit = source_unit
		CommonUtil.bean_properties_copy(item_meta_res, item)
		item.item_script = item_meta_res.item_script
		item.item_res = item_meta_res.duplicate() as ItemResource if item_meta_res.is_growth_equip else item_meta_res
		item.equip_level = clampi(item_meta_res.equip_level, 1, maxi(1, item_meta_res.equip_max_level))
		item.equip_exp = maxf(0.0, item_meta_res.equip_exp)
		item.equip_kills = maxi(0, item_meta_res.equip_kills)
		item.sort = idx
		if item.code == null:
			printerr("ERROR: item code not define")
			
		# skill id
		item.id = UUID.v4()

		if item.item_script != null:
			item.item_script_instance = item.item_script.new()
		elif not item_meta_res.has_runtime_effect():
			push_error("Item missing runtime effect: %s (%s)" % [item_meta_res.code, item_meta_res.resource_path])

		# 初始化 item chest
		item.chest = _chest.instantiate()
		item.chest.drop_item = DropItem.new()
		item.chest.drop_item.item_name = item.code
		item.chest.drop_item.chance = 10000 # 100% 掉
		
		return item
	
	return null
	


func pick_up(source: BaseUnit, chest: TreasureChest) -> Item:
	var max_slots := get_max_slots_for_unit(source)
	if not is_instance_valid(source) or not is_instance_valid(chest) or chest.is_queued_for_deletion() or chest.has_meta(&"warehouse_reserved") or max_slots <= 0 or source.item_map.size() >= max_slots:
		if is_instance_valid(SOS.main):
			SOS.main.message_bar.set_message("无法拾取：该单位装备栏已满或未解锁" if max_slots <= 0 else "无法拾取：背包已满或目标失效")
		return null
	var item_res: ItemResource = chest.get(&"item_resource") as ItemResource
	var item_code := ""
	if item_res != null:
		item_code = item_res.code
	else:
		var chest_drop: DropItem = chest.drop_item
		if chest_drop == null:
			return null
		item_code = chest_drop.item_name
		item_res = CommonUtil.get_resource(chest_drop.item_name, ItemManager.container())
	if source.item_map.has(item_code):
		if is_instance_valid(SOS.main):
			SOS.main.message_bar.set_message("已拥有同类物品")
		return null
	if item_res == null:
		printerr("ERROR: item resource not found for %s" % item_code)
		return null
	
	# 实例化 item
	var new_item: Item = _initialize_item(source, item_res)
	if new_item == null:
		printerr("ERROR: failed to initialize item for %s" % item_code)
		return null

	_apply_bundle_effects(new_item, source)

	new_item.unit = source

	source.item_map[new_item.code] = new_item

	# add to unit tree
	new_item.name = new_item.code
	source.add_child(new_item)
	if is_instance_valid(new_item.item_script_instance):
		new_item.add_child(new_item.item_script_instance)

	# 响应式通知装备栏刷新
	SignalBus.unit_item_added.emit(source, new_item)


	# 删除掉宝箱
	chest.queue_free()
	if chest.has_meta(&"monster_loot"):
		loot_recorded.emit(&"manual_pickup", item_res)


	return new_item




func _apply_bundle_effects(item: Item, unit: BaseUnit) -> void:
	if not is_instance_valid(item) or not is_instance_valid(unit) or item.item_res == null:
		return
	if item._bundle_scope != null:
		item._bundle_scope.release_all()
		item._bundle_scope = null
	_release_affix_leases(item)
	if item.item_res.modifier_bundle != null and is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
		var level := SOS.main.level_controller._cur_scene as Level
		if is_instance_valid(level) and level.combat_context != null:
			item._bundle_scope = level.combat_context.apply_bundle(item.item_res.modifier_bundle, unit, "item:%s" % item.id)
	if item.item_res.guaranteed_crit_interval > 0 and unit.get(&"runtime") != null:
		unit.runtime.register_guaranteed_crit_interval(item.id, item.item_res.guaranteed_crit_interval)
	if item.item_res.attack_orb != null and unit.get(&"runtime") != null:
		unit.runtime.register_attack_orb("item:%s" % item.id, item.item_res.attack_orb, true)
	var attr_svc: AttributeService = SystemUtil.buff_system.attribute_service if is_instance_valid(SystemUtil.buff_system) else null
	if attr_svc != null:
		sync_item_affix_leases(item, unit, attr_svc)


func sync_item_affix_leases(item: Item, unit: BaseUnit, attr_svc: AttributeService) -> void:
	if not is_instance_valid(item) or not is_instance_valid(unit) or attr_svc == null:
		return
	_release_affix_leases(item, attr_svc)
	var lvl_mult := 1.0 + 0.10 * float(item.refine_level)
	if item.is_growth_equip and item.equip_level > 1:
		lvl_mult += 0.06 * float(item.equip_level - 1)
	for attr_key in item.random_affixes.keys():
		var attr_name := StringName(str(attr_key))
		var val: float = float(item.random_affixes[attr_key]) * lvl_mult
		var op := CombatTypes.ModOp.PERCENT_ADD if attr_name in [&"attack_value", &"attack_rate"] else CombatTypes.ModOp.FLAT_ADD
		item._affix_leases.append(attr_svc.acquire_modifier(unit, attr_name, op, val, &"item_affix"))
	if item.item_res != null and not item.item_res.unique_modifiers.is_empty():
		for umod in item.item_res.unique_modifiers:
			if umod != null:
				item._affix_leases.append(attr_svc.acquire_modifier(unit, umod.attribute, umod.op, umod.value, &"item_unique", CombatTypes.StackingPolicy.INDEPENDENT, umod.affects_base))
	if item.item_res != null and item.equip_kills >= 30:
		match StringName(item.item_res.code):
			&"basher_mace":
				item._affix_leases.append(attr_svc.acquire_modifier(unit, &"armor_pen", CombatTypes.ModOp.FLAT_ADD, 0.05, &"item_kills"))
				if item.equip_kills >= 100:
					item._affix_leases.append(attr_svc.acquire_modifier(unit, &"shell_damage_mult", CombatTypes.ModOp.FLAT_ADD, 0.10, &"item_kills"))
			&"storm_crossbow":
				item._affix_leases.append(attr_svc.acquire_modifier(unit, &"attack_rate", CombatTypes.ModOp.PERCENT_ADD, 0.05, &"item_kills"))
				if item.equip_kills >= 100:
					item._affix_leases.append(attr_svc.acquire_modifier(unit, &"crit_chance", CombatTypes.ModOp.FLAT_ADD, 0.03, &"item_kills"))
	if item.is_growth_equip and item.equip_level > 1 and not item.stat_per_level.is_empty():
		var extra_lvls := float(item.equip_level - 1)
		var bonus_str := float(item.stat_per_level.get("str", 0.0)) * extra_lvls
		var bonus_agi := float(item.stat_per_level.get("agi", 0.0)) * extra_lvls
		var bonus_spi := float(item.stat_per_level.get("spi", 0.0)) * extra_lvls
		var bonus_con := float(item.stat_per_level.get("con", 0.0)) * extra_lvls
		if bonus_str > 0.0:
			item._affix_leases.append(attr_svc.acquire_modifier(unit, &"strength", CombatTypes.ModOp.FLAT_ADD, bonus_str, &"item_growth_stat"))
		if bonus_agi > 0.0:
			item._affix_leases.append(attr_svc.acquire_modifier(unit, &"agility", CombatTypes.ModOp.FLAT_ADD, bonus_agi, &"item_growth_stat"))
		if bonus_spi > 0.0:
			item._affix_leases.append(attr_svc.acquire_modifier(unit, &"spirit", CombatTypes.ModOp.FLAT_ADD, bonus_spi, &"item_growth_stat"))
		if bonus_con > 0.0:
			item._affix_leases.append(attr_svc.acquire_modifier(unit, &"constitution", CombatTypes.ModOp.FLAT_ADD, bonus_con, &"item_growth_stat"))
	if item.item_res != null and not item.item_res.element_affinity_bonuses.is_empty() and unit.get(&"runtime") != null:
		var aff_copy: Dictionary = {}
		for ek in item.item_res.element_affinity_bonuses.keys():
			aff_copy[int(ek)] = float(item.item_res.element_affinity_bonuses[ek])
		unit.runtime._item_element_affinities[item.id] = aff_copy


func roll_roguelike_drop(killed_enemy: BaseUnit, combat_ctx = null) -> Array[ItemResource]:
	if not is_instance_valid(killed_enemy) or not (killed_enemy is Enemy) or killed_enemy.clazz == null:
		return []
	return roll_drop_at(killed_enemy.clazz, killed_enemy.global_position, combat_ctx)


func roll_drop_at(clz: Resource, position_at_death: Vector3, combat_ctx = null) -> Array[ItemResource]:
	var drops: Array[ItemResource] = []
	var params := Balance.section("drops")
	var is_boss: bool = clz.get(&"is_boss") == true
	var pop_w: Variant = clz.get(&"population_weight")
	var is_elite: bool = (not is_boss) and pop_w != null and int(pop_w) >= 2
	var drop_mult := 1.0 + (float(combat_ctx.global_stats.get(&"drop_rate_mult", 0.0)) if combat_ctx != null else 0.0)
	var wave_idx := int(combat_ctx.current_wave_index) if combat_ctx != null else 1
	if is_boss:
		var boss_tier := int(params.get("boss_tiers", [3, 4, 5])[0 if wave_idx <= 5 else 1 if wave_idx <= 10 else 2])
		var main_item := ItemMergeServiceScript.generate_random_item(boss_tier, _drop_rng)

		drops.append(main_item)
		if wave_idx >= 31:
			var bonus_item := ItemMergeServiceScript.generate_random_item(5, _drop_rng)

			drops.append(bonus_item)
		elif wave_idx >= 21:
			if _drop_rng.randf() < 0.65:
				var bonus_tier := 5 if _drop_rng.randf() < 0.50 else 4
				var bonus_item := ItemMergeServiceScript.generate_random_item(bonus_tier, _drop_rng)

				drops.append(bonus_item)
		elif wave_idx >= 10 and _drop_rng.randf() < (0.40 if wave_idx <= 10 else 0.35):
			var bonus_tier := 5 if wave_idx <= 10 else 4
			var bonus_item := ItemMergeServiceScript.generate_random_item(bonus_tier, _drop_rng)

			drops.append(bonus_item)
	elif is_elite:
		var elite_base_rate := float(params.get("elite_rates", [0.55, 0.65, 0.75])[2 if wave_idx >= 31 else 1 if wave_idx >= 21 else 0])
		if _drop_rng.randf() < clampf(elite_base_rate * drop_mult, 0.0, 0.95):
			var e_weights: Array[float] = [0.0, 0.0, 70.0, 30.0, 0.0, 0.0]
			if wave_idx >= 31:
				e_weights = [0.0, 0.0, 0.0, 0.0, 25.0, 75.0]
			elif wave_idx >= 21:
				e_weights = [0.0, 0.0, 0.0, 0.0, 45.0, 55.0]
			elif wave_idx >= 11:
				e_weights = [0.0, 0.0, 0.0, 70.0, 30.0, 0.0]
			elif wave_idx >= 6:
				e_weights = [0.0, 0.0, 30.0, 48.0, 22.0, 0.0]
			e_weights.assign(params.get("elite_weights", {}).get(str(wave_idx), e_weights))
			var tier := _pick_weighted_tier(e_weights)
			var item := ItemMergeServiceScript.generate_random_item(tier, _drop_rng)

			drops.append(item)
	else:
		var rate := clampf(float(params.get("normal_rate", 0.035)) * drop_mult + (float(params.get("pity_bonus", 0.06)) if pity_misses >= int(params.get("pity_after", 22)) else 0.0), 0.0, 1.0)
		if _drop_rng.randf() < rate:
			pity_misses = 0
			var n_weights: Array[float] = [52.0, 36.0, 12.0, 0.0, 0.0, 0.0]
			if wave_idx >= 31:
				n_weights = [0.0, 0.0, 0.0, 40.0, 48.0, 12.0]
			elif wave_idx >= 21:
				n_weights = [0.0, 0.0, 0.0, 65.0, 30.0, 5.0]
			elif wave_idx >= 16:
				n_weights = [0.0, 0.0, 0.0, 85.0, 15.0, 0.0]
			elif wave_idx >= 11:
				n_weights = [0.0, 0.0, 48.0, 40.0, 12.0, 0.0]
			elif wave_idx >= 6:
				n_weights = [0.0, 48.0, 38.0, 14.0, 0.0, 0.0]
			n_weights.assign(params.get("normal_weights", {}).get(str(wave_idx), n_weights))
			var tier := _pick_weighted_tier(n_weights)
			var item := ItemMergeServiceScript.generate_random_item(tier, _drop_rng)

			drops.append(item)
		else:
			pity_misses += 1
	for item in drops:
		var chest := spawn_ground_chest_for_resource(item, position_at_death)
		if is_instance_valid(chest):
			chest.set_meta(&"monster_loot", true)
			loot_recorded.emit(&"drop", item)
	return drops



func _pick_weighted_tier(weights: Array[float]) -> int:
	var total := 0.0
	for w in weights:
		total += w
	var r := _drop_rng.randf() * maxf(0.001, total)
	var acc := 0.0
	for i in weights.size():
		acc += weights[i]
		if r <= acc:
			return i
	return 0


func salvage_from_backpack(index: int, combat_ctx = null) -> int:
	if index < 0 or index >= backpack_items.size():
		return 0
	var item: ItemResource = backpack_items[index]
	backpack_items.remove_at(index)
	var dust: int = ItemMergeServiceScript.salvage_item(item)
	if combat_ctx != null:
		dust = roundi(dust * (1.0 + float(combat_ctx.global_stats.get(&"salvage_dust_bonus", 0.0))))
	dust_balance += dust
	return dust


func merge_three_from_backpack(indices: Array[int], combat_ctx = null) -> ItemResource:
	if indices.size() != 3:
		return null
	if indices[0] == indices[1] or indices[0] == indices[2] or indices[1] == indices[2]:
		return null
	var sorted := indices.duplicate()
	sorted.sort()
	for i in sorted:
		if i < 0 or i >= backpack_items.size():
			return null
	var mats: Array = [backpack_items[sorted[0]], backpack_items[sorted[1]], backpack_items[sorted[2]]]
	var great_bonus := float(combat_ctx.global_stats.get(&"merge_great_bonus", 0.0)) if combat_ctx != null else 0.0
	var out: ItemResource = ItemMergeServiceScript.merge_three_to_one(mats, clampf(float(Balance.section("equipment").get("merge_jump_chance", 0.15)) + great_bonus, 0.0, 1.0), _drop_rng)
	if out == null:
		return null
	for k in range(2, -1, -1):
		backpack_items.remove_at(sorted[k])
	backpack_items.append(out)
	return out


func directed_forge_from_backpack(main_idx: int, sac_indices: Array[int], dust_cost: int = 25) -> ItemResource:
	if sac_indices.size() != 2 or main_idx in sac_indices or sac_indices[0] == sac_indices[1]:
		return null
	var all_idx := [main_idx, sac_indices[0], sac_indices[1]]
	for i in all_idx:
		if i < 0 or i >= backpack_items.size():
			return null
	var res: Dictionary = ItemMergeServiceScript.directed_merge(
		backpack_items[main_idx],
		[backpack_items[sac_indices[0]], backpack_items[sac_indices[1]]],
		dust_balance,
		dust_cost,
		_drop_rng
	)
	var out: ItemResource = res.get("item")
	if out == null:
		return null
	dust_balance -= int(res.get("dust_spent", 0))
	all_idx.sort()
	for k in range(2, -1, -1):
		backpack_items.remove_at(all_idx[k])
	backpack_items.append(out)
	return out


func unequip_item_to_backpack(item: Item, unit: BaseUnit) -> bool:
	if not is_instance_valid(item) or not is_instance_valid(unit):
		return false
	if not unit.item_map.has(item.code):
		return false
	remove_effects(item, unit)
	unit.item_map.erase(item.code)
	if item.item_res != null:
		backpack_items.append(item.item_res)
	SignalBus.unit_item_removed.emit(unit, item)
	item.queue_free()
	return true


func craft_legendary_from_backpack(idx_a: int, idx_b: int, recipe_id: StringName, dust_cost: int = -1) -> ItemResource:
	var player := SOS.main.player_controller if is_instance_valid(SOS.main) and SOS.main.level_controller.campaign_active else null
	if is_instance_valid(player) and player.wood < 6:
		SOS.main.message_bar.set_message("锻造传奇装备需要 6 木材")
		return null
	if idx_a == idx_b or idx_a < 0 or idx_b < 0 or idx_a >= backpack_items.size() or idx_b >= backpack_items.size():
		return null
	var res: Dictionary = ItemMergeServiceScript.craft_legendary_recipe(
		backpack_items[idx_a], backpack_items[idx_b], recipe_id, dust_balance, dust_cost
	)
	var out: ItemResource = res.get("item")
	if out == null:
		return null
	dust_balance -= int(res.get("dust_spent", 0))
	var hi := maxi(idx_a, idx_b)
	var lo := mini(idx_a, idx_b)
	backpack_items.remove_at(hi)
	backpack_items.remove_at(lo)
	backpack_items.append(out)
	if is_instance_valid(player):
		player.set_wood(self, player.wood - 6)
	return out


func auto_merge_all_in_backpack() -> int:
	var merge_count := 0
	for tier in range(0, 5):
		while true:
			var indices: Array[int] = []
			for i in backpack_items.size():
				var r: ItemResource = backpack_items[i] as ItemResource
				if r != null and r.rarity_tier == tier:
					indices.append(i)
					if indices.size() == 3:
						break
			if indices.size() < 3:
				break
			var out: ItemResource = merge_three_from_backpack(indices)
			if out == null:
				break
			merge_count += 1
	return merge_count


func spawn_ground_chest_for_resource(item_res: ItemResource, pos: Vector3) -> TreasureChest:
	if item_res == null:
		return null
	var chest_scene := _chest
	if chest_scene == null:
		return null
	var chest: TreasureChest = chest_scene.instantiate() as TreasureChest
	if not is_instance_valid(chest):
		return null
	var chest_drop := DropItem.new()
	chest_drop.item_name = item_res.code
	chest_drop.chance = 10000
	chest.drop_item = chest_drop
	chest.item_resource = item_res
	add_child(chest)
	chest.global_position = resolve_drop_position(pos, get_tree())
	if chest.has_method(&"refresh_selection_bounds"):
		chest.refresh_selection_bounds()
	return chest


func _release_affix_leases(item: Item, p_attr_svc: AttributeService = null) -> void:
	if not is_instance_valid(item):
		return
	if is_instance_valid(item.unit) and item.unit.get(&"runtime") != null:
		item.unit.runtime._item_element_affinities.erase(item.id)
	if item._affix_leases.is_empty():
		return
	var attr_svc: AttributeService = p_attr_svc
	if attr_svc == null and is_instance_valid(SystemUtil.buff_system):
		attr_svc = SystemUtil.buff_system.attribute_service
	if attr_svc != null:
		for l in item._affix_leases:
			if l != null and l.is_valid():
				attr_svc.release(l)
	item._affix_leases.clear()


# Inner Class
func remove_effects(item: Item, unit: BaseUnit) -> void:
	if is_instance_valid(item) and is_instance_valid(unit) and unit.get(&"runtime") != null:
		unit.runtime.unregister_guaranteed_crit_interval(item.id)
	if is_instance_valid(item) and item._bundle_scope != null:
		item._bundle_scope.release_all()
		item._bundle_scope = null
	_release_affix_leases(item)
	for buff in unit.buff_map.values().duplicate():
		if is_instance_valid(buff) and buff.reference_instance == item:
			# Equipment removal must not leave aura reference counts behind.
			buff.cooldown = 0.0
			SystemUtil.buff_system.remove(buff, unit)

func transfer_all(source: BaseUnit, destination: BaseUnit) -> void:
	for item in source.item_map.values().duplicate():
		remove_effects(item, source)
		if destination.item_map.has(item.code):
			remove_item_from_inventory(destination.item_map[item.code])
		source.item_map.erase(item.code)
		SignalBus.unit_item_removed.emit(source, item)
		CommonUtil.release_detached_nodes(item.buff_map)
		item.unit = destination
		item.slot = null
		item.reparent(destination)
		destination.item_map[item.code] = item
		_apply_bundle_effects(item, destination)
		SignalBus.unit_item_added.emit(destination, item)

# control item data
class ItemManager:

	static var _item_res_container = {}    # code => ItemResource
	static var _item_domain_container = {} # id => Item


	static func put(k: String, v: Object) -> Object:
		_item_domain_container[k] = v
		return v


	static func got(k: String) -> Object:
		return _item_domain_container[k]


	# 获取容器
	static func container() -> Dictionary:
		return _item_res_container

func set_drop_seed(value: int) -> void:
	_drop_rng.seed = value


func reset_session() -> void:
	for item in get_children():
		item.queue_free()
	ItemManager._item_domain_container.clear()
	backpack_items.clear()
	dust_balance = 0
	pity_misses = 0
