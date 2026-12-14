class_name SkillSystem extends Node

const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")


# SkillSystem 说明
# 加载 skill 元数据，实例化 skill
# 获取实例化后 skill 对象
# skill 执行
# 	0. 鼠标等效果处理， 施法效果, UI interactive
#	1. skill 准备( anim/cooldown/vfx/audio )
# 	2. skill 执行（ do action ） ，可包括任何逻辑, take_damage, vfx, other logic, audio 等
# 	3. skill 完成( vfx/anim/audio )

# variable define
var skill_meta_map: Dictionary = {}
static var _lightning_presets: Dictionary[String, Resource] = {}
var combat_ticker: CombatTicker = CombatTicker.new()
var presentation_port: PresentationPort = PresentationPort.new()
var _compiled_abilities: Dictionary = {}


func _physics_process(delta: float) -> void:
	var started := Pressure.begin()
	_advance_automatic_skills()
	Pressure.end("automatic_skills", started)
	if is_instance_valid(SOS.main) and SOS.main.level_controller.level_map.get("level1") is Level:
		return
	combat_ticker.advance(delta)


func _ready() -> void:
	SystemUtil.skill_system = self
	
	# await CommonUtil.await_timer(2.0)
	
	# load skill meta resources
	load_skill_meta_res()

	# load skill resource
	# CommonUtil.load_resources_to_container_from_directory("res://System/skill_system/resources", skill_meta_map)

	# 自动释放逻辑处理
	SignalBus.skill_auto_release.connect(_on_skill_auto_release)




# 加载技能信息
func load_skill_meta_res():
	CommonUtil.load_resources_to_container_from_directory("res://System/skill_system/resources", skill_meta_map)
	for definition in skill_meta_map.values():
		if definition is SkillMetaResource and definition.value_ext.has("lightning_preset"):
			lightning_preset(str(definition.value_ext.lightning_preset))


# Arc VFX copy properties from the preset. Keep the resource alive alongside
# the other skill assets so each bounce avoids another path lookup and load.
static func lightning_preset(path: String) -> Resource:
	if _lightning_presets.has(path):
		return _lightning_presets[path]
	if path.is_empty() or not ResourceLoader.exists(path):
		return null
	var preset := ResourceLoader.load(path)
	if preset != null:
		_lightning_presets[path] = preset
	return preset


# 获取技能元信息
func get_meta_skill_by_id(skill_code: String) -> SkillMetaResource:
	return skill_meta_map[skill_code]


func _populate_skill_buff_metadata(skill: Skill) -> void:
	if not is_instance_valid(skill) or skill.skill_meta_res == null:
		return
	for buff_res: BuffResource in skill.skill_meta_res.skill_buff_config:
		if buff_res == null:
			continue
		var buff_instance: Buff = buff_res.buff_script.new() if buff_res.buff_script != null else Buff.new()
		buff_instance = CommonUtil.bean_properties_copy(buff_res, buff_instance)
		buff_instance.reference_instance = skill
		buff_instance.res = buff_res
		buff_instance.vfx = buff_res.vfx
		skill.buff_map[buff_instance.code] = buff_instance


func _apply_skill_bundle(skill: Skill, source_unit: BaseUnit) -> void:
	if not is_instance_valid(skill) or skill.skill_meta_res == null or not is_instance_valid(source_unit):
		return
	if skill.has_meta(&"_bundle_scope"):
		var old_scope: CombatTypes.LeaseScope = skill.get_meta(&"_bundle_scope") as CombatTypes.LeaseScope
		if old_scope != null:
			old_scope.release_all()
		skill.remove_meta(&"_bundle_scope")
	if skill.skill_meta_res.modifier_bundle == null:
		return
	if not is_instance_valid(SOS.main) or not is_instance_valid(SOS.main.level_controller):
		return
	var level := SOS.main.level_controller._cur_scene as Level
	if is_instance_valid(level) and level.combat_context != null:
		var bundle_to_apply: ModifierBundle = skill.skill_meta_res.modifier_bundle
		if source_unit.get(&"is_illusion") == true:
			var rules_only := ModifierBundle.new()
			rules_only.bundle_id = bundle_to_apply.bundle_id
			rules_only.trigger_rules = bundle_to_apply.trigger_rules
			bundle_to_apply = rules_only
		var scope: CombatTypes.LeaseScope = level.combat_context.apply_bundle(
			bundle_to_apply, source_unit, "skill:%s" % skill.id
		)
		skill.set_meta(&"_bundle_scope", scope)
		if not skill.tree_exiting.is_connected(_on_skill_bundle_exiting.bind(skill)):
			skill.tree_exiting.connect(_on_skill_bundle_exiting.bind(skill), CONNECT_ONE_SHOT)
		if not skill.skill_level_up.is_connected(_on_skill_bundle_level_up.bind(source_unit)):
			skill.skill_level_up.connect(_on_skill_bundle_level_up.bind(source_unit))


