extends RefCounted

const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
var distances := PackedFloat64Array()
var cursors := PackedInt32Array()
var positions := PackedVector3Array()
var ahead_cursors := PackedInt32Array()
var directions := PackedVector3Array()
var active_effects := PackedByteArray()
var native: Variant
var corridor: BakedPathData
var speeds := PackedFloat64Array()
var lanes := PackedFloat64Array()
var looks := PackedFloat64Array()
var valid := PackedByteArray()
var revision := 0
var direct := false
var ranges := false
var _range_owner: WeakRef
var sparse := "--sparse-effects" in OS.get_cmdline_user_args()
var _effects_slots := {}


func watch_effects(unit: Enemy) -> void:
	if sparse:
		unit.effects_changed = refresh_effects
		unit.hud_state_changed.connect(refresh_effects)
		refresh_effects(unit)


func unwatch_effects(unit: Enemy) -> void:
	if sparse:
		unit.effects_changed = Callable()
		if unit.hud_state_changed.is_connected(refresh_effects):
			unit.hud_state_changed.disconnect(refresh_effects)
		_effects_slots.erase(unit)


func refresh_effects(unit: BaseUnit) -> void:
	if ranges and unit is Enemy and unit._mover.range_bound:
		unit._mover.restore_motion()
	if ((unit.mana_recove_rate_factor > 0.0 and unit.mana < unit.max_mana)
			or (unit.health < unit.max_health and (unit.health_recove_rate_factor > 0.0 or unit.health_regen_pct > 0.0))):
		_effects_slots[unit] = true
	else:
		_effects_slots.erase(unit)



func _init() -> void:
	if "--native-corridor" in OS.get_cmdline_user_args():
		var descriptor := ProjectSettings.globalize_path("res://.godot/native-flight/flight_step.gdextension")
		if "--stage" in OS.get_cmdline_user_args():
			descriptor = descriptor.replace("native-flight/", "native-flight-stage/")
		if FileAccess.file_exists(descriptor):
			GDExtensionManager.load_extension(descriptor)
			if ClassDB.class_exists(&"TDCorridor"):
				native = ClassDB.instantiate(&"TDCorridor")
				direct = native.has_method(&"advance_sparse") and "--pose-authority" in OS.get_cmdline_user_args()
				ranges = direct and sparse and native.has_method(&"commit_range") and "--native-ranges" in OS.get_cmdline_user_args()


func add(mover: PathCorridorMover) -> void:
	revision += 1
	corridor = null
	distances.append(mover.progress)
	cursors.append(mover._seg_cursor)
	positions.append(mover._sampled_pos)
	ahead_cursors.append(mover._seg_cursor)
	directions.append(mover._sampled_steer)
	active_effects.append(1)


func remove(i: int, last: int) -> void:
	revision += 1
	corridor = null
	distances[i] = distances[last]
	cursors[i] = cursors[last]
	positions[i] = positions[last]
	ahead_cursors[i] = ahead_cursors[last]
	directions[i] = directions[last]
	active_effects[i] = active_effects[last]
	ahead_cursors.resize(last)
	directions.resize(last)
	active_effects.resize(last)
	distances.resize(last)
	cursors.resize(last)
	positions.resize(last)


