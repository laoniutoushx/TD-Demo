class_name CombatBatchKernel
extends "res://System/combat/prepared_skill_hits.gd"
const CombatCoverage = preload("res://System/combat/combat_coverage.gd")

const ScreenHealthBars = preload("res://Components/health_bar/screen_health_bars.gd")
var _units: Array[BaseUnit] = []
var _amounts := PackedFloat64Array()
var _watched_bars: Array = []
var _trusted_cues := false
var _checked_sinks := false
var _quiet_controls := false
static var _cohort_stuns := CombatRuntime.has(&"cohort-stuns")
static var _quiet_near := CombatRuntime.has(&"quiet-near-strikes")
static var _native_insert := CombatRuntime.has(&"native-stun-insert")
static var _joined_holds := CombatRuntime.has(&"joined-holds")
static var _packed_holds := CombatRuntime.has(&"packed-holds")
var _quiet_status := false
var _packed_count := 0
class StunPage:
	var actors: Array[Enemy] = []
	var durations := PackedFloat64Array()

	func reserve(rows: int) -> void:
		if rows > actors.size():
			actors.resize(rows)
			durations.resize(rows)


# Main-thread submit is synchronous. Each nested cast borrows a distinct
# page and clears its actor references before returning to its caller.
static var _pages: Array[StunPage] = []
var _page: StunPage
var _pending_count := 0
var _owner_id := 0
var _pending_definition: BuffDefinition
var _inserted := 0
static var _native_resume := CombatRuntime.has(&"native-stun-resume")
static var _quiet_strikes := CombatRuntime.has(&"quiet-strikes")
var _strike_base := 0.0
var _strike_pen := 0.0
var _strike_text: FloatingTextSystem
var _strike_hits := 0
var _strike_ready := false
var _cohort_battle: Object
var _cohort_group: StringName
var _cohort_hits := 0
var _isolated_stun := false
const Crowd = preload("res://System/unit_system/crowd_vat.gd")


var strike_system: VFXSystem
var strike_play: Callable
var strike_definition: Resource