func _register_skill_orb(skill: Skill, source_unit: BaseUnit) -> void:
	if not is_instance_valid(skill) or skill.skill_meta_res == null or not is_instance_valid(source_unit):
		return
	var orb: Resource = skill.skill_meta_res.get(&"attack_orb") as Resource
	if orb == null or source_unit.get(&"runtime") == null:
		return
	var orb_key := "skill:%s" % skill.id
	source_unit.runtime.register_attack_orb(orb_key, orb, skill.auto_release)
	if not skill.tree_exiting.is_connected(_on_skill_orb_exiting.bind(source_unit, orb_key)):
		skill.tree_exiting.connect(_on_skill_orb_exiting.bind(source_unit, orb_key), CONNECT_ONE_SHOT)


func _on_skill_orb_exiting(source_unit: BaseUnit, orb_key: String) -> void:
	if is_instance_valid(source_unit) and source_unit.get(&"runtime") != null:
		source_unit.runtime.unregister_attack_orb(orb_key)


func _on_skill_bundle_exiting(skill: Skill) -> void:
	if is_instance_valid(skill) and skill.has_meta(&"_bundle_scope"):
		var scope: CombatTypes.LeaseScope = skill.get_meta(&"_bundle_scope") as CombatTypes.LeaseScope
		if scope != null:
			scope.release_all()
		skill.remove_meta(&"_bundle_scope")


func _on_skill_bundle_level_up(skill: Skill, _level: int, source_unit: BaseUnit) -> void:
	_apply_skill_bundle(skill, source_unit)

	
# 实例化 技能
func initialize_skills(source_unit: BaseUnit, skill_metas: Array[SkillMetaResource]) -> Dictionary:
	var skill_map: Dictionary = {}
	for idx in range(skill_metas.size()):
		var skill: Skill = _initialize_skill(source_unit, skill_metas[idx], idx)
		if skill == null: continue

		_populate_skill_buff_metadata(skill)

		if skill != null:
			skill_map[skill.code] = skill

			# add to unit tree
			skill.name = skill.code
			source_unit.add_child(skill)
			_apply_skill_bundle(skill, source_unit)
			_register_skill_orb(skill, source_unit)

			# 被动技能注册（攻击、受击触发）
			if (CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, skill.release_type)
				and CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, skill.target_type)):
				# 被动技能监听单位攻击事件
				source_unit.attack_unit.connect(skill._on_unit_attack)

				# 创建概率器
				skill._prob_controller = ProbabilityController.new(skill.probability)


			## 只处理玩家单位（不涉及敌人单位）
			if SystemUtil.unit_system.is_player_unit(source_unit):
				var is_defense_turret: bool = source_unit is Turret and str(source_unit.clz_name) != "jingwei_builder" and not source_unit.has_meta(&"jingwei_roster")
				var is_active_cast: bool = not CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type) \
					and not CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, skill.release_type) \
					and (skill.skill_meta_res == null or skill.skill_meta_res.attack_orb == null)
				if is_defense_turret and is_active_cast and not skill.auto_release:
					skill.auto_release = true
				# listener skill disabled cond
				# 技能初始化时，判断技能是否应该禁用（手动触发）
				if CommonUtil.is_flag_set(SkillMetaResource.SKILL_DISABLE_CHECK.MANA, skill.disable_check):
					skill._on_mana_changed(source_unit, source_unit.max_mana)

					skill.skill_released.connect(source_unit._on_skill_released)	# 技能释放触发单位魔法变动
					source_unit.mana_changed.connect(skill._on_mana_changed)		# 单位魔法变动触发技能魔法变动事件（管理 ui 等禁用）
					
				if CommonUtil.is_flag_set(SkillMetaResource.SKILL_DISABLE_CHECK.WOOD, skill.disable_check):	
					skill._on_wood_changed(source_unit, SOS.main.player_controller.wood)
					SignalBus.wood_changed.connect(skill._on_wood_changed)
				if CommonUtil.is_flag_set(SkillMetaResource.SKILL_DISABLE_CHECK.MONEY, skill.disable_check):	
					skill._on_money_changed(source_unit, SOS.main.player_controller.money)
					SignalBus.money_changed.connect(skill._on_money_changed)



	return skill_map


