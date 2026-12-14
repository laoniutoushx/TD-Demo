extends Node

# @trait
class_name WaveManager

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

enum WaveState {
	WAITING,
	START,
	END
}

const PopulationCapServiceScript = preload("res://System/combat/population_cap_service.gd")
const ContentRegistryScript = preload("res://System/combat/content_registry.gd")

@export var use_population_cap_mode := false
@export var loop_enemy_path := false
@export var boss_loop_path := false
@export var max_population: int = 50
@export var grace_seconds: float = 5.0
@export_range(0.0, 1.0, 0.01) var enemy_aura_chance: float = 0.0
@export var enemy_aura_min_wave: int = 2

var cur_wave_index: int = 1
var current_state: WaveState
var wave_delay: float = 5.0	# 5s per wave interval
var is_game_over: bool = false
var population_service = PopulationCapServiceScript.new()

var level_controller: LevelController
var wave_resources: Array[WaveResource]

var cur_wave_spawner
# Session-only spawn pacing. Empty in normal campaigns.
var spawn_admission: Callable
var all_spawning_finished := false
var live_enemies: Dictionary = {}
# Handle -> (wood, money, score, base damage). The spawner reuses its stats
# record immediately, so only retain these immutable scalar values.
var _handle_rewards := {}
# Model and animation definitions have stable spec IDs. Per-burst values
# are always computed from the parent's live stats at the original callback.
var minion_templates: Array[EnemyResource] = []
var _split_templates := {}
var _summon_templates := {}
var _coalesce_clear := CombatRuntime.has(&"unit-pool")
var _clear_pending := false
var wave_live_counts: Dictionary = {}
signal wave_cleared(index: int)
var generated_waves: Dictionary = {}
var cleared_waves: Dictionary = {}
var generation := 0
var manual_waves := false
var ready_for_wave := false
var auto_start_waves := false
var opening_wave_delay: float = 6.0
var wave_auto_interval: float = 0.0
var auto_wave_countdown: float = -1.0
var _final_boss_spawned := false
var final_boss_killed := false
signal preparation_started(next_wave: int)
signal auto_wave_countdown_updated(next_wave: int, remaining_seconds: float)

func cancel_spawning() -> void:
	is_game_over = true
	generation += 1
	for child in get_children():
		if child is EnemySpawner: child._on_game_over()
	if cur_wave_spawner != null and not cur_wave_spawner.finished:
		cur_wave_spawner.finished = true
		cur_wave_spawner.spawning_finished.emit()

const WAVE_THREATS := ["冲锋", "重甲", "破阵", "再生", "护卫", "魔抗"]

func get_wave_threat(index: int) -> String:
	return WAVE_THREATS[(maxi(index, 1) - 1) % WAVE_THREATS.size()]


var _resource_batches: Dictionary = {}
var _resource_recharge: Dictionary = {}
var _trial_cleared: Dictionary = {}
var _trial_failed: Dictionary = {}

func trial_status(healing: bool) -> String:
	var index := -4 if healing else -3
	if not cleared_waves.has(10 if healing else 5):
		return "第 %d 波解锁" % (10 if healing else 5)
	if _trial_cleared.has(index):
		return "已完成"
	return _batch_status(index)

func start_trial(healing: bool) -> bool:
	if is_game_over or trial_status(healing) != "可挑战":
		return false
	var index := -4 if healing else -3
	var template := wave_resources[0].enemy_spawner_resource[0].enemy_resource
	if template == null:
		return false
	var enemy := template.duplicate() as EnemyResource
	enemy.title = "宁静守卫" if healing else "破阵精英"
	enemy.tags.append(&"trial_healing" if healing else &"trial_jam")
	enemy.max_health *= 5.0 if healing else 3.0
	enemy.population_weight = 2
	enemy.money_reward = 0
	enemy.wood_reward = 0
	var spawn := EnemySpawnerResource.new()
	spawn.enemy_resource = enemy
	spawn.enemy_amount = 3 if healing else 5
	spawn.spawn_interval = 0.5
	_trial_failed.erase(index)
	_start_side_batch(index, spawn, 90.0)
	return true

func _finish_trial(index: int) -> void:
	if index > -3 or _resource_batches.has(index) or int(wave_live_counts.get(index, 0)) > 0 or is_game_over:
		return
	if _trial_failed.has(index) or _trial_cleared.has(index):
		return
	_trial_cleared[index] = true
	var player := SOS.main.player_controller
	player.set_money(self, player.money + (120 if index == -4 else 80))
	if index == -4 and is_instance_valid(SystemUtil.item_system):
		SystemUtil.item_system.backpack_items.append(load("res://Content/items/healing_potion.tres").duplicate())


