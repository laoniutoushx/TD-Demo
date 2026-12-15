extends Enemy

## A short-lived Enemy view for selection and legacy script dispatch. Never join
## the enemy, spatial, ticker, VAT or combat registries. In particular, never
## run clazz_init (random rolls) or UnitRuntime.bind_vitals (new actor).
var world_handle := 0
var world_session := 0
var _world: Variant
var _command: Callable
var _syncing := false
var _script_controls := 0
var _model_scale := Vector3.ONE
var _rolled := PackedFloat64Array()
var _buff_attachment: BuffService


func bind(world: Variant, session: int, handle: int, identity: String, resource: EnemyResource,
		bounds: AABB, command: Callable, path: BakedPathData = null) -> void:
	_world = world
	_model_scale = (self as Variant).scale
	world_handle = handle
	_mover.bind_world_route((self as Variant) as Node3D, world, handle, path)
	world_session = session
	_command = command
	runtime.session_id = session
	runtime.instance_id = get_instance_id()
	unit_uid = identity
	clazz = resource
	clz_name = resource.clz_name
	title = resource.title
	desc = resource.desc
	icon_path = resource.icon_path
	element_phase = resource.element_phase
	attack_element_type = resource.attack_element_type
	defense_element_type = resource.defense_element_type
	unit_move_type = resource.unit_move_type
	unit_cate = resource.unit_cate
	armor_type = resource.armor_type
	turn_speed = resource.turn_speed
	money_cost = resource.money_cost
	wood_cost = resource.wood_cost
	money_reward = resource.money_reward
	wood_reward = resource.wood_reward
	score_reward = resource.score_reward
	can_level_up = false
	runtime.can_level_up = false
	max_mana = resource.max_mana
	base_max_mana = max_mana
	base_max_health = resource.max_health
	base_move_speed = resource.move_speed
	base_armor_amount = resource.armor_amount
	base_magic_resistance = resource.magic_resistance
	base_health_recove_rate_factor = resource.health_recove_rate_factor
	base_mana_recove_rate_factor = resource.mana_recove_rate_factor
	base_health_regen_pct = resource.health_regen_pct
	use_layered_defense = resource.use_layered_defense
	health_recove_rate_factor = resource.health_recove_rate_factor
	health_regen_pct = resource.health_regen_pct
	mana_recove_rate_factor = resource.mana_recove_rate_factor
	attack_speed = resource.attack_speed
	attack_value = resource.attack_value
	attack_range = resource.attack_range
	attack_num = resource.attack_num
	base_attack_value = attack_value
	base_attack_range = attack_range
	base_attack_num = attack_num
	percent_hp_damage_resist = resource.percent_hp_damage_resist
	crit_chance_resist = resource.crit_chance_resist
	crit_damage_reduction = resource.crit_damage_reduction
	max_hit_hp_ratio = resource.max_hit_hp_ratio
	aabb_scale = resource.aabb_scale
	aabb_height_scale = resource.aabb_height_scale
	_selection_local_aabb = bounds
	# DamageSystem tests skill radii against the grown local hull. Only
	# selection transforms the box by yaw and world position.
	_transformed_aabb = bounds.grow(aabb_scale)
	_height = bounds.size.y * (aabb_height_scale if aabb_height_scale > 0.0 else 1.0)
	if _height <= 0.0:
		_height = 2.0
	_head_anchor_offset_y = maxf(_height, bounds.end.y) + 0.30
	if not runtime.borrow_vitals(world, handle):
		_is_logic_alive = false
		return
	effects_changed = _publish_motion


func apply_spawn_stats(values: PackedFloat64Array, aura: Array) -> void:
	_syncing = true
	_rolled = values
	wave_index = int(values[0])
	set_meta(&"origin_wave", wave_index)
	runtime.strength = values[1]
	runtime.agility = values[2]
	runtime.spirit = values[3]
	runtime.constitution = values[4]
	runtime.growth_rates = {"str": 0.0, "agi": 0.0, "spi": 0.0, "con": 0.0}
	runtime.sync_base_four_stats_to_unit(self)
	base_move_speed = values[5]
	base_armor_amount = values[6]
	base_magic_resistance = values[7]
	base_health_regen_pct = values[8]
	base_max_health = values[15]
	base_health_recove_rate_factor = values[19]
	health_regen_pct = values[9]
	evasion_chance = values[10]
	money_reward = int(values[11])
	wood_reward = int(values[12])
	score_reward = int(values[13])
	if values[14]:
		set_meta(&"wave_jammer", true)
	if not aura.is_empty():
		set_meta(&"enemy_aura_id", aura[0])
		if not aura[1].is_empty():
			title = "[%s] %s" % [aura[1], clazz.title]
	_syncing = false