func grant_skill(source_unit: BaseUnit, skill_meta: SkillMetaResource) -> Skill:
	if not is_instance_valid(source_unit) or skill_meta == null:
		return null
	if source_unit.skill_map.has(skill_meta.code):
		return source_unit.skill_map[skill_meta.code]
	var idx: int = source_unit.skill_map.size()
	var skill: Skill = _initialize_skill(source_unit, skill_meta, idx)
	if skill == null:
		return null
	_populate_skill_buff_metadata(skill)
	if source_unit.clazz != null and source_unit.skill_metas == source_unit.clazz.skill_metas:
		source_unit.skill_metas = source_unit.skill_metas.duplicate()
	source_unit.skill_metas.append(skill_meta)
	source_unit.skill_map[skill.code] = skill
	skill.name = skill.code
	source_unit.add_child(skill)
	_apply_skill_bundle(skill, source_unit)
	_register_skill_orb(skill, source_unit)
	if (CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, skill.release_type)
		and CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, skill.target_type)):
		source_unit.attack_unit.connect(skill._on_unit_attack)
		skill._prob_controller = ProbabilityController.new(skill.probability)
	if SystemUtil.unit_system.is_player_unit(source_unit):
		var is_defense_turret: bool = source_unit is Turret and str(source_unit.clz_name) != "jingwei_builder" and not source_unit.has_meta(&"jingwei_roster")
		var is_active_cast: bool = not CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type) \
			and not CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, skill.release_type) \
			and (skill.skill_meta_res == null or skill.skill_meta_res.attack_orb == null)
		if is_defense_turret and is_active_cast and not skill.auto_release:
			skill.auto_release = true
		if CommonUtil.is_flag_set(SkillMetaResource.SKILL_DISABLE_CHECK.MANA, skill.disable_check):
			skill._on_mana_changed(source_unit, source_unit.mana)
			skill.skill_released.connect(source_unit._on_skill_released)
			source_unit.mana_changed.connect(skill._on_mana_changed)
		if CommonUtil.is_flag_set(SkillMetaResource.SKILL_DISABLE_CHECK.WOOD, skill.disable_check):
			skill._on_wood_changed(source_unit, SOS.main.player_controller.wood)
			SignalBus.wood_changed.connect(skill._on_wood_changed)
		if CommonUtil.is_flag_set(SkillMetaResource.SKILL_DISABLE_CHECK.MONEY, skill.disable_check):
			skill._on_money_changed(source_unit, SOS.main.player_controller.money)
			SignalBus.money_changed.connect(skill._on_money_changed)
		if source_unit.is_combat_active():
			sync_skill_auto_release(skill)
	if is_instance_valid(BaseSlot.action_bar) and BaseSlot.action_bar.active_unit == source_unit:
		BaseSlot.action_bar.refresh_unit(source_unit)
	return skill


func upgrade_skill(source_unit: BaseUnit, skill_meta: SkillMetaResource, target_level: int = -1) -> Skill:
	if not is_instance_valid(source_unit) or skill_meta == null:
		return null
	if not source_unit.skill_map.has(skill_meta.code):
		return grant_skill(source_unit, skill_meta)
	var skill: Skill = source_unit.skill_map[skill_meta.code]
	if not is_instance_valid(skill):
		return null
	var max_level := maxi(skill.max_level, 5)
	var new_level := clampi(target_level if target_level > 0 else skill.level + 1, 1, max_level)
	var base_meta: SkillMetaResource = (skill.get_meta(&"base_skill_meta") as SkillMetaResource) if skill.has_meta(&"base_skill_meta") else null
	if base_meta == null:
		base_meta = skill.skill_meta_res
		skill.set_meta(&"base_skill_meta", base_meta)
	var scaled_meta := base_meta.duplicate_deep(Resource.DEEP_DUPLICATE_ALL) as SkillMetaResource
	var extra := maxi(0, new_level - 1)
	var mult := 1.0 + 0.35 * float(extra)
	var cd_mult := maxf(0.55, 1.0 - 0.08 * float(extra))
	scaled_meta.cooldown = maxf(2.0, base_meta.cooldown * cd_mult)
	scaled_meta.value = base_meta.value * mult
	if base_meta.wave > 0:
		scaled_meta.wave = base_meta.wave + extra
	if scaled_meta.ability_definition != null:
		if base_meta.has_meta(&"five_deity_amounts"):
			var ranks: Array = base_meta.get_meta(&"five_deity_amounts")
			scaled_meta.cooldown = base_meta.cooldown
			var phase0: PhaseDefinition = scaled_meta.ability_definition.phases[0]
			var target_eff: EffectDefinition = phase0.on_enter[0] if not phase0.on_enter.is_empty() else (phase0.sustained[0] if not phase0.sustained.is_empty() else null)
			if target_eff != null:
				target_eff.set(base_meta.get_meta(&"five_deity_rank_property", &"amount"), ranks[mini(new_level - 1, ranks.size() - 1)])
		else:
			_scale_ability_definition(scaled_meta.ability_definition, extra, mult)
		if not can_compile_ability(scaled_meta.ability_definition):
			return null
	skill.max_level = max_level
	skill.level = new_level
	skill.skill_meta_res = scaled_meta
	skill.cooldown = scaled_meta.cooldown
	skill.value = scaled_meta.value
	skill.wave = scaled_meta.wave
	skill.desc = "[Lv.%d] %s" % [new_level, base_meta.desc]
	if skill.slot and is_instance_valid(skill.slot):
		if skill.slot.has_method(&"reset_level"):
			skill.slot.reset_level(new_level)
		if skill.slot.has_method(&"_on_skill_level_up"):
			skill.slot._on_skill_level_up(skill, new_level)
	skill.skill_level_up.emit(skill, new_level)
	if is_instance_valid(BaseSlot.action_bar) and BaseSlot.action_bar.active_unit == source_unit:
		BaseSlot.action_bar.refresh_unit(source_unit)
	return skill


func _scale_ability_definition(ab_def: AbilityDefinition, extra: int, mult: float) -> void:
	if ab_def == null or extra <= 0:
		return
	var seen := {}
	for phase in ab_def.phases:
		if phase != null:
			for effect in phase.on_enter + phase.sustained:
				_scale_skill_effect(effect, extra, mult, seen)


