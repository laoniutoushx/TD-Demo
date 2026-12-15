extends RefCounted
const CombatCoverage = preload("res://System/combat/combat_coverage.gd")

const CpuDetail = preload("res://System/combat/cpu_detail.gd")
## Numeric submission for authored pulses whose script views may receive
## synchronous damage signals. World resolves the columns and RNG. The
## canonical resolver owns health notification, logical death and triggers.
const Compiler = preload("res://System/combat/native_damage_command.gd")
const Resolver = preload("res://System/damage_system/damage_resolver.gd")
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
const Observation = preload("res://System/combat/view_observation.gd")
const CHUNK := 64 # Temporary storage only. Never postpones work to another tick.
var _compiler := Compiler.new()
var _ids: Array = []
var _order: Array
var _cursor := 0
var _pulse: Variant
var _skill: Skill
var _source: BaseUnit
var _battle: Object
var _buffs: BuffService
var _value := 0.0
var _element := -1
var _visited: Dictionary
var _affected: Array
var _area := false
var _serial := false
var _splash: DamageCtx
var _world: Variant
var _index: SpatialUnitIndex
var _may_skip_normal := false
var _captured := false
var _quiet_allowed := false
var _quiet_damage := false
var _critical_filter := -1
var _floating: FloatingTextSystem
var _collect_survivors := false


# A fresh context owns the exact per-effect lineage, category and
# modifiers. It can escape to an observer only on the final hit.
class EffectPulse:
	var ctx: DamageCtx

	func prepare(_skill: Variant, _source: Object, target: Object, _value: float, _element: int) -> void:
		ctx.target = target


var _one := [0]
var _reuse_effect := false
var _apply_source := true
# Optional reference implementation supplied only by the M4 fixture.
static var curse_reference: Callable


func expiry_hit(ctx: DamageCtx, h: int) -> bool:
	_apply_source = false
	var consumed := effect_hits(ctx, [h], 0)
	_apply_source = true
	return consumed == 1


var _effect_bonus := 0.0
var _percent := 0.0
var _base := 0.0


func effect_hits(ctx: DamageCtx, members: Array, first: int, ratio := 0.0, base := 0.0, one := false) -> int:
	var effect := EffectPulse.new()
	effect.ctx = ctx
	if one:
		_one[0] = members[first]
		members = _one
		first = 0
		if _reuse_effect and _battle.accepting_events and _source == ctx.source:
			_pulse = effect
			var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
			Pressure.damage_depth += 1
			if CpuDetail.damage: CpuDetail.push("batch")
			var done := _consume_order(members, 0, Vector3.ZERO, -1, 0, _effect_bonus)
			if CpuDetail.damage: CpuDetail.pop()
			Pressure.damage_depth -= 1
			Pressure.end("damage_resolution", started)
			_pulse = null
			_reuse_effect = done == 1 and effect.ctx != null and _world.alive(members[0])
			return maxi(0, done)
	_percent = ratio
	_base = base
	var consumed := captured(ctx, members, first, effect, null, ctx.damage)
	_percent = 0.0
	_reuse_effect = one and consumed == 1 and effect.ctx != null and _world.alive(members[0])
	return consumed


# A wave must finish damage, status and presentation for one member before
# moving to the next. Return false only when no damage command was consumed.
func wave_hit(index: SpatialUnitIndex, h: int, ctx: DamageCtx, service: BuffService, buff: BuffDefinition) -> bool:
	if index.existing_proxy(h) != null or not index._world.is_node_free(h) or not index._world.alive(h):
		return false
	var survivors := []
	_affected = survivors
	_collect_survivors = true
	var done := effect_hits(ctx, [h], 0)
	_collect_survivors = false
	_affected = []
	if not survivors.is_empty() and buff != null and service != null:
		service.acquire_impact_batch(buff, ctx.source, survivors, index)
	return done == 1


