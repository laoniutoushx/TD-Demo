class_name Enemy extends BaseUnit

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

const BakedPathDataScript = preload("res://System/movement/baked_path_data.gd")
const PathCorridorMoverScript = preload("res://System/movement/path_corridor_mover.gd")

@onready var base = get_tree().get_first_node_in_group("base")

@export var use_model_front: bool = true
@export var look_ahead_distance: float = 1.6
@export var default_turn_speed: float = 9.0

signal boss_summon_requested(boss: Enemy, count: int)
signal boss_jam_requested(boss: Enemy, count: int, duration: float)
signal boss_enraged(boss: Enemy)
signal splitter_spawn_requested(dead_enemy: Enemy, count: int)

const FLAG_REGEN_AFFIX := 1
const FLAG_IS_BOSS := 2
const FLAG_IS_ELITE := 4
const FLAG_WAVE_HEAL := 8
const FLAG_WAVE_JAM := 16

var is_finish: bool = false
var loop_mode: bool = false
var burn_blocks_regen: bool = false
var is_burning: bool = false
var _enemy_flags: int = 0
var _cached_bctx_ref: WeakRef = null
var _crowd_director_ref: WeakRef = null
# Dense live-prefix offsets. Managers check identity before accepting an offset.
var _pending_stun_owner := 0
var _sim_row := -1
var _visual_row := -1
var _regular_visual := false
var _shadow_row := -1
var _contact_radius := 0.85
var _sim_manager_ref: WeakRef = null
var _sim_managed: bool = false
var _sim_active: bool = true:
	set(value):
		if not value and _mover != null and _mover.range_bound:
			_mover.restore_motion()
		_sim_active = value
var _boss_alive_time: float = 0.0
var _boss_summon_timer: float = 0.0
var _boss_shield_timer: float = 0.0
var _boss_shield_expiry_timer: float = 0.0
var _boss_jam_timer: float = 0.0
var _boss_enraged_flag: bool = false
var _boss_half_hp_triggered: bool = false
var _mover: PathCorridorMoverScript = PathCorridorMoverScript.new()
var _stun_anim_handle: Dictionary = {}

var progress: float:
	get:
		return _mover.progress
	set(value):
		_mover.set_progress_distance(value)

var progress_ratio: float:
	get:
		return _mover.get_progress_ratio()
	set(value):
		_mover.set_progress_ratio(value)

var v_offset: float:
	get:
		return _mover.v_offset
	set(value):
		_mover.v_offset = value
		if is_inside_tree() and _mover.get_baked_path() != null:
			_mover.snap_to_distance(_mover.progress)

var h_offset: float:
	get:
		return _mover.lane_offset
	set(value):
		_mover.lane_offset = value
		if is_inside_tree() and _mover.get_baked_path() != null:
			_mover.snap_to_distance(_mover.progress)


func _ready() -> void:
	super._ready()
	# Prototype and summoned units can activate before joining a BattleContext.
	if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.buff_system):
		var buffs: BuffService = SystemUtil.buff_system.buff_service
		if buffs != null and buffs.use_timed_store:
			buffs.control_service.register_unit_target(self, update_control_block_mask, _on_control_state_changed, _apply_movement_control)
			# BuffService connects death hooks when the first buff arrives, preserving signal order.
	_mover.bind_body((self as Variant) as Node3D)
	_mover.use_model_front = use_model_front
	_mover.look_ahead_distance = look_ahead_distance
	_mover.turn_speed = turn_speed if turn_speed > 0.0 else default_turn_speed
	_apply_initial_affixes()
	_cache_enemy_flags()
	if clazz is EnemyResource and (clazz as EnemyResource).is_boss:
		var er := clazz as EnemyResource
		_boss_summon_timer = er.summon_interval
		_boss_shield_timer = er.shield_interval
		_boss_jam_timer = er.jam_interval

	if _mover.native_holds:
		_mover.animation_sink = _on_locomotion_updated
	elif not _mover.locomotion_updated.is_connected(_on_locomotion_updated):
		_mover.locomotion_updated.connect(_on_locomotion_updated)
	if not _mover.path_progress_reached_end.is_connected(_on_path_reached_end):
		_mover.path_progress_reached_end.connect(_on_path_reached_end)

	if _mover.get_baked_path() == null and get_parent() is Path3D:
		_mover.set_baked_path(BakedPathDataScript.for_path3d(get_parent() as Path3D), _mover.lane_offset, true)
	elif _mover.get_baked_path() != null:
		_mover.snap_to_distance(_mover.progress)

	change_state(EnemyState.WALKING)
	_health_bar_create()
	var attacked_scope := get_node_or_null("AttackedScope") as Area3D
	if attacked_scope == null:
		attacked_scope = _find_unit_node(&"AttackedScope") as Area3D
	if is_instance_valid(attacked_scope):
		attacked_scope.monitoring = false
		attacked_scope.monitorable = false
		for ch in attacked_scope.get_children():
			if ch is CollisionShape3D:
				(ch as CollisionShape3D).disabled = true
	var director := get_tree().get_first_node_in_group("crowd_visual_director")
	if is_instance_valid(director) and director.has_method(&"register_enemy"):
		_crowd_director_ref = weakref(director)
		director.register_enemy(self)
	var sim_mgr := get_tree().get_first_node_in_group("enemy_simulation_manager")
	if is_instance_valid(sim_mgr) and sim_mgr.has_method(&"register_enemy"):
		_sim_manager_ref = weakref(sim_mgr)
		_sim_managed = true
		_sim_active = true
		super.set_physics_process(false)
		sim_mgr.register_enemy(self)