## Cue generation consumes RNG before each hit. Never pre-roll the next target.
func submit(targets: Array[BaseUnit], impact: BuffDefinition, before_hit: Callable,
		after_first: Callable, trusted_cues := false) -> void:
	_trusted_cues = trusted_cues
	_checked_sinks = false
	_batch_enabled = true
	_isolated_stun = false
	if impact != null and _buffs != null and impact.controls.size() == 1:
		_buffs.reserve_timed_controls(targets.size())
	if _native_insert and impact != null:
		_owner_id = get_instance_id()
		_page = StunPage.new() if _pages.is_empty() else _pages.pop_back()
		_page.reserve(maxi(1024, targets.size()))
	var first := true
	var page: VFXSystem.StrikeBatch
	var remaining := targets.size()
	var index := 0
	while index < targets.size():
		var target := targets[index]
		index += 1
		remaining -= 1
		if not is_instance_valid(target):
			continue
		# A repeated actor must see its first lock. A custom actor may run
		# script even in the liveness or position getter used by the cue.
		if _pending_count > 0 and (target.get_script() != Enemy or (target as Enemy)._pending_stun_owner == _owner_id):
			_commit_stuns(true)
		if not target.is_alive():
			continue
		if strike_play.is_valid() and is_instance_valid(strike_system) and strike_system.is_inside_tree() and not strike_system.is_queued_for_deletion():
			if (_strike_ready and _quiet_status and _native_insert and _native_resume and _joined_holds
					and page != null and page == strike_system._strike_write and target.get_script() == Enemy
					and (target as Enemy)._ap == null and (target as Enemy).runtime.vitals != null):
				var committed := _submit_parked(targets, index - 1, impact, page)
				if committed > 0:
					index += committed - 1
					remaining -= committed - 1
					continue
			var ground := target.get_world_position()
			var sky := ground + Vector3(randf_range(-0.4, 0.4), strike_definition.sky_height, randf_range(-0.4, 0.4))
			if page == null or page != strike_system._strike_write:
				page = strike_system.reserve_strike_cues(strike_play, remaining + 1)
			var row := page.count
			page.targets[row] = target.get_instance_id()
			page.ground[row] = ground
			page.sky[row] = sky
			page.impact[row] = ground + Vector3.UP * target._height * 0.5
			page.count += 1
			strike_system._cue_write_index += 1
			if Pressure.enabled:
				Pressure.count("staggered_cues_requested")
				Pressure.peak("staggered_cue_backlog", strike_system._cue_write_index - strike_system._cue_read_index)
		else:
			before_hit.call(target)
		var alive := _strike_ready and _try_quiet_strike(target)
		# The quiet hit checked the live actor, immunities, defenses, observers
		# and stacking groups. No script boundary occurs before this reservation.
		if alive and not first and impact != null and _joined_holds and _quiet_status and _native_insert and _native_resume:
			var stamp := Pressure.begin() if Pressure.profile_scale_work else -1
			var actor := target as Enemy
			var id := actor.get_instance_id()
			var mover := actor._mover
			if (actor._ap == null and mover.range_bound and mover.pose_authority
					and _buffs.use_timed_store and not _buffs._timed.by_target.has(id)
					and _buffs.control_service._registered_units.has(id)
					and mover.get_script() == PathCorridorMover and not mover.locomotion_updated.has_connections()
					and (not mover.animation_sink.is_valid() or mover.animation_sink == actor._on_locomotion_updated)):
				var crowd := actor.crowd_control_transition.get_object() as Crowd
				if (crowd != null and crowd.get_script() == Crowd and actor.crowd_control_transition == crowd._transition
						and crowd._parked.has(actor) and actor.anim_idle == crowd._control_clip
						and _queue_stun(impact, actor, true)):
					_cohort_battle._event_serial += 1
					_cohort_hits += 1
					Pressure.end("fullscreen_buff_acquire", stamp)
					continue
			Pressure.end("fullscreen_buff_acquire", stamp)
		if not alive:
			if _pending_count > 0:
				_commit_stuns(true)
			alive = hit(target)
		if alive and impact != null and _buffs != null and is_instance_valid(target) and target.is_alive():
			# External control, rule or animation callbacks can synchronously cast.
			var started := Pressure.begin() if Pressure.profile_scale_work else -1
			if _checked_sinks and _quiet_controls and not _isolated_stun:
				_isolated_stun = BuffService.is_isolated_control(impact) and impact.controls[0] == &"CanMove"
				if _cohort_stuns and _isolated_stun:
					_prepare_cohort(impact)
			if _prepared != null and _can_defer_control(target):
				var ordinary: bool = ControlService.direct_movement and target.get_script() == Enemy and target.clazz is EnemyResource
				if (_native_insert and _strike_ready and ordinary and _queue_stun(impact, target as Enemy)):
					_cohort_battle._event_serial += 1
					_cohort_hits += 1
				elif _try_immediate_stun(impact, target, ordinary):
					# The only status consumer would advance this serial without
					# dispatching. Keep it interleaved with individual damage IDs.
					_cohort_battle._event_serial += 1
					_cohort_hits += 1
					if _native_resume and (target as Enemy)._mover._held_in_range:
						var store := _buffs._timed
						var row: int = store.by_target[target.get_instance_id()]
						store.cohort_crowds[row] = (target as Enemy).crowd_control_transition.get_object()
						store.cohort_actors[row] = target
						store.resume_prefix = _resume_stuns
				else:
					_buffs.apply_prepared_stun(impact, _prepared, target, ordinary)
			else:
				if _pending_count > 0:
					_commit_stuns(false)
				_flush_notifications()
				apply_impact(target, impact)
				if started >= 0 and Pressure.profile_strike:
					Pressure.strike_mark(&"control_fallback", started)
			Pressure.end("fullscreen_buff_acquire", started)
		if first:
			_flush_notifications()
			after_first.call(target)
			first = false
	_flush_notifications()
	if _page != null:
		_pages.append(_page)
		_page = null
	if _packed_count > 0:
		Pressure.peak("packed_holds", _packed_count)
	if _inserted > 0:
		Pressure.peak("native_stun_inserts", _inserted)
	if _strike_hits > 0:
		Pressure.peak("quiet_strikes", _strike_hits)
		Pressure.peak("batch_damage_commits", _commits)
		Pressure.peak("scratch_hits_per_cast", _commits)
	if _cohort_hits > 0:
		Pressure.peak("cohort_stuns", _cohort_hits)
		Pressure.peak("timed_control_slots", _buffs._timed.by_lease.size())