func _scale_skill_effect(effect: EffectDefinition, extra: int, mult: float, seen: Dictionary) -> void:
	if effect == null or seen.has(effect):
		return
	seen[effect] = true
	for property in [&"primary_damage", &"aoe_damage", &"flat_bonus", &"damage_multiplier"]:
		_scale_skill_property(effect, property, mult, seen)
	_scale_skill_property(effect, &"duration", 1.0 + 0.15 * extra, seen)
	_scale_skill_property(effect, &"distance_m", 1.0 + 0.12 * extra, seen)
	for property in [&"ally_buff", &"on_enter_buff", &"impact_buff", &"on_hit_buff"]:
		var buff := effect.get(property) as BuffDefinition
		if buff == null or seen.has(buff):
			continue
		seen[buff] = true
		for mod in buff.modifiers:
			if mod == null or seen.has(mod):
				continue
			seen[mod] = true
			mod.value *= 1.0 + 0.30 * extra
			if mod.attribute == &"move_speed" and mod.op == CombatTypes.ModOp.MULTIPLY:
				mod.value = maxf(-0.65, mod.value)
		for stack_effect in buff.max_stack_effects:
			if stack_effect is EffectDefinition:
				_scale_skill_property(stack_effect, &"flat_bonus", mult, seen)
				_scale_skill_property(stack_effect, &"damage_multiplier", mult, seen)
	var periodic: Variant = effect.get(&"periodic_effects")
	if periodic is Array:
		for child in periodic:
			if child is EffectDefinition:
				_scale_skill_effect(child, extra, mult, seen)


func _scale_skill_property(effect: EffectDefinition, property: StringName, mult: float, seen: Dictionary) -> void:
	var value: Variant = effect.get(property)
	if value == null or is_zero_approx(float(value)) or (property == &"duration" and float(value) < 0.0):
		return
	var key := "%d:%s" % [effect.get_instance_id(), property]
	if not seen.has(key):
		seen[key] = true
		effect.set(property, float(value) * mult)


func grant_build_tower(builder_unit: BaseUnit, turret_res: BaseUnitResource) -> Skill:
	if not is_instance_valid(builder_unit) or turret_res == null:
		return null
	var overrides: Dictionary = ItemSystem.Balance.section("towers").get(turret_res.clz_name, {})
	if not overrides.is_empty():
		turret_res = turret_res.duplicate() as BaseUnitResource
		for field in ["money_cost", "wood_cost", "attack_value", "attack_speed", "attack_range", "max_health", "max_mana"]:
			if overrides.has(field):
				turret_res.set(field, float(overrides[field]))
	var template := load("res://System/skill_system/resources/building/building_base_turret.tres") as SkillMetaResource
	if template == null:
		return null
	var build := template.duplicate() as SkillMetaResource
	build.code = turret_res.clz_name if turret_res.clz_name != "" else turret_res.title
	build.title = turret_res.title
	build.desc = turret_res.desc
	build.icon_path = turret_res.icon_path
	build.mana_cost = 0.0
	build.money_cost = turret_res.money_cost
	build.wood_cost = turret_res.wood_cost
	build.building_res = turret_res
	build.building_scene = turret_res.model_path
	return grant_skill(builder_unit, build)


	
 # 实例化
func _initialize_skill(source_unit: BaseUnit, skill_meta_res: SkillMetaResource, idx: int = 0) -> Skill:
	if skill_meta_res != null:
		for level_definition in skill_meta_res.skill_level_config:
			if level_definition != null and not level_definition is SkillMetaResource:
				push_error("Invalid skill level resource: " + skill_meta_res.resource_path)
				return null
		var skill: Skill = Skill.new()
		skill.unit = source_unit

		# skill context init
		# skill.skill_context = SkillContext.new(skill, null, source_unit, Vector3.ZERO)

		# skill property init
		CommonUtil.bean_properties_copy(skill_meta_res, skill)
		
		skill.skill_meta_res = skill_meta_res
		skill.sort = idx

		if skill.code == null:
			printerr("ERROR: skill code not define")
			
		# skill id
		skill.id = UUID.v4()

		# skill unit
		skill.unit = source_unit

		if skill_meta_res.ability_definition == null and skill_meta_res.modifier_bundle == null and skill_meta_res.attack_orb == null:
			printerr("ERROR: %s skill ability_definition/modifier_bundle not define" % [skill.title])
		
		return skill
	
	return null


	
# 技能释放入口
func release(skill_context: SkillContext) -> void:
	var skill = skill_context.skill
	var source_unit = skill_context.source
	if not is_instance_valid(skill) or not is_instance_valid(source_unit):
		return
	preload("res://System/combat/combat_pressure_metrics.gd").count("skill_releases")
	var generation = SOS.main.level_controller.session_id
	if not skill_context.is_multicast_echo and not CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type) and not CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, skill.release_type):
		var lvl := SOS.main.level_controller._cur_scene as Level
		if is_instance_valid(lvl) and lvl.combat_context != null:
			var cast_uid := "cast:%d:%s:%d" % [source_unit.get_instance_id(), skill.code, skill_context.release_id]
			lvl.combat_context.emit_combat_event(&"on_skill_cast", CombatEventPayload.create(
				&"on_skill_cast",
				cast_uid,
				source_unit,
				skill_context.target,
				0,
				{"skill_context": skill_context, "skill_code": skill.code}
			))
	if skill.skill_meta_res != null and skill.skill_meta_res.ability_definition != null:
		_release_declarative(skill_context, skill.skill_meta_res.ability_definition, generation)