func _cache_enemy_flags() -> void:
	_enemy_flags = 0
	if clazz == null:
		return
	var affixes: Variant = clazz.get(&"affixes")
	if affixes is Array and (&"regen" in affixes):
		_enemy_flags |= FLAG_REGEN_AFFIX
	var er := clazz as EnemyResource
	if er != null:
		if er.is_boss:
			_enemy_flags |= FLAG_IS_BOSS
		if er.population_weight >= 2:
			_enemy_flags |= FLAG_IS_ELITE
		if &"trial_healing" in er.tags:
			_enemy_flags |= FLAG_WAVE_HEAL
		if &"trial_jam" in er.tags:
			_enemy_flags |= FLAG_WAVE_JAM


func _tick_enemy_effects(delta: float) -> void:
	if not is_alive():
		return
	_tick_regen(delta)
	if _enemy_flags & FLAG_REGEN_AFFIX:
		process_affix_regen(delta)
	process_pantheon_debuffs(delta)
	if _enemy_flags & FLAG_IS_BOSS:
		process_boss_mechanics(delta)
	if (_enemy_flags & (FLAG_WAVE_HEAL | FLAG_WAVE_JAM)) != 0 or has_meta(&"wave_jammer"):
		_process_wave_ability(delta)


func _process(delta: float) -> void:
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := metrics.process_begin()
	_process_profiled(delta)
	metrics.process_end("enemy_process", started)


func _process_profiled(delta: float) -> void:
	_tick_enemy_effects(delta)


var _crisis_slow_lease: CombatTypes.Lease = null
var _applied_crisis_slow_pct: float = 0.0


func _get_combat_context() -> Object:
	if _cached_bctx_ref != null:
		var cached: Variant = _cached_bctx_ref.get_ref()
		if cached != null:
			return cached as Object
		_cached_bctx_ref = null
	if has_meta(&"_combat_context_ref"):
		var wr: Variant = get_meta(&"_combat_context_ref")
		if wr is WeakRef:
			var ctx: Variant = (wr as WeakRef).get_ref()
			if ctx != null:
				_cached_bctx_ref = wr as WeakRef
				return ctx as Object
	return null


func _unregister_from_crowd_director() -> void:
	_crowd_control_pose_pending = false
	if _crowd_director_ref != null:
		var director: Variant = _crowd_director_ref.get_ref()
		_crowd_director_ref = null
		if is_instance_valid(director) and director.has_method(&"unregister_enemy"):
			director.unregister_enemy(self)


func _unregister_from_sim_manager() -> void:
	sync_actor_pose()
	_sim_active = false
	if _sim_manager_ref != null:
		var mgr: Variant = _sim_manager_ref.get_ref()
		_sim_manager_ref = null
		if is_instance_valid(mgr) and mgr.has_method(&"unregister_enemy"):
			mgr.unregister_enemy(self)


@warning_ignore("native_method_override")
func set_physics_process(enable: bool) -> void:
	if _sim_managed:
		_sim_active = enable
		super.set_physics_process(false)
	else:
		super.set_physics_process(enable)


@warning_ignore("native_method_override")
func is_physics_processing() -> bool:
	if _sim_managed:
		return _sim_active
	return super.is_physics_processing()


