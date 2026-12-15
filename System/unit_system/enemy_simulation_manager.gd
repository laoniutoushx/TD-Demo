class_name EnemySimulationManager
extends Node

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")

## Centralized 60 Hz physics-step driver for live Enemy instances.
## Replaces 200+ individual Node._physics_process() engine callbacks with a single
## tight loop while preserving exact 60 Hz combat/movement semantics.

var _enemies: Array[Enemy] = []
# The compatibility kernel keeps its dense actor rows. This separate order
# interleaves permanent actors and generation handles as they were admitted.
# Consumers must not use an actor's _sim_row as a mixed roster index.
var ordered_members: Array = []
var _member_rows := {}
var _handle_uids := {}
var _actor_admissions := 0
var _ordinary_actor_admissions := 0
var _actor_retirements := 0
var _handle_admissions := 0
var _handle_retirements := 0
var battle: Variant
var native_enemies: Variant
var _mixed_order := false
var _vitals: Object
var _magic: Object
var live_count := 0
var roster_growths := 0
var _kernel = preload("res://System/unit_system/enemy_movement_kernel.gd").new() if CombatRuntime.has(&"movement-kernel") else null


func _new_world() -> RefCounted:
	var world: RefCounted = ClassDB.instantiate(&"TDCombatWorld")
	return world if world.start_session(get_instance_id(), 2048) else null


func _ready() -> void:
	if CombatRuntime.has(&"native-vitals") and ClassDB.class_exists(&"TDCombatWorld"):
		_vitals = battle.world if battle != null and battle.world != null else _new_world()
		if _kernel != null and CombatRuntime.has(&"quiet-regen") and BaseUnit._split_vitals:
			_kernel.vitals = _vitals
	if CombatRuntime.has(&"native-magic") and ClassDB.class_exists(&"TDCombatWorld"):
		_magic = _new_world()
	if CombatRuntime.has(&"unit-pool"):
		_enemies.resize(2048)
		# A reserve, never a population limit. Record any overflow in the run.
		if _kernel != null:
			_kernel.reserve_rows(2048)
		for store in [_vitals, _magic]:
			if store != null and store.has_method(&"reserve_rows"):
				store.reserve_rows(2048)
	add_to_group("enemy_simulation_manager")


func _admit(member: Variant) -> void:
	_member_rows[member] = ordered_members.size()
	ordered_members.append(member)
	if member is int:
		_handle_admissions += 1
	else:
		_actor_admissions += 1
		var res := member.clazz as EnemyResource
		if res == null or (not res.is_boss and res.population_weight < 2):
			_ordinary_actor_admissions += 1


func _remove_member(member: Variant) -> bool:
	var row: int = _member_rows.get(member, -1)
	if row < 0:
		return false
	_member_rows.erase(member)
	if member is int:
		_handle_retirements += 1
	else:
		_actor_retirements += 1
	var last: Variant = ordered_members.pop_back()
	if row < ordered_members.size():
		ordered_members[row] = last
		_member_rows[last] = row
	return true


## Lifecycle totals catch permanent actor fallbacks that enter and leave
## between the start and finish population snapshots.
func roster_metrics() -> Dictionary:
	return {"members": ordered_members.size(), "actors_live": live_count, "handles_live": _handle_uids.size(),
		"actor_admissions": _actor_admissions, "actor_retirements": _actor_retirements,
		"ordinary_actor_admissions": _ordinary_actor_admissions,
		"handle_admissions": _handle_admissions, "handle_retirements": _handle_retirements}


## Spawn initialization owns the identity RNG. Registration and lookups
## never advance it, including duplicate and failed registrations.
func register_handle(handle: int, unit_uid: String) -> bool:
	if unit_uid.is_empty() or _member_rows.has(handle) or battle == null or battle.world == null or not battle.world.is_node_free(handle):
		return false
	_mixed_order = true
	_handle_uids[handle] = unit_uid
	_admit(handle)
	if Pressure.proof != null:
		Pressure.proof.bind_handle(handle, handle_uid(handle))
	return true


