class_name ModifyResourceEffect
extends EffectDefinition

@export var feathers_delta: int = 0
@export var tree_life_delta: int = 0
@export var embers_delta: float = 0.0
@export var voucher_tower_id: StringName = &""


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ModifyResourceRuntime.new(self)


class _ModifyResourceRuntime extends EffectRuntime:
	var _def: ModifyResourceEffect

	func _init(p_def: ModifyResourceEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if _def.feathers_delta != 0 and bctx != null and bctx.has_method(&"grant_feathers"):
			bctx.call(&"grant_feathers", _def.feathers_delta)
			if _def.tree_life_delta == 0 and _def.embers_delta == 0.0 and _def.voucher_tower_id == &"":
				return
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return
		var sos := (loop as SceneTree).root.get_node_or_null(^"SOS")
		if not is_instance_valid(sos) or not is_instance_valid(sos.get(&"main")):
			return
		var main_node: Object = sos.get(&"main")

		if _def.feathers_delta != 0 and (bctx == null or not bctx.has_method(&"grant_feathers")):
			var player: Object = main_node.get(&"player_controller")
			if is_instance_valid(player) and player.has_method(&"set_money"):
				player.call(&"set_money", self, maxi(0, int(player.get(&"money")) + _def.feathers_delta))

		if _def.tree_life_delta != 0:
			var base := (loop as SceneTree).get_first_node_in_group("base")
			if is_instance_valid(base) and base.get(&"current_life") != null and base.get(&"life") != null:
				base.set(&"current_life", clampi(int(base.get(&"current_life")) + _def.tree_life_delta, 0, int(base.get(&"life"))))

		if _def.embers_delta != 0.0:
			var source := ctx.get_source()
			if is_instance_valid(source) and source.get(&"mana") != null and source.get(&"max_mana") != null:
				source.set(&"mana", clampf(float(source.get(&"mana")) + _def.embers_delta, 0.0, float(source.get(&"max_mana"))))

		if _def.voucher_tower_id != &"":
			var lc: Object = main_node.get(&"level_controller")
			var level: Object = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
			if is_instance_valid(level) and level.get(&"combat_context") != null:
				var vouchers: Dictionary = level.get(&"combat_context").free_build_vouchers
				vouchers[_def.voucher_tower_id] = int(vouchers.get(_def.voucher_tower_id, 0)) + 1