func _release_crisis_slow_lease() -> void:
	if _crisis_slow_lease != null and _crisis_slow_lease.is_valid():
		var bctx := _get_combat_context()
		var attr_svc: AttributeService = bctx.call(&"_get_attribute_service") as AttributeService if (bctx != null and bctx.has_method(&"_get_attribute_service")) else null
		if attr_svc == null and is_instance_valid(SystemUtil.buff_system):
			attr_svc = SystemUtil.buff_system.attribute_service
		if attr_svc != null:
			attr_svc.release(_crisis_slow_lease)
	_crisis_slow_lease = null
	_applied_crisis_slow_pct = 0.0


func on_removed_from_battle_context() -> void:
	_mover.restore_motion()
	_cached_bctx_ref = null
	_release_crisis_slow_lease()


func do_after_logic_dead() -> void:
	_unregister_from_crowd_director()
	_unregister_from_sim_manager()
	super.do_after_logic_dead()


func _exit_tree() -> void:
	_unregister_from_crowd_director()
	_unregister_from_sim_manager()
	_cached_bctx_ref = null
	_release_crisis_slow_lease()
	super._exit_tree()


func process_pantheon_debuffs(delta: float) -> void:
	if not is_alive():
		_release_crisis_slow_lease()
		return
	var bctx := _get_combat_context()
	if bctx == null:
		_release_crisis_slow_lease()
		return
	var gstats: Dictionary = bctx.global_stats
	var erode_base := float(gstats.get(&"slow_armor_erode", 0.0))
	var crisis_cfg := float(gstats.get(&"crisis_slow_boost", 0.0))
	if erode_base <= 0.0 and crisis_cfg <= 0.0 and _crisis_slow_lease == null:
		return
	var is_slowed := false
	var bs: BuffService = bctx.resolve_buff_service() if bctx.has_method(&"resolve_buff_service") else null
	if bs != null:
		is_slowed = bs.has_active_group(self, &"move_slow")
	if not is_slowed:
		var threshold := base_move_speed * 0.99 * (1.0 - _applied_crisis_slow_pct)
		is_slowed = move_speed < threshold
	var erode := erode_base * (1.0 + float(gstats.get(&"slow_armor_erode_bonus", 0.0)))
	var crisis_boost := 0.0
	if is_slowed and crisis_cfg > 0.0 and bctx.is_population_crisis(0.60):
		crisis_boost = crisis_cfg
	if is_slowed and erode > 0.0 and armor_amount > 0.0:
		armor_amount = maxf(0.0, armor_amount - erode * delta)
	var attr_svc: AttributeService = bctx._get_attribute_service() if bctx.has_method(&"_get_attribute_service") else null
	if crisis_boost > 0.0 and attr_svc != null:
		if _crisis_slow_lease == null or not _crisis_slow_lease.is_valid():
			_applied_crisis_slow_pct = clampf(crisis_boost, 0.0, 0.60)
			_crisis_slow_lease = attr_svc.acquire_modifier(self, &"move_speed", CombatTypes.ModOp.MULTIPLY, 1.0 - _applied_crisis_slow_pct, &"crisis_slow_boost")
	elif _crisis_slow_lease != null and _crisis_slow_lease.is_valid():
		_release_crisis_slow_lease()


func _apply_initial_affixes() -> void:
	if clazz == null:
		return
	var affixes: Variant = clazz.get(&"affixes")
	if not (affixes is Array):
		return
	if &"swift" in affixes:
		move_speed *= 1.35
		base_move_speed *= 1.35
		evasion_chance = maxf(evasion_chance, 0.15)
	if &"haste" in affixes:
		move_speed *= 1.25
		base_move_speed *= 1.25
	if &"armored" in affixes:
		armor_amount += 20.0


func _has_active_burn() -> bool:
	if is_burning:
		return true
	if has_meta(&"burning") and bool(get_meta(&"burning")):
		return true
	for k in buff_map.keys():
		if "burn" in str(k).to_lower():
			return true
	if is_instance_valid(SystemUtil.buff_system) and SystemUtil.buff_system.buff_service != null:
		var bs: BuffService = SystemUtil.buff_system.buff_service
		return bs.has_active_burn(self)
	return false