func handle_uid(handle: int) -> String:
	return _handle_uids.get(handle, "")


func unregister_handle(handle: int) -> bool:
	# Also valid immediately after world.retire_batch, before any later
	# generation can take this slot. Never remove by the raw row index.
	_handle_uids.erase(handle)
	return _remove_member(handle)


func register_enemy(enemy: Enemy) -> void:
	if not is_instance_valid(enemy) or enemy.has_meta(&"_world_proxy"):
		return
	var row := enemy._sim_row
	if row >= 0 and row < live_count and _enemies[row] == enemy:
		return
	if live_count == _enemies.size():
		_enemies.resize(maxi(64, live_count * 2))
		roster_growths += 1
	enemy._sim_row = live_count
	_enemies[live_count] = enemy
	live_count += 1
	_admit(enemy)
	if _vitals != null and enemy.get_script() == Enemy:
		var armor := enemy.armor_amount
		enemy.runtime.bind_vitals(_vitals)
		if battle != null and battle.world == _vitals:
			var definition := enemy.clazz as EnemyResource
			var spec: int = battle.combat_specs.enemy_id(definition) if battle.combat_specs != null and definition != null else 0
			_vitals.bind_actor(enemy.runtime.vitals_handle, spec, enemy.player_group,
				definition != null and definition.population_weight >= 2, definition != null and definition.is_boss)
		enemy.armor_amount = armor
		if battle != null:
			var effects: BuffService = battle.resolve_buff_service()
			if effects != null and effects.has_active_group(enemy, &"move_slow"):
				_vitals.set_slow_group(enemy.runtime.vitals_handle, true)
		enemy.sync_defense_row()
		enemy.sync_recovery_row()
	if _magic != null and enemy.get_script() == Enemy:
		enemy._magic_handle = _magic.attach(0.0)
		enemy._magic_store = _magic
		enemy._magic_dirty = true
	if _kernel != null:
		_kernel.add(enemy._mover)
		_kernel.watch_effects(enemy)


func unregister_enemy(enemy: Enemy) -> void:
	if enemy == null:
		return
	var idx := enemy._sim_row
	if idx < 0 or idx >= live_count or _enemies[idx] != enemy:
		return
	_remove_member(enemy)
	var last_idx := live_count - 1
	if idx != last_idx:
		var swapped := _enemies[last_idx]
		_enemies[idx] = swapped
		if is_instance_valid(swapped):
			swapped._sim_row = idx
	if _kernel != null:
		_kernel.unwatch_effects(enemy)
		_kernel.remove(idx, last_idx)
	if _vitals != null and enemy.runtime.vitals == _vitals:
		var armor := enemy.armor_amount
		enemy.runtime.bind_vitals(null)
		enemy.armor_amount = armor
	if _magic != null and enemy._magic_store == _magic:
		_magic.retire(enemy._magic_handle)
		enemy._magic_handle = 0
		enemy._magic_store = null
	_enemies[last_idx] = null
	live_count = last_idx
	enemy._sim_row = -1


func _physics_process(delta: float) -> void:
	if _mixed_order and native_enemies != null:
		# After the first mixed removal, even the remaining actor order may
		# differ from the dense actor kernel. Keep the canonical order.
		var mixed_start := Pressure.begin()
		native_enemies.advance(ordered_members, delta, unregister_enemy)
		Pressure.end("enemy_simulation", mixed_start)
		return
	if live_count == 0:
		return
	var started := Pressure.begin()
	if _kernel != null:
		_kernel.advance(_enemies, delta, unregister_enemy)
		Pressure.end("enemy_simulation", started)
		return
	for i in range(live_count - 1, -1, -1):
		if i >= live_count:
			continue
		var enemy := _enemies[i]
		if not is_instance_valid(enemy) or not enemy.is_inside_tree() or not enemy.is_alive():
			unregister_enemy(enemy)
			continue
		if enemy._sim_active:
			enemy.step_managed_physics(delta)
	Pressure.end("enemy_simulation", started)
