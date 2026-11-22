class_name SpawnZoneEffect
extends EffectDefinition

@export var duration: float = 3.0
@export var radius: float = 2.5
@export var period: float = 0.5
@export var on_enter_buff: BuffDefinition = null
@export var periodic_effects: Array[EffectDefinition] = []
@export var max_active_per_owner: int = 0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _SpawnZoneRuntime.new(self)


class _SpawnZoneRuntime extends EffectRuntime:
	var _def: SpawnZoneEffect

	func _init(p_def: SpawnZoneEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if not is_instance_valid(sys_util):
			return
		var skill_sys: Variant = sys_util.get(&"skill_system")
		var ticker: CombatTicker = skill_sys.get(&"combat_ticker") as CombatTicker if is_instance_valid(skill_sys) else null
		if ticker == null:
			return
		var center: Vector3 = ctx.target_pos
		var target := ctx.get_target()
		if is_instance_valid(target) and target is Node3D and (target as Node3D).is_inside_tree():
			center = (target as Node3D).global_position
		var zone := _ActiveZone.new(_def, ctx.get_source(), center, ctx.source_snapshot)
		ticker.register_zone(zone, _def.max_active_per_owner)


class _ActiveZone extends EffectRuntime:
	var zone_key: String
	var _def: SpawnZoneEffect
	var _source_ref: WeakRef
	var _center: Vector3
	var _snapshot: Dictionary
	var _elapsed: float = 0.0
	var _period_accum: float = 0.0
	var _finished: bool = false

	func _init(p_def: SpawnZoneEffect, p_source: Object, p_center: Vector3, p_snapshot: Dictionary) -> void:
		_def = p_def
		zone_key = "%d:%d" % [p_def.get_instance_id(), p_source.get_instance_id() if is_instance_valid(p_source) else int(p_snapshot.get("source_id", 0))]
		_source_ref = weakref(p_source) if is_instance_valid(p_source) else null
		_center = p_center
		_snapshot = p_snapshot.duplicate()

	func is_finished() -> bool:
		return _finished

	func advance(delta: float) -> void:
		if _finished or delta <= 0.0:
			return
		var active_delta := minf(delta, maxf(0.0, _def.duration - _elapsed))
		_elapsed += active_delta
		if _def.period > 0.0:
			_period_accum += active_delta
			while _period_accum >= _def.period:
				_period_accum -= _def.period
				_tick_zone()
		if _elapsed >= _def.duration:
			_finished = true

	func cancel(_reason: StringName = &"cancelled") -> void:
		_finished = true

	func _tick_zone() -> void:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return
		var src: Object = _source_ref.get_ref() if _source_ref != null else null
		var radius_sq := _def.radius * _def.radius
		var buff_svc: BuffService = null
		var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(sys_util) and is_instance_valid(sys_util.get(&"buff_system")):
			buff_svc = sys_util.get(&"buff_system").get(&"buff_service") as BuffService

		for node in (loop as SceneTree).get_nodes_in_group("enemy"):
			if not is_instance_valid(node) or not (node is Node3D):
				continue
			if node.has_method(&"is_alive") and not node.call(&"is_alive"):
				continue
			var pos: Vector3 = (node as Node3D).global_position
			if Vector2(pos.x - _center.x, pos.z - _center.z).length_squared() > radius_sq:
				continue
			if _def.on_enter_buff != null and buff_svc != null:
				buff_svc.acquire(_def.on_enter_buff, src if is_instance_valid(src) else self, node)
			for eff in _def.periodic_effects:
				if eff is EffectDefinition:
					var sub_ctx := ExecutionContext.create_for_cast(0, 0, src if is_instance_valid(src) else null, node, _center)
					sub_ctx.source_snapshot = _snapshot.duplicate()
					var rt := (eff as EffectDefinition).create_runtime(sub_ctx)
					if rt != null:
						rt.start(sub_ctx)
						rt.dispose()