func _can_regen_health() -> bool:
	if has_meta(&"regen_dispelled") and bool(get_meta(&"regen_dispelled")):
		return false
	var blocks := burn_blocks_regen
	if not blocks:
		var bctx := _get_combat_context()
		if bctx != null:
			var gstats: Dictionary = bctx.get(&"global_stats")
			blocks = float(gstats.get(&"burn_blocks_regen", 0.0)) > 0.0
	if blocks and _has_active_burn():
		return false
	return true


func process_affix_regen(delta: float) -> void:
	if not is_alive() or clazz == null:
		return
	if has_meta(&"regen_dispelled") and bool(get_meta(&"regen_dispelled")):
		return
	var affixes: Variant = clazz.get(&"affixes")
	if affixes is Array and (&"regen" in affixes):
		var blocks := burn_blocks_regen
		if not blocks:
			var bctx := _get_combat_context()
			if bctx != null:
				var gstats: Dictionary = bctx.get(&"global_stats")
				blocks = float(gstats.get(&"burn_blocks_regen", 0.0)) > 0.0
		if blocks and _has_active_burn():
			return
		health = minf(max_health, health + max_health * 0.025 * delta * _burn_healing_multiplier())


func process_boss_mechanics(delta: float) -> void:
	if not is_alive() or not (clazz is EnemyResource):
		return
	var er := clazz as EnemyResource
	if not er.is_boss:
		return
	_boss_alive_time += delta
	if not _boss_half_hp_triggered and max_health > 0.0 and health <= max_health * 0.50:
		_boss_half_hp_triggered = true
		if er.half_hp_shield_ratio > 0.0:
			shield_remaining = maxf(shield_remaining, max_health * er.half_hp_shield_ratio)
		if er.half_hp_buff != null:
			var bctx := _get_combat_context()
			var bs: BuffService = bctx.call(&"resolve_buff_service") as BuffService if (bctx != null and bctx.has_method(&"resolve_buff_service")) else (SystemUtil.buff_system.buff_service if is_instance_valid(SystemUtil.buff_system) else null)
			if bs != null:
				bs.acquire(er.half_hp_buff, self, self)
	if not _boss_enraged_flag and er.enrage_seconds > 0.0 and _boss_alive_time >= er.enrage_seconds:
		_boss_enraged_flag = true
		boss_enraged.emit(self)
	if er.summon_interval > 0.0:
		_boss_summon_timer -= delta
		if _boss_summon_timer <= 0.0:
			_boss_summon_timer = er.summon_interval * (0.35 if _boss_enraged_flag else 1.0)
			boss_summon_requested.emit(self, er.summon_count)
	if er.shield_interval > 0.0:
		if _boss_shield_expiry_timer > 0.0:
			_boss_shield_expiry_timer -= delta
			if _boss_shield_expiry_timer <= 0.0:
				shield_remaining = 0.0
		_boss_shield_timer -= delta
		if _boss_shield_timer <= 0.0:
			_boss_shield_timer = er.shield_interval
			shield_remaining = maxf(shield_remaining, max_health * er.shield_hp_pct)
			_boss_shield_expiry_timer = 6.0
	if er.jam_interval > 0.0:
		_boss_jam_timer -= delta
		if _boss_jam_timer <= 0.0:
			_boss_jam_timer = er.jam_interval
			boss_jam_requested.emit(self, er.jam_count, er.jam_duration)


func set_baked_path(baked_path: BakedPathDataScript, p_lane_offset: float = 0.0) -> void:
	_mover.set_baked_path(baked_path, p_lane_offset, is_inside_tree())


func lane_offset() -> float:
	return _mover.lane_offset


func remaining_path_distance() -> float:
	var path := _mover.get_baked_path()
	if path == null:
		return INF
	return maxf(0.0, path.total_length * _mover.finish_ratio - _mover.progress)


func get_world_position() -> Vector3:
	if _mover.pose_authority:
		return _mover.pose_store.get_world_position(_mover.pose_slot)
	return (self as Variant).global_position


func get_world_transform() -> Transform3D:
	if _mover.pose_authority:
		return _mover.pose_store.get_world_transform(_mover.pose_slot)
	return (self as Variant).global_transform


func track_attached_visual(visual: Node) -> void:
	if _crowd_director_ref == null or visual.get_parent() != null:
		return
	var director := _crowd_director_ref.get_ref() as CrowdVisualDirector
	if director != null:
		director.track_visual(self, visual)