func resource_batch_status(wood: bool) -> String:
	return _batch_status(-2 if wood else -1)

func _batch_status(index: int) -> String:
	if _resource_batches.has(index) or int(wave_live_counts.get(index, 0)) > 0:
		return "怪物在场"
	var remaining := float(_resource_recharge.get(index, 0.0))
	return "%d 秒" % ceili(remaining) if remaining > 0.0 else "可挑战"


func start_resource_batch(wood: bool) -> bool:
	if is_game_over or not is_inside_tree() or wave_resources.is_empty() or wave_resources[0].enemy_spawner_resource.is_empty() or resource_batch_status(wood) != "可挑战":
		return false
	var index := -2 if wood else -1
	var template := wave_resources[0].enemy_spawner_resource[0].enemy_resource
	if template == null:
		return false
	var enemy := template.duplicate() as EnemyResource
	enemy.title = "运木怪" if wood else "运金怪"
	enemy.money_reward = 0 if wood else 6
	enemy.wood_reward = 1 if wood else 0
	enemy.max_health *= 1.0 + 0.18 * float(maxi(0, cur_wave_index - 1))
	var spawn := EnemySpawnerResource.new()
	spawn.enemy_resource = enemy
	spawn.enemy_amount = 4 if wood else 8
	spawn.spawn_interval = 0.15
	_start_side_batch(index, spawn, 75.0 if wood else 45.0)
	return true

func _start_side_batch(index: int, spawn: EnemySpawnerResource, cooldown: float) -> void:
	var batch := WaveSpawner.new()
	batch.wave_index = index
	batch.enemy_spawner_reses.assign([spawn])
	_resource_batches[index] = batch
	_resource_recharge[index] = cooldown
	batch.spawning_finished.connect(func():
		_resource_batches.erase(index)
		_finish_trial(index)
	, CONNECT_ONE_SHOT)
	var spawner := EnemySpawner.new(spawn, %Path3D, %StartMark, batch)
	add_child(spawner)
	spawner.start()


func _external_death_listener() -> bool:
	for connection in SignalBus.unit_logic_death.get_connections():
		var callback: Callable = connection.callable
		var listener := callback.get_object()
		if callback.get_method() != &"_on_unit_logic_death" or not (listener is PlayerController or listener is ActionBar):
			return true
		if connection.flags != 0 or callback.get_bound_arguments_count() != 0:
			return true
	return false


func _needs_reward_source(channel: Signal, method: StringName) -> bool:
	# Standard affordability and balance labels only consume the value.
	# A custom observer may inspect the dead enemy. Supply a real facade.
	for connection in channel.get_connections():
		var callback: Callable = connection.callable
		var listener := callback.get_object()
		if listener is BaseSlot and callback.get_method() == &"_on_resource_changed":
			continue
		if callback.get_method() == method and (listener is Skill or (is_instance_valid(listener)
				and listener.get_script() != null and listener.get_script().resource_path == "res://UI/UI.gd")):
			continue
		return true
	return false


## Preflight before rolling any per-spawn RNG. Keep custom scripts,
## summons, trials and external death hooks on the resident Actor path.
func can_register_handle(resource: EnemyResource, index: int) -> bool:
	if is_game_over or index < 0 or resource == null or resource.is_boss:
		return false
	if resource.get_script() != EnemyResource:
		return false
	if resource.clz_name in ["boss_summon_add", "splitter_child"] and resource not in minion_templates:
		return false
	var level := get_parent() as Level
	return level != null and level.combat_context != null and level.combat_context.world != null \
		and is_instance_valid(level.proxy_pool) and not _external_death_listener()


func register_handle(handle: int, index: int, stats: Variant) -> bool:
	var level := get_parent() as Level
	if level == null or level.combat_context == null or not is_instance_valid(stats):
		return false
	var battle := level.combat_context
	if battle.world == null or battle.combat_specs == null:
		return false
	var definition: EnemyResource = battle.combat_specs.enemy_resource(battle.world.spec_id(handle))
	if not can_register_handle(definition, index):
		return false
	var driver := level.get_node_or_null("EnemySimulationManager") as EnemySimulationManager
	var key := PopulationCapServiceScript.handle_key(handle)
	if live_enemies.has(key) or driver == null or not driver.register_handle(handle, stats.unit_uid):
		return false
	_handle_rewards[handle] = Vector4i(stats.wood_reward, stats.money_reward, stats.score_reward, int(stats.fields[18]))
	live_enemies[key] = index
	wave_live_counts[index] = wave_live_counts.get(index, 0) + 1
	if not population_service.register_handle(handle, int(stats.fields[15])):
		wave_live_counts[index] -= 1
		live_enemies.erase(key)
		_handle_rewards.erase(handle)
		driver.unregister_handle(handle)
		return false
	return true


