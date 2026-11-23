extends EffectDefinition

@export var shield_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ForceFieldRuntime.new(self)


class _ForceFieldRuntime extends EffectRuntime:
	static var _next_cast_token: int = 1
	var _def: EffectDefinition

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var source_unit := ctx.get_source() as BaseUnit
		var skill := ctx.source_snapshot.get("skill") as Skill
		if not is_instance_valid(source_unit) or not source_unit.is_alive() or not is_instance_valid(skill):
			return
		if not is_instance_valid(SystemUtil.buff_system):
			return

		var explicit_buff: BuffDefinition = _def.get(&"shield_buff") as BuffDefinition
		var dur := explicit_buff.duration if explicit_buff != null and explicit_buff.duration > 0.0 else 15.0
		if explicit_buff == null:
			for buff: Buff in skill.buff_map.values():
				if is_instance_valid(buff) and buff.cooldown > 0.0:
					dur = buff.cooldown
					break

		var key: int = skill.get_instance_id()
		var cast_token: int = _next_cast_token
		_next_cast_token += 1
		var token_meta_key := StringName("force_field_token_%d" % key)
		source_unit.set_meta(token_meta_key, cast_token)

		var unit_ref: WeakRef = weakref(source_unit)
		var svc: BuffService = SystemUtil.buff_system.buff_service
		var lease_holder: Array[CombatTypes.Lease] = []
		var vfx_holder: Array[Node3D] = []

		if is_instance_valid(SystemUtil.vfx_system):
			var vfx: Node3D = SystemUtil.vfx_system.create_vfx("force_field", VFXSystem.VFX_TYPE.RUNNING)
			if is_instance_valid(vfx):
				source_unit.add_child(vfx)
				vfx.position.y = source_unit._height / 2.0
				vfx_holder.append(vfx)

		var cleanup := func() -> void:
			var u := unit_ref.get_ref() as BaseUnit
			if is_instance_valid(u) and int(u.get_meta(token_meta_key, -1)) == cast_token:
				u.runtime.temporary_shields.erase(key)
				u.runtime.shield_expiry.erase(key)
			if not vfx_holder.is_empty() and is_instance_valid(vfx_holder[0]):
				if is_instance_valid(SystemUtil.vfx_system):
					SystemUtil.vfx_system.recycle_vfx(vfx_holder[0])
				else:
					vfx_holder[0].queue_free()
				vfx_holder.clear()

		var shield_val: float = float(ctx.source_snapshot.get("skill_value", skill.value))
		source_unit.runtime.temporary_shields[key] = maxf(shield_val, 0.0)
		source_unit.runtime.shield_expiry[key] = func() -> void:
			var u := unit_ref.get_ref() as BaseUnit
			if is_instance_valid(u):
				if int(u.get_meta(token_meta_key, -1)) != cast_token:
					return
				CommonUtil.play_audio(u, "魔法击中-YS070510_爱给网_aigei_com", 0.7)
				if is_instance_valid(SystemUtil.damage_system):
					SystemUtil.damage_system._vfx_projectile_destory(u)
			if not lease_holder.is_empty():
				svc.release(lease_holder[0])
			cleanup.call()

		var def: BuffDefinition = explicit_buff.duplicate() as BuffDefinition if explicit_buff != null else BuffDefinition.new()
		if explicit_buff == null:
			def.buff_id = &"force_field"
			def.title = "力场护盾"
			def.icon_path = "force_field"
			def.lifetime_mode = CombatTypes.LifetimeMode.TIMED
			def.duration = dur
			def.stacking = CombatTypes.StackingPolicy.REFRESH
		def.group_id = StringName("force_field_%d" % key)
		var lease := svc.acquire(def, skill, source_unit)
		lease_holder.append(lease)

		var on_removed_holder: Array[Callable] = []
		var disconnect_removed := func() -> void:
			if not on_removed_holder.is_empty():
				if svc.buff_removed.is_connected(on_removed_holder[0]):
					svc.buff_removed.disconnect(on_removed_holder[0])
				on_removed_holder.clear()
		var on_removed := func(t: Object, _bid: StringName, gid: StringName) -> void:
			if t == unit_ref.get_ref() and gid == def.group_id:
				cleanup.call()
				disconnect_removed.call()
		on_removed_holder.append(on_removed)
		svc.buff_removed.connect(on_removed)
		source_unit.tree_exiting.connect(func() -> void:
			cleanup.call()
			disconnect_removed.call()
		, CONNECT_ONE_SHOT)