func advance(units: Array[Enemy], delta: float, unregister: Callable) -> void:
	var moved := 0
	var effects := 0
	var predicted := PackedVector3Array()
	var events := PackedInt32Array()
	var next_event := -1
	var quiet_count := 0
	var epoch := revision
	var used := 0
	var stats_version := -1
	var stats_owner: Object
	var global_effects := false
	if native != null:
		if corridor == null:
			for actor in units:
				if is_instance_valid(actor) and actor._mover._baked_path != null:
					var p: BakedPathData = actor._mover._baked_path
					if p.is_valid_path() and native.configure(p.points, p.rights, p.tangents, p.cum_lengths, p.total_length, units.size()):
						corridor = p
						_range_owner = weakref(actor._get_combat_context()) if ranges and actor._get_combat_context() != null else null
						speeds.resize(units.size())
						lanes.resize(units.size())
						looks.resize(units.size())
						valid.resize(units.size())
						valid.fill(0)
					break
		if corridor != null:
			if direct:
				events = native.advance_sparse(delta)
				next_event = events.size() - 1
			else:
				predicted = native.advance(delta)
	var predictions_ready := corridor != null and (direct or not predicted.is_empty())
	var remaining := units.size()
	var in_ranges := 0
	var allow_range := false
	var range_version := -1
	while remaining > 0:
		if ranges and predictions_ready and epoch == revision:
			if range_version != PathCorridorMover.callback_revision:
				range_version = PathCorridorMover.callback_revision
				var owner: Object = _range_owner.get_ref() if _range_owner != null else null
				allow_range = _range_owner == null or owner != null
				if owner != null:
					var values: Dictionary = owner.global_stats
					allow_range = values.get(&"slow_armor_erode", 0.0) <= 0.0 and values.get(&"crisis_slow_boost", 0.0) <= 0.0
			var first := events[next_event] + 1 if next_event >= 0 else 0
			if allow_range and remaining > first:
				var left: int = native.commit_range(remaining - 1, first) + 1
				in_ranges += remaining - left
				remaining = left
				if remaining == 0:
					break
		remaining -= 1
		var i := remaining
		if i >= units.size():
			continue
		var unit := units[i]
		if not is_instance_valid(unit) or not unit.is_inside_tree() or not unit.is_alive():
			unregister.call(unit)
			continue
		if ranges and unit._mover.range_bound:
			unit._mover.restore_motion()
			distances[i] = unit._mover.progress
		var quiet := direct and (next_event < 0 or events[next_event] != i)
		if direct and not quiet:
			next_event -= 1
		var ready := revision == epoch and predictions_ready and valid[i] != 0
		if revision == epoch and predictions_ready:
			valid[i] = 0
		if not unit._sim_active:
			continue
		if unit._enemy_flags != 0 or unit.current_state != Enemy.EnemyState.WALKING:
			stats_version = -1
			range_version = -1
			unit.step_managed_physics(delta)
			continue
		var started := -1
		if sparse:
			# In-place dictionary edits are legal in callbacks.
			var owner := unit._get_combat_context()
			if stats_owner != owner or stats_version != PathCorridorMover.callback_revision:
				stats_owner = owner
				stats_version = PathCorridorMover.callback_revision
				global_effects = false
				if owner != null:
					var values: Dictionary = owner.global_stats
					global_effects = (float(values.get(&"slow_armor_erode", 0.0)) > 0.0
						or float(values.get(&"crisis_slow_boost", 0.0)) > 0.0)
			if global_effects or _effects_slots.has(unit) or unit._crisis_slow_lease != null or unit.has_meta(&"wave_jammer"):
				started = Pressure.begin()
				effects += 1
				unit._tick_enemy_effects(delta)
				stats_version = -1
				range_version = -1
				Pressure.end("enemy_effects_tick", started)
		else:
			started = Pressure.begin()
			# Direct property writes and in-place card edits can happen in earlier
			# unit callbacks. Revalidate eligibility in original simulation order.
			var battle := unit._get_combat_context()
			var requires_tick := (unit._crisis_slow_lease != null or unit.has_meta(&"wave_jammer")
				or (unit.mana_recove_rate_factor > 0.0 and unit.mana < unit.max_mana)
				or (unit.health < unit.max_health and (unit.health_recove_rate_factor > 0.0 or unit.health_regen_pct > 0.0)))
			if not requires_tick and battle != null:
				var stats: Dictionary = battle.global_stats
				requires_tick = (float(stats.get(&"slow_armor_erode", 0.0)) > 0.0
					or float(stats.get(&"crisis_slow_boost", 0.0)) > 0.0)
			active_effects[i] = int(requires_tick)
			if requires_tick:
				effects += 1
				unit._tick_enemy_effects(delta)
			Pressure.end("enemy_effects_tick", started)
		if i >= units.size() or units[i] != unit or not is_instance_valid(unit) or not unit.is_inside_tree():
			continue
		if unit.current_state != Enemy.EnemyState.WALKING:
			unit.step_managed_motion(delta)
			continue
		started = Pressure.begin() if not quiet else -1
		var mover := unit._mover
		var path: BakedPathData = mover._baked_path
		var speed := maxf(unit.move_speed, unit.base_move_speed * 0.35)
		if path == null or not path.is_valid_path() or not mover._has_motion_sample:
			mover.step(delta, speed, true, true)
		elif revision == epoch and corridor == path and predictions_ready:
			speed = maxf(speed, 0.0)
			if ready and distances[i] == mover.progress and speeds[i] == speed and lanes[i] == mover.lane_offset and looks[i] == mover.look_ahead_distance:
				distances[i] += delta * speed
				mover.progress = distances[i]
				valid[i] = 1
				var committed := false
				if quiet and mover.pose_authority and mover.native_revision >= 0:
					var state: Vector3 = native.commit_quiet(i, mover.native_revision)
					if state.z >= 0.0:
						mover.native_revision += 1
						mover.native_moved = true
						mover._cached_yaw = state.x
						mover._smoothed_speed = state.y
						mover._seg_cursor = int(state.z)
						quiet_count += 1
						committed = true
				if not committed:
					if direct:
						mover.restore_motion()
						var row: PackedVector3Array = native.sample_row(i)
						mover._sampled_pos = row[0]
						mover._sampled_steer = row[1]
						mover._seg_cursor = int(row[2].x)
					else:
						mover._sampled_pos = predicted[i * 3]
						mover._sampled_steer = predicted[i * 3 + 1]
						mover._seg_cursor = int(predicted[i * 3 + 2].x)
					mover.commit_sample(delta, speed, speed, mover._sampled_pos + Vector3.UP * mover.v_offset)
					if direct and revision == epoch and mover.pose_authority and mover.progress == distances[i]:
						_bind_motion(i, mover, unit)
				used += 1
				moved += 1
			else:
				mover.step(delta, speed, true, true)
				if revision == epoch and mover._baked_path == corridor:
					distances[i] = mover.progress
					speeds[i] = speed
					lanes[i] = mover.lane_offset
					looks[i] = mover.look_ahead_distance
					native.sync_row(i, distances[i], speed, lanes[i], looks[i])
					valid[i] = 1
					if direct and mover.pose_authority:
						_bind_motion(i, mover, unit)
		else:
			# External snaps and path changes take effect before sampling.
			distances[i] = mover.progress + delta * maxf(speed, 0.0)
			var distance := clampf(distances[i], 0.0, path.total_length)
			var ahead := minf(distance + maxf(mover.look_ahead_distance, 0.25), path.total_length)
			var lengths := path.cum_lengths
			var last := path.points.size() - 2
			var cursor := clampi(mover._seg_cursor, 0, last)
			while cursor < last and lengths[cursor + 1] < distance:
				cursor += 1
			while cursor > 0 and lengths[cursor] > distance:
				cursor -= 1
			cursors[i] = cursor
			var next := clampi(ahead_cursors[i], cursor, last)
			while next < last and lengths[next + 1] < ahead:
				next += 1
			while next > cursor and lengths[next] >= ahead:
				next -= 1
			ahead_cursors[i] = next
			positions[i] = _point(path, cursor, distance, mover.lane_offset)
			var direction := _point(path, next, ahead, mover.lane_offset) - positions[i]
			direction.y = 0.0
			if direction.length_squared() <= 0.0004:
				direction = path.tangents[next]
				direction.y = 0.0
			directions[i] = direction.normalized() if direction.length_squared() > 0.0001 else Vector3.FORWARD
			mover._sampled_steer = directions[i]
			mover._sampled_pos = positions[i]
			positions[i].y += mover.v_offset
			mover.progress = distances[i]
			mover._seg_cursor = cursors[i]
			mover.commit_sample(delta, speed, maxf(speed, 0.0), positions[i])
			moved += 1
		if started >= 0:
			Pressure.end("enemy_mover_step", started)
	if direct:
		Pressure.peak("native_quiet_rows", quiet_count + in_ranges)
		Pressure.peak("native_range_rows", in_ranges)
		moved += in_ranges
		used += in_ranges
	Pressure.peak("kernel_moved", moved)
	Pressure.peak("native_corridor_rows", used)
	Pressure.peak("kernel_effect_ticks", effects)