func impact(pulse: Variant, skill: Skill, source: BaseUnit, targets: Array, value: float,
		element: int, survivors: Array) -> int:
	pulse.prepare(skill, source, null, value, element)
	_collect_survivors = true
	_affected = survivors
	var consumed := captured(pulse.ctx, targets, 0, pulse, skill, value)
	_collect_survivors = false
	_affected = []
	return consumed


# A checked-out scratch object is never shared across synchronous hits.
func clear_references() -> void:
	_order = []
	_affected = []
	_visited = {}
	_pulse = null
	_skill = null
	_source = null
	_battle = null
	_buffs = null
	_world = null
	_index = null
	_floating = null
	_splash = null
	_compiler.rng = null


func _eligible(target: BaseUnit, world: Object) -> bool:
	return (is_instance_valid(target) and target.runtime.vitals_borrowed and target.runtime.vitals == world
		and target.is_alive() and not target.is_queued_for_deletion() and target.is_inside_tree()
		and not target.has_meta(&"invulnerable") and not target.has_meta(&"physical_immune")
		and not target.has_meta(&"magic_immune") and target.runtime.temporary_shields.is_empty()
		and target.runtime.legacy_evasion_rolls.is_empty() and target.take_damage_callback_list.is_empty()
		and not target.hud_state_changed.has_connections() and not target.health_changed.has_connections()
		and _buffs.hit_traits_for_damage(target.get_instance_id()) == 0)


func _authorize(request: RefCounted, world: Object, h: int) -> bool:
	var view := _index.existing_proxy(h)
	if (not is_instance_valid(view) or not view.runtime.vitals_borrowed or view.runtime.vitals != world
			or not view.is_alive() or view.is_queued_for_deletion() or not view.is_inside_tree()
			or view.runtime.vitals_handle != h or view.get_meta(&"_world_proxy", 0) != h
			or view.get(&"world_session") != _battle.session_id):
		return false
	if Observation.bind().is_empty():
		return false
	var mask := Observation.mask(view, _buffs, _battle.rules)
	if mask != 0:
		return false
	return world.observe_view(request, h, _battle.session_id, view.get_instance_id(), mask,
		_effect_bonus > 0 and _buffs.count_distinct_curse_groups(view) >= 2,
		_compiler.command.melt != 1.0 and _buffs.has_active_group(view, &"five_deity_burn"))


func _in_area(unit: BaseUnit, center: Vector3, radius: float) -> bool:
	if _visited.has(unit.get_instance_id()) or unit.player_group == _source.player_group:
		return false
	var p := unit.get_world_position()
	if absf(p.x - center.x) > radius + 3.0 or absf(p.z - center.z) > radius + 3.0:
		return false
	var half := unit._transformed_aabb.size * 0.5
	var offset := (p - center).abs()
	var edge := Vector2(maxf(offset.x - half.x, 0.0), maxf(offset.z - half.z, 0.0))
	return edge.length_squared() <= radius * radius


func submit(pulse: Variant, skill: Skill, source: BaseUnit, targets: Array, first: int,
		value: float, element := -1, radius := -1.0, center := Vector3.ZERO,
		visited := {}, affected: Array = []) -> int:
	_battle = Resolver._get_active_battle()
	if _battle == null or _battle.world == null or not _battle.accepting_events or skill.get_script() != Skill:
		return 0
	_buffs = _battle.resolve_buff_service()
	var world: Object = _battle.world
	_captured = false
	_index = SystemUtil.skill_system.spatial_index
	var target: BaseUnit = _index.resolve_member(targets[first], &"observed_damage") if targets[first] is int else targets[first]
	if _buffs == null or not _eligible(target, world):
		return 0
	pulse.prepare(skill, source, target, value, element)
	if not _compiler.compile(pulse.ctx, _battle, true, true, true):
		return 0
	# External subscribers can change an arbitrary target without changing
	# the source. Process such calls individually at the same boundary.
	_serial = _has_observers()
	_splash = null
	_source = source
	_skill = skill
	_order = targets
	_cursor = first
	_pulse = pulse
	_value = value
	_element = element
	_area = radius >= 0.0
	_visited = visited
	_affected = affected
	_ids.resize(1)
	_ids[0] = target.runtime.vitals_handle
	if not _serial:
		for i in range(first+1, mini(first+CHUNK, targets.size())):
			if targets[i] is int or not is_instance_valid(targets[i]):
				break
			var other := targets[i] as BaseUnit
			if not _eligible(other, world) or (_area and not _in_area(other, center, radius)):
				break
			_ids.append(other.runtime.vitals_handle)
	return _run(world)


