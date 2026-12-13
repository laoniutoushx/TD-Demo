extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const PROJECTILE = preload("res://System/skill_system/domain/SkillProjectile.gd")


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ScreamPainRuntime.new()


class _ScreamPainRuntime extends EffectRuntime:
	var _skill: Skill
	var _source: BaseUnit
	var _waves_left: int = 0
	var _interval: float = 0.2
	var _accum: float = 0.0

	func is_sustained() -> bool:
		return true

	static func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_skill = ctx.get_snapshot_node("skill") as Skill
		_source = ctx.get_source() as BaseUnit
		if not is_instance_valid(_skill) or not is_instance_valid(_source) or not _source.is_alive():
			return
		var snap_wave: int = int(ctx.source_snapshot.get("wave_count", 0))
		_waves_left = maxi(1, snap_wave if snap_wave > 0 else _skill.wave)
		if ctx.source_snapshot.has("wave_interval") and float(ctx.source_snapshot["wave_interval"]) >= 0.0:
			_interval = float(ctx.source_snapshot["wave_interval"])
		else:
			_interval = _skill.internal_time if _skill.internal_time > 0.0 else 0.2
		_fire_wave()
		_waves_left -= 1
		if _interval <= 0.0:
			while _waves_left > 0:
				_fire_wave()
				_waves_left -= 1

	func advance(delta: float) -> void:
		if _waves_left <= 0 or disposed or not is_instance_valid(_source) or not _source.is_alive():
			return
		_accum += delta
		while _accum >= _interval and _waves_left > 0:
			_accum -= _interval
			_fire_wave()
			_waves_left -= 1

	func _fire_wave() -> void:
		if not is_instance_valid(_source) or not _source.is_alive() or not is_instance_valid(_skill):
			return
		var parent_node := _source.get_parent()
		if not is_instance_valid(parent_node):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var unit_sys: Object = sys_util.get(&"unit_system") if is_instance_valid(sys_util) else null

		if is_instance_valid(vfx_sys):
			var shockwave: Node3D = vfx_sys.call(&"create_vfx", "shockwave", VFXSystem.VFX_TYPE.RUNNING)
			if is_instance_valid(shockwave):
				parent_node.add_child(shockwave)
				shockwave.global_position = _source.global_position + Vector3.UP * maxf(0.4, _source._height * 0.35)
		CommonUtil.play_audio(_source, "施法")
		if is_instance_valid(unit_sys):
			var targets: Array = unit_sys.call(&"get_units_in_range", _source, _skill.range, BaseUnit.ARMOR_TYPE_ENUM.ENEMY)
			for target in targets:
				var projectile = PROJECTILE.new()
				parent_node.add_child(projectile)
				var ball_vfx = vfx_sys.call(&"create_vfx", "scream_ball", VFXSystem.VFX_TYPE.RUNNING) if is_instance_valid(vfx_sys) else null
				projectile.configure(_source, target, ball_vfx, _skill.projection_speed)
				projectile.hit.connect(_ScreamPainRuntime._on_hit.bind(_skill, _source), CONNECT_ONE_SHOT)

	static func _on_hit(target: BaseUnit, skill: Skill, source: BaseUnit) -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(dmg_sys):
			dmg_sys.call(&"skill_damage", skill, source, target)
		if is_instance_valid(target):
			CommonUtil.play_audio(target, "魔法击中-YS070510_爱给网_aigei_com")
			if is_instance_valid(vfx_sys):
				var impact: Node3D = vfx_sys.call(&"create_vfx", "scream_ball", VFXSystem.VFX_TYPE.DESTORY)
				if is_instance_valid(impact) and is_instance_valid(target.get_parent()):
					target.get_parent().add_child(impact)
					impact.global_position = WorldPose.position_of(target) + Vector3.UP * maxf(0.6, target._height * 0.5)
