class_name TalentSystem extends Node3D

var talent_resources: Dictionary = {}


func _ready() -> void:
	SystemUtil.talent_system = self
	# 在系统启动时，初始化所有 item template resource，将起保存在 container 当中
	CommonUtil.load_resources_to_container_from_directory("res://System/talent_system/resources/", talent_resources)

	# IOC 注册到 SystemUtil
	SystemUtil.talent_system = self




func show_player_talent_ui() -> void:
	SOS.main.level_controller._cur_scene.ui.talent_choose.show()


# 实例化 天赋
func initialize_talent(talent_code: String) -> Talent:

	# 获取资源文件
	var talent_meta_res: TalentResource = talent_resources.get(talent_code)


	if talent_meta_res == null:
		return null
	var talent: Talent = _initialize_talent(talent_meta_res)

	if talent != null:
		# add to unit tree
		talent.name = talent.code

		# 固定单位（source unit）
		talent.unit = SOS.main.level_controller._cur_scene.gdbot
		if talent_meta_res.modifier_bundle != null and is_instance_valid(SOS.main):
			var level := SOS.main.level_controller._cur_scene as Level
			if is_instance_valid(level) and level.combat_context != null:
				var scope: CombatTypes.LeaseScope = level.combat_context.apply_bundle(
					talent_meta_res.modifier_bundle, talent.unit, "talent:%s" % talent.id
				)
				talent.tree_exiting.connect(func() -> void: scope.release_all(), CONNECT_ONE_SHOT)



	return talent


	

# # 实例化
func _initialize_talent(talent_meta_res: TalentResource, idx: int = 0) -> Talent:
	if talent_meta_res != null:
		var talent: Talent = Talent.new()
		talent.unit = SOS.main.level_controller._cur_scene.gdbot

		CommonUtil.bean_properties_copy(talent_meta_res, talent)

		talent.talent_res = talent_meta_res
		if talent.code == null:
			printerr("ERROR: talent code not define")
			
		# skill id
		talent.id = UUID.v4()

		if talent_meta_res.ability_definition == null and talent_meta_res.modifier_bundle == null:
			printerr("ERROR: talent ability_definition/modifier_bundle not define")

		return talent
	
	return null







# 天赋释放入口
func release(talent_context: TalentContext) -> void:
	# 加载技能 元数据 对应 action 脚本，执行
	# 0. 鼠标等效果处理， 施法效果, UI interactive
	# 1. talent 准备( anim/cooldown/vfx/audio )
	# 2. talent 执行（ do action ）可包括任何逻辑, take_damage, vfx, other logic, audio 等
	# 3. talent 完成( vfx/anim/audio )

	var talent: Talent = talent_context.talent
	var generation = SOS.main.level_controller.session_id
	var source_unit: BaseUnit = talent_context.source
	var target_unit: BaseUnit = talent_context.target
	if is_instance_valid(talent) and talent.talent_res != null and talent.talent_res.ability_definition != null and is_instance_valid(SystemUtil.skill_system):
		SystemUtil.skill_system.release_ability(
			talent.talent_res.ability_definition,
			generation,
			source_unit,
			target_unit,
			talent_context.target_position
		)
		return

func reset_session() -> void:
	pass
