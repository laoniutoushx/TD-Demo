class_name EnemySimulationManager
extends Node

const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")

## Centralized 60 Hz physics-step driver for live Enemy instances.
## Replaces 200+ individual Node._physics_process() engine callbacks with a single
## tight loop while preserving exact 60 Hz combat/movement semantics.

var _enemies: Array[Enemy] = []
var _vitals: Object
var _magic: Object
var _enemy_idx: Dictionary = {} # instance_id -> index
var _kernel = preload("res://System/unit_system/enemy_movement_kernel.gd").new() if "--movement-kernel" in OS.get_cmdline_user_args() else null


func _ready() -> void:
	if _kernel != null:
		_kernel.actor_indices = _enemy_idx
	if "--native-vitals" in OS.get_cmdline_user_args() and ClassDB.class_exists(&"TDCombatVitals"):
		_vitals = ClassDB.instantiate(&"TDCombatVitals")
	if "--native-magic" in OS.get_cmdline_user_args() and ClassDB.class_exists(&"TDCombatVitals"):
		_magic = ClassDB.instantiate(&"TDCombatVitals")
	add_to_group("enemy_simulation_manager")


func register_enemy(enemy: Enemy) -> void:
	if not is_instance_valid(enemy):
		return
	var eid := enemy.get_instance_id()
	if _enemy_idx.has(eid):
		return
	_enemy_idx[eid] = _enemies.size()
	_enemies.append(enemy)
	if _vitals != null and enemy.get_script() == Enemy:
		enemy.runtime.bind_vitals(_vitals)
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
	var eid := enemy.get_instance_id()
	if not _enemy_idx.has(eid):
		return
	var idx: int = int(_enemy_idx[eid])
	var last_idx := _enemies.size() - 1
	if idx != last_idx:
		var swapped := _enemies[last_idx]
		_enemies[idx] = swapped
		if is_instance_valid(swapped):
			_enemy_idx[swapped.get_instance_id()] = idx
	if _kernel != null:
		_kernel.unwatch_effects(enemy)
		_kernel.remove(idx, last_idx)
	if _vitals != null and enemy.runtime.vitals == _vitals:
		enemy.runtime.bind_vitals(null)
	if _magic != null and enemy._magic_store == _magic:
		_magic.retire(enemy._magic_handle)
		enemy._magic_handle = 0
		enemy._magic_store = null
	_enemies.pop_back()
	_enemy_idx.erase(eid)


func _physics_process(delta: float) -> void:
	if _enemies.is_empty():
		return
	var started := Pressure.begin()
	if _kernel != null:
		_kernel.advance(_enemies, delta, unregister_enemy)
		Pressure.end("enemy_simulation", started)
		return
	for i in range(_enemies.size() - 1, -1, -1):
		if i >= _enemies.size():
			continue
		var enemy := _enemies[i]
		if not is_instance_valid(enemy) or not enemy.is_inside_tree() or not enemy.is_alive():
			unregister_enemy(enemy)
			continue
		if enemy._sim_active:
			enemy.step_managed_physics(delta)
	Pressure.end("enemy_simulation", started)