func sync_actor_pose() -> void:
	if _mover.pose_authority and is_inside_tree():
		_mover.pose_store.sync_actor_pose((self as Variant) as Node3D, _mover.pose_slot)


func teleport(pose: Transform3D) -> void:
	_mover.restore_motion()
	var actor := (self as Variant) as Node3D
	if _mover.pose_store != null:
		_mover.pose_store.teleport(actor, _mover.pose_slot, pose, _mover.progress)
	else:
		actor.global_transform = pose
	_mover._cached_yaw = pose.basis.get_euler().y
	_mover._cached_scale = pose.basis.get_scale()
	_mover._prev_world_pos = pose.origin
	_mover.reset_motion_sample()
	_mover._sync_spatial_cell_if_changed(pose.origin)


func get_move_direction() -> Vector3:
	return _mover.get_move_direction()


func _health_bar_create() -> void:
	await self.ready
	var bars = get_tree().get_first_node_in_group("screen_health_bars")
	if is_instance_valid(bars):
		bars.register_unit(self)


func _on_locomotion_updated(actual_speed: float, desired_speed: float, is_moving: bool, can_move: bool) -> void:
	if not (_mover.pose_authority and _ap == null):
		get_animation_controller().set_locomotion_intent(actual_speed, desired_speed, is_moving, can_move, &"", not _crowd_control_pose_pending)


func _on_path_reached_end(_ratio: float) -> void:
	if is_finish or not is_alive():
		return
	if has_meta(&"loop_path") and bool(get_meta(&"loop_path")):
		progress = 0.0
		return
	is_finish = true
	var tree_damage := (clazz as EnemyResource).tree_damage if clazz is EnemyResource else 1
	if has_meta(&"resource_enemy"):
		tree_damage = 0
		money_reward = 0
		wood_reward = 0
	var context := _get_combat_context()
	if tree_damage > 0 and context != null and context.has_method(&"adjust_leak_damage"):
		tree_damage = int(context.call(&"adjust_leak_damage", tree_damage))
	if is_instance_valid(base) and tree_damage > 0:
		base.take_damage(tree_damage)
	do_logical_death("leaked")
	if context != null:
		context.emit_combat_event(&"on_enemy_leaked", CombatEventPayload.create(&"on_enemy_leaked", "", self, null, 0, {"tree_damage": tree_damage}))
	set_physics_process(false)


func take_damage(damage_ctx: DamageCtx) -> bool:
	return super.take_damage(damage_ctx)


func _apply_movement_control(allowed: bool) -> void:
	if not ControlService.direct_movement or get_script() != Enemy:
		update_control_block_mask(&"CanMove", allowed)
		_on_control_state_changed(&"CanMove", allowed)
		return
	if allowed:
		_control_block_mask &= ~CTRL_NO_MOVE
	else:
		_control_block_mask |= CTRL_NO_MOVE
	if not _is_logic_alive:
		change_state(EnemyState.DEAD)
	elif allowed and current_state == EnemyState.STUN:
		change_state(EnemyState.WALKING)
	elif not allowed and current_state != EnemyState.STUN:
		change_state(EnemyState.STUN)


func _on_control_state_changed(capability: StringName, _allowed: bool) -> void:
	if capability != &"CanMove":
		return
	if not is_alive():
		change_state(EnemyState.DEAD)
		return
	if (_control_block_mask & CTRL_NO_MOVE) != 0:
		if current_state != EnemyState.STUN:
			change_state(EnemyState.STUN)
	elif current_state == EnemyState.STUN:
		change_state(EnemyState.WALKING)


enum EnemyState {
	IDLE, WALKING, STUN, DEAD
}
var pre_state: EnemyState
var current_state: EnemyState


func _physics_process(delta: float) -> void:
	step_managed_physics(delta)


func step_managed_physics(delta: float) -> void:
	if not is_alive():
		return
	var pressure := preload("res://System/combat/combat_pressure_metrics.gd")
	var effects_started := pressure.begin()
	_tick_enemy_effects(delta)
	pressure.end("enemy_effects_tick", effects_started)
	step_managed_motion(delta)


func step_managed_motion(delta: float) -> void:
	var pressure := preload("res://System/combat/combat_pressure_metrics.gd")
	var mover_started := pressure.begin()
	match current_state:
		EnemyState.IDLE:
			_mover.reset_for_idle(move_speed, true)
		EnemyState.STUN:
			_mover.reset_for_idle(0.0, false)
		EnemyState.WALKING:
			_mover.step(delta, maxf(move_speed, base_move_speed * 0.35), true, true)
		EnemyState.DEAD:
			_release_crisis_slow_lease()
			_mover.reset_for_idle(0.0, false)
	pressure.end("enemy_mover_step", mover_started)