# A built-in cue page and a validated isolated movement lock are required.
# All observers are checked again after script returns from a barrier.
func _submit_parked(targets: Array[BaseUnit], offset: int, impact: BuffDefinition,
		page: VFXSystem.StrikeBatch) -> int:
	if (not _trusted_cues or not _isolated_stun or not _checked_sinks or impact == null
			or not PathCorridorMover.native_holds or PathCorridorMover.advancing_ranges != 0
			or not _buffs.use_timed_store or _buffs._timeline == null or _buffs._expiry_display_depth != 0
			or _buffs.control_service.control_changed.has_connections()
			or _prepared.validated_definition != impact or _prepared.validation_epoch != _buffs._asset_validation_epoch
			or _prepared.validation_owner_id != _buffs.get_instance_id()
			or (_strike_text != null and not _strike_text.normal_budget_full())):
		return 0
	var first := targets[offset] as Enemy
	var crowd := first.crowd_control_transition.get_object() as Crowd
	if (crowd == null or crowd.get_script() != Crowd or not crowd._native_clips or crowd.native_rows == null
			or crowd._control_duration <= 0.0 or not crowd.native_rows.has_method(&"strike_span")):
		return 0
	if _pending_count > 0:
		_commit_stuns(true)
	var audio := -1
	if is_instance_valid(SOS.main) and SOS.main.config.sound_volume > 0.0:
		audio = int(CommonUtil._sfx_throttle.get(BaseUnit.DAMAGE_CONTACT_AUDIO, 0)) + 35
	var store := _buffs._timed
	var snapshots := []
	var now := _buffs._combat_time
	var stop := mini(targets.size(), offset + page.targets.size() - page.count)
	for at in range(offset, stop):
		var enemy := targets[at] as Enemy
		if (not is_instance_valid(enemy) or enemy.get_script() != Enemy or not enemy.is_inside_tree()
				or enemy.is_queued_for_deletion() or not enemy.is_in_group(&"enemy")):
			break
		var id := enemy.get_instance_id()
		var asset := enemy.clazz as EnemyResource
		if (id <= 0 or id >= ControlService.FLAT_LEASE_BASE or _buffs._groups.has(id)
				or (_strike_text != null and _strike_text._bucket_channels.has(id))
				or not enemy._is_logic_alive or enemy._enemy_flags != 0 or enemy._boss_enraged_flag
				or enemy._control_block_mask & (BaseUnit.CTRL_NO_DAMAGE | BaseUnit.CTRL_NO_MAGIC_DAMAGE)
				or enemy.has_meta(&"invulnerable") or enemy.has_meta(&"magic_immune")
				or enemy.health_changed.has_connections() or enemy.hud_state_changed.has_connections()
				or not enemy.take_damage_callback_list.is_empty() or asset == null or asset.get_script() != EnemyResource
				or asset.is_boss or asset.population_weight >= 2 or enemy.runtime == null
				or enemy.runtime.defense_mask != 0 or not enemy.runtime.temporary_shields.is_empty()
				or not _buffs.can_install_cohort(id) or not crowd._slots.has(enemy)
				or not crowd._parked.has(enemy) or crowd._controlled.has(enemy) or not crowd._rates.has(enemy)
				or is_instance_valid(enemy._ap) or not enemy.immune_tags.is_empty()
				or enemy.current_state != Enemy.EnemyState.WALKING or enemy.anim_idle != crowd._control_clip
				or enemy.crowd_control_transition != crowd._transition):
			break
		var controls: ControlService.UnitControls = _buffs.control_service._registered_units[id]
		var mover := enemy._mover
		if (controls.movement_transition != enemy._apply_movement_control or not is_instance_valid(mover)
				or mover.get_script() != PathCorridorMover or not mover.range_bound or not mover.pose_authority
				or mover.locomotion_updated.has_connections() or not mover._last_emitted_moving
				or (mover.animation_sink.is_valid() and mover.animation_sink != enemy._on_locomotion_updated)):
			break
		var window: float = _buffs._hard_control_windows.get(id, -1.0)
		if window >= 0.0 and now >= window and now < window + BuffService.CONTROL_RESIST_WINDOW[0]:
			break
		snapshots.append({"id": id, "element": enemy.defense_element_type, "resistance": enemy.magic_resistance,
			"max_hp": enemy.max_health, "limit": enemy.max_hit_hp_ratio, "incoming": enemy.damage_taken_mult,
			"layered": enemy.use_layered_defense, "slot": crowd._slots[enemy], "pose_slot": mover.pose_slot,
			"control_resist": asset.hard_control_resist, "height": enemy._height})
	if snapshots.is_empty():
		return 0
	var config := {
		"timeline": _buffs._timeline, "vitals": first.runtime.vitals, "profile": Pressure.enabled,
		"leases": _buffs._leases, "first_lease": _buffs._next_lease_id, "group_deadlines": BuffService._group_deadlines,
		"now": now, "cutoff": now + BuffService.CONTROL_DURATION_CAP[0],
		"audio": audio, "damage": _strike_base, "pen": _strike_pen,
		"elements": DamageTypeMatrix._matrix, "duration": impact.duration,
		"resistance": BuffService.ENEMY_RESISTANCE[0],
		"clip": 2 if crowd._hold_last else 1, "rate": Vector2(-crowd._clock / crowd._control_duration, 1.0 / crowd._control_duration),
		"sky_height": strike_definition.sky_height}
	var cues := {"count": page.count, "targets": page.targets, "ground": page.ground, "sky": page.sky, "impact": page.impact}
	var stats: Vector4i = crowd.native_rows.strike_span(snapshots, cues, config)
	if Pressure.enabled:
		Pressure.add_usec(&"damage_resolution", stats.y)
		Pressure.add_usec(&"fullscreen_buff_acquire", stats.z)
		if Pressure.profile_strike:
			Pressure.strike_usec.native_damage = int(Pressure.strike_usec.get("native_damage", 0)) + stats.y
			Pressure.strike_usec.native_control = int(Pressure.strike_usec.get("native_control", 0)) + stats.z
			Pressure.strike_usec.native_timeline = int(Pressure.strike_usec.get("native_timeline", 0)) + stats.w
	var n := stats.x
	if n == 0:
		return 0
	_buffs.install_timed_controls(impact, _prepared, _cohort_group, targets, offset, config.durations, n)
	for i in n:
		var enemy := targets[offset + i] as Enemy
		crowd._controlled[enemy] = crowd._rates[enemy]
		crowd._rates[enemy] = config.rate
		enemy._control_block_mask |= BaseUnit.CTRL_NO_MOVE
		enemy.pre_state = Enemy.EnemyState.WALKING
		enemy.current_state = Enemy.EnemyState.STUN
		enemy._crowd_control_pose_pending = false
		var mover := enemy._mover
		mover._held_in_range = true
		mover._resume_pending = false
		mover._has_motion_sample = false
		mover._smoothed_speed = 0.0
		mover._last_emitted_speed = 0.0
		mover._last_emitted_desired = 0.0
		mover._last_emitted_moving = false
		mover._last_emitted_can_move = false
		var index: int = store.by_lease[_buffs._next_lease_id - n + i]
		store.cohort_actors[index] = enemy
		store.cohort_crowds[index] = crowd
		if CombatCoverage.active: CombatCoverage.add_event("hits", CombatCoverage.identity(enemy))
		_units.append(enemy)
	page.targets = cues.targets
	page.ground = cues.ground
	page.sky = cues.sky
	page.impact = cues.impact
	page.count = cues.count
	_amounts.append_array(config.amounts)
	if Pressure.proof != null:
		var serial := _buffs._next_lease_id - n
		for i in n:
			var actor := targets[offset + i]
			Pressure.proof.hit(_source.get_ref(), actor, config.amounts[i], false)
			Pressure.proof.lease(serial + i, actor.get_instance_id(), _prepared.instance_id, impact, config.durations[i])
	store.resume_prefix = _resume_stuns
	PathCorridorMover.callback_revision += n
	_cohort_battle._event_serial += n * 2
	strike_system._cue_write_index += n
	_commits += n
	_strike_hits += n
	_cohort_hits += n
	_packed_count += n
	_inserted += n
	if Pressure.enabled:
		Pressure.count_work(&"native_strike_hits", n)
		Pressure.count_work(&"damaging_hits", n)
		Pressure.count_work(&"staggered_cues_requested", n)
		Pressure.peak("staggered_cue_backlog", strike_system._cue_write_index - strike_system._cue_read_index)
	return n


