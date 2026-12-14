extends EffectDefinition

@export var mode: StringName
@export var amount: float
@export var duration: float = 4.0
@export var nearby_limit: int = 0
@export var radius: float = 8.0


func create_runtime(_context: ExecutionContext) -> EffectRuntime:
	return SupportRuntime.new(self)


class SupportRuntime extends EffectRuntime:
	var definition: EffectDefinition

	func _init(effect: EffectDefinition) -> void:
		definition = effect

	func start(context: ExecutionContext) -> void:
		var source := context.get_source() as BaseUnit
		var battle = context.params.get(&"battle_context")
		if battle == null and is_instance_valid(SOS.main):
			var level = SOS.main.level_controller._cur_scene
			battle = level.get(&"combat_context") if is_instance_valid(level) else null
		if battle == null or not is_instance_valid(source):
			return
		var mode: StringName = definition.get(&"mode")
		var amount: float = definition.get(&"amount")
		var targets: Array = []
		var radius: float = definition.get(&"radius")
		var origin: Vector3 = source.global_position
		for ally in battle.get_active_allies():
			if ally != source and origin.distance_to(ally.global_position) <= radius:
				targets.append(ally)
		targets.sort_custom(func(a, b): return origin.distance_squared_to(a.global_position) < origin.distance_squared_to(b.global_position))
		var maximum: int = definition.get(&"nearby_limit")
		for unit in targets.slice(0, maximum if maximum > 0 else targets.size()):
			if mode == &"mana":
				unit.mana = minf(unit.max_mana, unit.mana + unit.max_mana * amount)
			elif mode == &"shield":
				var key := get_instance_id()
				unit.runtime.set_temporary_shield(key, unit.max_health * amount * unit.wood_support_multiplier())
				var ref: WeakRef = weakref(unit)
				unit.get_tree().create_timer(float(definition.get(&"duration")), false).timeout.connect(func():
					var receiver = ref.get_ref()
					if is_instance_valid(receiver):
						receiver.runtime.remove_temporary_shield(key)
				)