var _crowd_control_pose_pending := false
var crowd_defers_control_pose := false
var restore_crowd_visual: Callable
var crowd_control_transition: Callable
var sync_crowd_flash: Callable


func show_selected_circle() -> void:
	if restore_crowd_visual.is_valid():
		restore_crowd_visual.call(self)
	super.show_selected_circle()


func set_hit_flash(active: bool, flash_mat: Material) -> void:
	super.set_hit_flash(active, flash_mat)
	if sync_crowd_flash.is_valid():
		sync_crowd_flash.call(self)


func do_logical_death(reason := "killed") -> void:
	if not _is_logic_alive:
		return
	const Metrics = preload("res://System/combat/combat_pressure_metrics.gd")
	var started := Metrics.begin() if Metrics.profile_scale_work and Metrics.death_depth == 0 else -1
	var sample := Metrics.sample_damage_sources
	var entered := Time.get_ticks_usec() if sample else -1
	if CpuDetail.damage: CpuDetail.push("node_death")
	Metrics.death_depth += 1
	if sample:
		Metrics.death_children.append(0)
		Metrics.peak("death_depth", Metrics.death_depth)
	if restore_crowd_visual.is_valid():
		var batch := restore_crowd_visual.get_object()
		if (reason != "killed" or not is_alive() or not is_instance_valid(batch)
				or not batch.has_method(&"_begin_death") or not batch._begin_death(self)):
			restore_crowd_visual.call(self)
	if sample:
		Metrics.death_mark(&"restore", entered)
	super.do_logical_death(reason)
	if _pool_death and is_instance_valid(SystemUtil.buff_system):
		var service: BuffService = SystemUtil.buff_system.buff_service
		if service != null:
			service.control_service.retire_idle_target(get_instance_id())
	if sample:
		Metrics.death_mark(&"actor_total", entered)
		Metrics.death_children.pop_back()
		if not Metrics.death_children.is_empty():
			Metrics.death_children[-1] += Time.get_ticks_usec() - entered
	Metrics.death_depth -= 1
	if CpuDetail.damage: CpuDetail.pop()
	if started >= 0:
		Metrics.end("enemy_logical_death", started)


func set_crowd_control_pose_mode(enabled: bool) -> void:
	if not enabled:
		flush_crowd_control_pose()
	get_animation_controller().set_stun_lod(enabled)


func flush_crowd_control_pose() -> void:
	if not _crowd_control_pose_pending:
		return
	_crowd_control_pose_pending = false
	if not is_alive() or not is_inside_tree():
		return
	var ctrl := get_animation_controller()
	if current_state == EnemyState.STUN and _stun_anim_handle.is_empty():
		_stun_anim_handle = ctrl.acquire_action(&"stunned", {"auto_release_on_finish": false})
	elif current_state == EnemyState.WALKING:
		ctrl.refresh_locomotion()
		if not _stun_anim_handle.is_empty():
			ctrl.release_action(_stun_anim_handle, &"stun_ended")
			_stun_anim_handle = {}


