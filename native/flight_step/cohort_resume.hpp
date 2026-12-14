#pragma once

// Called only for already drained timed leases. Commit the longest quiet
// prefix, never skip an observable row. All shared row updates finish before
// returning to the caller, which can then run arbitrary script callbacks.
inline int TDCrowdBuffer::resume_stuns(const Array &due, int start, Object *store,
		Object *service, Object *crowd, const Array &schema) {
	if (!store || !service || !crowd || start < 0 || start >= due.size() || schema.size() != 7) return 0;
	Array actors = store->get("cohort_actors"), crowds = store->get("cohort_crowds");
	int free_count = store->get("free_count");
	Dictionary by_lease = store->get("by_lease"), by_target = store->get("by_target");
	const Array targets = store->get("targets");
	Array locks = store->get("ids"), generations = store->get("generations");
	Array references = store->get("references"), definitions = store->get("definitions");
	Array free_slots = store->get("free_slots");
	Dictionary traits = service->get("_hit_traits"), burns = service->get("_burn_cache");
	Object *controls = service->get("control_service");
	if (!controls) return 0;
	const Dictionary registered = controls->get("_registered_units");
	Dictionary caps = controls->get("_target_caps");
	const Dictionary slots = crowd->get("_slots");
	Dictionary rates = crowd->get("_rates"), controlled = crowd->get("_controlled");
	const StringName clip = crowd->get("_control_clip");
	const int move = schema[1], blocked = schema[2], stun = schema[3], walk = schema[4];
	const int64_t base = schema[5];
	const StringName state("current_state"), mask("_control_block_mask"), gen("move_generation");
	const StringName counts_key("counts"), held("_held_in_range"), bound("range_bound");
	const StringName alive("_is_logic_alive");
	const StringName idle("anim_idle");
	const StringName motion("_mover"), movement("movement_transition"), apply("_apply_movement_control");
	const StringName authority("pose_authority");
	const StringName index_key("pose_slot");
	const StringName locomotion("locomotion_updated");
	const StringName transition_key("crowd_control_transition");
	const StringName resume("_resume_pending");
	const StringName sample("_has_motion_sample");
	const StringName previous("pre_state");
	const StringName pose_pending("_crowd_control_pose_pending");
	const Callable builtin(crowd, "_transition");
	const int64_t limit = std::min<int64_t>({targets.size(), locks.size(), generations.size(), references.size(), definitions.size()});
	const int end = due.size();
	PackedInt32Array zeros;
	int n = 0;
	for (int at = start; at < end; ++at) {
		const int64_t lid = due[at];
		if (!by_lease.has(lid) || free_count < 0 || free_count >= free_slots.size()) break;
		const int index = by_lease[lid];
		if (index < 0 || index >= limit || index >= actors.size() || index >= crowds.size()
				|| crowds[index].get_validated_object() != crowd) break;
		Object *enemy = actors[index].get_validated_object();
		if (!enemy) break;
		const int64_t id = targets[index];
		if (uint64_t(id) != enemy->get_instance_id() || int64_t(locks[index]) != base + id || !registered.has(id)
				|| !caps.has(id) || caps[id].get_type() != Variant::INT || int(caps[id]) != move) break;
		Object *unit = registered[id].get_validated_object();
		if (!unit || int64_t(unit->get(gen)) != int64_t(generations[index]) || int64_t(generations[index]) <= 0
				|| Callable(unit->get(movement)) != Callable(enemy, apply)) break;
		const PackedInt32Array counts = unit->get(counts_key);
		const auto size = counts.size();
		const int32_t *values = counts.ptr();
		if (move < 0 || move >= size || values[move] != 1) break;
		bool exclusive = true;
		for (int c = 0; c < size; ++c) if (c != move && values[c]) exclusive = false;
		if (!exclusive || !slots.has(enemy) || !controlled.has(enemy) || enemy->get_script() != schema[0]
				|| int(enemy->get(state)) != stun || !bool(enemy->get(alive))
				|| StringName(enemy->get(idle)) != clip) break;
		const int slot = slots[enemy];
		if (slot < 0 || size_t(slot) >= rows.size()) break;
		auto &row = rows[slot];
		Object *mover = enemy->get(motion);
		if (row.id != uint64_t(id) || !row.poses.is_valid() || !mover || mover->get_script() != schema[6]
				|| !bool(mover->get(bound))
				|| !bool(mover->get(held)) || !bool(mover->get(authority))
				|| int(mover->get(index_key)) != row.index || mover->has_connections(locomotion)) break;
		const Callable transition = enemy->get(transition_key);
		if (transition != builtin || !row.poses->hold_range(row.index, row.generation, false)) break;

		const Vector2 rate = controlled[enemy];
		rates[enemy] = rate;
		controlled.erase(enemy);
		set_clip(slot, 0, rate.x, rate.y);
		mover->set(held, false);
		mover->set(resume, true);
		mover->set(sample, false);
		enemy->set(mask, int(enemy->get(mask)) & ~blocked);
		enemy->set(previous, stun);
		enemy->set(state, walk);
		enemy->set(pose_pending, false);
		if (zeros.size() != size) {
			zeros.resize(size);
			zeros.fill(0);
		}
		unit->set(counts_key, zeros);
		unit->set(gen, 0);
		caps.erase(id);
		traits.erase(id);
		burns.erase(id);
		by_lease.erase(lid);
		by_target.erase(id);
		actors[index] = Variant();
		crowds[index] = Variant();
		references[index] = Variant();
		definitions[index] = Variant();
		locks[index] = 0;
		generations[index] = 0;
		free_slots[free_count++] = index;
		++n;
	}
	if (n) {
		store->set("free_count", free_count);
	}
	return n;
}