func _set_terminal_rewards(unit: BaseUnit, wave: int, reward: Vector4i) -> void:
	if not unit.has_meta(&"origin_wave"):
		unit.wave_index = wave
	unit.set_meta(&"origin_wave", wave)
	unit.wood_reward = reward.x
	unit.money_reward = reward.y
	unit.score_reward = reward.z


## Run at the original logical death point, before World retires the row.
## The director owns damage events, kill credit and native retirement.
func finish_handle(handle: int, reason: StringName, source: BaseUnit = null) -> bool:
	var level := get_parent() as Level
	if level == null or not _handle_rewards.has(handle) or not is_instance_valid(level.proxy_pool):
		return false
	var battle := level.combat_context
	var driver := level.get_node_or_null("EnemySimulationManager") as EnemySimulationManager
	if driver == null or battle == null or battle.world == null or not battle.world.valid(handle):
		return false
	var key := PopulationCapServiceScript.handle_key(handle)
	var uid := driver.handle_uid(handle)
	if not live_enemies.has(key) or uid.is_empty():
		return false
	var wave: int = live_enemies[key]
	var reward: Vector4i = _handle_rewards[handle]
	# Claim this generation before any callback, including leak damage,
	# which can synchronously finish the battle and re-enter cleanup.
	_handle_rewards.erase(handle)
	var unit: BaseUnit = level.proxy_pool.terminal_proxy(handle)
	if unit == null and is_instance_valid(source) and source.unit_uid == uid:
		unit = source
	if unit == null and reason == &"leaked":
		unit = level.proxy_pool.terminal_proxy(handle, true)
		if unit == null:
			_handle_rewards[handle] = reward
			return false
	if is_instance_valid(unit):
		if unit is Enemy and reason == &"leaked":
			unit.is_finish = true
		_set_terminal_rewards(unit, wave, reward)
	var tree_damage := reward.w
	if reason == &"leaked" and tree_damage > 0:
		tree_damage = battle.adjust_leak_damage(tree_damage)
		var base := get_tree().get_first_node_in_group(&"base")
		if is_instance_valid(base) and tree_damage > 0:
			base.take_damage(tree_damage)
	if is_instance_valid(unit):
		unit.exit_reason = String(reason)
		unit._is_logic_alive = false
		if unit is Enemy:
			unit.current_state = Enemy.EnemyState.DEAD
	driver.unregister_handle(handle)
	_enemy_left(key)
	# Grace and population notifications above may subscribe to death or
	# reward signals synchronously. Decide once, after those callbacks, and
	# keep this generation's identity without re-registering or rolling RNG.
	if unit == null and reason == &"killed" and (
			_external_death_listener()
			or (reward.x > 0 and _needs_reward_source(SignalBus.wood_changed, &"_on_wood_changed"))
			or (reward.y > 0 and _needs_reward_source(SignalBus.money_changed, &"_on_money_changed"))):
		unit = level.proxy_pool.terminal_proxy(handle, true, uid)
		if unit == null:
			level.proxy_pool.retire(handle)
			return false
		_set_terminal_rewards(unit, wave, reward)
		(unit as Variant).close_life(reason)
	# Existing observers keep the precise order of their subscriptions.
	# An ordinary row without a target hook still retires its native state
	# here, before global rewards, leak events or slot reuse.
	var buffs: BuffService = battle.resolve_buff_service()
	var hooked := buffs != null and is_instance_valid(unit) and unit.logical_death.is_connected(buffs._on_unit_target_ended)
	if is_instance_valid(unit):
		unit.logical_death.emit(unit)
	if buffs != null and not hooked:
		buffs.retire_handle(handle)
	if reason == &"killed":
		if is_instance_valid(unit):
			if _external_death_listener():
				unit.set_meta(&"_world_observed_terminal", "global_listener")
			SignalBus.unit_logic_death.emit(unit.get_instance_id(), unit)
		elif is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
			var pc := SOS.main.player_controller
			if SignalBus.unit_logic_death.is_connected(pc._on_unit_logic_death):
				pc.award_handle_kill(level, reward.x, reward.y, reward.z)
	elif reason == &"leaked":
		battle.emit_combat_event(&"on_enemy_leaked", CombatEventPayload.create(
			&"on_enemy_leaked", "", unit, null, 0, {"tree_damage": tree_damage}))
	level.proxy_pool.retire(handle, true)
	return true


