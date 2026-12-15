#pragma once

// One ordered, unobservable prefix of the sky-strike effect. Nothing in
// preflight rolls RNG or changes gameplay. A public observer, repeated target,
// different VAT model or exceptional defense is a barrier. Script resumes at
// that exact target. The existing timeline remains the only lease authority.
inline Vector4i TDCrowdBuffer::strike_span(const Array &snapshots, Dictionary page, Dictionary ctx) {
	Vector4i result;
	if (snapshots.is_empty() || page.is_read_only() || ctx.is_read_only() || !ctx.has("timeline")) return result;
	auto *clock = Time::get_singleton();
	const bool measure = ctx["profile"];
	const auto begin = measure ? clock->get_ticks_usec() : uint64_t(0);
	const Ref<TDBuffTimeline> timeline = ctx["timeline"];
	const Ref<RefCounted> owner = ctx["vitals"];
	CombatVitals *vitals = nullptr;
	if (auto *world = Object::cast_to<TDCombatWorld>(owner.ptr())) vitals = &world->vital_store();
	else if (auto *adapter = Object::cast_to<TDCombatVitals>(owner.ptr())) vitals = &adapter->vital_store();
	if (!timeline.is_valid() || !vitals) return result;
	const double duration = ctx["duration"], now = ctx["now"], cutoff = ctx["cutoff"];
	const double fallback = ctx["resistance"];
	const int64_t audio = ctx["audio"], token = ctx["first_lease"];
	const double base = ctx["damage"], penetration = ctx["pen"], sky_height = ctx["sky_height"];
	const PackedFloat64Array factors = ctx["elements"];
	const int clip_index = ctx["clip"];
	const Vector2 rate = ctx["rate"];
	const int offset = page["count"];
	PackedInt64Array ids = page["targets"];
	PackedVector3Array ground = page["ground"], sky = page["sky"], impact = page["impact"];
	const int end = std::min<int64_t>(snapshots.size(), ids.size() - offset);
	if (offset < 0 || end <= 0 || ids.size() != ground.size() || ids.size() != sky.size() ||
			ids.size() != impact.size() || factors.size() < 7) return result;
	struct Strike {
		int64_t id, handle;
		int slot;
		double health, height;
		Vector3 point;
	};
	std::vector<Strike> accepted;
	accepted.reserve(end);
	PackedFloat64Array amounts, durations;
	PackedInt64Array pending;
	// Duplicate ObjectIDs are rejected by the timeline before any mutation.
	uint64_t control_us = 0;
	for (int at = 0; at < end; ++at) {
		const Dictionary input = snapshots[at];
		const int64_t id = input["id"];
		const auto h = vitals->quiet_hit_handle(id);
		if (!h || (audio >= 0 && int64_t(clock->get_ticks_msec()) >= audio)) break;
		const int element = input["element"];
		const double raw = input["resistance"], max_hp = input["max_hp"], ratio = input["limit"];
		double damage = base * std::max(0.0, double(input["incoming"])) *
				(element >= 0 && element < 7 ? factors[element] : 1.0);
		if (bool(input["layered"]) || std::abs(raw) >= 0.00001) {
			const double effective = raw >= 0.0 ? raw * (1.0 - std::clamp(penetration, 0.0, 0.85)) : raw;
			damage *= std::clamp(1.0 - std::clamp(effective, -0.65, 0.90), 0.10, 1.65);
		}
		if (ratio > 0.0 && max_hp > 0.0) damage = std::min(damage, ratio * max_hp);
		const double hp = vitals->health(h);
		if (!(damage > 0.0 && damage < hp && hp <= max_hp)) break;

		const auto check = measure ? clock->get_ticks_usec() : uint64_t(0);
		const int slot = input["slot"];
		if (slot < 0 || size_t(slot) >= rows.size()) break;
		const auto &row = rows[slot];
		Transform3D pose;
		if (row.id != uint64_t(id) || !row.poses.is_valid() || row.index != int(input["pose_slot"]) ||
				!row.poses->read(row.index, row.generation, pose) || row.poses->held(row.index)) break;
		const double configured = input["control_resist"];
		const double resist = configured >= 0.0 ? std::clamp(configured, 0.0, 0.95) : fallback;
		const double seconds = std::min(duration * (1.0 - resist), cutoff - now);
		if (!(seconds >= 0.0)) break;
		pending.append(id);
		durations.append(seconds);
		if (measure) control_us += clock->get_ticks_usec() - check;
		amounts.append(damage);
		accepted.push_back({id, h, slot, hp - damage, double(input["height"]), pose.origin});
	}
	const int count = int(accepted.size());
	const auto checked = measure ? clock->get_ticks_usec() : uint64_t(0);
	if (measure) {
		result.y = int(checked - begin - control_us);
		result.z = int(control_us);
	}
	if (!count) return result;
	if (!timeline->insert_stuns(pending, durations, count, token, now, ctx["group_deadlines"], ctx["leases"])) return result;
	const auto inserted = measure ? clock->get_ticks_usec() : uint64_t(0);
	for (const auto &s : accepted) {
		auto &row = rows[s.slot];
		row.poses->hold_range(row.index, row.generation, true);
		set_clip(s.slot, clip_index, rate.x, rate.y);
	}
	const auto posed = measure ? clock->get_ticks_usec() : uint64_t(0);
	for (const auto &s : accepted) {
		vitals->set_health(s.handle, s.health);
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
	page["targets"] = ids;
	page["ground"] = ground;
	page["sky"] = sky;
	page["impact"] = impact;
	page["count"] = offset + count;
	ctx["amounts"] = amounts;
	ctx["durations"] = durations;
	result.x = count;
	if (measure) {
		result.y += int(notified - posed);
		result.z += int(posed - checked);
		result.w = int(inserted - checked);
	}
	return result;
}
