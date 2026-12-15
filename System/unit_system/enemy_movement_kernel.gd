extends RefCounted

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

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
var _rows := 0
var capacity_growths := 0
var revision := 0
var direct := false
var ranges := false
var preserve_ranges := CombatRuntime.has(&"preserve-ranges")
var vitals: Object
const Bars = preload("res://Components/health_bar/screen_health_bars.gd")


func _regen_hud() -> Object:
	var links := SignalBus.unit_take_damage.get_connections()
	if links.size() != 1:
		return null
	var cb: Callable = links[0].callable
	var bar := cb.get_object()
	if (links[0].flags != 0 or not is_instance_valid(bar) or bar.get_script() != Bars
			or not bar._coalesce_hud or cb != Callable(bar, &"_on_unit_take_damage")):
		return null
	return bar


var range_effects := false
var regen_ranges := false
var _range_owner: WeakRef
var incremental := false
var _advancing := false
var _pruning := -1
var corridor_builds := 0
var sparse := CombatRuntime.has(&"sparse-effects")

# Mutually exclusive routing buckets. A row with several flags is charged
# once to the first condition that actually prevents contiguous submission.
enum Route { RANGE, REVISION, CROSSING, SPEED, FINISH, GLOBAL, INACTIVE, SPECIAL, HELD, NEAR, EFFECT, REBIND, OTHER }
const ROUTES := ["range", "revision", "crossing", "speed", "finish", "global", "inactive", "special", "held", "near", "effect", "rebind", "other"]
var route_samples := {}
var route_totals := PackedInt64Array()
var route_cost := PackedInt64Array()
var _route_rows := PackedInt64Array()
var _route_us := PackedInt64Array()


func _begin_routes() -> void:
	if route_totals.is_empty():
		for array in [route_totals, route_cost, _route_rows, _route_us]:
			array.resize(ROUTES.size())
	_route_rows.fill(0)
	_route_us.fill(0)


func _end_routes() -> void:
	var tick := Engine.get_physics_frames()
	var sample := {}
	for i in ROUTES.size():
		route_totals[i] += _route_rows[i]
		route_cost[i] += _route_us[i]
		if _route_rows[i] or _route_us[i]:
			sample[ROUTES[i]] = [_route_rows[i], _route_us[i]]
	route_samples[tick] = sample


func route_report() -> Dictionary:
	var cost := {}
	for i in route_totals.size():
		cost[ROUTES[i]] = {"rows": route_totals[i], "us": route_cost[i]}
	return {"totals": cost, "ticks": route_samples}



var _effects_slots := {}
const PoseStore = preload("res://System/unit_system/enemy_pose_store.gd")
var _scene_samples: PoseStore
# Priority rendering of an elite does not imply a gameplay callback.
const PASSIVE_FLAGS := Enemy.FLAG_IS_ELITE | Enemy.FLAG_REGEN_AFFIX



func watch_effects(unit: Enemy) -> void:
	if sparse:
		unit.effects_changed = refresh_effects
		unit.watch_vitals(unit.system_vitals_signal(), refresh_vitals)
		refresh_effects(unit)


func unwatch_effects(unit: Enemy) -> void:
	unit._mover.release_scene_sample()
	if sparse:
		unit.effects_changed = Callable()
		if unit._system_vitals_changed.is_connected(refresh_vitals):
			unit._system_vitals_changed.disconnect(refresh_vitals)
		if unit.hud_state_changed.is_connected(refresh_vitals):
			unit.watch_vitals(unit.hud_state_changed, refresh_vitals, false)
		_effects_slots.erase(unit)


func refresh_effects(unit: BaseUnit) -> void:
	if ranges and unit is Enemy and unit._mover.range_bound:
		if not preserve_ranges or not _preserve_prediction(unit):
			unit._mover.restore_motion()
	refresh_vitals(unit)


# Regeneration and identical speed writes do not change a movement row.
# Between sweeps the current native progress is authoritative. Replacing
# speed there keeps prediction and pose bound, even for a whole aura exit.
# Mid-sweep edits must invalidate the pending prediction immediately.
func _preserve_prediction(unit: Enemy) -> bool:
	if corridor == null:
		return false
	var i: int = unit._sim_row
	if i < 0 or i >= _rows or not valid[i]:
		return false
	# Compare the raw values before the locomotion floor is applied. A
	# change to base speed alone can cross the pantheon threshold.
	_sync_slow_status(i, unit)
	var speed := maxf(unit.move_speed, unit.base_move_speed * 0.35)
	if speeds[i] == speed:
		return true
	var mover := unit._mover
	if _advancing or speed < 0.0:
		return false
	if not mover._held_in_range and (not mover.pose_authority or unit._ap != null
			or not mover.native_holds or unit.get_script() != Enemy or mover.locomotion_updated.has_connections()
			or mover.animation_sink != unit._on_locomotion_updated):
		return false
	speeds[i] = speed
	distances[i] = mover.pose_store.native.distance_at(mover.pose_slot)
	native.sync_row(i, distances[i], speed, lanes[i], looks[i])
	return true


