extends EffectDefinition

@export var base_gold: int = 0
@export var per_star_gold: int = 0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _WaveClearGoldRuntime.new(self)


class _WaveClearGoldRuntime extends EffectRuntime:
	var _def: EffectDefinition

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var owner := ctx.get_source()
		if not is_instance_valid(owner):
			return
		if owner.has_method(&"is_alive") and not owner.call(&"is_alive"):
			return
		var star := 0
		var rt: Variant = owner.get(&"runtime")
		if rt != null and rt.get(&"star_level") != null:
			star = int(rt.get(&"star_level"))
		var amount: int = int(_def.get(&"base_gold")) + int(_def.get(&"per_star_gold")) * star
		if amount <= 0:
			return
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx != null and bctx.has_method(&"grant_feathers"):
			bctx.call(&"grant_feathers", amount)