func register_enemy(enemy: Enemy, index: int) -> void:
	enemy.set_meta(&"origin_wave", index)
	var is_boss_unit := enemy.clazz is EnemyResource and (enemy.clazz as EnemyResource).is_boss
	if index >= 0 and (loop_enemy_path or (boss_loop_path and is_boss_unit)) and is_instance_valid(enemy):
		enemy.set_meta(&"loop_path", true)
	var level := get_parent() as Level
	if level != null and level.combat_context != null:
		level.combat_context.register_unit(enemy)
	var id := enemy.get_instance_id()
	live_enemies[id] = index
	wave_live_counts[index] = wave_live_counts.get(index, 0) + 1
	var pop_w := 1
	if enemy.clazz != null and enemy.clazz.get(&"population_weight") != null:
		pop_w = int(enemy.clazz.get(&"population_weight"))
	population_service.register_unit(id, pop_w)
	enemy.logical_death.connect(_on_enemy_died, CONNECT_ONE_SHOT)
	enemy.tree_exiting.connect(_on_enemy_exiting.bind(id), CONNECT_ONE_SHOT)
	if index >= 0 and enemy.clazz is EnemyResource:
		var er := enemy.clazz as EnemyResource
		if is_instance_valid(SOS.main) and SOS.main.level_controller.campaign_active:
			if not er.is_boss and not enemy.has_meta(&"is_split_child"):
				match get_wave_threat(index):
					"冲锋":
						enemy.move_speed *= 1.15
					"重甲":
						enemy.armor_amount += 8.0
					"破阵":
						if er.population_weight >= 2:
							enemy.set_meta(&"wave_jammer", true)
					"再生":
						enemy.health_regen_pct += 0.01
					"护卫":
						if er.population_weight >= 2:
							enemy.shield_remaining += enemy.max_health * 0.10
					"魔抗":
						enemy.magic_resistance += 0.10
			enemy.wood_reward = 3 if er.is_boss else int(er.population_weight >= 2 and not enemy.has_meta(&"is_split_child"))
		if not er.is_boss and level != null and level.combat_context != null:
			var suppress: float = clampf(float(level.combat_context.global_stats.get(&"enemy_shell_suppress_pct", 0.0)), 0.0, 0.75)
			if suppress > 0.0 and enemy.armor_shell_remaining > 0.0:
				enemy.armor_shell_remaining *= (1.0 - suppress)
		if &"splitter" in er.affixes and not (enemy.has_meta(&"is_split_child") and bool(enemy.get_meta(&"is_split_child"))):
			enemy.splitter_spawn_requested.connect(_on_splitter_spawn_requested.bind(index), CONNECT_ONE_SHOT)
		if er.is_boss:
			if index == wave_resources.size():
				_final_boss_spawned = true
				enemy.logical_death.connect(func(unit):
					if is_instance_valid(unit) and str(unit.get(&"exit_reason")) == "killed":
						final_boss_killed = true
				, CONNECT_ONE_SHOT)
			enemy.boss_summon_requested.connect(_on_boss_summon_requested.bind(index))
			enemy.boss_jam_requested.connect(_on_boss_jam_requested)
		elif enemy_aura_chance > 0.0 and index >= enemy_aura_min_wave and level != null and level.combat_context != null:
			var is_split := enemy.has_meta(&"is_split_child") and bool(enemy.get_meta(&"is_split_child"))
			if not is_split and String(er.clz_name) != "boss_summon_add" and not enemy.has_meta(&"enemy_aura_id"):
				var eff_chance := clampf(enemy_aura_chance + float(maxi(0, index - enemy_aura_min_wave)) * 0.002, 0.0, 0.22)
				var auras: Array[ModifierBundle] = ContentRegistryScript.get_enemy_auras()
				if not auras.is_empty() and level.combat_context.rng.randf() < eff_chance:
					var chosen := auras[level.combat_context.rng.randi_range(0, auras.size() - 1)]
					apply_enemy_aura_bundle(enemy, chosen, level)


func apply_enemy_aura_bundle(enemy: Enemy, aura_bundle: ModifierBundle, level: Level = null) -> bool:
	if not is_instance_valid(enemy) or aura_bundle == null:
		return false
	var lvl: Level = level if is_instance_valid(level) else (get_parent() as Level)
	if lvl == null or lvl.combat_context == null:
		return false
	lvl.combat_context.apply_unit_bundle(aura_bundle, enemy, "enemy_aura")
	enemy.set_meta(&"enemy_aura_id", aura_bundle.bundle_id)
	if aura_bundle.aura_buff != null and not aura_bundle.aura_buff.title.is_empty():
		enemy.title = "[%s] %s" % [aura_bundle.aura_buff.title, enemy.title]
	enemy.scale *= 1.12
	if enemy.money_reward > 0:
		enemy.money_reward = maxi(enemy.money_reward + 2, roundi(float(enemy.money_reward) * 1.25))
	return true


