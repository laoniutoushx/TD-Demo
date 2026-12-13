#pragma once
#include <unordered_set>

namespace godot {
// Only called on the main thread between observer boundaries. No actor, array,
// dictionary or hook callable is retained in the native timeline.
inline bool TDBuffTimeline::insert_stuns(Object *svc, Object *store, const Array &targets,
		const PackedFloat64Array &seconds, const Array &params) {
	const int n = targets.size();
	if (!svc || !store || !n || n != seconds.size() || params.size() != 9) return false;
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
	PackedInt64Array ids = store->get("ids"), generations = store->get("generations");
	PackedInt64Array actors = store->get("targets"), sources = store->get("sources");
	PackedInt64Array tokens = store->get("leases"), versions = store->get("versions");
	PackedInt32Array capabilities = store->get("capabilities");
	PackedFloat64Array deadlines = store->get("deadlines"), durations = store->get("durations");
	int next = store->get("_next_row");
	const int64_t capacity = ids.size();
	if (next < 0 || next > capacity || next + n > capacity + free.size() || cap < 0 || cap >= cap_count
			|| cap_count > 64 || capacity != generations.size() || capacity != actors.size()
			|| capacity != sources.size() || capacity != tokens.size() || capacity != versions.size()
			|| capacity != capabilities.size() || capacity != deadlines.size() || capacity != durations.size()
			|| capacity != definitions.size() || capacity != groups.size() || capacity != references.size()) return false;
	const StringName gen("move_generation"), count_key("counts"), ref_key("target_ref");
	std::unordered_set<int64_t> seen;
	seen.reserve(n);
	struct Binding { Object *actor, *unit; int64_t id; };
	std::vector<Binding> bindings;
	bindings.reserve(n);
	for (int i = 0; i < n; ++i) {
		Object *actor = targets[i].get_validated_object();
		if (!actor || !(seconds[i] >= 0.0)) return false;
		const int64_t id = actor->get_instance_id();
		if (by_target.has(id) || caps.has(id) || !registered.has(id) || !seen.insert(id).second) return false;
		Object *unit = registered[id].get_validated_object();
		if (!unit || int64_t(unit->get(gen)) != 0) return false;
		if (i < free.size()) {
			const int row = free[free.size() - 1 - i];
			if (row < 0 || row >= next) return false;
		}
		bindings.push_back({actor,unit,id});
	}
	PackedInt32Array active;
	active.resize(cap_count);
	active.fill(0);
	active.set(cap, 1);
	int64_t serial = control->get("_next_flat_generation"), token = svc->get("_next_lease_id");
	const StringName death("logical_death"), exiting("tree_exiting");
	const Callable died(svc, "_on_target_ended"), left(svc, "_on_target_tree_exiting");
	for (int i = 0; i < n; ++i, ++serial, ++token) {
		const auto &b = bindings[i];
		const Variant ref = b.unit->get(ref_key);
		if (!hooks.has(b.id)) {
			refs[b.id] = ref;
			hooks[b.id] = true;
			const Callable on_death = died.bind(b.id), on_exit = left.bind(b.id);
			if (!b.actor->is_connected(death, on_death)) b.actor->connect(death, on_death, Object::CONNECT_ONE_SHOT);
			if (!b.actor->is_connected(exiting, on_exit)) b.actor->connect(exiting, on_exit, Object::CONNECT_ONE_SHOT);
		}
		windows[b.id] = window;
		traits.erase(b.id);
		burns.erase(b.id);
		const int row = free.is_empty() ? next++ : int(free.pop_back());
		ids.set(row, move_base + b.id);
		generations.set(row, serial);
		actors.set(row, b.id);
		sources.set(row, source);
		references[row] = params[4];
		definitions[row] = params[5];
		groups[row] = params[6];
		capabilities.set(row, cap);
		tokens.set(row, token);
		versions.set(row, 1);
		durations.set(row, seconds[i]);
		deadlines.set(row, now + seconds[i]);
		by_target[b.id] = row;
		by_lease[token] = row;
		schedule(now + seconds[i], token, 1, true, leases);
		b.unit->set(gen, serial);
		b.unit->set(count_key, active);
		caps[b.id] = cap;
		control_refs[b.id] = ref;
	}
	store->set("ids", ids);
	store->set("generations", generations);
	store->set("targets", actors);
	store->set("sources", sources);
	store->set("capabilities", capabilities);
	store->set("leases", tokens);
	store->set("versions", versions);
	store->set("deadlines", deadlines);
	store->set("durations", durations);
	store->set("_next_row", next);
	control->set("_next_flat_generation", serial);
	svc->set("_next_lease_id", token);
	return true;
}
} // namespace godot