func _try_immediate_stun(impact: BuffDefinition, target: BaseUnit, ordinary: bool) -> bool:
	if _pending_count > 0:
		_commit_stuns(false)
	return _cohort_battle != null and ordinary and _buffs.try_cohort_stun(impact, _prepared, target, _cohort_group)


func _queue_stun(impact: BuffDefinition, enemy: Enemy, checked_hit := false) -> bool:
	var id := enemy.get_instance_id()
	if (_page == null or enemy._pending_stun_owner == _owner_id or id <= 0 or id >= ControlService.FLAT_LEASE_BASE
			or not enemy.is_in_group(&"enemy") or enemy.is_queued_for_deletion()
			or not enemy.immune_tags.is_empty() or (not checked_hit and enemy.is_magic_immune())
			or _buffs.control_service._target_caps.has(id) or _buffs._expiry_display_depth > 0
			or _prepared.validated_definition != impact or _prepared.validation_epoch != _buffs._asset_validation_epoch
			or _prepared.validation_owner_id != _buffs.get_instance_id()):
		return false
	var controls: ControlService.UnitControls = _buffs.control_service._registered_units[id]
	if controls.movement_transition != enemy._apply_movement_control or controls.move_generation != 0:
		return false
	var now := _buffs._combat_time
	var window: float = _buffs._hard_control_windows.get(id, -1.0)
	if window >= 0.0 and now >= window and now < window + BuffService.CONTROL_RESIST_WINDOW[0]:
		return false
	var configured: float = enemy.clazz.hard_control_resist
	var resistance := clampf(configured, 0.0, 0.95) if configured >= 0.0 else BuffService.ENEMY_RESISTANCE[0]
	var duration := minf(impact.duration * (1.0 - resistance), (now + BuffService.CONTROL_DURATION_CAP[0]) - now)
	if duration < 0.0:
		return false
	_pending_definition = impact
	if Pressure.proof != null:
		Pressure.proof.lease(_buffs._next_lease_id + _pending_count, id, _prepared.instance_id, impact, duration)
	_page.actors[_pending_count] = enemy
	_page.durations[_pending_count] = duration
	enemy._pending_stun_owner = _owner_id
	_pending_count += 1
	return true


