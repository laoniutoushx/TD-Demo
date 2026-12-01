extends EffectDefinition

const DamageCtxScript = preload("res://System/damage_system/damage_ctx.gd")

@export var radius: float = 3.5
@export var damage_multiplier: float = 0.45
@export var flat_bonus: float = 0.0
@export var shell_multiplier: float = 1.0
@export var attack_element_override: int = -1
@export var hit_role: StringName = &"aoe_burst"
@export var on_hit_buff: BuffDefinition = null
@export var target_selector: TargetSelector = null
@export var apply_source_modifiers := true
@export var spread_buff_group: StringName = &""


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _AoeBurstRuntime.new(self)


class _AoeBurstRuntime extends EffectRuntime:
	var _def: EffectDefinition

	func _init(p_def: EffectDefinition) -> void:
		_def = p_def

	func _resolve_buff_service(ctx: ExecutionContext) -> BuffService:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx != null and bctx.has_method(&"resolve_buff_service"):
			var resolved: BuffService = bctx.call(&"resolve_buff_service") as BuffService
			if resolved != null:
				return resolved
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"buff_system") != null:
				return su.get(&"buff_system").get(&"buff_service") as BuffService
		return null

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		var target := ctx.get_target()
		if not is_instance_valid(target):
			return
		var targets: Array = [target]
		var loop := Engine.get_main_loop()
		var rad := float(_def.get(&"radius"))
		if loop is SceneTree and target is Node3D and (target as Node3D).is_inside_tree():
			var origin := ctx.target_pos
			targets.clear()
			for e in (loop as SceneTree).get_nodes_in_group("enemy"):
				if is_instance_valid(e) and e is BaseUnit and e.is_alive():
					if e.global_position.distance_to(origin) <= rad:
						targets.append(e)
			if targets.is_empty():
				targets.append(target)

		var base_atk := float(ctx.source_snapshot.get("base_damage", 20.0))
		var dmg_val := base_atk * float(_def.get(&"damage_multiplier")) + float(_def.get(&"flat_bonus"))
		var elem_ov := int(_def.get(&"attack_element_override"))
		var role_name: StringName = _def.get(&"hit_role")
		var sh_mult := float(_def.get(&"shell_multiplier"))
		var buff_def: BuffDefinition = _def.get(&"on_hit_buff") as BuffDefinition
		var bs := _resolve_buff_service(ctx) if buff_def != null else null
		var spread_group: StringName = _def.get(&"spread_buff_group")
		var stack_count := 1
		if spread_group != &"":
			var payload := ctx.source_snapshot.get("event_payload") as CombatEventPayload
			if bs == null or payload == null:
				return
			var recorded_stacks: Dictionary = payload.meta.get("buff_stacks", {})
			stack_count = mini(int(recorded_stacks.get(spread_group, 0)), maxi(1, buff_def.max_stacks))
			if stack_count <= 0:
				return
			targets = targets.filter(func(unit): return not bs.has_active_group(unit, spread_group))
		var selector := _def.get(&"target_selector") as TargetSelector
		if selector != null:
			targets = selector.select(source, targets)
		for e in targets:
			if not is_instance_valid(e):
				continue
			if e.has_method(&"take_damage") and dmg_val > 0.0:
				var f_ctx = DamageCtxScript.new(source if is_instance_valid(source) else null, e, dmg_val, DamageCtxScript.DamageType.NORMAL, DamageCtxScript.DamageSourceType.SKILL)
				f_ctx.shell_multiplier = sh_mult
				if elem_ov >= 0:
					f_ctx.attack_element_type = elem_ov
				f_ctx.is_secondary = true
				f_ctx.hit_role = role_name
				ctx.apply_lineage_to_damage(f_ctx)
				if not bool(_def.get(&"apply_source_modifiers")) and e.has_method(&"receive_damage"):
					load("res://System/damage_system/damage_resolver.gd").apply_combat_context_defaults(f_ctx, source)
					e.call(&"receive_damage", f_ctx, false, true)
				else:
					e.call(&"take_damage", f_ctx)
			if bs != null and buff_def != null:
				for stack in stack_count:
					bs.acquire(buff_def, source if is_instance_valid(source) else self, e, ctx.source_snapshot)