# Connections can change outside our code in the same physics step.
# Cache only a proven built-in listener and compare its live identity and
# flags at each new dispatch. A bound callable is never equivalent.
var _safe_listener := Callable()


func _has_observers() -> bool:
	if _battle.damage_monitor.is_valid():
		return true
	var live := SignalBus.unit_take_damage.get_connections()
	if live.is_empty():
		return false
	if live.size() == 1 and live[0].flags == 0 and _safe_listener.is_valid() and live[0].callable == _safe_listener:
		var owner := _safe_listener.get_object()
		if owner.get_script() == preload("res://Components/health_bar/screen_health_bars.gd"):
			if Pressure.enabled:
				Pressure.count("batch_observer_cache_hit")
			return false
	if Pressure.enabled:
		Pressure.count("batch_observer_scan")
	for conn in live:
		var callback: Callable = conn.callable
		var listener := callback.get_object()
		if (conn.flags != 0 or not is_instance_valid(listener)
				or listener.get_script() != preload("res://Components/health_bar/screen_health_bars.gd")
				or callback != Callable(listener, &"_on_unit_take_damage")):
			return true
		_safe_listener = callback
	return false


func splash(ctx: DamageCtx, primary: BaseUnit, origin: Vector3, radius: float, targets: Array, first: int) -> int:
	_battle = Resolver._get_active_battle()
	if _battle == null or _battle.world == null or not _battle.accepting_events:
		return 0
	_buffs = _battle.resolve_buff_service()
	var world: Object = _battle.world
	_captured = false
	_index = SystemUtil.skill_system.spatial_index
	var target: BaseUnit = _index.resolve_member(targets[first], &"observed_damage") if targets[first] is int else targets[first]
	if (_buffs == null or not _eligible(target, world)
			or ctx.damage_source_type != DamageCtx.DamageSourceType.UNIT
			or ctx.damage_type not in [DamageCtx.DamageType.NORMAL, DamageCtx.DamageType.CRITICAL]
			or ctx.resolve_damage_category() not in [DamageCtx.DamageCategory.PHYSICAL, DamageCtx.DamageCategory.MAGICAL, DamageCtx.DamageCategory.PURE]):
		return 0
	# Splash inherits the source's critical multiplier and damage snapshot.
	# No second source roll. Target evasion is still checked in target order.
	var inherited := ctx.damage_type
	ctx.damage_type = DamageCtx.DamageType.NORMAL
	var compiled := _compiler.compile(ctx, _battle, false, true, true)
	ctx.damage_type = inherited
	if not compiled:
		if Pressure.enabled:
			Pressure.count("native_batch_reject_" + String(_compiler.rejected))
		return 0
	_splash = ctx
	_serial = _has_observers()
	_source = ctx.source
	_order = targets
	_cursor = first
	_area = false
	_ids.resize(1)
	_ids[0] = target.runtime.vitals_handle
	if not _serial:
		for i in range(first+1, mini(first+CHUNK, targets.size())):
			if targets[i] is int or not is_instance_valid(targets[i]):
				break
			var other := targets[i] as BaseUnit
			if (other == primary or not _eligible(other, world) or not other.is_targetable()
					or other.get_world_position().distance_to(origin) > radius):
				break
			_ids.append(other.runtime.vitals_handle)
	return _run(world)


