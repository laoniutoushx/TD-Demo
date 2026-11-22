extends EffectDefinition

@export var mana_pool := false
@export var percent_of_current := false
@export var amount := 0.0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return ModifyUnitPoolRuntime.new(self)


class ModifyUnitPoolRuntime extends EffectRuntime:
	var definition: EffectDefinition

	func _init(effect: EffectDefinition) -> void:
		definition = effect


	func start(ctx: ExecutionContext) -> void:
		var target := ctx.get_target() as BaseUnit
		if not is_instance_valid(target) or not target.is_alive():
			return
		var mana: bool = definition.get(&"mana_pool")
		var current: float = target.mana if mana else target.health
		var maximum: float = target.max_mana if mana else target.max_health
		var delta: float = definition.get(&"amount")
		if definition.get(&"percent_of_current"):
			delta *= current / 100.0
		var next := clampf(current + delta, 0.0, maximum)
		if mana:
			target.mana = next
		else:
			target.health = next