## Match AttributeService's first-injection rule. A recreated proxy can
## already see a positive, aura-modified World value. The seed must instead
## come from the per-spawn roll, including affixes and wave bonuses.
func seed_aura_base(attribute: StringName) -> void:
	if _rolled.is_empty():
		return
	match attribute:
		&"max_health":
			if base_max_health <= 0.0 and _rolled[15] > 0.0:
				base_max_health = _rolled[15]
		&"move_speed":
			if base_move_speed <= 0.0 and _rolled[16] > 0.0:
				base_move_speed = _rolled[16]
		&"armor_amount":
			if base_armor_amount <= 0.0 and _rolled[17] > 0.0:
				base_armor_amount = _rolled[17]
		&"magic_resistance":
			if base_magic_resistance <= 0.0 and _rolled[18] > 0.0:
				base_magic_resistance = _rolled[18]
		&"health_recove_rate_factor":
			if base_health_recove_rate_factor <= 0.0 and _rolled[19] > 0.0:
				base_health_recove_rate_factor = _rolled[19]
		&"health_regen_pct":
			if base_health_regen_pct <= 0.0 and _rolled[9] > 0.0:
				base_health_regen_pct = _rolled[9]


func _ready() -> void:
	set_process(false)
	set_physics_process(false)
	# A split is emitted by Enemy.change_state(DEAD) only if releasing a
	# movement lock enters that state during cleanup. Keep WaveManager's
	# real, synchronous spawner and death-time stats, including lane offset.
	if clazz is EnemyResource and &"splitter" in (clazz as EnemyResource).affixes:
		var level := get_parent().get_parent() as Level
		if is_instance_valid(level) and is_instance_valid(level.wave_manager):
			splitter_spawn_requested.connect(level.wave_manager._on_splitter_spawn_requested.bind(wave_index), CONNECT_ONE_SHOT)


func _exit_tree() -> void:
	unbind()
	lifecycle_scope.release_all()


func resume_view(world: Variant, session: int, handle: int, command: Callable, path: BakedPathData) -> bool:
	if (is_inside_tree() or handle != world_handle or session != world_session
			or not world.is_node_free(handle) or not runtime.borrow_vitals(world, handle)):
		return false
	_world = world
	_command = command
	_is_logic_alive = true
	_script_controls = 0
	_mover.bind_world_route((self as Variant) as Node3D, world, handle, path)
	effects_changed = _publish_motion
	return true


func unbind() -> void:
	if _buff_attachment != null:
		var service := _buff_attachment
		_buff_attachment = null
		service.detach_proxy(get_instance_id())
	_is_logic_alive = false
	_mover.bind_world_route(null, null, 0)
	effects_changed = Callable()
	if runtime.vitals_borrowed:
		var last_armor := armor_amount
		runtime.release_borrowed()
		armor_amount = last_armor
	_world = null
	_command = Callable()


func activate_combat(_battle_ctx: Object = null) -> bool:
	return false


func is_alive() -> bool:
	return _is_logic_alive and is_instance_valid(_world) and _world.is_node_free(world_handle)


func get_world_position() -> Vector3:
	if is_instance_valid(_world) and _world.valid(world_handle):
		return _world.position_at(world_handle)
	return (self as Variant).global_position if is_inside_tree() else Vector3.ZERO


func get_world_transform() -> Transform3D:
	if is_instance_valid(_world) and _world.valid(world_handle):
		var basis := Basis.from_euler(Vector3(0.0, _world.route_yaw(world_handle), 0.0)).scaled(_model_scale)
		return Transform3D(basis, _world.position_at(world_handle))
	return Transform3D(Basis.IDENTITY, get_world_position())


func remaining_path_distance() -> float:
	return _world.remaining_path_distance(world_handle) if is_alive() else INF