func _sync_slow_status(i: int, unit: Enemy) -> void:
	if vitals == null or unit.runtime.vitals != vitals:
		return
	var h: int = unit.runtime.vitals_handle
	native.bind_actor(i, h)
	vitals.sync_speed(h, unit.move_speed, unit.base_move_speed)


func refresh_vitals(unit: BaseUnit) -> void:
	# A HUD refresh alone does not invalidate a native movement prediction.
	var active := ((unit.mana_recove_rate_factor > 0.0 and unit.mana < unit.max_mana)
			or (unit.health < unit.max_health and (unit.health_recove_rate_factor > 0.0 or unit.health_regen_pct > 0.0)))
	# The affix only heals missing HP. Burn and dispel are still checked on every
	# wounded tick, including the first tick after an arbitrarily small hit.
	if regen_ranges and unit is Enemy and unit._enemy_flags & Enemy.FLAG_REGEN_AFFIX and unit.health < unit.max_health:
		active = true
	if active == _effects_slots.has(unit):
		return
	if ranges and unit is Enemy and unit._mover.range_bound:
		if range_effects:
			if not _mark_effects(unit._mover, active):
				unit._mover.restore_motion()
		elif active:
			unit._mover.restore_motion()
	if active:
		_effects_slots[unit] = true
	else:
		_effects_slots.erase(unit)



func _mark_effects(mover: PathCorridorMover, active: bool) -> bool:
	return mover.pose_store.native.mark_effects(mover.pose_slot, mover.pose_store.generations[mover.pose_slot], active)


func _init() -> void:
	if not CombatRuntime.has(&"native-corridor"):
		return
	native = ClassDB.instantiate(&"TDCorridor")
	direct = CombatRuntime.has(&"pose-authority")
	incremental = direct and CombatRuntime.has(&"incremental-corridor")
	ranges = direct and sparse and CombatRuntime.has(&"native-ranges")
	range_effects = ranges and CombatRuntime.has(&"range-effects")
	regen_ranges = range_effects and CombatRuntime.has(&"regen-ranges")


# Keep the allocated capacity independent of the dense live prefix.
# Swapping the tail out must not resize ten PackedArrays during a kill chain.
func reserve_rows(capacity: int) -> void:
	if capacity <= distances.size():
		return
	distances.resize(capacity)
	cursors.resize(capacity)
	positions.resize(capacity)
	ahead_cursors.resize(capacity)
	directions.resize(capacity)
	active_effects.resize(capacity)
	speeds.resize(capacity)
	lanes.resize(capacity)
	looks.resize(capacity)
	valid.resize(capacity)
	if incremental and native.has_method(&"reserve_rows"):
		native.reserve_rows(capacity)


func add(mover: PathCorridorMover) -> void:
	var row := _rows
	if row == distances.size():
		capacity_growths += 1
		reserve_rows(maxi(64, row * 2))
	# A boss can summon during the reverse sweep. The snapshot ends at
	# the old tail, so appending changes none of the pending indices or
	# their predictions. The new unit first advances on the next tick.
	if incremental and corridor != null and native.append_row(row):
		Pressure.count("corridor_in_tick_append" if _advancing else "corridor_append")
	else:
		revision += 1
		corridor = null
	_rows += 1
	valid[row] = 0
	speeds[row] = 0.0
	lanes[row] = 0.0
	looks[row] = 0.0
	distances[row] = mover.progress
	cursors[row] = mover._seg_cursor
	positions[row] = mover._sampled_pos
	ahead_cursors[row] = mover._seg_cursor
	directions[row] = mover._sampled_steer
	active_effects[row] = 1