func _session_valid(generation: int, source) -> bool:
	return is_instance_valid(SOS.main) and is_instance_valid(source) and source.is_inside_tree() and SOS.main.level_controller.battle_active and SOS.main.level_controller.session_id == generation

# 自动施法入口（激活/取消技能自动释放）
# auto release
const QUERY_CELL_SIZE := 8.0
const AUTO_QUERY_INTERVAL := 6
const MAX_AUTO_RELEASES_PER_STEP := 24
const SpatialUnitIndexScript = preload("res://System/unit_system/spatial_unit_index.gd")

var spatial_index: SpatialUnitIndexScript = SpatialUnitIndexScript.new()
var _query_frame := -1
var _query_grids: Dictionary = {}
var auto_release_skill_command_container: Dictionary = {}
var _auto_skill_tick := 0
var _auto_skill_seq := 0
var _auto_skill_order: Dictionary = {}
var _ready_auto_skills: Dictionary = {}
var _auto_skill_scratch: Array[int] = []
var _auto_phase_offsets: Array[int] = [0, 0, 0, 0, 0, 0]
var _auto_release_frame := -1
var _auto_releases_in_frame := 0
var auto_release_step_limit := MAX_AUTO_RELEASES_PER_STEP


func _query_cell(point: Vector3) -> Vector2i:
	return Vector2i(floori(point.x / QUERY_CELL_SIZE), floori(point.z / QUERY_CELL_SIZE))


static func query_enemies_or_all(center: Vector3, radius: float = INF, planar: bool = true) -> Array:
	var loop := Engine.get_main_loop()
	if not (loop is SceneTree):
		return []
	var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
	var ss: Object = su.get(&"skill_system") if is_instance_valid(su) else null
	if is_instance_valid(ss):
		var si: Variant = ss.get(&"spatial_index")
		if si != null and si.has_method(&"has_group") and si.call(&"has_group", &"enemy"):
			if is_finite(radius):
				return si.call(&"query_radius", &"enemy", center, radius, planar)
			return si.call(&"get_all_units", &"enemy")
	return (loop as SceneTree).get_nodes_in_group(&"enemy")


## Infinite queries use legacy bucket order. These selectors model finite
## radius spells, whose candidates are ordered by registration.
static func mixed_enemy_index(radius: float) -> SpatialUnitIndex:
	if not is_finite(radius) or radius < 0.0:
		return null
	var loop := Engine.get_main_loop() as SceneTree
	var util := loop.root.get_node_or_null(^"SystemUtil") if loop != null else null
	var skills: Object = util.get(&"skill_system") if is_instance_valid(util) else null
	var index := skills.get(&"spatial_index") as SpatialUnitIndex if is_instance_valid(skills) else null
	return index if index != null and index.has_handles() else null


## Capture the same ordered broad phase once. Effects read the current
## pose per member, since an earlier callback may move a later target.
static func sweep_members(index: SpatialUnitIndex, center: Vector3, radius: float) -> Array:
	if index != null:
		return index.query_radius_members(&"enemy", center, radius, true)
	return query_enemies_or_all(center, radius, true)


## Moon Starfall uses a private generator, Eye of the Storm the battle
## generator. A nearest or empty selection never advances either one.
static func pick_planar_enemy(center: Vector3, radius: float, team: int,
		nearest: bool, rng: RandomNumberGenerator) -> BaseUnit:
	var index := mixed_enemy_index(radius)
	var candidates: Array = []
	if index != null:
		if nearest:
			return index.nearest_planar_enemy(center, radius, team)
		candidates = index.planar_enemy_members(center, radius, team)
	else:
		var best: BaseUnit
		var best_distance := INF
		for enemy in query_enemies_or_all(center, radius, true):
			if not is_instance_valid(enemy) or not enemy is BaseUnit or not enemy.is_alive() or enemy.player_group == team:
				continue
			var pos: Vector3 = enemy.get_world_position()
			var distance := Vector2(pos.x - center.x, pos.z - center.z).length_squared()
			if distance <= radius * radius:
				if not nearest:
					candidates.append(enemy)
				elif distance < best_distance:
					best = enemy
					best_distance = distance
		if nearest:
			return best
	if candidates.is_empty():
		return null
	var pick := rng.randi_range(0, candidates.size() - 1) if rng != null else randi_range(0, candidates.size() - 1)
	return index.resolve_member(candidates[pick]) if index != null else candidates[pick]


