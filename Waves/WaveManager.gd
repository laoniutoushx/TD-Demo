extends Node
# @trait
class_name WaveManager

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
var all_spawning_finished := false
var live_enemies: Dictionary = {}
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

func register_enemy(enemy: Enemy, index: int) -> void:
	var is_boss_unit := enemy.clazz is EnemyResource and (enemy.clazz as EnemyResource).is_boss
	if (loop_enemy_path or (boss_loop_path and is_boss_unit)) and is_instance_valid(enemy):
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
	enemy.logical_death.connect(func(_unit): _enemy_left(id), CONNECT_ONE_SHOT)
	enemy.tree_exiting.connect(_enemy_left.bind(id), CONNECT_ONE_SHOT)
	if enemy.clazz is EnemyResource:
		var er := enemy.clazz as EnemyResource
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
	for i in maxi(1, count):
		if is_instance_valid(SystemUtil.unit_system):
			var minion := SystemUtil.unit_system.create_unit(res, 1) as Enemy
			if is_instance_valid(minion):
				if is_split_child:
					minion.set_meta(&"is_split_child", true)
				%Path3D.add_child(minion)
				minion.progress = maxf(0.0, source_enemy.progress - 1.2 * float(i))
				register_enemy(minion, wave_idx)


func _on_splitter_spawn_requested(dead_enemy: Enemy, count: int, wave_idx: int) -> void:
	if dead_enemy == null or dead_enemy.clazz == null:
		return
	var child_res := EnemyResource.new()
	child_res.clz_name = &"splitter_child"
	child_res.title = "分裂子怪"
	child_res.model_path = dead_enemy.clazz.model_path
	child_res.max_health = maxf(25.0, dead_enemy.max_health * 0.30)
	child_res.move_speed = maxf(2.0, dead_enemy.move_speed * 1.1)
	child_res.armor_amount = dead_enemy.armor_amount * 0.5
	child_res.population_weight = 1
	child_res.use_layered_defense = false
	_spawn_minion_on_path(dead_enemy, child_res, count, wave_idx, true)


func _on_boss_summon_requested(boss: Enemy, count: int, wave_idx: int) -> void:
	if boss == null or boss.clazz == null:
		return
	var add_res := EnemyResource.new()
	add_res.clz_name = &"boss_summon_add"
	add_res.title = "兽人召唤兵"
	add_res.model_path = boss.clazz.model_path
	add_res.max_health = maxf(60.0, boss.max_health * 0.04)
	add_res.move_speed = maxf(2.5, boss.move_speed * 1.15)
	add_res.population_weight = 1
	add_res.use_layered_defense = false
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
	candidates.shuffle()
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

func _enemy_left(id: int) -> void:
	if not live_enemies.has(id): return
	var index: int = live_enemies[id]
	live_enemies.erase(id)
	population_service.unregister_unit(id)
	wave_live_counts[index] = maxi(0, wave_live_counts.get(index, 0) - 1)
	_check_clear.call_deferred()


func schedule_auto_wave(delay_sec: float) -> void:
	if not auto_start_waves or is_game_over or cur_wave_index >= wave_resources.size():
		return
	ready_for_wave = true
	auto_wave_countdown = maxf(0.0, delay_sec)
	auto_wave_countdown_updated.emit(cur_wave_index + 1, auto_wave_countdown)


func _process(delta: float) -> void:
	if is_game_over:
		return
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
			if is_opening_gate and lvl != null and lvl.combat_context != null and lvl.combat_context.draft.card_stacks.is_empty():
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
			if manual_waves:
				if ctx != null:
					var base_rw := float(ctx.global_stats.get(&"wave_reward_base", 45.0))
					var per_w := float(ctx.global_stats.get(&"wave_reward_per_wave", 7.0))
					var reward := base_rw + float(maxi(0, index - 1)) * per_w + float(ctx.global_stats.get(&"wave_bonus_gold", 0.0))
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
	if all_spawning_finished and live_enemies.is_empty():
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
		if is_opening_gate and current_level != null and current_level.combat_context != null and current_level.combat_context.draft.card_stacks.is_empty():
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
	
	
