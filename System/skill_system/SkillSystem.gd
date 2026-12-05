class_name SkillSystem extends Node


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
var combat_ticker: CombatTicker = CombatTicker.new()
var presentation_port: PresentationPort = PresentationPort.new()
var _compiled_abilities: Dictionary = {}


func _physics_process(delta: float) -> void:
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
		if not skill.skill_level_up.is_connected(_on_skill_bundle_level_up.bind(skill, source_unit)):
			skill.skill_level_up.connect(_on_skill_bundle_level_up.bind(skill, source_unit))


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


func _on_skill_bundle_level_up(_sk: Variant, skill: Skill, source_unit: BaseUnit) -> void:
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
func _on_skill_auto_release(is_auto_release: bool, skill_context: SkillContext):
	if not skill_context:
		return 

	var skill: Skill = skill_context.skill
	var source_unit: BaseUnit = skill_context.source
	var target_unit: BaseUnit = skill_context.target
	if is_instance_valid(skill) and skill.skill_meta_res != null and skill.skill_meta_res.get(&"attack_orb") != null:
		if is_instance_valid(source_unit) and source_unit.get(&"runtime") != null:
			source_unit.runtime.set_attack_orb_enabled("skill:%s" % skill.id, is_auto_release)
		return

	# await skill.ready
	# await skill.unit.ready

	if is_auto_release:
		# 判断技能类型（不是建筑类型）
		if not CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):


			# 技能需要范围判断（自释放除外）
			if not CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.SELF_CAST, skill.release_type):
				# load area_tscn
				var area_tscn: PackedScene = load("res://Components/area/area.tscn")
				var area_inst: Area = area_tscn.instantiate()

				area_inst.init(skill.release_distance)
				source_unit.add_child(area_inst)

				skill._area_ai = area_inst
				area_inst.area_entered.connect(_on_area_3d_area_entered.bind(skill_context))
				area_inst.area_exited.connect(_on_area_3d_area_exited.bind(skill_context))

				# add_child() has already completed _ready synchronously.
			
			# 技能冷却
			skill.skill_cool_down.connect(_on_skill_cool_down)

			

			# 等待 area_ai 完成后，立即执行
			skill_release_right_now(skill_context)
 
	else:
		if skill.skill_cool_down.is_connected(_on_skill_cool_down):
			skill.skill_cool_down.disconnect(_on_skill_cool_down)
		if skill._area_ai:
			skill._area_ai.area_entered.disconnect(_on_area_3d_area_entered)
			skill._area_ai.area_exited.disconnect(_on_area_3d_area_exited)
			skill._area_ai.queue_free()
		skill._area_ai = null




## Skill AI Hanlder（事件驱动 - 技能冷却、进入释放范围） + Command Queue
var auto_release_skill_command_container: Dictionary = {}



# 技能冷却完成
func _on_skill_cool_down(skill_context: SkillContext) -> void:
	await CommonUtil.await_timer(0.3)
	skill_release_right_now(skill_context)


# 单位进入技能释放范围
func _on_area_3d_area_entered(area: Area3D, skill_context: SkillContext):
	skill_release_right_now(skill_context)


# 单位离开技能释放范围
func _on_area_3d_area_exited(area: Area3D, skill_context: SkillContext):
	pass	# do nothing


# 立即执行一次技能释放
func skill_release_right_now(skill_context: SkillContext) -> void:
	var skill: Skill = skill_context.skill
	if not is_instance_valid(skill) or not is_instance_valid(skill_context.source) or not skill_context.source.is_alive() or not SOS.main.level_controller.battle_active:
		return

	# 1. 技能状态判断（技能未在释放或冷却中 或 技能禁用）
	if (skill.current_state == Skill.SKILL_STATE.Cool_Down or skill.current_state == Skill.SKILL_STATE.Release 
			or skill._is_disabled):
		return

	# 2. 技能释放条件是否满足
	if skill._area_ai and skill._area_ai.has_overlapping_areas() and CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, skill.target_type):
		var areas:Array[Area3D] =  skill._area_ai.get_overlapping_areas()
		for area in areas:
			var matched_unit = area.owner
			if matched_unit is Enemy and matched_unit.is_targetable_by_skill(skill) and matched_unit.player_group != SOS.main.player_controller.player_group_idx:
				skill_context.source = skill.unit
				skill_context.target = matched_unit
				skill_context.target_position = matched_unit.global_position
				skill.change_state(Skill.SKILL_STATE.Release)
				break
		return

	if skill._area_ai and skill._area_ai.has_overlapping_areas() and CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.FRIEND, skill.target_type):
		var areas:Array[Area3D] =  skill._area_ai.get_overlapping_areas()
		for area in areas:
			var matched_unit = area.owner
			if matched_unit is Turret and matched_unit.player_group == SOS.main.player_controller.player_group_idx:
				skill_context.source = skill.unit
				skill_context.target = matched_unit
				skill_context.target_position = matched_unit.global_position
				skill.change_state(Skill.SKILL_STATE.Release)
				break
		return

	if (CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.SELF, skill.target_type)
			or CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.NO_TARGET, skill.target_type)):
		skill_context.source = skill.unit
		skill_context.target = skill.unit
		skill_context.target_position = skill.unit.global_position
		skill.change_state(Skill.SKILL_STATE.Release)
		return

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
			snap["skill_range"] = sk.range
			snap["skill_damage_range"] = sk.damage_range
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
	var snap := initial_snapshot.duplicate()
	if not snap.has("wave_count") and def.wave_count > 0:
		snap["wave_count"] = def.wave_count
	if not snap.has("wave_interval") and def.wave_interval >= 0.0:
		snap["wave_interval"] = def.wave_interval
	var buff_svc: BuffService = SystemUtil.buff_system.buff_service if SystemUtil.buff_system != null else null
	var ctrl_svc: ControlService = SystemUtil.buff_system.control_service if SystemUtil.buff_system != null else null
	var validator := func(sid: int) -> bool:
		return is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.session_id == sid
	return combat_ticker.spawn_runner(
		plan,
		session_id,
		source,
		target,
		target_pos,
		presentation_port,
		buff_svc,
		ctrl_svc,
		validator,
		snap,
		on_completed,
		commit_cost_fn
	)


func reset_session() -> void:
	auto_release_skill_command_container.clear()
	combat_ticker.cancel_all(&"session_reset")
	_compiled_abilities.clear()
	AreaEffectEmitter.clear_pool()