func query_combat_units(group: StringName, center: Vector3, radius: float, planar := false) -> Array:
	if radius < 0.0:
		return []
	if group == &"enemy" or group == &"ally" or spatial_index.has_group(group):
		return spatial_index.query_radius(group, center, radius, planar)
	var frame := Engine.get_physics_frames()
	if frame != _query_frame:
		_query_frame = frame
		_query_grids.clear()
	if not _query_grids.has(group):
		var index: Dictionary = {}
		var order := 0
		for node in get_tree().get_nodes_in_group(group):
			if node is BaseUnit and node.is_inside_tree() and not node.is_queued_for_deletion():
				var cell := _query_cell(node.get_world_position())
				index.get_or_add(cell, []).append([order, node])
				order += 1
		_query_grids[group] = index
	var grid: Dictionary = _query_grids[group]
	var extent := Vector3(radius, 0.0, radius)
	var first := _query_cell(center - extent)
	var last := _query_cell(center + extent)
	var cells: Array = []
	var covered_cells := (last.x - first.x + 1) * (last.y - first.y + 1)
	if covered_cells > grid.size():
		for cell in grid:
			if cell.x >= first.x and cell.x <= last.x and cell.y >= first.y and cell.y <= last.y:
				cells.append(cell)
	else:
		for x in range(first.x, last.x + 1):
			for z in range(first.y, last.y + 1):
				cells.append(Vector2i(x, z))
	var matches: Array = []
	var radius_squared := radius * radius
	for cell in cells:
		for entry in grid.get(cell, []):
			var unit = entry[1]
			if not is_instance_valid(unit) or unit.is_queued_for_deletion():
				continue
			var offset: Vector3 = unit.get_world_position() - center
			if planar:
				offset.y = 0.0
			if offset.length_squared() <= radius_squared:
				matches.append(entry)
	matches.sort_custom(func(a: Array, b: Array): return a[0] < b[0])
	var units: Array = []
	for entry in matches:
		units.append(entry[1])
	return units


func sync_unit_auto_release(unit: BaseUnit) -> void:
	if not is_instance_valid(unit) or not unit.is_combat_active():
		return
	for sk_v in unit.skill_map.values():
		var sk := sk_v as Skill
		if is_instance_valid(sk):
			sync_skill_auto_release(sk)


func sync_skill_auto_release(skill: Skill) -> void:
	if not is_instance_valid(skill) or not is_instance_valid(skill.skill_context):
		return
	var src := skill.unit
	if not is_instance_valid(src) or not src.is_combat_active():
		return
	if skill.skill_meta_res != null and skill.skill_meta_res.attack_orb != null:
		src.runtime.set_attack_orb_enabled("skill:%s" % skill.id, skill.auto_release)
		return
	_on_skill_auto_release(skill.auto_release, skill.skill_context)


func unregister_unit_auto_release(unit: BaseUnit) -> void:
	if not is_instance_valid(unit):
		return
	for sk_v in unit.skill_map.values():
		var sk := sk_v as Skill
		if not is_instance_valid(sk):
			continue
		var sid := sk.get_instance_id()
		auto_release_skill_command_container.erase(sid)
		_auto_skill_order.erase(sid)
		_remove_ready_auto_skill(sid)


func notify_auto_skill_state(skill: Skill) -> void:
	if not is_instance_valid(skill):
		return
	var id := skill.get_instance_id()
	if not auto_release_skill_command_container.has(id):
		return
	if skill.auto_release and skill.current_state == Skill.SKILL_STATE.Idle and not skill._is_disabled and (skill.charge_capacity == 0 or skill.charges_remaining > 0):
		if not _ready_auto_skills.has(id):
			_ready_auto_skills[id] = true
	else:
		_remove_ready_auto_skill(id)


func _on_skill_auto_release(enabled: bool, context: SkillContext) -> void:
	if context == null or not is_instance_valid(context.skill) or not is_instance_valid(context.source):
		return
	var skill := context.skill
	if skill.skill_meta_res != null and skill.skill_meta_res.attack_orb != null:
		context.source.runtime.set_attack_orb_enabled("skill:%s" % skill.id, enabled)
		return
	var id := skill.get_instance_id()
	if enabled and context.source.is_combat_active() and not CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):
		auto_release_skill_command_container[id] = weakref(skill)
		if not _auto_skill_order.has(id):
			_auto_skill_seq += 1
			_auto_skill_order[id] = _auto_skill_seq
		notify_auto_skill_state(skill)
		_try_automatic_release(context)
	else:
		auto_release_skill_command_container.erase(id)
		_auto_skill_order.erase(id)
		_remove_ready_auto_skill(id)


func _remove_ready_auto_skill(id: int) -> void:
	_ready_auto_skills.erase(id)


func _advance_automatic_skills() -> void:
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := metrics.begin() if metrics.profile_phase2 else -1
	_advance_automatic_skills_profiled()
	metrics.end("auto_scan_and_release", started)