func _spawn_minion_on_path(source_enemy: Enemy, res: EnemyResource, count: int, wave_idx: int, is_split_child: bool = false) -> void:
	if is_game_over or not is_instance_valid(source_enemy) or not is_instance_valid(%Path3D):
		return
	if res.model_path == null:
		return
	var route := %Path3D as Path3D
	var baked := preload("res://System/movement/baked_path_data.gd").for_path3d(route)
	var half_width := EnemySpawner.lane_half_width(route)
	var level := get_parent() as Level
	var template: EnemyResource = (_split_templates if is_split_child else _summon_templates).get(source_enemy.clazz)
	for i in maxi(1, count):
		if is_instance_valid(SystemUtil.unit_system):
			var centered := float(i) - float(maxi(1, count) - 1) * 0.5
			var lane := clampf(source_enemy.lane_offset() + centered * 0.65, -half_width, half_width)
			if template != null and level != null and level.native_enemies != null and level.wave_manager == self:
				var progress := maxf(0.0, source_enemy.progress - 1.2 * float(i))
				if level.native_enemies.try_spawn_minion(template, res, wave_idx, baked, lane, progress):
					continue
			var minion := SystemUtil.unit_system.create_unit(res, 1) as Enemy
			if is_instance_valid(minion):
				if is_split_child:
					minion.set_meta(&"is_split_child", true)
				minion.set_baked_path(baked, lane)
				route.add_child(minion)
				minion.progress = maxf(0.0, source_enemy.progress - 1.2 * float(i))
				register_enemy(minion, wave_idx)


## Append prototypes in authored wave/spawner order. Keep their IDs after
## all ordinary rows and never modify an authored enemy or the spawner list.
func prepare_minion_templates() -> void:
	minion_templates.clear()
	_split_templates.clear()
	_summon_templates.clear()
	for wave in wave_resources:
		for entry in wave.enemy_spawner_resource:
			var parent: EnemyResource = entry.enemy_resource
			if parent == null or parent.model_path == null:
				continue
			if &"splitter" in parent.affixes and not _split_templates.has(parent):
				var split := _minion_definition(parent, true)
				_split_templates[parent] = split
				minion_templates.append(split)
			if parent.is_boss and parent.summon_interval > 0.0 and not _summon_templates.has(parent):
				var summon := _minion_definition(parent, false)
				_summon_templates[parent] = summon
				minion_templates.append(summon)


func native_spec_roots() -> Array:
	var roots := []
	roots.append_array(ContentRegistryScript.get_enemy_auras())
	roots.append_array(minion_templates)
	roots.append_array(ContentRegistryScript.combat_tower_roots())
	return roots


# Children share their parent's rig, not the generic unit animation names.
func _minion_definition(parent: BaseUnitResource, split: bool) -> EnemyResource:
	var child := EnemyResource.new()
	child.clz_name = &"splitter_child" if split else &"boss_summon_add"
	child.title = "分裂子怪" if split else "兽人召唤兵"
	child.max_health = 25.0 if split else 60.0
	child.move_speed = 2.0 if split else 2.5
	child.population_weight = 1
	child.use_layered_defense = false
	child.model_path = parent.model_path
	child.animation_player_path = parent.animation_player_path
	child.animation_tree_path = parent.animation_tree_path
	child.anim_idle = parent.anim_idle
	child.anim_walk = parent.anim_walk
	child.anim_run = parent.anim_run
	child.anim_death = parent.anim_death
	child.anim_attack = parent.anim_attack
	child.anim_release = parent.anim_release
	return child


func _on_splitter_spawn_requested(dead_enemy: Enemy, count: int, wave_idx: int) -> void:
	if dead_enemy == null or dead_enemy.clazz == null:
		return
	var child_res := _minion_definition(dead_enemy.clazz, true)
	child_res.max_health = maxf(child_res.max_health, dead_enemy.max_health * 0.30)
	child_res.move_speed = maxf(child_res.move_speed, dead_enemy.move_speed * 1.1)
	child_res.armor_amount = dead_enemy.armor_amount * 0.5
	_spawn_minion_on_path(dead_enemy, child_res, count, wave_idx, true)


func _on_boss_summon_requested(boss: Enemy, count: int, wave_idx: int) -> void:
	if boss == null or boss.clazz == null:
		return
	var add_res := _minion_definition(boss.clazz, false)
	add_res.max_health = maxf(add_res.max_health, boss.max_health * 0.04)
	add_res.move_speed = maxf(add_res.move_speed, boss.move_speed * 1.15)
	_spawn_minion_on_path(boss, add_res, count, wave_idx, false)