# A captured list may contain unbound handles, borrowed views and actors.
# The iterator validates each view before RNG, and stops for any script
# effect that can change eligibility or source stats for the next hit.
func captured(ctx: DamageCtx, targets: Array, first: int, pulse: Variant, skill: Skill,
		value: float, origin := Vector3.ZERO, radius := -1.0, exclude := 0) -> int:
	_battle = Resolver._get_active_battle()
	if _battle == null or _battle.world == null or not _battle.accepting_events:
		return 0
	_buffs = _battle.resolve_buff_service()
	if _buffs == null or _buffs.get_script() != BuffService:
		return 0
	var inherited := ctx.damage_type
	if pulse == null:
		if (ctx.damage_source_type != DamageCtx.DamageSourceType.UNIT
				or inherited not in [DamageCtx.DamageType.NORMAL, DamageCtx.DamageType.CRITICAL]
				or ctx.resolve_damage_category() not in [DamageCtx.DamageCategory.PHYSICAL, DamageCtx.DamageCategory.MAGICAL, DamageCtx.DamageCategory.PURE]):
			return 0
		ctx.damage_type = DamageCtx.DamageType.NORMAL
	var bonus := float(_battle.global_stats.get(&"origination_dual_curse_mult", 0.0))
	var cursed: bool = bonus > 0.0 and _battle.world.has_method(&"resolve_span")
	if Pressure.enabled:
		Pressure.count("batch_compile")
	if CpuDetail.damage: CpuDetail.push("compile")
	var compiled := _compiler.compile(ctx, _battle, pulse != null and _apply_source, true, true, cursed)
	if CpuDetail.damage: CpuDetail.pop()
	ctx.damage_type = inherited
	if not compiled:
		if Pressure.enabled:
			Pressure.count("native_batch_reject_" + String(_compiler.rejected))
		return 0
	if _percent > 0.0:
		if not _battle.world.has_method(&"resolve_span"):
			return 0
		_compiler.set_pre_percent(_base, _percent, ctx.source.runtime.get_spirit_skill_mult())
	_effect_bonus = bonus if cursed else 0.0
	_index = SystemUtil.skill_system.spatial_index
	_world = _battle.world
	_source = ctx.source
	_captured = true
	_area = false
	_pulse = pulse
	_skill = skill
	_value = value
	_element = ctx.attack_element_type if _collect_survivors else -1
	_splash = ctx if pulse == null else null
	_serial = _has_observers()
	_may_skip_normal = (not _serial and _battle.use_rule_event_shortcut
		and not _battle.rules.observes_normal_damage(_source, null)
		and (SystemUtil.floating_text_system == null or SystemUtil.floating_text_system.get_script() == FloatingTextSystem))
	var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
	Pressure.damage_depth += 1
	_floating = SystemUtil.floating_text_system
	_quiet_allowed = _may_skip_normal
	_critical_filter = -1
	if CpuDetail.damage: CpuDetail.push("batch")
	var done := _consume_order(targets, first, origin, radius, exclude, bonus if cursed else 0.0)
	if CpuDetail.damage: CpuDetail.pop()
	Pressure.damage_depth -= 1
	Pressure.end("damage_resolution", started)
	_splash = null
	_pulse = null
	if done < 0:
		push_error("Rejected World membership command")
	return maxi(done, 0)