func _publish_motion(_unit: BaseUnit) -> void:
	if not _syncing and is_alive():
		_world.sync_speed(world_handle, move_speed, base_move_speed)


func sync_recovery_row() -> void:
	# Borrowing must not enter the actor ID -> row map, even temporarily.
	if not _syncing and runtime != null and runtime.vitals_borrowed and is_alive():
		_world.sync_proxy_recovery(world_handle, max_health, health_recove_rate_factor,
			health_regen_pct, mana_recove_rate_factor)


func sync_burn_state(service: BuffService) -> void:
	if not is_alive():
		return
	# is_burning mirrors the native BuffStore. Never read the native bit
	# back into the independently owned script flags on a lease transition.
	var active := bool(get_meta(&"burning", false))
	if not active:
		for key in buff_map:
			if "burn" in str(key).to_lower():
				active = true
				break
	if not active and service != null:
		active = service.has_active_burn(self)
	_world.sync_burn(world_handle, active, burn_blocks_regen, bool(get_meta(&"regen_dispelled", false)))


func update_control_block_mask(capability: StringName, allowed: bool) -> void:
	if not is_alive():
		return
	_control_block_mask = _script_controls
	super.update_control_block_mask(capability, allowed)
	_script_controls = _control_block_mask
	_world.sync_proxy_control(world_handle, _script_controls)
	_control_block_mask = int(_world.control_mask(world_handle))


func _on_control_state_changed(capability: StringName, _allowed: bool) -> void:
	if capability != &"CanMove":
		return
	if is_alive():
		current_state = EnemyState.STUN if _control_block_mask & CTRL_NO_MOVE else EnemyState.WALKING
	elif (not _is_logic_alive and not is_finish and is_instance_valid(_world) and _world.valid(world_handle)
			and clazz is EnemyResource and &"splitter" in (clazz as EnemyResource).affixes):
		_release_crisis_slow_lease()
		splitter_spawn_requested.emit(self, 2)


func refresh_from_world(level: int, terminal := false) -> void:
	if not is_instance_valid(_world) or not _world.valid(world_handle) or (not terminal and not is_alive()):
		return
	var row: Dictionary = _world.snapshot(world_handle)
	if row.is_empty():
		return
	# HP, armor, shell and shield are direct reads from the borrowed row.
	# Synchronize only fields which BaseUnit still stores locally.
	_syncing = true
	if runtime.unit_level != level:
		runtime.unit_level = level
		level_changed.emit(self, level)
	if max_health != row.max_hp:
		max_health = row.max_hp
	if mana != row.mana:
		mana = row.mana
	if magic_resistance != row.magic_resistance:
		magic_resistance = row.magic_resistance
	if move_speed != row.speed:
		move_speed = row.speed
	is_burning = (int(row.flags) & 128) != 0
	_control_block_mask = int(row.control_mask)
	current_state = EnemyState.STUN if _control_block_mask & CTRL_NO_MOVE else EnemyState.WALKING
	if damage_taken_mult != row.taken:
		damage_taken_mult = row.taken
	if row.has("regen_pct"):
		if health_recove_rate_factor != row.regen:
			health_recove_rate_factor = row.regen
		if health_regen_pct != row.regen_pct:
			health_regen_pct = row.regen_pct
	_syncing = false


func close_life(reason: StringName) -> void:
	exit_reason = String(reason)
	_is_logic_alive = false
	current_state = EnemyState.DEAD


func take_damage(damage_ctx: DamageCtx) -> bool:
	return receive_damage(damage_ctx, true, true)


func receive_damage(damage_ctx: DamageCtx, source_modifiers := true, target_modifiers := true) -> bool:
	if not is_alive() or not runtime.vitals_borrowed:
		return false
	# The standard resolver mutates the borrowed HP/shell/shield columns.
	# It also owns all RNG, callbacks, feedback, kill events and XP.
	return super.receive_damage(damage_ctx, source_modifiers, target_modifiers)


func heal(amount: int) -> void:
	if is_alive() and _command.is_valid():
		_command.call(&"heal", world_handle, amount)


func do_logical_death(reason := "killed") -> void:
	if is_alive() and _command.is_valid():
		_command.call(&"do_logical_death", world_handle, reason)
