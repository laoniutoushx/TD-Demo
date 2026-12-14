#pragma once
#include <algorithm>

namespace godot {
// Only called on the main thread between observer boundaries. No actor, array,
// dictionary or hook callable is retained in the native timeline.
inline bool TDBuffTimeline::insert_stuns(Object *svc, Object *store, const Array &targets,
		const PackedFloat64Array &seconds, const Array &params) {
	if (!svc || !store || params.size() != 11) return false;
	const int n = params[10];
	if (n <= 0 || n > targets.size() || n > seconds.size()) return false;
	Object *control = svc->get("control_service");
	if (!control) return false;
	const int cap = params[0], cap_count = params[1];
	const int64_t move_base = params[2], source = params[3];
	const double window = params[7], now = params[8];
	const Dictionary registered = control->get("_registered_units");
	Dictionary caps = control->get("_target_caps"), control_refs = control->get("_targets");
	Dictionary hooks = svc->get("_hooked_targets"), refs = svc->get("_targets");
	Dictionary traits = svc->get("_hit_traits"), burns = svc->get("_burn_cache"), windows = svc->get("_hard_control_windows");
	const Dictionary leases = svc->get("_leases");
	Dictionary by_target = store->get("by_target"), by_lease = store->get("by_lease");
	Array free = store->get("free_slots"), definitions = store->get("definitions");
	Array groups = store->get("groups"), references = store->get("references");
	Array ids = store->get("ids"), generations = store->get("generations");
	Array actors = store->get("targets"), sources = store->get("sources");
	Array tokens = store->get("leases"), versions = store->get("versions");
	Array capabilities = store->get("capabilities");
	Array deadlines = store->get("deadlines"), durations = store->get("durations");
	int next = store->get("_next_row");
	int free_count = store->get("free_count");
	const int64_t capacity = ids.size();
	if (next < 0 || next > capacity || free_count < 0 || free_count > next || free.size() != capacity
			|| next + n > capacity + free_count || cap < 0 || cap >= cap_count
			|| cap_count > 64 || capacity != generations.size() || capacity != actors.size()
			|| capacity != sources.size() || capacity != tokens.size() || capacity != versions.size()
			|| capacity != capabilities.size() || capacity != deadlines.size() || capacity != durations.size()
			|| capacity != definitions.size() || capacity != groups.size() || capacity != references.size()) return false;
	const StringName gen("move_generation"), count_key("counts"), ref_key("target_ref");
	if (validating || n > 1000000) return false;
	reserve_stuns(n);
	validating = true;
	ResetValidation guard{*this};
	std::fill(seen.begin(), seen.end(), uint64_t(0));
	const auto mask = seen.size() - 1;
	for (int i = 0; i < n; ++i) {
		Object *actor = targets[i].get_validated_object();
		if (!actor || !(seconds[i] >= 0.0)) return false;
		const int64_t id = actor->get_instance_id();
		if (id <= 0 || by_target.has(id) || caps.has(id) || !registered.has(id)) return false;
		const uint64_t key = uint64_t(id);
		size_t probe = ((key ^ (key >> 32)) * 0x9e3779b97f4a7c15ULL) & mask;
		while (seen[probe]) {
			if (seen[probe] == key) return false;
			probe = (probe + 1) & mask;
		}
		seen[probe] = key;
		Object *unit = registered[id].get_validated_object();
		if (!unit || int64_t(unit->get(gen)) != 0) return false;
		if (i < free_count) {
			const int row = free[free_count - 1 - i];
			if (row < 0 || row >= next) return false;
		}
		bindings.push_back({actor,unit,id});
	}
	PackedInt32Array active;
	active.resize(cap_count);
	active.fill(0);
	active.set(cap, 1);
	int64_t serial = control->get("_next_flat_generation"), token = svc->get("_next_lease_id");
	const bool group_deadlines = bool(params[9]);
	int next_deadline = 0;
	const StringName death("logical_death"), exiting("tree_exiting");
	const Callable died(svc, "_on_unit_target_ended"), left(svc, "_on_target_tree_exiting");
	for (int i = 0; i < n; ++i, ++serial, ++token) {
		const auto &b = bindings[i];
		const Variant ref = b.unit->get(ref_key);
		if (!hooks.has(b.id)) {
			refs[b.id] = ref;
			hooks[b.id] = true;
			const Callable on_exit = left.bind(b.id);
			if (!b.actor->is_connected(death, died)) b.actor->connect(death, died, Object::CONNECT_ONE_SHOT);
			if (!b.actor->is_connected(exiting, on_exit)) b.actor->connect(exiting, on_exit, Object::CONNECT_ONE_SHOT);
		}
		windows[b.id] = window;
		traits.erase(b.id);
		burns.erase(b.id);
		const int row = free_count == 0 ? next++ : int(free[--free_count]);
		ids[row] = move_base + b.id;
		generations[row] = serial;
		actors[row] = b.id;
		sources[row] = source;
		references[row] = params[4];
		definitions[row] = params[5];
		groups[row] = params[6];
		capabilities[row] = cap;
		tokens[row] = token;
		versions[row] = 1;
		durations[row] = seconds[i];
		deadlines[row] = now + seconds[i];
		by_target[b.id] = row;
		by_lease[token] = row;
		if (i == next_deadline) {
			++next_deadline;
			if (group_deadlines)
				while (next_deadline < n && seconds[next_deadline] == seconds[i]) ++next_deadline;
			schedule(now + seconds[i], token, 1, true, leases);
			const int count = next_deadline - i;
			if (count > 1) {
				add_span(token, token + count - 1);
				extra += count - 1;
			}
		}
		b.unit->set(gen, serial);
		b.unit->set(count_key, active);
		caps[b.id] = cap;
		control_refs[b.id] = ref;
	}
	store->set("_next_row", next);
	store->set("free_count", free_count);
	control->set("_next_flat_generation", serial);
	svc->set("_next_lease_id", token);
	return true;
}
} // namespace godot