## Consume an ordered run of native hits. A borrowed view is checked before
## RNG. A synchronous event invalidates the command for the remaining run.
func _consume_order(targets: Array, first: int, origin: Vector3, radius: float, exclude: int, bonus := 0.0) -> int:
	var cursor := first
	var approved := 0
	var result: RefCounted = ClassDB.instantiate(&"TDDamageSpanResult")
	var request: RefCounted = ClassDB.instantiate(&"TDDamageSpanRequest")
	var channels: Dictionary = {} if _floating == null else _floating._bucket_channels
	request.prepare(_compiler.command, _compiler.rng, targets, channels)
	request.area(origin, radius, exclude)
	var visuals: RefCounted = result.visuals
	var multipliers := PackedFloat64Array()
	var limit := targets.size()
	var reference := bonus > 0.0 and curse_reference.is_valid()
	if reference:
		multipliers = curse_reference.call(_buffs, targets, first, bonus)
		limit = first + multipliers.size()
		request.curses(multipliers, first)
	var bits := Observation.bind() if _world.has_method(&"observe_view") else {}
	var mode := 0
	if not bits.is_empty() and _quiet_allowed and Pressure.proof == null and not Pressure.sample_damage_sources and _world.has_method(&"resolve_span"):
		var template: DamageCtx = _splash if _splash != null else _pulse.ctx
		mode = int(bits.SPAN_PRESENT) | int(bits.SPAN_VIEWS)
		if _battle.rules.critical_dispatch_empty(template.is_secondary, template.resolve_damage_category() == DamageCtx.DamageCategory.MAGICAL):
			mode |= int(bits.SPAN_CRIT)
		if not _battle.rules.has_listeners(&"on_shell_broken", _source, null):
			mode |= int(bits.SPAN_SHELL)
		if _splash != null and _splash.damage_type == DamageCtx.DamageType.CRITICAL:
			mode |= int(bits.SPAN_INHERITED)
	while cursor < limit:
		_quiet_damage = _quiet_allowed
		var audible: bool = is_instance_valid(SOS.main) and SOS.main.config.sound_volume > 0.0 and not CommonUtil.audio_throttled(
				BaseUnit.DAMAGE_CONTACT_AUDIO, Time.get_ticks_msec())
		var quiet: bool = not audible and _quiet_damage and (_splash == null or _splash.damage_type == DamageCtx.DamageType.NORMAL) and Pressure.proof == null and not Pressure.sample_damage_sources and (
			_floating == null or _floating.normal_budget_full())
		var consumed: int
		var deferred := mode != 0 and _quiet_damage
		if deferred or bonus > 0.0:
			var options := (mode | (int(bits.SPAN_AUDIO) if audible else 0)) if deferred else 0
			if bonus > 0.0 and not reference:
				options |= int(bits.SPAN_CURSE) if not bits.is_empty() else 32
				request.dual_curses(1.0 + bonus, 1.0)
			var saturated := (_floating == null or _floating.normal_budget_full()) if deferred else quiet
			request.resume(cursor, saturated, approved, options)
			if approved and not _authorize(request, _world, approved):
				break
			if CpuDetail.damage: CpuDetail.push("native_span")
			consumed = _world.resolve_span(request, result)
			if CpuDetail.damage: CpuDetail.pop()
			if Pressure.enabled and bonus > 0.0 and consumed > 0:
				Pressure.count_work(&"reference_curse_rows" if reference else &"native_curse_rows", consumed)
		else:
			request.resume(cursor, quiet, approved, 0)
			if approved and not _authorize(request, _world, approved):
				break
			if CpuDetail.damage: CpuDetail.push("native_packed")
			consumed = _world.resolve_span(request, result)
			if CpuDetail.damage: CpuDetail.pop()
		if Pressure.enabled:
			Pressure.record_batch(consumed, targets.size(), cursor)
			if consumed >= 0:
				if result.blocked:
					Pressure.count("batch_stop_view")
					Pressure.count("view_stop_deferred" if deferred else "view_stop_serial")
					Pressure.count("view_stop_zero" if consumed == 0 else "view_stop_single" if consumed == 1 else "view_stop_multi")
				elif result.has_hit:
					Pressure.count("batch_stop_" + ("lethal" if result.killed else "outcome" if result.outcome else "shell" if result.broken else "crit" if result.critical else "audio" if audible else "bucket" if channels.has(-result.handle) else "observed"))
		if consumed < 0:
			return -1 if cursor == first else cursor - first
		cursor += consumed
		if result.quiet_count > 0:
			if _collect_survivors:
				var end := cursor - int(result.has_hit)
				for i in range(end - int(result.quiet_count), end):
					_affected.append(targets[i])
			var drained := 0
			if deferred:
				if CpuDetail.damage: CpuDetail.push("visuals")
				for j in visuals.size():
					var ordinal: int = visuals.ordinal(j)
					if ordinal > drained:
						_commit_quiet_count(ordinal - drained)
					var flags: int = visuals.flags(j)
					_settle_captured(visuals.handle(j), visuals.damage(j), 0, 0, bool(flags & 2),
						bool(flags & 4), Compiler.Outcome.DAMAGE, 0, bool(flags & 1), true)
					if flags & 1:
						audible = false
					drained = ordinal + 1
				if CpuDetail.damage: CpuDetail.pop()
				if Pressure.enabled:
					Pressure.count_work(&"batch_visual_rows", visuals.size())
			if result.quiet_count > drained:
				_commit_quiet_count(result.quiet_count - drained)
		approved = result.blocked
		if approved != 0:
			continue
		if not result.has_hit:
			break
		var resume := _settle_captured(result.handle, result.hp, result.shell, result.shield, result.critical,
			result.broken, result.outcome, result.rolled, audible)
		if _collect_survivors and not result.killed and result.outcome not in [Compiler.Outcome.IMMUNE, Compiler.Outcome.MISS] and _world.alive(result.handle):
			_affected.append(result.handle)
		if result.killed:
			_world.confirm_lethal(result.handle)
			break
		if not resume or result.broken:
			break
	return cursor - first