func _commit_stuns(separate_timer: bool) -> void:
	var started := Pressure.begin() if separate_timer and Pressure.profile_scale_work else -1
	var mark := Time.get_ticks_usec() if Pressure.profile_strike else -1
	var store := _buffs._timed
	if _buffs.acquire_timed_control_batch(_pending_definition, _prepared, _cohort_group, _page.actors, _page.durations, _pending_count):
		if mark >= 0:
			mark = Pressure.strike_mark(&"native_insert", mark)
		_inserted += _pending_count
		if _native_resume:
			store.resume_prefix = _resume_stuns
		var token := _buffs._next_lease_id - _pending_count
		var packed := _packed_holds and PathCorridorMover.native_holds and PathCorridorMover.advancing_ranges == 0
		var previous: Crowd
		var joined := false
		var rate := Vector2.ZERO
		var clip := 0
		for index in _pending_count:
			var enemy := _page.actors[index]
			_page.actors[index] = null
			enemy._pending_stun_owner = 0
			var crowd := enemy.crowd_control_transition.get_object() as Crowd
			var mover := enemy._mover
			if packed and _joined_holds and previous != crowd:
				previous = crowd
				joined = crowd._native_clips and crowd.native_rows.has_method(&"hold_clip") and crowd._control_duration > 0.0
				if joined:
					rate = Vector2(-crowd._clock / crowd._control_duration, 1.0 / crowd._control_duration)
					clip = 2 if crowd._hold_last else 1
			# _can_defer_control already checked actor type, clip, movement
			# sink and observers. Near actors keep their actual animation.
			if (packed and enemy._ap == null and mover.range_bound and mover.pose_authority
					and enemy.current_state == Enemy.EnemyState.WALKING and crowd._native_clips
					and crowd._parked.has(enemy) and not crowd._controlled.has(enemy)
					and (crowd.native_rows.hold_clip(crowd._slots[enemy], enemy.get_instance_id(), mover.pose_slot,
						mover.pose_store.generations[mover.pose_slot], clip, rate) if joined else
						mover.pose_store.native.hold_range(mover.pose_slot, mover.pose_store.generations[mover.pose_slot], true))):
				enemy._control_block_mask |= BaseUnit.CTRL_NO_MOVE
				enemy.pre_state = Enemy.EnemyState.WALKING
				enemy.current_state = Enemy.EnemyState.STUN
				enemy._crowd_control_pose_pending = false
				if joined:
					crowd._controlled[enemy] = crowd._rates[enemy]
					crowd._rates[enemy] = rate
				else:
					crowd._transition(enemy, true)
				mover._held_in_range = true
				mover._resume_pending = false
				mover._has_motion_sample = false
				mover._smoothed_speed = 0.0
				# A parked authoritative actor's only permitted animation sink is a no-op.
				if joined and mover._last_emitted_moving:
					mover._last_emitted_speed = 0.0
					mover._last_emitted_desired = 0.0
					mover._last_emitted_moving = false
					mover._last_emitted_can_move = false
					PathCorridorMover.callback_revision += 1
				else:
					mover._emit_locomotion_if_changed(0.0, 0.0, false, false)
				_packed_count += 1
			else:
				enemy._apply_movement_control(false)
			if _native_resume and mover._held_in_range:
				var row: int = store.by_lease[token]
				store.cohort_crowds[row] = crowd
				store.cohort_actors[row] = enemy
			token += 1
		if mark >= 0:
			Pressure.strike_mark(&"apply_poses", mark)
	else:
		for index in _pending_count:
			var enemy := _page.actors[index]
			_page.actors[index] = null
			enemy._pending_stun_owner = 0
			if not _buffs.try_cohort_stun(_pending_definition, _prepared, enemy, _cohort_group):
				# Undo the reserved serial before ordinary status dispatch.
				_cohort_battle._event_serial -= 1
				apply_impact(enemy, _pending_definition)
	_pending_count = 0
	Pressure.end("fullscreen_buff_acquire", started)


# A listener may be installed by the preceding row. Recheck at each boundary.
static func _resume_stuns(service: BuffService, due: Array[int], offset: int) -> int:
	var started := Pressure.expiry_begin()
	var resumed := _resume_checked(service, due, offset)
	Pressure.expiry_end(&"control_callbacks", started)
	return resumed


