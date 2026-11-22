extends EffectDefinition


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ThunderclapRuntime.new()


class _ThunderclapRuntime extends EffectRuntime:
	func start(ctx: ExecutionContext) -> void:
		var skill := ctx.source_snapshot.get("skill") as Skill
		var source_unit := ctx.get_source() as BaseUnit
		var target_unit := ctx.get_target() as BaseUnit
		if not is_instance_valid(skill) or not is_instance_valid(source_unit) or not is_instance_valid(target_unit):
			return
		var loop := Engine.get_main_loop()
		var sys_util: Object = (loop as SceneTree).root.get_node_or_null(^"SystemUtil") if loop is SceneTree else null
		var common_util: Object = (loop as SceneTree).root.get_node_or_null(^"CommonUtil") if loop is SceneTree else null
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var dmg_sys: Object = sys_util.get(&"damage_system") if is_instance_valid(sys_util) else null

		var vfx: Node3D = vfx_sys.call(&"create_vfx", "thunderclap", VFXSystem.VFX_TYPE.RUNNING) if is_instance_valid(vfx_sys) else null
		if is_instance_valid(vfx):
			target_unit.add_child(vfx)
			if vfx.has_method("play"):
				vfx.call("play", target_unit.global_position)
			var vfx_ref: WeakRef = weakref(vfx)
			(loop as SceneTree).create_timer(2.0).timeout.connect(func() -> void:
				var v := vfx_ref.get_ref() as Node3D
				if is_instance_valid(v) and is_instance_valid(vfx_sys):
					vfx_sys.call(&"recycle_vfx", v)
			)
		if is_instance_valid(common_util):
			common_util.call(&"play_audio", target_unit, "爆炸电类击中－mcx20070509_爱给网_aigei_com", 0.8)
		if is_instance_valid(dmg_sys):
			dmg_sys.call(&"skill_damage", skill, source_unit, target_unit)