func _commit_quiet_count(count: int) -> void:
	if CombatCoverage.active: CombatCoverage.add_event("hits", "native", count)
	_battle.reserve_unobserved_damage(count)
	if Pressure.enabled:
		Pressure.count_work(&"damaging_hits", count)
		Pressure.count_work(&"world_direct_skill_hits" if _pulse != null else &"world_direct_splash_hits", count)
		Pressure.count_work(&"world_ordered_hits", count)


func _settle_captured(h: int, hp: float, shell: float, shield: float, critical: bool,
		broken: bool, outcome: int, rolled: float, audible: bool, committed := false) -> bool:
	var ctx: DamageCtx = _splash if _splash != null else _pulse.ctx
	var total := shell + shield + hp
	var crit := critical if _splash == null else ctx.damage_type == DamageCtx.DamageType.CRITICAL
	var spell := crit and ctx.resolve_damage_category() == DamageCtx.DamageCategory.MAGICAL
	if outcome == Compiler.Outcome.MISS or outcome == Compiler.Outcome.IMMUNE:
		if audible:
			CommonUtil.play_audio(_index._proxy_pool, BaseUnit.DAMAGE_CONTACT_AUDIO, -5)
		if _floating != null:
			var location := _index.handle_position(h)
			location.y = _index.damage_height(h)
			if outcome == Compiler.Outcome.MISS:
				_floating.spawn(location, "闪避", Color(0.75, 0.82, 0.9, 1.0), DamageCtx.DamageType.MISS)
			elif _index._proxy_pool.admit_immune_text(h):
				var blocked := int(_world.control_mask(h))
				var physical := ctx.resolve_damage_category() == DamageCtx.DamageCategory.PHYSICAL
				var label := "物免" if physical else "魔免"
				var color := Color(0.45, 0.85, 1.0) if physical else Color(0.95, 0.65, 0.25)
				if blocked & BaseUnit.CTRL_NO_DAMAGE:
					label = "无敌"
					color = Color(1.0, 0.88, 0.35)
				_floating.spawn(location, label, color, ctx.damage_type)
		return false
	var lethal: bool = not committed and hp >= _world.health(h)
	var quiet_shell: bool = broken and not lethal and not crit and _index.existing_proxy(h) == null and not _battle.rules.has_listeners(&"on_shell_broken", _source, null)
	if committed or _quiet_damage and (not broken or quiet_shell) and outcome == Compiler.Outcome.DAMAGE and total > 0.0:
		if lethal and (not _index._proxy_pool.can_finish_direct(h) or ctx.credit_ref != null
				or _source.is_illusion or _source.resolve_credit_unit() != _source
				or _battle.rules.has_listeners(&"on_unit_killed", _source, null)
				or _battle.rules.has_listeners(&"on_kill_streak", _source, null)):
			return _settle(h, hp, shell, shield, critical, broken, outcome, rolled)
		if crit and not committed:
			if _critical_filter < 0:
				_critical_filter = int(_battle.rules.critical_dispatch_empty(ctx.is_secondary, spell))
			if Pressure.sample_damage_sources:
				return _settle(h, hp, shell, shield, critical, broken, outcome, rolled)
			if not _critical_filter:
				var root := ctx.attack_uid
				if root.is_empty():
					root = "%d:event:%d" % [_battle.session_id, _battle._event_serial + 1]
				if lethal or not _battle.rules.critical_dispatch_empty(ctx.is_secondary, spell,
						_battle.triggers, root, ctx.proc_depth + 1):
					return _settle(h, hp, shell, shield, critical, broken, outcome, rolled)
		if audible:
			CommonUtil.play_audio(_index._proxy_pool, BaseUnit.DAMAGE_CONTACT_AUDIO, -5)
		if Pressure.proof != null:
			Pressure.proof.hit(_source, h, total, crit)
		var impact := Vector3.ZERO
		var height := 0.0
		if lethal:
			impact = _world.position_at(h)
			height = _index.damage_height(h)
			_world.set_health(h, 0.0)
			if not _index._proxy_pool.finish_direct(h):
				push_error("Failed to retire lethal World target")
				return false
		elif not committed and hp > 0.0:
			_world.set_health(h, _world.health(h) - hp)
		var floating := SystemUtil.floating_text_system
		if crit or (floating != null and not floating.normal_damage_saturated(-h)):
			var position: Vector3 = impact if lethal else _world.position_at(h)
			var kind := ctx.damage_type
			if crit:
				BaseUnit.play_critical_trauma(position)
				kind = DamageCtx.DamageType.SPELL_CRITICAL if spell else DamageCtx.DamageType.CRITICAL
			if floating != null:
				position.y = height if lethal else _index.damage_height(h)
				floating.spawn_damage_key(-h, position, total, kind, ctx.resolve_damage_category())
		if not _battle.accepting_events:
			return false
		if crit:
			_battle.publish_filtered_critical(_source, h, ctx.parent_event_id)
		else:
			_battle.reserve_unobserved_damage(1)
		if broken:
			_battle.prepare_rule_only_event(&"on_shell_broken", _source, null)
			if Pressure.enabled:
				Pressure.count("world_quiet_shell_breaks")
		if lethal:
			var kill := CombatEventPayload.create(&"on_unit_killed", ctx.attack_uid, _source, null, ctx.proc_depth)
			kill.parent_event_id = ctx.parent_event_id
			kill.position = impact
			_battle.record_kill(kill, h)
			if Pressure.enabled:
				Pressure.count("world_direct_kills")
		if CombatCoverage.active: CombatCoverage.add_event("hits", "native")
		if Pressure.enabled:
			if Pressure.sample_damage_sources:
				var result := Resolver.DamageResult.new()
				result.health_damage = hp
				result.shell_damage = shell
				result.shield_damage = shield
				Resolver._record_hit(ctx, result)
			else:
				Pressure.count("damaging_hits")
			Pressure.count("world_direct_skill_hits" if _pulse != null else "world_direct_splash_hits")
		return true
	return _settle(h, hp, shell, shield, critical, broken, outcome, rolled)