func _on_boss_jam_requested(boss: Enemy, count: int, duration: float) -> void:
	if is_game_over or not is_inside_tree():
		return
	var level := get_parent() as Level
	if level == null or level.combat_context == null:
		return
	var allies: Array = level.combat_context.get_active_allies()
	if allies.is_empty():
		return
	var buff_svc: BuffService = SystemUtil.buff_system.buff_service if is_instance_valid(SystemUtil.buff_system) else null
	if buff_svc == null:
		return
	var candidates: Array = []
	for u in allies:
		if is_instance_valid(u) and u.is_alive():
			candidates.append(u)
	candidates.sort_custom(func(a: BaseUnit, b: BaseUnit) -> bool:
		return int(a.get_meta(&"_sim_order", a.get_instance_id())) < int(b.get_meta(&"_sim_order", b.get_instance_id()))
	)
	var jam_rng: RandomNumberGenerator = level.combat_context.combat_rng
	for idx in range(candidates.size() - 1, 0, -1):
		var swap_idx := jam_rng.randi_range(0, idx)
		var tmp = candidates[idx]
		candidates[idx] = candidates[swap_idx]
		candidates[swap_idx] = tmp
	for i in mini(count, candidates.size()):
		var u: BaseUnit = candidates[i]
		var resist: float = u.runtime.get_jam_resistance() if u.get(&"runtime") != null else 0.0
		var jam_resist_global: float = float(level.combat_context.global_stats.get(&"jam_resist_pct", 0.0))
		var final_dur := maxf(0.3, duration * maxf(0.2, 1.0 - resist - jam_resist_global))
		var jam_def := BuffDefinition.new()
		jam_def.buff_id = &"boss_jam"
		jam_def.group_id = &"boss_jam"
		jam_def.lifetime_mode = CombatTypes.LifetimeMode.TIMED
		jam_def.duration = final_dur
		jam_def.stacking = CombatTypes.StackingPolicy.REFRESH
		jam_def.controls.assign([&"CanAttack"])
		buff_svc.acquire(jam_def, boss, u)

func _on_enemy_died(unit: BaseUnit) -> void:
	var id := unit.get_instance_id()
	var index: int = live_enemies.get(id, -1)
	if index <= -3 and unit.exit_reason != "killed":
		_trial_failed[index] = true
	_enemy_left(id)


func _on_enemy_exiting(id: int) -> void:
	var index: int = live_enemies.get(id, -1)
	if index <= -3:
		_trial_failed[index] = true
	_enemy_left(id)


func _enemy_left(id: int) -> void:
	if not live_enemies.has(id): return
	var index: int = live_enemies[id]
	live_enemies.erase(id)
	population_service.unregister_unit(id)
	wave_live_counts[index] = maxi(0, wave_live_counts.get(index, 0) - 1)
	_finish_trial(index)
	if not _coalesce_clear:
		_check_clear.call_deferred()
	elif not _clear_pending:
		_clear_pending = true
		_drain_clear.call_deferred()


func _drain_clear() -> void:
	# Clear first so a wave reward that causes another death can enqueue
	# a new check. Population and trial counters always update synchronously.
	_clear_pending = false
	_check_clear()


func _has_live_wave_enemy() -> bool:
	for id in live_enemies:
		if live_enemies[id] >= 0:
			return true
	return false


func schedule_auto_wave(delay_sec: float) -> void:
	if not auto_start_waves or is_game_over or cur_wave_index >= wave_resources.size():
		return
	ready_for_wave = true
	auto_wave_countdown = maxf(0.0, delay_sec)
	auto_wave_countdown_updated.emit(cur_wave_index + 1, auto_wave_countdown)


func _process(delta: float) -> void:
	_physics_process(delta)


func _physics_process(delta: float) -> void:
	if is_game_over:
		return
	for index in _resource_recharge:
		_resource_recharge[index] = maxf(0.0, float(_resource_recharge[index]) - delta)
	var lvl := get_parent() as Level
	var ctx = lvl.combat_context if lvl != null else null
	if use_population_cap_mode:
		var grace_delta := float(ctx.global_stats.get(&"population_grace_delta", 0.0)) if ctx != null else 0.0
		if population_service.tick(delta, grace_delta):
			is_game_over = true
			if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
				SOS.main.level_controller.finish_battle(false)
			return
	if auto_start_waves and ready_for_wave and auto_wave_countdown >= 0.0:
		var is_opening_gate := cur_wave_index == 0
		if is_opening_gate and lvl != null and is_instance_valid(lvl.draft_overlay) and lvl.draft_overlay.visible:
			return
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.campaign_active:
			if is_opening_gate and lvl != null and lvl.combat_context != null and lvl.combat_context.draft.card_stacks.is_empty() and not ItemSystem.Balance.scenario_options.get("no_blessings", false):
				return
		auto_wave_countdown = maxf(0.0, auto_wave_countdown - delta)
		auto_wave_countdown_updated.emit(cur_wave_index + 1, auto_wave_countdown)
		if auto_wave_countdown <= 0.0:
			auto_wave_countdown = -1.0
			start_next_wave()