func _bind_motion(i: int, mover: PathCorridorMover, unit: Enemy) -> void:
	var turn := mover.turn_speed if mover.turn_speed > 0.0 else PathCorridorMover.DEFAULT_TURN_SPEED
	var params := PackedFloat64Array([mover.v_offset, turn, mover.finish_ratio,
		mover._last_emitted_speed, mover._cached_yaw, mover._smoothed_speed])
	if (ranges and unit._sim_active and unit.current_state == Enemy.EnemyState.WALKING
			and not _effects_slots.has(unit) and unit._crisis_slow_lease == null and not unit.has_meta(&"wave_jammer")
			and unit._get_combat_context() == (_range_owner.get_ref() if _range_owner != null else null)
			and speeds[i] == maxf(unit.move_speed, unit.base_move_speed * 0.35)
			and lanes[i] == mover.lane_offset and looks[i] == mover.look_ahead_distance):
		var dir := mover.get_move_direction()
		params.append_array(PackedFloat64Array([mover._seg_cursor, dir.x, dir.y, dir.z]))
	mover.native_revision = native.bind_motion(i, mover.pose_store.native, mover.pose_slot,
		mover._cached_scale, params, mover.use_model_front)
	mover.range_bound = params.size() == 10 and mover.native_revision >= 0


func _point(path: BakedPathData, idx: int, distance: float, lane: float) -> Vector3:
	var start := path.cum_lengths[idx]
	var span := path.cum_lengths[idx + 1] - start
	var t := clampf((distance - start) / span, 0.0, 1.0) if span > 0.0001 else 0.0
	var center := path.points[idx].lerp(path.points[idx + 1], t)
	var right := path.rights[idx].lerp(path.rights[idx + 1], t)
	return center + (right.normalized() if right.length_squared() > 0.0001 else path.rights[idx]) * lane
