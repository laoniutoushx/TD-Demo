#pragma once
#include <memory>
namespace godot {
struct ObserverRegistry {
	using Handle = td::Handle;
	using Row = td::Row;
	td::CombatTable &table;
	bool is_node_free(Handle h) const {
		return table.living(h) && !(table.flags[Row(h)] & td::HAS_PROXY) && table.definition[Row(h)];
	}
	// The proxy bridge supplies aliases, never a script object to inspect.
	// Resolve the weak identity and re-read live containers on each hit.
	struct ViewInputs {
		Array callbacks;
		Dictionary shields, evasion;
	};
	struct Observation {
		Handle handle{};
		int64_t proxy{};
		uint64_t revision{};
		uint32_t mask{};
		bool dual{}, burn{};
		std::unique_ptr<ViewInputs> inputs;
	};
	std::vector<Observation> observations;
	uint64_t revision = 0;
	void prepare(Row i) {
		if (i >= observations.size()) observations.resize(i+1);
		observations[i] = {};
	}
	// Only the proxy pool may opt in to write-through tracking. A bare
	// set_view() remains untrusted, and detach always clears the generation.
	void bind_observers(Handle h, int64_t proxy, uint32_t mask, bool dual, bool burn) {
		if (is_node_free(h) && (table.flags[Row(h)] & td::BORROWED_VIEW))
			observations[Row(h)] = {h, proxy, ++revision, mask, dual, burn};
	}
	bool bind_inputs(Handle h, int64_t proxy, const Array &callbacks, const Dictionary &shields, const Dictionary &evasion) {
		if (!is_node_free(h)) return false;
		auto &o = observations[Row(h)];
		if (!proxy || o.handle != h || o.proxy != proxy) return false;
		o.inputs.reset(new ViewInputs{callbacks, shields, evasion});
		o.revision = ++revision;
		return true;
	}
	bool clear_now(Handle h, const Observation &o) const {
		if (!o.inputs || o.handle != h || o.mask || !o.inputs->callbacks.is_empty() ||
				!o.inputs->shields.is_empty() || !o.inputs->evasion.is_empty()) return false;
		auto *unit = Object::cast_to<Node>(ObjectDB::get_instance(o.proxy));
		return unit && unit->is_inside_tree() && !unit->is_queued_for_deletion() &&
				!unit->has_connections(health) && !unit->has_connections(hud) &&
				!unit->has_meta(immune) && !unit->has_meta(physical) && !unit->has_meta(magical);
	}
	int observer_mask(Handle h) const {
		if (!is_node_free(h)) return -1;
		const auto &o = observations[Row(h)];
		return o.handle == h ? int(o.mask) : -1;
	}
	void set_observer(Handle h, uint32_t bit, bool enabled) {
		if (!is_node_free(h)) return;
		auto &o = observations[Row(h)];
		if (o.handle != h) return;
		o.revision = ++revision;
		if (enabled) o.mask |= bit;
		else o.mask &= ~bit;
	}
	void set_observed_status(Handle h, bool traits, bool dual, bool burn) {
		if (!is_node_free(h)) return;
		auto &o = observations[Row(h)];
		if (o.handle != h) return;
		set_observer(h, hit_traits, traits);
		o.dual = dual;
		o.burn = burn;
	}
	uint32_t hit_traits;
	const StringName health{"health_changed"}, hud{"hud_state_changed"},
			immune{"invulnerable"}, physical{"physical_immune"}, magical{"magic_immune"};
	void set_view(Handle h, bool attached) {
		if (!table.units.valid(h)) return;
		auto &f = table.flags[Row(h)];
		// Conservatively treat the entire lifetime of a view as script-owned:
		// timed overlays and aliases can change without a native lease write.
		observations[Row(h)] = {};
		constexpr uint32_t view_bits = td::BORROWED_VIEW | td::HAS_SCRIPT_CURSE;
		if (attached) f |= view_bits;
		else f &= ~view_bits;
	}
};
}
