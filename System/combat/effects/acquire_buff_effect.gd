class_name AcquireBuffEffect
extends EffectDefinition

@export var buff_definition: BuffDefinition
@export var persist_after_phase: bool = false
@export var apply_to_source: bool = false
@export var target_selector: TargetSelector = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _AcquireBuffRuntime.new(self)


class _AcquireBuffRuntime extends EffectRuntime:
	var _def: AcquireBuffEffect
	var _lease: CombatTypes.Lease = null

	var _ctx_bctx_ref: WeakRef = null

	func _init(p_def: AcquireBuffEffect) -> void:
		_def = p_def

	func _get_buff_service(ctx: ExecutionContext = null) -> BuffService:
		var bctx: Variant = ctx.params.get(&"battle_context") if ctx != null else (_ctx_bctx_ref.get_ref() if _ctx_bctx_ref != null else null)
		if bctx != null and bctx.has_method(&"resolve_buff_service"):
			var resolved: BuffService = bctx.call(&"resolve_buff_service") as BuffService
			if resolved != null:
				return resolved
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var sys_util := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(sys_util):
				var bs: Variant = sys_util.get(&"buff_system")
				if is_instance_valid(bs):
					return bs.get(&"buff_service") as BuffService
		return null

	func start(ctx: ExecutionContext) -> void:
		var bctx: Variant = ctx.params.get(&"battle_context")
		if bctx is Object and is_instance_valid(bctx):
			_ctx_bctx_ref = weakref(bctx)
		var svc := _get_buff_service(ctx)
		if _def.buff_definition == null or svc == null:
			return
		var target := ctx.get_source() if _def.apply_to_source else ctx.get_target()
		if not is_instance_valid(target):
			target = ctx.get_source()
		if not is_instance_valid(target):
			return
		var src := ctx.get_source()
		if _def.target_selector != null:
			var selected := _def.target_selector.select(src, [target])
			if selected.is_empty():
				return
		var definition := _def.buff_definition
		if (
			bctx != null
			and definition.lifetime_mode == CombatTypes.LifetimeMode.TIMED
			and not definition.controls.is_empty()
			and svc.has_active_group(target, &"move_slow")
			and bctx.has_method(&"is_population_crisis")
			and bctx.is_population_crisis()
		):
			var boost := clampf(float(bctx.global_stats.get(&"crisis_slow_boost", 0.0)), 0.0, 0.60)
			if boost > 0.0:
				definition = definition.duplicate() as BuffDefinition
				definition.duration *= 1.0 + boost
		_lease = svc.acquire(definition, src if is_instance_valid(src) else self, target, ctx.source_snapshot)

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		if not _def.persist_after_phase and _lease != null and _lease.is_valid() and _def.buff_definition != null and _def.buff_definition.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
			var svc := _get_buff_service()
			if svc != null:
				svc.release(_lease)
		_lease = null