static func _resume_checked(service: BuffService, due: Array[int], offset: int) -> int:
	if (not PathCorridorMover.native_holds or PathCorridorMover.advancing_ranges != 0
			or service.control_service.control_changed.has_connections() or not ControlService.direct_movement):
		return 0
	var store := service._timed
	var row: int = store.by_lease[due[offset]]
	if not is_instance_valid(store.cohort_crowds[row]):
		return 0
	var crowd := store.cohort_crowds[row] as Crowd
	if (crowd == null or crowd.get_script() != Crowd or not crowd._native_clips
			or not crowd.native_rows.has_method(&"resume_stuns_shared")):
		return 0
	for connection in service.buff_removed.get_connections():
		var callback: Callable = connection.callable
		if connection.flags != 0 or not callback.is_standard() or callback.get_method() != &"_on_service_buff_removed":
			return 0
		var sink := callback.get_object()
		if sink is BuffSystem and sink.get_script() == BuffSystem and sink._service_cue_handles.is_empty():
			continue
		if sink is ActionBar.BuffBarComponent and sink.get_script() == ActionBar.BuffBarComponent:
			if not is_instance_valid(sink._action_bar.active_unit) or not sink._action_bar.active_unit is Enemy:
				continue
		return 0
	var ids := PackedInt64Array()
	var slots := PackedInt32Array()
	var poses := PackedInt32Array()
	var rates := PackedVector2Array()
	var controls := service.control_service
	var seen := {}
	for at in range(offset, due.size()):
		var index: int = store.by_lease.get(due[at], -1)
		if index < 0 or seen.has(index) or store.cohort_crowds[index] != crowd:
			break
		var enemy := store.cohort_actors[index] as Enemy
		var id: int = store.targets[index]
		if (not is_instance_valid(enemy) or enemy.get_script() != Enemy or enemy.get_instance_id() != id
				or store.ids[index] != ControlService.INLINE_MOVE_BASE + id
				or controls._target_caps.get(id) != ControlService.MOVE_CAPABILITY
				or enemy.current_state != Enemy.EnemyState.STUN or not enemy._is_logic_alive
				or enemy.anim_idle != crowd._control_clip or not crowd._slots.has(enemy)
				or not crowd._controlled.has(enemy) or enemy.crowd_control_transition != crowd._transition):
			break
		var unit: ControlService.UnitControls = controls._registered_units.get(id)
		if (unit == null or unit.move_generation <= 0 or unit.move_generation != store.generations[index]
				or unit.movement_transition != enemy._apply_movement_control
				or unit.counts.size() <= ControlService.MOVE_CAPABILITY
				or unit.counts[ControlService.MOVE_CAPABILITY] != 1
				or unit.counts.count(0) != unit.counts.size() - 1):
			break
		var mover := enemy._mover
		if (not is_instance_valid(mover) or mover.get_script() != PathCorridorMover or not mover.range_bound
				or not mover._held_in_range or not mover.pose_authority or mover.locomotion_updated.has_connections()):
			break
		seen[index] = true
		ids.append(id)
		slots.append(crowd._slots[enemy])
		poses.append(mover.pose_slot)
		rates.append(crowd._controlled[enemy])
	var resumed: int = crowd.native_rows.resume_stuns_shared(ids, slots, poses, rates)
	for i in resumed:
		var index: int = store.by_lease[due[offset + i]]
		var enemy := store.cohort_actors[index] as Enemy
		crowd._rates[enemy] = rates[i]
		crowd._controlled.erase(enemy)
		enemy._mover._held_in_range = false
		enemy._mover._resume_pending = true
		enemy._mover._has_motion_sample = false
		enemy._control_block_mask &= ~BaseUnit.CTRL_NO_MOVE
		enemy.pre_state = Enemy.EnemyState.STUN
		enemy.current_state = Enemy.EnemyState.WALKING
		enemy._crowd_control_pose_pending = false
		var id := ids[i]
		var unit: ControlService.UnitControls = controls._registered_units[id]
		unit.counts.fill(0)
		unit.move_generation = 0
		controls._target_caps.erase(id)
		service._hit_traits.erase(id)
		service._burn_cache.erase(id)
		store.erase(index)
	return resumed


func _prepare_cohort(impact: BuffDefinition) -> void:
	if _prepared == null or &"buff" in impact.tags or not ControlService.direct_movement:
		return
	var battle := Resolver._get_active_battle()
	if battle == null or not battle.accepting_events or not battle.use_rule_event_shortcut:
		return
	if not is_instance_valid(SOS.main) or not is_instance_valid(SOS.main.level_controller):
		return
	var level := SOS.main.level_controller._cur_scene as Level
	if not is_instance_valid(level) or level.combat_context != battle:
		return
	var found := false
	for connection in _buffs.buff_applied.get_connections():
		var callback: Callable = connection.callable
		if connection.flags != 0 or not callback.is_standard():
			return
		var sink := callback.get_object()
		if sink is BuffSystem:
			if (found or sink.get_script() != BuffSystem or sink.buff_service != _buffs
					or not sink._service_cue_handles.is_empty()):
				return
			found = true
		elif not sink is ActionBar.BuffBarComponent or sink.get_script() != ActionBar.BuffBarComponent:
			return
	if found:
		_cohort_battle = battle
		_cohort_group = impact.group_id if impact.group_id != &"" else impact.buff_id
		if _quiet_strikes:
			_prepare_quiet_strikes(battle)


func _prepare_quiet_strikes(battle: Object) -> void:
	var source := _source.get_ref() as BaseUnit
	if (source == null or not source.action_damage_callback_list.is_empty()
			or source.spell_crit_chance > 0.0 or Resolver.damage_trace.is_valid()
			or battle.damage_monitor.is_valid() or battle.resolve_buff_service() != _buffs
			or float(battle.global_stats.get(&"origination_dual_curse_mult", 0.0)) > 0.0
			or battle.rules.observes_normal_damage(source, null)
			or battle.rules._by_unit_event.has(&"on_damage_dealt")):
		return
	_strike_text = SystemUtil.floating_text_system
	if _strike_text != null and _strike_text.get_script() != FloatingTextSystem:
		return
	_strike_base = maxf(_damage, 0.0) * maxf(source.damage_dealt_mult, 0.0)
	_strike_pen = source.magic_pen
	_quiet_status = (_packed_holds and not battle.rules._by_event.has(&"on_status_applied")
		and not battle.rules._by_unit_event.has(&"on_status_applied"))
	for bar in _watched_bars:
		if not is_instance_valid(bar) or bar._action_bar.active_unit is Enemy:
			_quiet_status = false
	_strike_ready = true


