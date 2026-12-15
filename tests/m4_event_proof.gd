extends RefCounted

## Fixed-clock differential tests only. Snapshot values, never retain actors.
## Normalize transient ObjectIDs by first use. Unit IDs come from the seeded
## gameplay generator. The JSONL sidecar locates the first divergent event.
var _identities := {}
var _handles := {}
var _events: Array = []
var _records := PackedStringArray()
var _hashes := PackedByteArray()
var _source_index := 0
var count := 0


func seed_roster(driver: EnemySimulationManager) -> void:
	# The initial population predates the sampled window. Later admissions
	# bind synchronously in the manager. Keep retired generations for effects
	# whose source was already removed before the last event or lease.
	for member in driver.ordered_members:
		if member is int:
			bind_handle(member, driver.handle_uid(member))


func bind_handle(handle: int, uid: String) -> void:
	if handle == 0 or uid.is_empty() or (_handles.has(handle) and _handles[handle] != uid):
		push_error("Invalid or reassigned World identity in M4 proof")
		return
	_handles[handle] = uid


func ordered_state_rows(driver: EnemySimulationManager) -> PackedFloat64Array:
	# Preserve the original ten-double row format and swap-removal order.
	# No temporary adapter, sort, registration, or extra RNG draw is allowed.
	var data := PackedFloat64Array()
	data.resize(driver.ordered_members.size() * 10)
	var i := 0
	for member in driver.ordered_members:
		var point: Vector3
		if member is int:
			var world: Variant = driver.battle.world
			if not _handles.has(member) or not world.is_node_free(member):
				push_error("Stale or unbound World member in M4 proof")
				return PackedFloat64Array()
			var state: Dictionary = world.snapshot(member)
			if state.is_empty():
				push_error("Incomplete World state in M4 proof")
				return PackedFloat64Array()
			data[i + 0] = state.hp
			data[i + 1] = state.max_hp
			data[i + 2] = state.mana
			data[i + 3] = state.shell
			data[i + 4] = state.shield
			# Enemy._on_control_state_changed changes its FSM on CanMove
			# loss/recovery only. Preserve every other control bit separately.
			data[i + 5] = Enemy.EnemyState.STUN if int(state.control_mask) & BaseUnit.CTRL_NO_MOVE else Enemy.EnemyState.WALKING
			data[i + 6] = state.control_mask
			point = world.position_at(member)
		else:
			var actor: Enemy = member
			data[i] = actor.health
			data[i + 1] = actor.max_health
			data[i + 2] = actor.mana
			data[i + 3] = actor.armor_shell_remaining
			data[i + 4] = actor.shield_remaining
			data[i + 5] = actor.current_state
			data[i + 6] = actor._control_block_mask
			point = actor.get_world_position()
		data[i + 7] = point.x
		data[i + 8] = point.y
		data[i + 9] = point.z
		i += 10
	return data


func _id(raw: int) -> Variant:
	if raw == 0:
		return 0
	if not _identities.has(raw):
		var ref := instance_from_id(raw) if raw > 0 and is_instance_id_valid(raw) else null
		if ref is BaseUnit and not ref.unit_uid.is_empty():
			_identities[raw] = ref.unit_uid
		else:
			_source_index += 1
			_identities[raw] = _source_index
	return _identities[raw]


func unit(actor: Variant) -> Variant:
	if actor is int:
		if actor != 0 and not _handles.has(actor):
			push_error("Unbound World handle in M4 event proof")
		return _handles.get(actor, 0)
	return _id(actor.get_instance_id()) if is_instance_valid(actor) else 0


func hit(source: Variant, target: Variant, amount: float, critical: bool) -> void:
	_events.append(["hit", unit(source), unit(target), amount, critical])


func lease(lid: int, target: int, source: int, definition: BuffDefinition, duration: float) -> void:
	_events.append(["lease", lid, _id(target), _id(source), String(definition.buff_id), duration])


func acquired(lid: int, entry: Dictionary) -> void:
	lease(lid, entry.target_id, entry.source_key, entry.definition, entry.get("duration", 0.0))


func world_lease(lid: int, target: Variant, source: Variant, definition: BuffDefinition, duration: float) -> void:
	_events.append(["lease", lid, unit(target), unit(source), String(definition.buff_id), duration])


func removed(lid: int) -> void:
	_events.append(["release", lid])


func event(name: StringName, payload: CombatEventPayload) -> void:
	world_event(name, payload.event_id, payload.parent_event_id, payload.source, payload.target)


func world_event(name: StringName, event_id: int, parent_id: int, source: Variant, target: Variant) -> void:
	_events.append([String(name), event_id, parent_id, unit(source), unit(target)])


func rule(key: StringName, payload: CombatEventPayload) -> void:
	world_rule(key, payload.event_id, payload.source, payload.target)


func world_rule(key: StringName, event_id: int, source: Variant, target: Variant) -> void:
	_events.append(["rule", String(key), event_id, unit(source), unit(target)])


func loot(action, item) -> void:
	_events.append(["loot", String(action), item.code, item.rarity_tier])


func end_step() -> void:
	count += _events.size()
	var digest := HashingContext.new()
	digest.start(HashingContext.HASH_SHA256)
	digest.update(var_to_bytes(_events))
	_hashes.append_array(digest.finish())
	_records.append(JSON.stringify(_events, "", true, true))
	_events.clear()


func save(path: String) -> Error:
	var proof := FileAccess.open(path + ".events", FileAccess.WRITE)
	if proof == null:
		return FileAccess.get_open_error()
	proof.store_buffer(_hashes)
	proof.flush()
	if proof.get_error() != OK:
		return proof.get_error()
	var events := FileAccess.open(path + ".events.jsonl", FileAccess.WRITE)
	if events == null:
		return FileAccess.get_open_error()
	for row in _records:
		events.store_line(row)
	events.flush()
	return events.get_error()