func _run(world: Object) -> int:
	var started := Pressure.begin() if Pressure.damage_depth == 0 else -1
	if CpuDetail.damage: CpuDetail.push("batch")
	Pressure.damage_depth += 1
	var done := 0
	var result: RefCounted = ClassDB.instantiate(&"TDDamageSpanResult")
	var request: RefCounted = ClassDB.instantiate(&"TDDamageSpanRequest")
	var channels := {}
	request.prepare(_compiler.command, _compiler.rng, _ids, channels)
	while done < _ids.size():
		var h: int = _ids[done]
		request.resume(done, false, h, 0)
		if not _authorize(request, world, h):
			break
		if CpuDetail.damage: CpuDetail.push("native_packed")
		var n: int = world.resolve_span(request, result)
		if CpuDetail.damage: CpuDetail.pop()
		if Pressure.enabled:
			Pressure.record_batch(n, _ids.size(), done)
		if n != 1 or not result.has_hit or result.handle != h:
			break
		done += 1
		var resume := _settle(h, result.hp, result.shell, result.shield, result.critical, result.broken, result.outcome, result.rolled)
		if result.killed:
			world.confirm_lethal(h)
			break
		if not resume or result.broken:
			break
	Pressure.damage_depth -= 1
	if CpuDetail.damage: CpuDetail.pop()
	Pressure.end("damage_resolution", started)
	_pulse = null
	_splash = null
	_order = []
	_affected = []
	_visited = {}
	if done < 0:
		push_error("Rejected compiled skill command")
		return 0
	return done