func _check_clear() -> void:
	if is_game_over or not is_inside_tree(): return
	var level := get_parent() as Level
	var ctx = level.combat_context if level != null else null
	for index in generated_waves:
		if wave_live_counts.get(index, 0) == 0 and not cleared_waves.has(index):
			cleared_waves[index] = true
			var economy := ItemSystem.Balance.section("economy")
			var override: Dictionary = economy.get("wave_overrides", {}).get(str(index), {})
			if is_instance_valid(SOS.main) and SOS.main.level_controller.campaign_active:
				var player := SOS.main.player_controller
				var wood_bonus := int(ctx.global_stats.get(&"wave_bonus_wood", 0)) if ctx != null else 0
				player.set_wood(self, player.wood + int(override.get("wood", (economy.get("wave_wood", 3) if index == 1 or index % maxi(1, int(economy.get("wood_reward_every", 1))) == 0 else 0))) + wood_bonus)
			if manual_waves:
				if ctx != null:
					var base_rw := float(ctx.global_stats.get(&"wave_reward_base", 45.0))
					var per_w := float(ctx.global_stats.get(&"wave_reward_per_wave", 7.0))
					var reward := float(override.get("gold", base_rw + float(maxi(0, index - 1)) * per_w)) + float(ctx.global_stats.get(&"wave_bonus_gold", 0.0))
					ctx.grant_feathers(maxi(0, roundi(reward)))
				else:
					var player := SOS.main.player_controller
					player.set_money(self, player.money + 45)
			if level != null and level.combat_context != null:
				level.combat_context.emit_combat_event(&"on_wave_clear", CombatEventPayload.create(&"on_wave_clear", "", null, null, 0, {"wave_index": index}))
				level.combat_context.triggers.advance()
				level.combat_context.on_wave_cleared_check(index)
			wave_cleared.emit(index)
			if manual_waves and index < wave_resources.size():
				ready_for_wave = true
				preparation_started.emit(index + 1)
	if all_spawning_finished and not _has_live_wave_enemy():
		if use_population_cap_mode and (_final_boss_spawned or wave_resources.size() >= 20) and not final_boss_killed:
			is_game_over = true
			SOS.main.level_controller.finish_battle(false)
			return
		var base = get_tree().get_first_node_in_group("base")
		if is_instance_valid(base) and base.current_life > 0:
			SOS.main.level_controller.finish_battle(true)


class WaveSpawner:
	var start_delay
	var next_wave_delay
	var level_code
	var enemy_spawner_reses: Array[EnemySpawnerResource]
	signal spawning_finished		# is finished spawing
	var finished_enemy_spawner_counter := 0
	var finished := false		# EnemySpawner finished counter
	var wave_index := -1

	# Note 是否完成
	func finish_listener():
		finished_enemy_spawner_counter += 1
		if finished_enemy_spawner_counter == enemy_spawner_reses.size():
			CommonUtil.debug_log(["finished wave spawner"])
			finished = true
			spawning_finished.emit()
	


		


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	set_process(false)
	current_state = WaveState.WAITING
	population_service.configure(max_population, grace_seconds)
	
	# waiting for scene loaded, get levelresource

	CommonUtil.debug_log(["wave manager ready"])
	CommonUtil.debug_log([get_tree().get_meta(Constants.WAVE_RESOURCE)])
	
	# game over listener
	SignalBus.game_over.connect(self._on_game_over)
	
	wave_resources = get_tree().get_meta(Constants.WAVE_RESOURCE) as Array[WaveResource]
	var lc := SOS.main.level_controller if is_instance_valid(SOS.main) else null
	var is_campaign: bool = is_instance_valid(lc) and lc.campaign_active
	manual_waves = is_instance_valid(lc) and (lc.prototype_active or is_campaign)
	if is_campaign:
		use_population_cap_mode = true
	if manual_waves:
		cur_wave_index = 0
		ready_for_wave = (not wave_resources.is_empty()) and not is_campaign
	else:
		wave_start()
	pass # Replace with function body.


