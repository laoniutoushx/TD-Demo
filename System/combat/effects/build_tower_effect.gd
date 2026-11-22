extends EffectDefinition

const CONSTRUCTION_CIRCLE_SCENE = preload("res://VFX/building/vfx_construction_circle.tscn")
const CONSTRUCTION_DUST_SCENE = preload("res://VFX/building/vfx_construction_dust.tscn")
const BUILDING_IMPACT_SCENE = preload("res://VFX/building/vfx_building_impact.tscn")


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _BuildTowerRuntime.new()


class _BuildTowerRuntime extends EffectRuntime:
	var _circle: Node3D
	var _dust: Node3D
	var _finished := false
	var _elapsed := 0.0
	var _generation: int = 0
	var _source_unit: BaseUnit
	var _building: BaseUnit
	var _gp: Vector3
	var _foundation: Node
	var _callback: Variant

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			return (loop as SceneTree).root.get_node_or_null(node_name)
		return null

	func start(ctx: ExecutionContext) -> void:
		_source_unit = ctx.get_source() as BaseUnit
		_building = ctx.source_snapshot.get("building") as BaseUnit
		_callback = ctx.source_snapshot.get("callback")
		if not is_instance_valid(_building) or not is_instance_valid(_building.get_parent()):
			return
		_generation = ctx.session_id
		_gp = _building.global_position

		_circle = CONSTRUCTION_CIRCLE_SCENE.instantiate()
		_building.get_parent().add_child(_circle)
		_circle.global_position = _gp

		_dust = CONSTRUCTION_DUST_SCENE.instantiate()
		_building.get_parent().add_child(_dust)
		_dust.global_position = _gp

		var common_util := _get_autoload(^"CommonUtil")
		if is_instance_valid(_source_unit) and is_instance_valid(common_util) and common_util.has_method(&"play_audio"):
			common_util.call(&"play_audio", _source_unit, "271137__strange_dragoon__building-constructing", 0.5)

		_foundation = _building.get_node_or_null("FoundationBase")
		if not is_instance_valid(_foundation):
			_foundation = _building.get_node_or_null("DecalMeshGround")
		if not is_instance_valid(_foundation):
			var fb_scene = load("res://Components/foundation_base/foundation_base.tscn")
			if fb_scene:
				_foundation = fb_scene.instantiate()
				_foundation.name = "FoundationBase"
				_building.add_child(_foundation)
		if is_instance_valid(_foundation) and _foundation.has_method("start_construction"):
			_foundation.start_construction(1.2)

		_building.global_position = _gp
		_building.scale = Vector3(0.2, 0.05, 0.2)
		var tween: Tween = _building.create_tween()
		tween.set_ease(Tween.EASE_OUT)
		tween.set_trans(Tween.TRANS_BACK)
		tween.tween_property(_building, "scale", Vector3.ONE, 1.2)

	func advance(delta: float) -> void:
		if _finished or disposed or not is_instance_valid(_building):
			return
		_elapsed += delta
		if _elapsed >= 1.2:
			_on_finished()

	func _on_finished() -> void:
		_finished = true
		var sys_util := _get_autoload(^"SystemUtil")
		var skill_sys: Object = sys_util.get(&"skill_system") if is_instance_valid(sys_util) else null
		if disposed or not is_instance_valid(skill_sys) or not bool(skill_sys.call(&"_session_valid", _generation, _source_unit)) or not is_instance_valid(_building):
			_cleanup_vfx()
			return
		var common_util := _get_autoload(^"CommonUtil")
		if is_instance_valid(common_util) and common_util.has_method(&"play_audio"):
			common_util.call(&"play_audio", _source_unit, "271134__strange_dragoon__building-placement", 1.0)
		var impact: Node3D = BUILDING_IMPACT_SCENE.instantiate()
		_building.get_parent().add_child(impact)
		impact.global_position = _gp
		if is_instance_valid(_foundation) and _foundation.has_method("settle_and_lock"):
			_foundation.settle_and_lock()
		if is_instance_valid(_dust) and _dust.has_method("stop_emitting"):
			_dust.stop_emitting()
		elif is_instance_valid(_dust):
			_dust.queue_free()
		_dust = null
		if is_instance_valid(_circle) and _circle.has_method("fade_out"):
			_circle.fade_out(0.4)
		elif is_instance_valid(_circle):
			_circle.queue_free()
		_circle = null
		if _callback is Callable and (_callback as Callable).is_valid():
			(_callback as Callable).call()
		if _building.has_method("change_state"):
			_building.change_state(_building.TurretState.IDLE)

	func _cleanup_vfx() -> void:
		if is_instance_valid(_circle):
			_circle.queue_free()
		_circle = null
		if is_instance_valid(_dust):
			_dust.queue_free()
		_dust = null

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		if not _finished:
			_cleanup_vfx()