func _settle(h: int, hp: float, shell: float, shield: float, critical: bool, broken: bool,
		outcome: int, rolled: float) -> bool:
	var target: BaseUnit
	if _captured or _order[_cursor] is int:
		var reason: StringName = &"observed_splash" if _splash != null else &"observed_skill"
		if broken:
			reason = &"broken_shell"
		elif hp >= _world.health(h):
			reason = &"lethal_listener"
		elif _quiet_damage and outcome == Compiler.Outcome.DAMAGE:
			reason = &"critical_splash" if _splash != null else &"critical_skill"
		elif outcome == Compiler.Outcome.ZERO:
			reason = &"zero_damage"
		target = _index.resolve_member(h, reason)
	else:
		target = _order[_cursor]
	_cursor += 1
	assert(target.runtime.vitals_handle == h)
	if _area:
		_visited[target.get_instance_id()] = true
	var ctx: DamageCtx
	if _splash != null:
		ctx = _splash
		ctx.target = target
		critical = ctx.damage_type == DamageCtx.DamageType.CRITICAL
	else:
		_pulse.prepare(_skill, _source, target, _value, _element)
		ctx = _pulse.ctx
	var result := Resolver.DamageResult.new()
	result.target_alive = true
	ctx.damage_dealt_mult = _compiler.command.outgoing
	ctx.damage = rolled
	target.play_damage_contact_audio()
	if outcome == Compiler.Outcome.MISS:
		ctx.damage_type = DamageCtx.DamageType.MISS
		target.notify_damage_resolved(ctx, 0.0)
		if _pulse != null:
			_pulse.ctx = null
		return false
	if outcome == Compiler.Outcome.IMMUNE:
		ctx.immune_reason = &"invulnerable" if target.is_invulnerable() else (
			&"physical_immune" if ctx.resolve_damage_category() == DamageCtx.DamageCategory.PHYSICAL else &"magic_immune")
		target.notify_damage_resolved(ctx, 0.0)
		if _pulse != null:
			_pulse.ctx = null
		return false
	if critical:
		ctx.is_spell_crit = ctx.resolve_damage_category() == DamageCtx.DamageCategory.MAGICAL
		ctx.damage_type = DamageCtx.DamageType.SPELL_CRITICAL if ctx.is_spell_crit else DamageCtx.DamageType.CRITICAL
	result.spell_critical = ctx.is_spell_crit
	result.critical = critical
	result.shell_damage = shell
	result.shield_damage = shield
	result.shell_broken = broken
	var revision := _buffs.hit_traits_revision
	Resolver._commit_hit(ctx, result, target, _battle, _buffs, target.get_world_position(),
		hp, true, 0, revision, true)
	if Pressure.enabled:
		Resolver._record_hit(ctx, result)
		if hp + shell + shield > 0.0:
			Pressure.count("world_observed_skill_hits" if _splash == null else "world_observed_splash_hits")
	if _area and result.target_alive:
		_affected.append(target)
	if _captured or result.exposed or result.killed or broken or _serial or revision != _buffs.hit_traits_revision:
		if _pulse != null:
			_pulse.ctx = null
		return false
	return _battle.accepting_events and is_instance_valid(_source) and (_splash != null or is_instance_valid(_skill))