func start_next_wave() -> bool:
	if not manual_waves or not ready_for_wave or is_game_over:
		return false
	var current_level := get_parent() as Level
	var is_opening_gate := cur_wave_index == 0
	if is_opening_gate and current_level != null and is_instance_valid(current_level.draft_overlay) and current_level.draft_overlay.visible:
		return false
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.campaign_active:
		if is_opening_gate and current_level != null and current_level.combat_context != null and current_level.combat_context.draft.card_stacks.is_empty() and not ItemSystem.Balance.scenario_options.get("no_blessings", false):
			return false
	ready_for_wave = false
	auto_wave_countdown = -1.0
	cur_wave_index += 1
	var index := cur_wave_index
	var resource := wave_resources[index - 1]
	var spawner := _wave_spawner_initial(resource)
	var current_generation := generation
	var level := get_parent() as Level
	if level != null and level.combat_context != null:
		level.combat_context.on_wave_start(index)
	SignalBus.wave_start.emit(index - 1, resource, wave_resources)
	_wave_spawner_start(spawner)
	if not spawner.finished:
		await spawner.spawning_finished
	if not is_inside_tree() or is_game_over or current_generation != generation:
		return false
	generated_waves[index] = true
	all_spawning_finished = index == wave_resources.size()
	_check_clear()
	if auto_start_waves and not is_game_over and cur_wave_index < wave_resources.size():
		schedule_auto_wave(wave_auto_interval)
	return true


func wave_start():
	var started_generation := generation
	for idx in wave_resources.size():	
		if is_game_over or started_generation != generation:
			return
			
		var wave_resource: WaveResource = wave_resources[idx]
		if wave_resource:

			cur_wave_index = idx + 1

			var level := get_parent() as Level
			if level != null and level.combat_context != null:
				level.combat_context.on_wave_start(cur_wave_index)
			SignalBus.wave_start.emit(idx, wave_resource, wave_resources)
			CommonUtil.debug_log(["wave start: ", idx, wave_resource.level_code])

			# init
			var wave_spawner = _wave_spawner_initial(wave_resource)

			# start_delay
			await CommonUtil.await_timer(wave_spawner.start_delay)
			if not is_inside_tree() or is_game_over or started_generation != generation:
				return

			# start
			_wave_spawner_start(wave_spawner)

			# next_wave_delay
			await CommonUtil.await_timer(wave_spawner.next_wave_delay)
			if not is_inside_tree() or is_game_over or started_generation != generation:
				return			

			# waiting for wave_spawner over
			if not wave_spawner.finished:
				await wave_spawner.spawning_finished
			if not is_inside_tree() or is_game_over or started_generation != generation:
				return			
			generated_waves[cur_wave_index] = true
			_check_clear()
	all_spawning_finished = true
	_check_clear.call_deferred()


func _wave_spawner_initial(wave_resource: WaveResource) -> WaveSpawner:
	var wave_spawner = WaveSpawner.new()
	wave_spawner.next_wave_delay = wave_resource.next_wave_delay
	wave_spawner.start_delay = wave_resource.start_delay
	wave_spawner.wave_index = cur_wave_index
	
	# level code assign
	# enemy resource load
	var enemy_spawner_res: Array[EnemySpawnerResource] = wave_resource.enemy_spawner_resource as  Array[EnemySpawnerResource]
	wave_spawner.enemy_spawner_reses = enemy_spawner_res
	
	#enemy_resource

	return wave_spawner


func _wave_spawner_start(wave_spawner: WaveManager.WaveSpawner) -> WaveSpawner:
	cur_wave_spawner = wave_spawner		# 当前 wave spawner 保存
	var enemy_spawner_reses: Array[EnemySpawnerResource] = wave_spawner.enemy_spawner_reses
	if enemy_spawner_reses.is_empty():
		wave_spawner.finished = true
		wave_spawner.spawning_finished.emit()
	
	# spawning	(parallel spawning unit)
	for enemy_spawner_res: EnemySpawnerResource in enemy_spawner_reses:
		if is_game_over:
			return wave_spawner
			
		var enemy_spawner: EnemySpawner = EnemySpawner.new(enemy_spawner_res, %Path3D, %StartMark, wave_spawner)
		#var enemy_spawner =  EnemySpawner.new(enemy_spawner_res, %OffsetNode, %StartMark, wave_spawner)

		add_child(enemy_spawner)
		enemy_spawner.start()
	
	return wave_spawner



func _on_game_over():
	cancel_spawning()
	if cur_wave_spawner != null and not cur_wave_spawner.finished:
		cur_wave_spawner.finished = true
		cur_wave_spawner.spawning_finished.emit()
	
	