func _advance_automatic_skills_profiled() -> void:
	if _ready_auto_skills.is_empty() or not is_instance_valid(SOS.main) or not SOS.main.level_controller.battle_active:
		return
	if spatial_index.has_group(&"enemy"):
		if spatial_index.is_empty(&"enemy"):
			return
	elif get_tree().get_nodes_in_group(&"enemy").is_empty():
		return
	_auto_skill_tick += 1
	var phase := _auto_skill_tick % AUTO_QUERY_INTERVAL
	_auto_skill_scratch.clear()
	for id in _ready_auto_skills:
		if int(_auto_skill_order.get(id, 0)) % AUTO_QUERY_INTERVAL == phase:
			_auto_skill_scratch.append(id)
	var candidates := _auto_skill_scratch
	var scanned := _ready_auto_skills.size()
	var count := candidates.size()
	if Pressure.profile_phase2:
		Pressure.count_work(&"auto_ready_scanned", scanned)
		Pressure.count_work(&"auto_phase_candidates", count)
	if count == 0:
		_auto_phase_offsets[phase] = 0
		return
	var offset := _auto_phase_offsets[phase] % count
	for step in count:
		var index := (offset + step) % count
		var id: int = candidates[index]
		if not auto_release_skill_command_container.has(id):
			_remove_ready_auto_skill(id)
			_auto_skill_order.erase(id)
			continue
		var skill: Skill = auto_release_skill_command_container[id].get_ref()
		if not is_instance_valid(skill) or not skill.auto_release:
			_remove_ready_auto_skill(id)
			auto_release_skill_command_container.erase(id)
			_auto_skill_order.erase(id)
			continue
		if skill.current_state != Skill.SKILL_STATE.Idle or skill._is_disabled or (skill.charge_capacity > 0 and skill.charges_remaining == 0):
			_remove_ready_auto_skill(id)
			continue
		if not _try_automatic_release(skill.skill_context):
			_auto_phase_offsets[phase] = index
			return
	_auto_phase_offsets[phase] = 0


func _try_automatic_release(context: SkillContext) -> bool:
	var frame := Engine.get_physics_frames()
	if _auto_release_frame != frame:
		_auto_release_frame = frame
		_auto_releases_in_frame = 0
	if _auto_releases_in_frame >= auto_release_step_limit:
		return false
	_auto_releases_in_frame += 1
	if not skill_release_right_now(context):
		_auto_releases_in_frame -= 1
		if Pressure.profile_phase2:
			Pressure.count("auto_rejected")
	elif Pressure.profile_phase2:
		Pressure.count("auto_released")
	return true


func skill_release_right_now(context: SkillContext) -> bool:
	var started := Pressure.begin() if Pressure.profile_phase2 else -1
	var released := _try_release_context(context)
	Pressure.end("skill_release_attempt", started)
	return released


func _try_release_context(context: SkillContext) -> bool:
	var skill := context.skill
	var source := context.source
	if not is_instance_valid(skill) or not is_instance_valid(source) or not source.is_alive() or not source.is_inside_tree() or not SOS.main.level_controller.battle_active:
		return false
	if skill.current_state != Skill.SKILL_STATE.Idle or skill._is_disabled:
		return false
	if skill.charge_capacity > 0 and skill.charges_remaining == 0:
		return false
	var target: BaseUnit
	var enemy := CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, skill.target_type)
	var friend := CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.FRIEND, skill.target_type)
	if enemy or friend:
		var eff_dist: float = skill.get_effective_release_distance() if skill.has_method(&"get_effective_release_distance") else skill.release_distance
		if enemy and spatial_index.has_handles():
			target = spatial_index.first_skill_enemy(source.global_position, eff_dist, source.player_group, skill)
		else:
			for candidate in query_combat_units(&"enemy" if enemy else &"friend", source.global_position, eff_dist):
				if enemy and candidate is Enemy and candidate.player_group != source.player_group and candidate.is_targetable_by_skill(skill):
					target = candidate
					break
				if friend and not enemy and candidate is Turret and candidate.player_group == source.player_group and candidate.is_alive():
					target = candidate
					break
	elif CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.SELF, skill.target_type) or CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.NO_TARGET, skill.target_type):
		if CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.DAMAGE, skill.effect_type):
			var check_r: float = skill.damage_range if skill.damage_range > 0.0 else (skill.range if skill.range > 0.0 else INF)
			var q_rad: float = check_r if check_r < 500.0 else INF
			var has_enemy := false
			if (is_finite(q_rad) or spatial_index.has_handles()) and spatial_index.has_group(&"enemy"):
				has_enemy = spatial_index.has_any_in_radius(&"enemy", source.global_position, q_rad, true, source.player_group)
			else:
				for cand in query_enemies_or_all(source.global_position, q_rad, true):
					if is_instance_valid(cand) and cand is BaseUnit and cand.is_alive() and cand.player_group != source.player_group:
						has_enemy = true
						break
			if not has_enemy:
				return false
		target = source
	if is_instance_valid(target):
		context.target = target
		context.target_position = target.get_world_position()
		skill.change_state(Skill.SKILL_STATE.Release)
		return true
	return false


