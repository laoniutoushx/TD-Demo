extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const DamageCtxScript = preload("res://System/damage_system/damage_ctx.gd")

@export var exclude_bosses := false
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
@export var ignore_defense: bool = false
@export_enum("AUTO", "PHYSICAL", "MAGICAL", "PURE") var damage_category: int = 0
@export var can_crit: bool = false
@export var can_spell_crit: bool = true
@export var pierces_magic_immune: bool = false
@export var target_max_hp_ratio: float = 0.0
@export var boss_hp_ratio_scale: float = 0.25
@export var scale_by_buff_stacks_group: StringName = &""


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _AoeBurstRuntime.new(self)


class _AoeBurstRuntime extends EffectRuntime:
	static var _native_bursts := "--native-bursts" in OS.get_cmdline_user_args()
	static var _skip_resolved := "--skip-resolved-bursts" in OS.get_cmdline_user_args()
	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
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
		var origin := Vector3.ZERO
		if ctx.target_pos != Vector3.ZERO:
			origin = ctx.target_pos
		elif is_instance_valid(target) and target is Node3D and (target as Node3D).is_inside_tree():
			origin = WorldPose.position_of(target)
		elif is_instance_valid(source) and source is Node3D and (source as Node3D).is_inside_tree():
			origin = (source as Node3D).global_position
		if origin == Vector3.ZERO and not is_instance_valid(target):
			return
		var targets: Array = []
		var rad := float(_def.get(&"radius")) * float(ctx.source_snapshot.get("element_area_multiplier", 1.0))
		var src_group: Variant = source.get(&"player_group") if is_instance_valid(source) else null
		if origin != Vector3.ZERO:
			var sampling := Pressure.sample_damage_sources and Pressure.death_depth > 0
			var query_start := Pressure.death_clock() if sampling else -1
			var candidates := SkillSystem.query_enemies_or_all(origin, rad, false)
			if sampling:
				query_start = Pressure.death_mark(&"burst_query", query_start)
			var filtered: Variant
			if _native_bursts and candidates.size() >= 8:
				var loop := Engine.get_main_loop() as SceneTree
				var su := loop.root.get_node_or_null(^"SystemUtil") if loop != null else null
				var ss: Object = su.get(&"skill_system") if su != null else null
				var index: Variant = ss.get(&"spatial_index") if is_instance_valid(ss) else null
				if index is SpatialUnitIndex and index._native_query != null and index._native_query.has_method(&"burst_targets"):
					filtered = index._native_query.burst_targets(candidates, origin, rad, src_group, Enemy)
			if filtered is Array:
				targets = filtered
				if Pressure.enabled:
					Pressure.count_work(&"native_burst_candidates", candidates.size())
			else:
				for e in candidates:
					if is_instance_valid(e) and e is BaseUnit and e.is_alive() and (e as Node3D).is_inside_tree():
						if src_group != null and e.get(&"player_group") == src_group:
							continue
						if WorldPose.position_of(e).distance_to(origin) <= rad:
							targets.append(e)
			if sampling:
				Pressure.death_mark(&"burst_filter", query_start)
		if targets.is_empty() and is_instance_valid(target) and target != source:
			var tgt_is_enemy: bool = target.is_in_group(&"enemy") or (target.get_script() != null and String(target.get_script().resource_path).ends_with("/enemy.gd"))
			var is_same_ally: bool = (not tgt_is_enemy) and src_group != null and target.get(&"player_group") == src_group
			if not is_same_ally:
				targets.append(target)
		if targets.is_empty():
			return

		var base_atk := float(ctx.source_snapshot.get("base_damage", 20.0))
		var dmg_val := base_atk * float(_def.get(&"damage_multiplier")) + float(_def.get(&"flat_bonus"))
		var bs_scale_grp: StringName = _def.get(&"scale_by_buff_stacks_group")
		var max_hp_r: float = float(_def.get(&"target_max_hp_ratio"))
		var boss_hp_sc: float = float(_def.get(&"boss_hp_ratio_scale"))
		var ign_def: bool = bool(_def.get(&"ignore_defense"))
		var elem_ov := int(_def.get(&"attack_element_override"))
		var role_name: StringName = _def.get(&"hit_role")
		var sh_mult := float(_def.get(&"shell_multiplier"))
		var buff_def: BuffDefinition = _def.get(&"on_hit_buff") as BuffDefinition
		var bs := _resolve_buff_service(ctx) if (buff_def != null or bs_scale_grp != &"") else null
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
		var resolver = load("res://System/damage_system/damage_resolver.gd")
		var can_skip := _skip_resolved and buff_def == null and bs_scale_grp == &""
		var skipped := 0
		for e in targets:
			if not is_instance_valid(e):
				continue
			# An earlier hit can trigger another burst and kill later targets.
			# Only elide calls that the unmodified resolver would immediately reject.
			if (can_skip and e is Enemy and e.get_script() == Enemy
					and (not e.is_alive() or e.is_queued_for_deletion()) and not resolver.damage_trace.is_valid()):
				skipped += 1
				continue
			if _def.get(&"exclude_bosses") and e.clazz != null and e.clazz.get(&"is_boss") == true:
				continue
			var per_target_dmg := dmg_val
			if max_hp_r > 0.0 and e.get(&"max_health") != null:
				var pct_res := clampf(float(e.get(&"percent_hp_damage_resist")), 0.0, 0.95) if e.get(&"percent_hp_damage_resist") != null else 0.0
				var e_clz: Variant = e.get(&"clazz")
				var is_b: bool = e_clz != null and e_clz.get(&"is_boss") == true
				var mult_pct := (1.0 - pct_res) if pct_res > 0.0 else (boss_hp_sc if is_b else 1.0)
				per_target_dmg += maxf(0.0, float(e.get(&"max_health"))) * max_hp_r * mult_pct
			if bs != null and bs_scale_grp != &"":
				var s_cnt: int = bs.get_group_stacks(e, bs_scale_grp)
				if s_cnt > 0:
					per_target_dmg *= float(s_cnt)
			if e.has_method(&"take_damage") and per_target_dmg > 0.0:
				var valid_src: Variant = source if (is_instance_valid(source) and source is BaseUnit) else null
				var f_ctx = DamageCtxScript.new(valid_src, e, per_target_dmg, DamageCtxScript.DamageType.NORMAL, DamageCtxScript.DamageSourceType.SKILL)
				f_ctx.shell_multiplier = sh_mult
				if elem_ov >= 0:
					f_ctx.attack_element_type = elem_ov
				f_ctx.is_secondary = true
				f_ctx.ignore_defense = ign_def
				f_ctx.damage_category = int(_def.get(&"damage_category")) as DamageCtxScript.DamageCategory
				f_ctx.can_crit = bool(_def.get(&"can_crit"))
				f_ctx.can_spell_crit = bool(_def.get(&"can_spell_crit"))
				f_ctx.pierces_magic_immune = bool(_def.get(&"pierces_magic_immune"))
				f_ctx.hit_role = role_name
				ctx.apply_lineage_to_damage(f_ctx)
				resolver.apply_combat_context_defaults(f_ctx, source)
				if not bool(_def.get(&"apply_source_modifiers")) and e.has_method(&"receive_damage"):
					e.call(&"receive_damage", f_ctx, false, true)
				else:
					e.call(&"take_damage", f_ctx)
			if bs != null and buff_def != null:
				for stack in stack_count:
					bs.acquire(buff_def, source if is_instance_valid(source) else self, e, ctx.source_snapshot)
		if Pressure.sample_damage_sources:
			Pressure.count_work(&"burst_targets", targets.size())
			Pressure.count_work(&"burst_already_resolved", skipped)