func change_state(new_state: EnemyState) -> void:
	if crowd_control_transition.is_valid() and is_alive() and (
			new_state == EnemyState.STUN or (new_state == EnemyState.WALKING and current_state == EnemyState.STUN)):
		if crowd_control_transition.call(self, new_state == EnemyState.STUN):
			pre_state = current_state
			current_state = new_state
			_crowd_control_pose_pending = false
			if _mover.set_crowd_hold(self, new_state == EnemyState.STUN):
				return
			if new_state == EnemyState.STUN:
				_mover.reset_for_idle(0.0, false)
			else:
				_mover.reset_motion_sample(false)
			return
	if new_state != EnemyState.WALKING and restore_crowd_visual.is_valid():
		restore_crowd_visual.call(self)
	if not is_alive() and new_state != EnemyState.DEAD:
		return
	pre_state = current_state
	current_state = new_state

	var ctrl := get_animation_controller()
	var defer_pose := ((new_state == EnemyState.STUN or (new_state == EnemyState.WALKING and pre_state == EnemyState.STUN))
		and crowd_defers_control_pose and ctrl.can_defer_stun_pose())
	_crowd_control_pose_pending = defer_pose
	ctrl.set_stun_lod(defer_pose)
	if new_state != EnemyState.STUN and new_state != EnemyState.WALKING and not _stun_anim_handle.is_empty():
		ctrl.release_action(_stun_anim_handle, &"stun_ended")
		_stun_anim_handle = {}

	match current_state:
		EnemyState.IDLE:
			_mover.reset_for_idle(move_speed, true)

		EnemyState.STUN:
			if not defer_pose and _stun_anim_handle.is_empty():
				_stun_anim_handle = ctrl.acquire_action(&"stunned", {"auto_release_on_finish": false})
			_mover.reset_for_idle(0.0, false)

		EnemyState.WALKING:
			_mover.reset_motion_sample(not defer_pose)
			ctrl.set_locomotion_intent(move_speed, move_speed, true, true, &"", not defer_pose)
			if not defer_pose and not _stun_anim_handle.is_empty():
				ctrl.release_action(_stun_anim_handle, &"stun_ended")
				_stun_anim_handle = {}

		EnemyState.DEAD:
			_release_crisis_slow_lease()
			_mover.reset_for_idle(0.0, false)
			set_physics_process(false)
			if not is_finish and clazz != null:
				var affixes: Variant = clazz.get(&"affixes")
				if affixes is Array and (&"splitter" in affixes) and not (has_meta(&"is_split_child") and bool(get_meta(&"is_split_child"))):
					splitter_spawn_requested.emit(self, 2)

var _wave_ability_timer := 1.0
var _wave_ability_pending := false
var _tranquility_ticks := 0

func _process_wave_ability(delta: float) -> void:
	var definition := clazz as EnemyResource
	if definition == null:
		return
	var healing := &"trial_healing" in definition.tags
	var jamming := &"trial_jam" in definition.tags or has_meta(&"wave_jammer")
	if not healing and not jamming:
		return
	var context := _get_combat_context()
	if context == null:
		return
	var buffs: BuffService = context.resolve_buff_service()
	if buffs == null:
		return
	if not buffs.control_service.is_allowed(self, &"CanCast"):
		if _wave_ability_pending or _tranquility_ticks > 0:
			_wave_ability_pending = false
			_tranquility_ticks = 0
			_wave_ability_timer = 20.0 if healing else 14.0
		return
	if healing and health > max_health * 0.5 and _tranquility_ticks == 0:
		return
	_wave_ability_timer -= delta
	if _wave_ability_timer > 0.0:
		return
	if healing:
		if _tranquility_ticks == 0:
			_tranquility_ticks = 3
			_wave_ability_timer = 1.0
			SOS.main.message_bar.set_message("%s正在引导宁静" % title)
			return
		for enemy in get_tree().get_nodes_in_group(&"enemy"):
			if enemy is Enemy and enemy.is_alive() and enemy.get_world_position().distance_squared_to(get_world_position()) <= 64.0:
				enemy.health += enemy.max_health * 0.03
		_tranquility_ticks -= 1
		_wave_ability_timer = 1.0 if _tranquility_ticks > 0 else 17.0
	else:
		if not _wave_ability_pending:
			_wave_ability_pending = true
			_wave_ability_timer = 0.6
			SOS.main.message_bar.set_message("%s正在准备破阵" % title)
			return
		_wave_ability_pending = false
		_wave_ability_timer = 13.4
		var closest: Turret
		var distance := INF
		for ally in context.get_active_allies():
			if ally is Turret and ally.is_alive():
				var candidate: float = ally.global_position.distance_squared_to(self.get("global_position"))
				if candidate < distance:
					closest = ally
					distance = candidate
		if closest != null:
			var stun := BuffDefinition.new()
			stun.buff_id = &"wave_tower_stun"
			stun.group_id = stun.buff_id
			stun.duration = 1.0
			stun.controls.assign([&"CanAttack", &"CanCast"])
			buffs.acquire(stun, self, closest)


func _burn_healing_multiplier() -> float:
	if not _has_active_burn():
		return 1.0
	var context := _get_combat_context()
	if context == null:
		return 1.0
	return 1.0 - clampf(float(context.global_stats.get(&"burn_healing_reduction", 0.0)), 0.0, 0.95)


func heal(amount: int) -> void:
	super.heal(roundi(amount * _burn_healing_multiplier()))
