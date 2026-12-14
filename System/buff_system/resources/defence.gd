extends Buff

var _vfx: Node3D


func _ready() -> void:
	super._ready()
	_set_shield()
	if is_instance_valid(SystemUtil.vfx_system):
		_vfx = SystemUtil.vfx_system.create_vfx("force_field", VFXSystem.VFX_TYPE.RUNNING)
		if is_instance_valid(_vfx):
			add_child(_vfx)
			_vfx.position.y = unit._height / 2


func _set_shield() -> void:
	if is_instance_valid(unit):
		var id := get_instance_id()
		unit.runtime.set_temporary_shield(id, maxf(value, 0.0))
		unit.runtime.shield_expiry[id] = _on_shield_depleted


func refresh() -> void:
	super.refresh()
	if reference_instance:
		value = reference_instance.value
	_set_shield()


func _on_shield_depleted() -> void:
	if not is_instance_valid(unit) or unit.runtime.temporary_shields.has(get_instance_id()):
		return
	CommonUtil.play_audio(unit, "魔法击中-YS070510_爱给网_aigei_com", 0.7)
	if is_instance_valid(SystemUtil.damage_system):
		SystemUtil.damage_system._vfx_projectile_destory(unit)
	SystemUtil.buff_system.remove(self, unit)


func _exit_tree() -> void:
	if is_instance_valid(unit):
		var id := get_instance_id()
		unit.runtime.remove_temporary_shield(id)
		unit.runtime.shield_expiry.erase(id)
	if is_instance_valid(_vfx):
		if is_instance_valid(SystemUtil.vfx_system):
			SystemUtil.vfx_system.recycle_vfx(_vfx)
		else:
			_vfx.queue_free()
		_vfx = null
