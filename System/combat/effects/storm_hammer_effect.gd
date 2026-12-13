extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const PROJECTILE = preload("res://System/skill_system/domain/SkillProjectile.gd")
const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var stun_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _StormHammerRuntime.new(self)


class _StormHammerRuntime extends EffectRuntime:
	var _def: EffectDefinition

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	static func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		var skill := ctx.get_snapshot_node("skill") as Skill
		var source_unit := ctx.get_source() as BaseUnit
		var target_unit := ctx.get_target() as BaseUnit
		if not is_instance_valid(skill) or not is_instance_valid(source_unit) or not is_instance_valid(target_unit):
			return
		var parent_node := source_unit.get_parent()
		if not is_instance_valid(parent_node):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var explicit_stun: BuffDefinition = _def.get(&"stun_buff") as BuffDefinition
		for _i in maxi(1, skill.init_num):
			var projectile = PROJECTILE.acquire_or_new()
			parent_node.add_child(projectile)
			var hammer_vfx = vfx_sys.call(&"create_vfx", "hammer", VFXSystem.VFX_TYPE.RUNNING) if is_instance_valid(vfx_sys) else null
			projectile.configure(source_unit, target_unit, hammer_vfx, skill.projection_speed)
			projectile.hit.connect(_StormHammerRuntime._on_hit.bind(skill, source_unit, explicit_stun), CONNECT_ONE_SHOT)
			CommonUtil.play_audio(source_unit, "雷神之锤技巧(Leishenzhichui_SkillC)_爱给网_aigei_com")

	static var _stun_def_cache: Dictionary = {}

	static func _on_hit(target: BaseUnit, skill: Skill, source: BaseUnit, explicit_stun: BuffDefinition = null) -> void:
		if not is_instance_valid(target):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null

		var impact: Node3D = vfx_sys.call(&"create_vfx", "hammer", VFXSystem.VFX_TYPE.DESTORY) if is_instance_valid(vfx_sys) else null
		if is_instance_valid(impact):
			WorldPose.attach_visual(target, impact)
			impact.position.y = target._height * 0.5
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"schedule_recycle"):
				vfx_sys.call(&"schedule_recycle", impact, 2.0)
		RTS_CTRL.add_trauma(0.26, WorldPose.position_of(target))
		if is_instance_valid(dmg_sys):
			dmg_sys.call(&"skill_damage", skill, source, target)
		if is_instance_valid(target) and target.is_alive() and is_instance_valid(buff_sys):
			var stun_def: BuffDefinition = explicit_stun
			if stun_def == null:
				var dur := 2.0
				if is_instance_valid(skill):
					for buff in skill.buff_map.values():
						if is_instance_valid(buff) and buff.cooldown > 0.0:
							dur = buff.cooldown
							break
				var ckey := roundi(dur * 1000.0)
				stun_def = _stun_def_cache.get(ckey) as BuffDefinition
				if stun_def == null:
					stun_def = BuffDefinition.new()
					stun_def.buff_id = &"storm_hammer_stun"
					stun_def.group_id = &"stun"
					stun_def.controls = [&"CanMove", &"CanAttack", &"CanCast"]
					stun_def.lifetime_mode = CombatTypes.LifetimeMode.TIMED
					stun_def.duration = dur
					stun_def.stacking = CombatTypes.StackingPolicy.LONGEST_REMAINING
					stun_def.tags = [&"control"]
					_stun_def_cache[ckey] = stun_def
			var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService
			if buff_svc != null:
				buff_svc.acquire(stun_def, source if is_instance_valid(source) else target, target)
		CommonUtil.play_audio(target, "爆炸电类击中－mcx20070509_爱给网_aigei_com", 0.65)
		CommonUtil.play_audio(target, "魔法击中-YS070510_爱给网_aigei_com", 0.3)