# Between callbacks, the built-in sky cue only records its two RNG draws and
# enqueues a visual. Return to the ordered resolver before any observable hit.
func _try_quiet_strike(target: BaseUnit) -> bool:
	var started := Pressure.begin() if Pressure.enabled and Pressure.damage_depth == 0 else -1
	if Pressure.CpuDetail.damage: Pressure.CpuDetail.push("quiet_strike")
	var accepted := _commit_quiet_strike(target)
	if Pressure.CpuDetail.damage: Pressure.CpuDetail.pop()
	Pressure.end("damage_resolution", started)
	return accepted


func _commit_quiet_strike(target: BaseUnit) -> bool:
	if target.get_script() != Enemy:
		return false
	var enemy := target as Enemy
	var id := enemy.get_instance_id()
	if (enemy._enemy_flags != 0 or enemy._boss_enraged_flag or not enemy.clazz is EnemyResource
			or enemy.clazz.is_boss or enemy.clazz.population_weight >= 2
			or enemy.is_queued_for_deletion() or not enemy.is_inside_tree()
			or enemy.health_changed.has_connections() or enemy.hud_state_changed.has_connections()
			or not enemy.take_damage_callback_list.is_empty() or enemy.runtime.defense_mask != 0
			or not enemy.runtime.temporary_shields.is_empty() or enemy.is_magic_immune()
			or enemy.health_recove_rate_factor > 0.0 or enemy.health_regen_pct > 0.0
			or _buffs._groups.has(id) or (_strike_text != null and not _strike_text.normal_damage_saturated(id))
			or not enemy.damage_contact_silent()):
		return false
	var amount := _strike_base * maxf(enemy.damage_taken_mult, 0.0) * DamageTypeMatrix.get_multiplier(0, enemy.defense_element_type)
	if enemy.use_layered_defense or not is_zero_approx(enemy.magic_resistance):
		amount = Resolver.magic_after_resistance(amount, enemy.magic_resistance, _strike_pen)
	if enemy.max_hit_hp_ratio > 0.0 and enemy.max_health > 0.0:
		amount = minf(amount, enemy.max_health * enemy.max_hit_hp_ratio)
	var hp := enemy.runtime.health
	if not (amount > 0.0 and amount < hp):
		return false
	if Pressure.proof != null:
		Pressure.proof.hit(_source.get_ref(), enemy, amount, false)
	enemy.runtime.health = clampf(hp - amount, 0.0, enemy.max_health)
	_units.append(enemy)
	_amounts.append(amount)
	_cohort_battle._event_serial += 1
	_commits += 1
	_strike_hits += 1
	if CombatCoverage.active: CombatCoverage.add_event("hits", CombatCoverage.identity(enemy))
	Pressure.count("damaging_hits")
	return true


func _can_defer_control(target: BaseUnit) -> bool:
	if not _checked_sinks or not _quiet_controls or not _isolated_stun or not target is Enemy:
		return false
	var enemy := target as Enemy
	if not _quiet_status:
		for bar in _watched_bars:
			if not is_instance_valid(bar) or bar._is_active_target(target):
				return false
	if enemy.clazz == null or enemy.clazz.is_boss or enemy.clazz.population_weight >= 2:
		return false
	var id := enemy.get_instance_id()
	if (not _buffs.use_timed_store or _buffs._groups.has(id) or _buffs._timed.by_target.has(id)
			or not _buffs.control_service._registered_units.has(id)):
		return false
	var crowd := enemy.crowd_control_transition.get_object() as Crowd
	if crowd == null or enemy.anim_idle != crowd._control_clip or enemy._mover.get_script() != PathCorridorMover:
		return false
	if _cohort_battle != null and (enemy.get_script() != Enemy or crowd.get_script() != Crowd
			or enemy.crowd_control_transition != crowd._transition
			or (enemy._mover.animation_sink.is_valid() and enemy._mover.animation_sink != enemy._on_locomotion_updated)):
		return false
	if not crowd._parked.has(enemy):
		if not _quiet_near or _cohort_battle == null or not _quiet_animation(enemy, crowd):
			return false
	elif not enemy._mover.pose_authority or enemy._ap != null:
		return false
	if enemy._mover.locomotion_updated.has_connections():
		if enemy._mover.native_holds:
			return false
		for connection in enemy._mover.locomotion_updated.get_connections():
			if connection.callable != enemy._on_locomotion_updated:
				return false
	if _quiet_status:
		return true
	var battle := Resolver._get_active_battle()
	return battle != null and not battle.rules.has_listeners(&"on_status_applied", null, target)


