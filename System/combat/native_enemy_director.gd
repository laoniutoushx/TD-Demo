extends RefCounted

const CpuDetail = preload("res://System/combat/cpu_detail.gd")
## Campaign-owned adapter. The World owns ordinary rows. Actors, handles and
## borrowed script views share one insertion order and one damage history.
const BattleContext = preload("res://System/combat/battle_context.gd")
const Rolls = preload("res://System/combat/native_spawn_stats.gd")
const CombatRng = preload("res://System/combat/combat_rng.gd")
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
const Registry = preload("res://System/combat/content_registry.gd")

var _battle: BattleContext
var _manager: WaveManager
var _crowd: Node
var _pool: Variant
var _world: Variant
var _index: Variant
var _bridge: Variant
var _path: BakedPathData
var _stats: Variant
var _auras: Array
var _spawning := false
var _closing := false
var _finishing := {}
var fallback_counts := {}


func configure(level: Level, crowd: Node) -> bool:
	_battle = level.combat_context
	_manager = level.wave_manager
	_pool = level.proxy_pool
	_crowd = crowd
	if not is_instance_valid(_pool) or not is_instance_valid(SystemUtil.skill_system):
		return false
	_world = _battle.world
	_index = SystemUtil.skill_system.spatial_index
	if not _index.bind_world(_world, _pool):
		return false
	var statuses := _battle.resolve_buff_service()
	if statuses != null:
		statuses.bind_handle_auras(_battle, _pool)
	_stats = Rolls.new()
	_auras = Registry.get_enemy_auras()
	_bridge = load("res://System/combat/world_enemy_auras.gd").new()
	level.add_child(_bridge)
	_bridge.configure(_battle, _pool)
	_pool.set_command_handler(_command)
	return true


func _reject(why: StringName) -> bool:
	fallback_counts[why] = int(fallback_counts.get(why, 0)) + 1
	return false


func try_spawn(res: EnemyResource, index: int, path: BakedPathData, lane: float, height: float) -> bool:
	return _spawn(res, index, path, lane, height, 0.0, null)


func try_spawn_minion(template: EnemyResource, res: EnemyResource, index: int, path: BakedPathData,
		lane: float, progress: float) -> bool:
	if template == null or res == null or template not in _manager.minion_templates:
		return _reject(&"minion_template")
	# Path children start at their parent's distance, never the spawner's
	# start-marker height. No random lane draw or wave admission here.
	return _spawn(res, index, path, lane, 0.0, progress, template)


func _spawn(res: EnemyResource, index: int, path: BakedPathData, lane: float, height: float,
		progress: float, template: EnemyResource) -> bool:
	if _closing or _spawning or index < 1 or not is_instance_valid(path) or not path.is_valid_path():
		return _reject(&"route")
	if not is_instance_valid(SOS.main) or not SOS.main.level_controller.campaign_active:
		return _reject(&"mode")
	var definition := template if template != null else res
	if not _manager.can_register_handle(definition, index):
		return _reject(&"actor_hooks")
	if res.population_weight >= 2:
		return _reject(&"special_tick")
	var spec: int = _battle.combat_specs.enemy_id(definition)
	if spec == 0 or not _crowd.can_render_handle(res):
		return _reject(&"visual_or_spec")
	if _path == null and _world.set_path(path.points, path.rights, path.cum_lengths):
		_path = path
		_pool.bind_route(path)
	if _path != path:
		return _reject(&"other_path")
	if CombatRng.current == null:
		return _reject(&"rng")
	var suppress := float(_battle.global_stats.get(&"enemy_shell_suppress_pct", 0.0))
	# Admission may fail before publication (e.g. no compatible VAT slot).
	# Roll back only this unpublished spawn. The lane was drawn by the spawner.
	var uid_before := BaseUnit._uid_rng.state
	var combat_before := CombatRng.current.state
	var battle_before := _battle.rng.state
	if template != null:
		if not _stats.roll_minion(template, res, index, _manager.get_wave_threat(index), suppress):
			return _reject(_stats.rejected)
	elif not _stats.roll(res, index, _manager.get_wave_threat(index), true, suppress,
			_manager.enemy_aura_chance, _manager.enemy_aura_min_wave, _auras, _battle.rng):
		return _reject(_stats.rejected)
	_spawning = true
	var h: int = _world.spawn_resolved(spec, 1, _stats.fields, _stats.base_speed,
		_stats.evasion_chance, progress, lane, height)
	var aura: ModifierBundle = _stats.aura
	var displayed: bool = h > 0 and _crowd.register_handle(_world, h, res, 1.12 if aura != null else 1.0)
	if displayed and template != null:
		# Population observers can acquire the first facade synchronously.
		_pool.set_spawn_stats(h, _stats, res, index)
	if not displayed or not _manager.register_handle(h, index, _stats):
		if displayed:
			_crowd.retire_handle(h, false)
			if template != null:
				_pool.retire(h)
		if h > 0:
			_world.retire(h)
		BaseUnit._uid_rng.state = uid_before
		CombatRng.current.state = combat_before
		_battle.rng.state = battle_before
		_spawning = false
		return _reject(&"admission")
	if _stats.regen_affix:
		_world.set_regen_affix(h)
	_pool.set_level(h, 1 if template != null else index)
	if template == null:
		_pool.set_spawn_stats(h, _stats)
	_spawning = false
	var order: int = SystemUtil.unit_system.next_sim_order()
	if not _index.register_handle(h, order):
		push_error("Native spatial registration failed for %d" % h)
	if aura != null and not _bridge.attach(h, aura):
		push_error("Native aura registration failed for %d" % h)
	return true