func remove(i: int, last: int) -> void:
	# During the reverse sweep the tail has already committed. Pruning the
	# current dead row does not move any pending row. Other reentrant
	# removals invalidate the prediction epoch as before.
	var pruning := _advancing and i == _pruning
	if incremental and (not _advancing or pruning) and corridor != null and native.remove_row(i, last):
		if not pruning:
			revision += 1
		speeds[i] = speeds[last]
		lanes[i] = lanes[last]
		looks[i] = looks[last]
		valid[i] = valid[last]
		Pressure.count("corridor_remove")
		if last == 0:
			corridor = null
			_range_owner = null
	else:
		revision += 1
		corridor = null
	distances[i] = distances[last]
	cursors[i] = cursors[last]
	positions[i] = positions[last]
	ahead_cursors[i] = ahead_cursors[last]
	directions[i] = directions[last]
	active_effects[i] = active_effects[last]
	valid[last] = 0
	_rows = last


func advance(units: Array[Enemy], delta: float, unregister: Callable) -> void:
	_advancing = true
	PathCorridorMover.advancing_ranges += 1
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
			for index in _rows:
				var actor := units[index]
				if is_instance_valid(actor) and actor._mover._baked_path != null:
					var p: BakedPathData = actor._mover._baked_path
					if p.is_valid_path() and native.configure(p.points, p.rights, p.tangents, p.cum_lengths, p.total_length, _rows):
						corridor_builds += 1
						Pressure.count("corridor_configure")
						corridor = p
						_range_owner = weakref(actor._get_combat_context()) if ranges and actor._get_combat_context() != null else null
						valid.fill(0)
					break
		if corridor != null:
			if direct:
				events = native.advance_sparse(delta)
				next_event = events.size() - 1
			else:
				predicted = native.advance(delta)
	var predictions_ready := corridor != null and (direct or not predicted.is_empty())
	var remaining := _rows
	var in_ranges := 0
	var flagged := 0
	var stopped := 0
	var global_ticks := 0
	var unbound := 0
	var serviced_ticks := 0
	var allow_range := false
	var erosion := 0.0
	var crisis_active := false
	var range_version := -1
	var healed := 0
	var hud: Object
	var can_heal: bool = vitals != null and range_effects and vitals.has_method(&"commit_motion")
	var frame_hud := _regen_hud() if can_heal else null
	var profile := Pressure.sample_damage_sources
	var routed := -1
	var route_time := 0
	if profile:
		_begin_routes()
	while remaining > 0:
		if profile:
			if routed >= 0:
				_route_us[routed] += Time.get_ticks_usec() - route_time
				routed = -1
			route_time = Time.get_ticks_usec()
		if ranges and predictions_ready and epoch == revision:
			if range_version != PathCorridorMover.callback_revision:
				range_version = PathCorridorMover.callback_revision
				var owner: Object = _range_owner.get_ref() if _range_owner != null else null
				allow_range = _range_owner == null or owner != null
				hud = frame_hud if _range_owner == null else null
				if owner != null:
					var values: Dictionary = owner.global_stats
					var erode := float(values.get(&"slow_armor_erode", 0.0))
					var crisis := float(values.get(&"crisis_slow_boost", 0.0))
					erosion = erode * (1.0 + float(values.get(&"slow_armor_erode_bonus", 0.0))) * delta
					crisis_active = crisis > 0.0 and owner.is_population_crisis(0.60)
					allow_range = can_heal or (erode <= 0.0 and crisis <= 0.0)
					if (allow_range and can_heal and values.get(&"burn_blocks_regen", 0.0) <= 0.0):
						hud = frame_hud
			var first := events[next_event] + 1 if next_event >= 0 else 0
			if allow_range and remaining > first:
				var left: int
				if can_heal:
					var eligible := {}
					if is_instance_valid(hud):
						for actor: Enemy in _effects_slots:
							if not is_instance_valid(actor):
								continue
							var row: int = actor._sim_row
							if row < first or row >= remaining or units[row] != actor:
								continue
							if (not actor.is_inside_tree() or actor.is_queued_for_deletion()
									or actor.get_script() != Enemy or actor.health_changed.has_connections()
									or actor.hud_state_changed.has_connections() or actor.has_meta(&"regen_dispelled")
									or actor.has_meta(&"wave_jammer") or actor._enemy_flags & ~4
									or not actor._sim_active or not actor._is_logic_alive or actor.burn_blocks_regen):
								continue
							var id := actor.get_instance_id()
							if hud.states.has(id):
								eligible[row] = id
					var recovered := {}
					var span: Vector2i = vitals.commit_motion(native, remaining - 1, first, eligible,
						recovered, erosion, crisis_active)
					if not recovered.is_empty():
						hud._dirty_ids.merge(recovered, true)
					left = span.x + 1
					healed += span.y
					effects += span.y
					serviced_ticks += span.y
				else:
					left = native.commit_range(remaining - 1, first) + 1
				in_ranges += remaining - left
				if profile:
					_route_rows[Route.RANGE] += remaining - left
					_route_us[Route.RANGE] += Time.get_ticks_usec() - route_time
				remaining = left
				if remaining == 0:
					break
		remaining -= 1
		var i := remaining
		if i >= _rows:
			continue
		var unit := units[i]
		if profile:
			if not is_instance_valid(unit) or not unit._sim_active or not unit.is_alive():
				routed = Route.INACTIVE
			elif epoch != revision or not predictions_ready:
				routed = Route.REVISION
			elif not allow_range:
				routed = Route.GLOBAL
			elif unit._enemy_flags & ~PASSIVE_FLAGS or (not regen_ranges and unit._enemy_flags & Enemy.FLAG_REGEN_AFFIX):
				routed = Route.SPECIAL
			elif unit.current_state != Enemy.EnemyState.WALKING:
				routed = Route.HELD
			elif not unit._mover.pose_authority and not unit._mover.range_bound:
				routed = Route.NEAR
			elif not unit._mover.range_bound:
				routed = Route.REBIND
			elif next_event >= 0 and events[next_event] == i:
				match native.event_reason(i):
					1: routed = Route.FINISH
					2: routed = Route.CROSSING
					3: routed = Route.SPEED
					_: routed = Route.REBIND
			elif _effects_slots.has(unit):
				routed = Route.EFFECT
			else:
				routed = Route.OTHER
			_route_rows[routed] += 1
			route_time = Time.get_ticks_usec()
		if not is_instance_valid(unit) or not unit.is_inside_tree() or not unit.is_alive():
			if next_event >= 0 and events[next_event] == i:
				next_event -= 1
			_pruning = i
			unregister.call(unit)
			_pruning = -1
			continue
		# A flagged row stopped commit_range before motion. Keep the authoritative
		# pose live while vitals and their synchronous callbacks run in actor order.
		var serviced := false
		if (range_effects and allow_range and predictions_ready and revision == epoch and unit._mover.range_bound
				and unit._sim_active and _effects_slots.has(unit)
				and (unit._enemy_flags & ~PASSIVE_FLAGS) == 0
				and (regen_ranges or (unit._enemy_flags & Enemy.FLAG_REGEN_AFFIX) == 0)
				and (next_event < 0 or events[next_event] != i)):
			var tick_start := Pressure.begin()
			unit._tick_enemy_effects(delta)
			Pressure.end("enemy_effects_tick", tick_start)
			stats_version = -1
			range_version = -1
			effects += 1
			serviced = true
			serviced_ticks += 1
			if i >= _rows or units[i] != unit or not is_instance_valid(unit) or not unit.is_inside_tree():
				continue
			if revision == epoch and unit._mover.range_bound and native.commit_after_effects(i):
				in_ranges += 1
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
		var flags := unit._enemy_flags & ~Enemy.FLAG_IS_ELITE
		var regen_row := regen_ranges and flags == Enemy.FLAG_REGEN_AFFIX
		if (flags != 0 and not regen_row) or unit.current_state != Enemy.EnemyState.WALKING:
			if Pressure.sample_damage_sources:
				flagged += int(unit._enemy_flags != 0)
				stopped += int(unit.current_state != Enemy.EnemyState.WALKING)
			stats_version = -1
			range_version = -1
			if serviced:
				unit.step_managed_motion(delta)
			else:
				unit.step_managed_physics(delta)
			continue
		var started := -1
		if Pressure.sample_damage_sources and not unit._mover.pose_authority:
			unbound += 1
		if serviced:
			pass
		elif sparse:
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
			if Pressure.sample_damage_sources and global_effects:
				global_ticks += 1
			if regen_row or global_effects or _effects_slots.has(unit) or unit._crisis_slow_lease != null or unit.has_meta(&"wave_jammer"):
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
		if i >= _rows or units[i] != unit or not is_instance_valid(unit) or not unit.is_inside_tree():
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
					var point := mover._sampled_pos
					if unit._enemy_flags & Enemy.FLAG_IS_ELITE or (unit._enemy_flags != 0 and not mover.pose_authority):
						point.y += mover.v_offset
					else:
						point += Vector3.UP * mover.v_offset
					mover.commit_sample(delta, speed, speed, point)
					if direct and revision == epoch and mover.progress == distances[i]:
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
					if direct:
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
	if profile:
		if routed >= 0:
			_route_us[routed] += Time.get_ticks_usec() - route_time
		_end_routes()
	if direct:
		Pressure.peak("native_quiet_rows", quiet_count + in_ranges)
		Pressure.peak("native_range_rows", in_ranges)
		moved += in_ranges
		used += in_ranges
	Pressure.peak("kernel_moved", moved)
	Pressure.peak("native_corridor_rows", used)
	Pressure.peak("kernel_effect_ticks", effects)
	if Pressure.sample_damage_sources:
		Pressure.count_work(&"motion_rows", _rows)
		Pressure.count_work(&"motion_flags", flagged)
		Pressure.count_work(&"motion_stopped", stopped)
		Pressure.count_work(&"motion_global", global_ticks)
		Pressure.count_work(&"motion_scene", unbound)
		Pressure.count_work(&"motion_active_vitals", _effects_slots.size())
		Pressure.count_work(&"motion_effect_ticks", effects)
		Pressure.count_work(&"motion_serviced", serviced_ticks)
		Pressure.count_work(&"motion_ranges", in_ranges)
		Pressure.count_work(&"motion_quiet", quiet_count)
	if healed > 0 and Pressure.enabled:
		Pressure.count_work(&"native_regen_ticks", healed)
	PathCorridorMover.advancing_ranges -= 1
	_advancing = false