# Full near actors still play the original controller action synchronously.
# A manual mixer may catch up on play. Only skeletal tracks with no external
# observers can advance without re-entering combat.
func _quiet_animation(enemy: Enemy, crowd: Crowd) -> bool:
	var player := enemy._ap
	var controller := enemy._anim_controller
	return (player != null and player.get_script() == null and controller != null
		and controller.get_script() == UnitAnimationController and controller._ap == player
		and enemy.current_state == Enemy.EnemyState.WALKING and not enemy.crowd_defers_control_pose
		and enemy._stun_anim_handle.is_empty() and controller._action_stack.is_empty()
		and not controller._has_tree and not controller._dead_locked
		and not controller._stun_lod and enemy._at == null
		and enemy.restore_crowd_visual == crowd._restore and crowd._control_duration > 0.0
		and player.has_animation(crowd._control_clip)
		and not player.animation_started.has_connections()
		and not player.animation_changed.has_connections()
		and not player.current_animation_changed.has_connections()
		and (not controller._in_manual_lod or controller._loco_lod_accum <= 0.0
			or _quiet_mixer(player, controller, crowd._control_clip)))


func _quiet_mixer(player: AnimationPlayer, controller: UnitAnimationController, clip: StringName) -> bool:
	if (player.mixer_applied.has_connections() or player.mixer_updated.has_connections()
			or player.caches_cleared.has_connections() or player.get_blend_time(player.current_animation, clip) > 0.0):
		return false
	for link in player.animation_finished.get_connections():
		if link.flags != 0 or link.callable != controller._on_ap_animation_finished:
			return false
	for name in [clip, player.current_animation]:
		if name == &"":
			continue
		if not player.has_animation(name):
			return false
		var animation := player.get_animation(name)
		for i in animation.get_track_count():
			var kind := animation.track_get_type(i)
			if kind != Animation.TYPE_POSITION_3D and kind != Animation.TYPE_ROTATION_3D and kind != Animation.TYPE_SCALE_3D:
				return false
	return true


func _can_group_controls() -> bool:
	if _buffs == null or _buffs.control_service.control_changed.has_connections():
		return false
	_watched_bars.clear()
	for connection in _buffs.buff_applied.get_connections():
		var listener: Callable = connection.callable
		if listener.get_method() != &"_on_service_buff_applied":
			return false
		if listener.get_object() is ActionBar.BuffBarComponent:
			_watched_bars.append(listener.get_object())
		elif not listener.get_object() is BuffSystem:
			return false
	return true


func _flush_notifications() -> void:
	if _pending_count > 0:
		_commit_stuns(true)
	_cohort_battle = null
	_strike_ready = false
	_quiet_status = false
	_isolated_stun = false
	_checked_sinks = false
	if _units.is_empty():
		return
	var units := _units
	var amounts := _amounts
	_units = []
	_amounts = PackedFloat64Array()
	if Pressure.profile_scale_work:
		Pressure.count("damage_batch_flushes")
		Pressure.peak("damage_batch_size", units.size())
	SignalBus.damage_batch.emit(units, amounts)


func _commit_simple(target: BaseUnit, battle: Object, pos: Vector3, amount: float) -> void:
	var mark := Time.get_ticks_usec() if Pressure.profile_strike else -1
	if battle.damage_monitor.is_valid() or target.health_changed.has_connections() or not _only_batch_sinks(target):
		_flush_notifications()
		super._commit_simple(target, battle, pos, amount)
		return
	if mark >= 0:
		mark = Pressure.strike_mark(&"sinks", mark)
	if Pressure.proof != null:
		Pressure.proof.hit(_source.get_ref(), target, amount, false)
	target.runtime.health = clampf(target.health - amount, 0.0, target.max_health)
	if target.effects_changed.is_valid() and (target.health_recove_rate_factor > 0.0 or target.health_regen_pct > 0.0):
		target.effects_changed.call(target)
	_result.health_damage = amount
	_units.append(target)
	_amounts.append(amount)
	if mark >= 0:
		mark = Pressure.strike_mark(&"health", mark)
	target.notify_damage_resolved(_ctx, amount, true, pos)
	if mark >= 0:
		mark = Pressure.strike_mark(&"feedback", mark)
	# Even the shortcut increments the event serial.
	battle.prepare_rule_only_event(&"on_damage_dealt", _ctx.source, target, true)
	if Pressure.enabled:
		Pressure.peak("batch_damage_commits", _commits + 1)
	if mark >= 0:
		Pressure.strike_mark(&"rule", mark)


func _only_batch_sinks(target: BaseUnit) -> bool:
	if target.hud_state_changed.has_connections():
		for connection in target.hud_state_changed.get_connections():
			var listener: Callable = connection.callable
			if connection.flags != 0:
				return false
			if listener.get_method() == &"refresh_vitals" and listener.get_object() == target.effects_changed.get_object():
				continue
			if not listener.get_object() is ScreenHealthBars or listener.get_method() != &"_on_unit_hud_state_changed":
				return false
	if _checked_sinks:
		return true
	var monitor: Callable = SignalBus.get_meta(&"pressure_damage_listener", Callable())
	for connection in SignalBus.unit_take_damage.get_connections():
		var listener: Callable = connection.callable
		if listener != monitor and not (listener.get_object() is ScreenHealthBars and listener.get_method() == &"_on_unit_take_damage"):
			return false
	if _trusted_cues:
		_checked_sinks = true
		_quiet_controls = _can_group_controls()
	return true
