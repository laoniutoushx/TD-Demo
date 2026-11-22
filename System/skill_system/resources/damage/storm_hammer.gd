class_name StormHammer extends Node3D

const PROJECTILE = preload("res://System/skill_system/domain/SkillProjectile.gd")


func action(context: SkillContext) -> void:
	if not is_instance_valid(context.target):
		return
	for i in context.skill.init_num:
		var projectile = PROJECTILE.new()
		add_child(projectile)
		projectile.configure(context.source, context.target, SystemUtil.vfx_system.create_vfx("hammer", VFXSystem.VFX_TYPE.RUNNING), context.skill.projection_speed)
		projectile.hit.connect(_on_hit.bind(context.skill, context.source), CONNECT_ONE_SHOT)
		CommonUtil.play_audio(context.source, "雷神之锤技巧(Leishenzhichui_SkillC)_爱给网_aigei_com")


func _on_hit(target, skill, source) -> void:
	var impact = SystemUtil.vfx_system.create_vfx("hammer", VFXSystem.VFX_TYPE.DESTORY)
	if impact:
		target.add_child(impact)
		impact.position.y = target._height * 0.5
		CommonUtil.delay_execution(2.0, impact, func():
			if is_instance_valid(impact):
				SystemUtil.vfx_system.recycle_vfx(impact)
		)
	var rts = preload("res://Scripts/controller/RTSController.gd")
	if rts:
		rts.add_trauma(0.26, target.global_position)
	SystemUtil.damage_system.skill_damage(skill, source, target)
	if is_instance_valid(target) and target.is_alive() and is_instance_valid(SystemUtil.buff_system):
		var dur := 2.0
		for buff in skill.buff_map.values():
			if is_instance_valid(buff) and buff.cooldown > 0.0:
				dur = buff.cooldown
				break
		var stun_def := BuffDefinition.new()
		stun_def.buff_id = &"storm_hammer_stun"
		stun_def.group_id = &"stun"
		stun_def.controls = [&"CanMove", &"CanAttack", &"CanCast"]
		stun_def.lifetime_mode = CombatTypes.LifetimeMode.TIMED
		stun_def.duration = dur
		stun_def.stacking = CombatTypes.StackingPolicy.LONGEST_REMAINING
		stun_def.tags = [&"control"]
		SystemUtil.buff_system.buff_service.acquire(stun_def, source if is_instance_valid(source) else self, target)
	CommonUtil.play_audio(target, "爆炸电类击中－mcx20070509_爱给网_aigei_com", 0.65)
	CommonUtil.play_audio(target, "魔法击中-YS070510_爱给网_aigei_com", 0.3)