func _command(operation: StringName, handle: int, payload: Variant) -> bool:
	if not _world.is_node_free(handle):
		return false
	match operation:
		&"heal":
			var target: Variant = _pool.existing_proxy(handle)
			var amount := float(payload)
			if is_instance_valid(target):
				amount = roundi(amount * target._burn_healing_multiplier())
				target.health = minf(target.health + amount, target.max_health)
			else:
				_world.heal(handle, amount)
			return true
		&"do_logical_death":
			return finish(handle, StringName(payload))
	return false


func finish(h: int, reason: StringName) -> bool:
	if _finishing.has(h) or not _world.valid(h) or _closing:
		return false
	_finishing[h] = true
	if _world.alive(h) and not _world.mark_exit(h):
		_finishing.erase(h)
		return false
	var killed := reason == &"killed"
	var started := Pressure.begin() if Pressure.profile_scale_work and Pressure.death_depth == 0 else -1
	if CpuDetail.damage: CpuDetail.push("native_death")
	Pressure.death_depth += 1
	var sample := Pressure.sample_damage_sources
	var entered := Time.get_ticks_usec() if sample else -1
	if sample:
		Pressure.death_children.append(0)
		Pressure.peak("death_depth", Pressure.death_depth)
	_index.unregister_handle(h)
	_crowd.retire_handle(h, killed, _pool.existing_proxy(h) if killed else null)
	if killed and is_instance_valid(SystemUtil.item_system):
		var definition: EnemyResource = _battle.combat_specs.enemy_resource(_world.spec_id(h))
		SystemUtil.item_system.roll_drop_at(definition, _world.position_at(h), _battle)
	_bridge.detach(h)
	var removed := _manager.finish_handle(h, reason)
	if not removed:
		push_error("Native wave removal failed for %d" % h)
	if _world.valid(h):
		_world.retire(h)
	if sample:
		Pressure.death_mark(&"native_total", entered)
		Pressure.death_children.pop_back()
		if not Pressure.death_children.is_empty():
			Pressure.death_children[-1] += Time.get_ticks_usec() - entered
	Pressure.death_depth -= 1
	if CpuDetail.damage: CpuDetail.pop()
	if started >= 0:
		Pressure.end("enemy_logical_death", started)
	_finishing.erase(h)
	return removed


func advance(members: Array, delta: float, unregister: Callable) -> void:
	# A callback may append a new spawn, remove a lower row or finish a level.
	# Resume at the previous index and re-read the live roster after each one.
	var last := members.size() - 1
	var stats := _battle.global_stats
	var erosion := float(stats.get(&"slow_armor_erode", 0.0)) * (1.0 + float(stats.get(&"slow_armor_erode_bonus", 0.0))) * delta
	while last >= 0 and not _closing:
		var step: Vector2i = _world.step_members(members, last, delta, erosion,
			stats.get(&"burn_blocks_regen", 0.0) > 0.0, stats.get(&"burn_healing_reduction", 0.0),
			stats.get(&"crisis_slow_boost", 0.0) > 0.0 and _battle.is_population_crisis(0.60))
		last = step.x
		if last < 0:
			break
		var member: Variant = members[last]
		last -= 1
		if member is int:
			if not _world.is_node_free(member):
				push_error("Inactive handle retained in simulation order")
				continue
			if step.y == 1:
				var unit: Enemy = _pool.acquire_tick(member, &"crisis")
				if unit == null:
					push_error("Crisis transition needs a live view")
					continue
				unit.process_pantheon_debuffs(delta)
				if _closing or not _world.finish_slow_step(member, delta, unit._crisis_slow_lease != null):
					continue
			if _manager.loop_enemy_path:
				_world.loop_member(member)
			else:
				finish(member, &"leaked")
		elif is_instance_valid(member):
			if not member.is_inside_tree() or not member.is_alive():
				unregister.call(member)
			elif member._sim_active:
				member.step_managed_physics(delta)


func close() -> void:
	_closing = true
	if _bridge != null:
		_bridge.clear()
	if is_instance_valid(_pool):
		_pool.set_command_handler(Callable())
	_battle = null
