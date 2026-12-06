extends EffectDefinition

@export var mana_pool := false
@export var percent_of_current := false
@export var percent_of_max := false
@export var scale_by_recovery_factor := false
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
		if definition.get(&"percent_of_max"):
			delta = maximum * (delta / 100.0)
		elif definition.get(&"percent_of_current"):
			delta *= current / 100.0
		if definition.get(&"scale_by_recovery_factor"):
			var factor: float = target.mana_recove_rate_factor if mana else target.health_recove_rate_factor
			delta *= maxf(1.0, factor)
		var next := clampf(current + delta, 0.0, maximum)
		if mana:
			target.mana = next
		else:
			if delta > 0.0:
				var source := ctx.get_source()
				if is_instance_valid(source) and source.has_method(&"wood_support_multiplier"):
					delta *= float(source.call(&"wood_support_multiplier"))
				elif target.has_method(&"wood_support_multiplier"):
					delta *= float(target.call(&"wood_support_multiplier"))
				if target.has_method(&"_burn_healing_multiplier"):
					delta *= float(target.call(&"_burn_healing_multiplier"))
				next = clampf(current + delta, 0.0, maximum)
			target.health = next