func _release_declarative(skill_context: SkillContext, def: AbilityDefinition, session_id: int) -> void:
	var snap := {}
	if skill_context != null:
		snap["skill"] = weakref(skill_context.skill) if is_instance_valid(skill_context.skill) else null
		snap["building"] = weakref(skill_context.building) if is_instance_valid(skill_context.building) else null
		snap["callback"] = skill_context.callback
		if is_instance_valid(skill_context.source) and skill_context.source.get(&"attack_value") != null:
			snap["base_damage"] = float(skill_context.source.get(&"attack_value"))
		var sk: Skill = skill_context.skill
		if is_instance_valid(sk):
			snap["skill_code"] = sk.code
			snap["skill_value"] = sk.value
			var area_multiplier := skill_context.source.elemental_area_multiplier() if is_instance_valid(skill_context.source) else 1.0
			snap["element_area_multiplier"] = area_multiplier
			snap["skill_range"] = sk.range * area_multiplier
			snap["skill_damage_range"] = sk.damage_range * area_multiplier
			snap["skill_match_range"] = sk.match_range
			snap["skill_init_num"] = sk.init_num
			snap["skill_target_type"] = sk.target_type
			snap["wave_count"] = def.wave_count if (def != null and def.wave_count > 0) else sk.wave
			snap["wave_interval"] = def.wave_interval if (def != null and def.wave_interval >= 0.0) else sk.internal_time
	elif def != null:
		if def.wave_count > 0:
			snap["wave_count"] = def.wave_count
		if def.wave_interval >= 0.0:
			snap["wave_interval"] = def.wave_interval

	var receipt_holder: Array[SkillContext] = []
	if skill_context != null and skill_context.cost_paid:
		receipt_holder.append(skill_context.snapshot())

	var commit_cost_fn := Callable()
	if skill_context != null and def != null and not def.charge_on_accept and not skill_context.cost_paid:
		commit_cost_fn = func() -> bool:
			if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
				if SOS.main.player_controller.commit_skill_cost(skill_context):
					receipt_holder.clear()
					receipt_holder.append(skill_context.snapshot())
					return true
			return false

	var on_completed := Callable()
	if def != null and skill_context != null and (def.refund_on_interrupt or skill_context.paid_charge):
		on_completed = func(reason: StringName) -> void:
			if reason != &"cost_failed" and (reason != &"interrupted" or not def.refund_on_interrupt):
				return
			if not receipt_holder.is_empty() and is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
				var sc: SkillContext = receipt_holder[0]
				SOS.main.player_controller.refund_skill_cost(sc)
				skill_context.cost_paid = false
				skill_context.paid_charge = false
			elif skill_context.paid_charge and is_instance_valid(skill_context.skill):
				skill_context.paid_charge = false
				skill_context.skill.refund_charge()

	release_ability(def, session_id, skill_context.source, skill_context.target, skill_context.target_position, snap, on_completed, commit_cost_fn)


func _ability_cache_key(def: AbilityDefinition) -> StringName:
	var base := def.ability_id if def.ability_id != &"" else StringName(def.resource_path)
	return StringName("%s#%d" % [String(base), def.get_instance_id()])


func can_compile_ability(def: AbilityDefinition) -> bool:
	if def == null:
		return false
	var key := _ability_cache_key(def)
	if _compiled_abilities.has(key):
		return true
	var res := CombatCompiler.compile(def)
	if not res.get("ok", false):
		push_error("Failed to compile AbilityDefinition '%s': %s" % [key, str(res["diagnostics"].errors)])
		return false
	_compiled_abilities[key] = res["plan"]
	return true


func release_ability(
	def: AbilityDefinition,
	session_id: int,
	source: BaseUnit,
	target: BaseUnit,
	target_pos: Vector3,
	initial_snapshot: Dictionary = {},
	on_completed: Callable = Callable(),
	commit_cost_fn: Callable = Callable()
) -> AbilityRunner:
	if def == null:
		return null
	var key := _ability_cache_key(def)
	if not can_compile_ability(def):
		return null
	var plan: CombatCompiler.CompiledAbility = _compiled_abilities[key]
	var snap := initial_snapshot
	var add_wave_count := not snap.has("wave_count") and def.wave_count > 0
	var add_wave_interval := not snap.has("wave_interval") and def.wave_interval >= 0.0
	if add_wave_count or add_wave_interval:
		snap = initial_snapshot.duplicate()
		if add_wave_count:
			snap["wave_count"] = def.wave_count
		if add_wave_interval:
			snap["wave_interval"] = def.wave_interval
	var buff_svc: BuffService = SystemUtil.buff_system.buff_service if SystemUtil.buff_system != null else null
	var ctrl_svc: ControlService = SystemUtil.buff_system.control_service if SystemUtil.buff_system != null else null
	return combat_ticker.spawn_runner(
		plan,
		session_id,
		source,
		target,
		target_pos,
		presentation_port,
		buff_svc,
		ctrl_svc,
		_is_runner_session_valid,
		snap,
		on_completed,
		commit_cost_fn
	)


func _is_runner_session_valid(sid: int) -> bool:
	return is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.session_id == sid


func reset_session() -> void:
	auto_release_skill_command_container.clear()
	_ready_auto_skills.clear()
	_auto_skill_order.clear()
	_auto_phase_offsets.fill(0)
	_auto_release_frame = -1
	_auto_releases_in_frame = 0
	_auto_skill_tick = 0
	_auto_skill_seq = 0
	spatial_index.clear()
	_query_grids.clear()
	_query_frame = -1
	combat_ticker.cancel_all(&"session_reset")
	var sp_cls := load("res://System/skill_system/domain/SkillProjectile.gd")
	if sp_cls != null:
		sp_cls.call(&"clear_pool")
	_compiled_abilities.clear()
	AreaEffectEmitter.clear_pool()
