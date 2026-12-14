#pragma once

// One ordered, unobservable prefix of the sky-strike effect. Nothing in
// preflight rolls RNG or changes gameplay. A public observer, repeated target,
// different VAT model or exceptional defense is a barrier. Script resumes at
// that exact target. The existing timeline remains the only lease authority.
inline Vector4i TDCrowdBuffer::strike_span(const Array &targets, int start, Object *page,
		Dictionary ctx, Array recipients) {
	Vector4i result;
	if (!page || start < 0 || start >= targets.size() || !ctx.has("service")) return result;
	auto *clock = Time::get_singleton();
	const bool measure = ctx["profile"];
	const auto begin = measure ? clock->get_ticks_usec() : uint64_t(0);
	Object *svc = ctx["service"], *store = ctx["store"], *crowd = ctx["crowd"];
	Object *control = ctx["controls"];
	const Ref<TDBuffTimeline> timeline = ctx["timeline"];
	const Ref<RefCounted> owner = ctx["vitals"];
	CombatVitals *vitals = nullptr;
	if (auto *world = Object::cast_to<TDCombatWorld>(owner.ptr())) vitals = &world->vital_store();
	else if (auto *adapter = Object::cast_to<TDCombatVitals>(owner.ptr())) vitals = &adapter->vital_store();
	if (!svc || !store || !crowd || !control || !timeline.is_valid() || !vitals) return result;
	Array params = ctx["params"];
	if (params.size() != 11) return result;
	const double duration = ctx["duration"], now = params[8], cutoff = params[7];
	const double resist_window = ctx["resist_window"], fallback = ctx["resistance"];
	const int mask = ctx["blocked"], move = ctx["move"], walk = ctx["walk"], stun = ctx["stun"];
	const int64_t flat_base = ctx["flat_base"], audio = ctx["audio"], token = svc->get("_next_lease_id");
	const double base = ctx["damage"], penetration = ctx["pen"], sky_height = ctx["sky_height"];
	const Variant enemy = ctx["enemy"], mover_type = ctx["mover"], definition = ctx["definition"];
	const PackedFloat64Array factors = ctx["elements"];
	const Dictionary slots = crowd->get("_slots"), parked = crowd->get("_parked");
	Dictionary rates = crowd->get("_rates"), controlled = crowd->get("_controlled");
	const StringName clip = crowd->get("_control_clip");
	const int clip_index = ctx["clip"];
	const Vector2 rate = ctx["rate"];
	const Dictionary registered = control->get("_registered_units"), caps = control->get("_target_caps");
	const Dictionary groups = svc->get("_groups"), windows = svc->get("_hard_control_windows");
	const Dictionary by_target = store->get("by_target"), by_lease = store->get("by_lease");
	const Dictionary text = ctx["text"];
	Array actors = store->get("cohort_actors"), crowds = store->get("cohort_crowds");
	const int offset = page->get("count");
	PackedInt64Array ids = page->get("targets");
	PackedVector3Array ground = page->get("ground"), sky = page->get("sky"), impact = page->get("impact");
	const int end = std::min<int64_t>(targets.size(), start + ids.size() - offset);
	if (offset < 0 || end <= start || ids.size() != ground.size() || ids.size() != sky.size() ||
			ids.size() != impact.size() || factors.size() < 7 || actors.size() < Array(store->get("ids")).size() ||
			crowds.size() != actors.size()) return result;

	const StringName alive("_is_logic_alive"), flag("_enemy_flags"), enraged("_boss_enraged_flag");
	const StringName invulnerable("invulnerable"), magic_immune("magic_immune"), blocked("_control_block_mask");
	const StringName hp_signal("health_changed"), hud("hud_state_changed"), callbacks("take_damage_callback_list");
	const StringName def("clazz"), boss("is_boss"), weight("population_weight"), group("enemy");
	const StringName runtime("runtime"), layers("defense_mask"), shields("temporary_shields");
	const StringName incoming("damage_taken_mult"), elem("defense_element_type"), resistance("magic_resistance");
	const StringName layered("use_layered_defense"), maximum("max_health"), limit("max_hit_hp_ratio");
	const StringName idle("anim_idle"), current("current_state"), previous("pre_state"), ap("_ap");
	const StringName immunity("immune_tags"), escape("hard_control_resist"), height("_height");
	const StringName movement("movement_transition"), apply("_apply_movement_control"), generation("move_generation");
	const StringName mover_key("_mover"), authority("pose_authority"), bound("range_bound"), pose_slot("pose_slot");
	const StringName transition("crowd_control_transition"), sink("animation_sink"), listener("locomotion_updated");
	const StringName updated("_on_locomotion_updated"), moving("_last_emitted_moving");
	const Callable native_transition(crowd, "_transition");
	struct Strike {
		Object *actor, *mover;
		int64_t id, handle;
		int slot;
		double health, height;
		Vector3 point;
	};
	std::vector<Strike> accepted;
	accepted.reserve(end - start);
	PackedFloat64Array amounts, durations;
	Array pending;
	// Duplicate ObjectIDs are rejected by the timeline before any mutation.
	uint64_t control_us = 0;
	for (int at = start; at < end; ++at) {
		auto *actor = Object::cast_to<Node>(targets[at].get_validated_object());
		if (!actor || actor->get_script() != enemy || !actor->is_inside_tree() ||
				actor->is_queued_for_deletion() || !actor->is_in_group(group)) break;
		const int64_t id = actor->get_instance_id();
		const auto h = vitals->quiet_hit_handle(id);
		if (!h || id <= 0 || id >= flat_base || groups.has(id) || text.has(id) ||
				!bool(actor->get(alive)) || int(actor->get(flag)) != 0 || bool(actor->get(enraged)) ||
				(int(actor->get(blocked)) & mask) || actor->has_meta(invulnerable) || actor->has_meta(magic_immune) ||
				actor->has_connections(hp_signal) || actor->has_connections(hud) ||
				!Array(actor->get(callbacks)).is_empty() || (audio >= 0 && int64_t(clock->get_ticks_msec()) >= audio)) break;
		Object *asset = actor->get(def), *state = actor->get(runtime);
		if (!asset || asset->get_script() != definition || bool(asset->get(boss)) || int(asset->get(weight)) >= 2 ||
				!state || int(state->get(layers)) || !Dictionary(state->get(shields)).is_empty()) break;
		const int element = actor->get(elem);
		const double raw = actor->get(resistance), max_hp = actor->get(maximum), ratio = actor->get(limit);
		double damage = base * std::max(0.0, double(actor->get(incoming))) *
				(element >= 0 && element < 7 ? factors[element] : 1.0);
		if (bool(actor->get(layered)) || std::abs(raw) >= 0.00001) {
			const double effective = raw >= 0.0 ? raw * (1.0 - std::clamp(penetration, 0.0, 0.85)) : raw;
			damage *= std::clamp(1.0 - std::clamp(effective, -0.65, 0.90), 0.10, 1.65);
		}
		if (ratio > 0.0 && max_hp > 0.0) damage = std::min(damage, ratio * max_hp);
		const double hp = vitals->health(h);
		if (!(damage > 0.0 && damage < hp && hp <= max_hp)) break;

		const auto check = measure ? clock->get_ticks_usec() : uint64_t(0);
		if (by_target.has(id) || caps.has(id) || !registered.has(id) || !slots.has(actor) ||
				!parked.has(actor) || controlled.has(actor) || !rates.has(actor) ||
				actor->get(ap).get_validated_object() || !Array(actor->get(immunity)).is_empty() ||
				int(actor->get(current)) != walk || StringName(actor->get(idle)) != clip ||
				Callable(actor->get(transition)) != native_transition) break;
		auto *unit = registered[id].get_validated_object();
		auto *mover = actor->get(mover_key).get_validated_object();
		if (!unit || int64_t(unit->get(generation)) != 0 || Callable(unit->get(movement)) != Callable(actor, apply) ||
				!mover || mover->get_script() != mover_type || !bool(mover->get(bound)) ||
				!bool(mover->get(authority)) || mover->has_connections(listener) || !bool(mover->get(moving))) break;
		const Callable observer = mover->get(sink);
		if (observer.is_valid() && observer != Callable(actor, updated)) break;
		const int slot = slots[actor];
		if (slot < 0 || size_t(slot) >= rows.size()) break;
		const auto &row = rows[slot];
		Transform3D pose;
		if (row.id != uint64_t(id) || !row.poses.is_valid() || row.index != int(mover->get(pose_slot)) ||
				!row.poses->read(row.index, row.generation, pose) || row.poses->held(row.index)) break;
		const double window = windows.get(id, -1.0);
		if (window >= 0.0 && now >= window && now < window + resist_window) break;
		const double configured = asset->get(escape);
		const double resist = configured >= 0.0 ? std::clamp(configured, 0.0, 0.95) : fallback;
		const double seconds = std::min(duration * (1.0 - resist), cutoff - now);
		if (!(seconds >= 0.0)) break;
		pending.append(actor);
		durations.append(seconds);
		if (measure) control_us += clock->get_ticks_usec() - check;
		amounts.append(damage);
		accepted.push_back({actor, mover, id, h, slot, hp - damage, double(actor->get(height)), pose.origin});
	}
	const int count = int(accepted.size());
	const auto checked = measure ? clock->get_ticks_usec() : uint64_t(0);
	if (measure) {
		result.y = int(checked - begin - control_us);
		result.z = int(control_us);
	}
	if (!count) return result;
	params[10] = count;
	if (!timeline->insert_stuns(svc, store, pending, durations, params)) return result;
	const auto inserted = measure ? clock->get_ticks_usec() : uint64_t(0);
	const StringName held("_held_in_range"), resume("_resume_pending"), sample("_has_motion_sample");
	const StringName smooth("_smoothed_speed"), emitted("_last_emitted_speed"), desired("_last_emitted_desired");
	const StringName can_move("_last_emitted_can_move"), pose_pending("_crowd_control_pose_pending");
	for (int i = 0; i < count; ++i) {
		const auto &s = accepted[i];
		auto &row = rows[s.slot];
		row.poses->hold_range(row.index, row.generation, true);
		set_clip(s.slot, clip_index, rate.x, rate.y);
		controlled[s.actor] = rates[s.actor];
		rates[s.actor] = rate;
		s.actor->set(blocked, int(s.actor->get(blocked)) | move);
		s.actor->set(previous, walk);
		s.actor->set(current, stun);
		s.actor->set(pose_pending, false);
		s.mover->set(held, true);
		s.mover->set(resume, false);
		s.mover->set(sample, false);
		s.mover->set(smooth, 0.0);
		s.mover->set(emitted, 0.0);
		s.mover->set(desired, 0.0);
		s.mover->set(moving, false);
		s.mover->set(can_move, false);
		const int index = by_lease[token + i];
		actors[index] = s.actor;
		crowds[index] = crowd;
	}
	const auto posed = measure ? clock->get_ticks_usec() : uint64_t(0);
	for (const auto &s : accepted) {
		vitals->set_health(s.handle, s.health);
		recipients.append(s.actor);
	}
	const auto notified = measure ? clock->get_ticks_usec() : uint64_t(0);
	auto *target_ids = ids.ptrw();
	auto *points = ground.ptrw();
	auto *starts = sky.ptrw();
	auto *contacts = impact.ptrw();
	for (int i = 0; i < count; ++i) {
		const auto &s = accepted[i];
		const auto x = UtilityFunctions::randf_range(-0.4, 0.4);
		const auto z = UtilityFunctions::randf_range(-0.4, 0.4);
		target_ids[offset+i] = s.id;
		points[offset+i] = s.point;
		starts[offset+i] = s.point + Vector3(x, sky_height, z);
		contacts[offset+i] = s.point + Vector3(0, 1, 0) * s.height * 0.5;
	}
	page->set("targets", ids);
	page->set("ground", ground);
	page->set("sky", sky);
	page->set("impact", impact);
	page->set("count", offset + count);
	ctx["amounts"] = amounts;
	if (bool(ctx["audit"])) ctx["durations"] = durations;
	result.x = count;
	if (measure) {
		result.y += int(notified - posed);
		result.z += int(posed - checked);
		result.w = int(inserted - checked);
	}
	return result;
}