func _bind_motion(i: int, mover: PathCorridorMover, unit: Enemy) -> void:
	if not mover.pose_authority:
		var body := (unit as Variant) as Node3D
		if (not ranges or not preserve_ranges or not sparse or not direct or unit.get_script() != Enemy
				or mover.get_script() != PathCorridorMover or (mover.pose_store != null and not mover.scene_sample)
				or body == null or body.is_local_transform_notification_enabled()):
			return
		if not mover.scene_sample:
			if _scene_samples == null:
				_scene_samples = PoseStore.new()
				_scene_samples.reserve(256)
			mover.pose_store = _scene_samples
			mover.pose_slot = _scene_samples.attach(body, mover.progress)
			mover.scene_sample = true
	var turn := mover.turn_speed if mover.turn_speed > 0.0 else PathCorridorMover.DEFAULT_TURN_SPEED
	var params := PackedFloat64Array([mover.v_offset, turn, mover.finish_ratio,
		mover._last_emitted_speed, mover._cached_yaw, mover._smoothed_speed])
	if (ranges and unit._sim_active and unit.current_state == Enemy.EnemyState.WALKING
			and (range_effects or not _effects_slots.has(unit)) and unit._crisis_slow_lease == null and not unit.has_meta(&"wave_jammer")
			and unit._get_combat_context() == (_range_owner.get_ref() if _range_owner != null else null)
			and speeds[i] == maxf(unit.move_speed, unit.base_move_speed * 0.35)
			and lanes[i] == mover.lane_offset and looks[i] == mover.look_ahead_distance):
		var dir := mover.get_move_direction()
		params.append_array(PackedFloat64Array([mover._seg_cursor, dir.x, dir.y, dir.z]))
	var silent: bool = (params.size() == 10 and mover.pose_authority and mover.native_holds and unit._ap == null
		and unit.get_script() == Enemy and mover.animation_sink == unit._on_locomotion_updated)
	mover.native_revision = native.bind_motion(i, mover.pose_store.native, mover.pose_slot,
		mover._cached_scale, params, mover.use_model_front, mover if silent else null, unit if mover.scene_sample else null, unit._enemy_flags == 0)
	mover.range_bound = params.size() == 10 and mover.native_revision >= 0
	if mover.range_bound:
		_sync_slow_status(i, unit)
	if range_effects and mover.range_bound and not _mark_effects(mover, _effects_slots.has(unit)):
		mover.restore_motion()


func _point(path: BakedPathData, idx: int, distance: float, lane: float) -> Vector3:
	var start := path.cum_lengths[idx]
	var span := path.cum_lengths[idx + 1] - start
	var t := clampf((distance - start) / span, 0.0, 1.0) if span > 0.0001 else 0.0
	var center := path.points[idx].lerp(path.points[idx + 1], t)
	var right := path.rights[idx].lerp(path.rights[idx + 1], t)
	return center + (right.normalized() if right.length_squared() > 0.0001 else path.rights[idx]) * lane
