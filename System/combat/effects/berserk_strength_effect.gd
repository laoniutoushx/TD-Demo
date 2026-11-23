class_name BerserkStrengthEffect
extends EffectDefinition

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var duration: float = 6.0
@export var berserk_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _BerserkRuntime.new(self)


class _BerserkRuntime extends EffectRuntime:
	var _def: BerserkStrengthEffect
	var _source: BaseUnit
	var _elapsed: float = 0.0
	var _burst_triggered: bool = false
	var _vfx: Node3D = null
	var _buff_lease: CombatTypes.Lease = null

	func _init(p_def: BerserkStrengthEffect) -> void:
		_def = p_def

	func is_sustained() -> bool:
		return true

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_source = ctx.get_source() as BaseUnit
		if not is_instance_valid(_source) or not _source.is_alive():
			return
		_elapsed = 0.0
		_burst_triggered = false

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null

		if _def.berserk_buff != null and buff_svc != null:
			_buff_lease = buff_svc.acquire(_def.berserk_buff, _source, _source)

		if is_instance_valid(vfx_sys):
			_vfx = vfx_sys.call(&"create_vfx", "berserk_strength", VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(_vfx):
				_source.add_child(_vfx)
				if _vfx.has_method(&"bind_unit"):
					_vfx.call(&"bind_unit", _source)
				if _vfx.has_method(&"set_stage_state"):
					_vfx.call(&"set_stage_state", 0.0, _def.duration)

	func advance(delta: float) -> void:
		if disposed or not is_instance_valid(_source) or not _source.is_alive():
			_cleanup()
			dispose()
			return
		_elapsed += delta
		if is_instance_valid(_vfx) and _vfx.has_method(&"set_stage_state"):
			_vfx.call(&"set_stage_state", _elapsed, _def.duration)
		if not _burst_triggered and _elapsed >= 0.40:
			_burst_triggered = true
			RTS_CTRL.add_trauma(0.18, _source.global_position)
		if _elapsed >= _def.duration:
			_cleanup()
			dispose()

	func _cleanup() -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
		if _buff_lease != null and buff_svc != null:
			buff_svc.release(_buff_lease)
			_buff_lease = null
		if is_instance_valid(_vfx):
			if _vfx.has_method(&"stop_and_fade"):
				_vfx.call(&"stop_and_fade")
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"recycle_vfx"):
				vfx_sys.call(&"recycle_vfx", _vfx)
			else:
				_vfx.queue_free()
			_vfx = null

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup()
