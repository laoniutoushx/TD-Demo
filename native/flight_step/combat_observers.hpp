#pragma once
namespace godot {
struct ObserverRegistry {
	using Handle = td::Handle;
	using Row = td::Row;
	td::CombatTable &table;
	bool is_node_free(Handle h) const {
		return table.living(h) && !(table.flags[Row(h)] & td::HAS_PROXY) && table.definition[Row(h)];
	}
	struct Observation {
		Handle handle{};
		uint64_t stamp{};
		uint32_t mask{};
		bool dual{}, burn{};
	};
	std::vector<Observation> observations;
	uint64_t span_stamp = 0;
	void prepare(Row i) {
		if (i >= observations.size()) observations.resize(i+1);
		observations[i] = {};
	}
	// Only the proxy pool may opt in to write-through tracking. A bare
	// set_view() remains untrusted, and detach always clears the generation.
	void bind_observers(Handle h, uint32_t mask, bool dual, bool burn) {
		if (is_node_free(h) && (table.flags[Row(h)] & td::BORROWED_VIEW))
			observations[Row(h)] = {h, 0, mask, dual, burn};
	}
	int observer_mask(Handle h) const {
		if (!is_node_free(h)) return -1;
		const auto &o = observations[Row(h)];
		return o.handle == h && !o.stamp ? int(o.mask) : -1;
	}
	void set_observer(Handle h, uint32_t bit, bool enabled) {
		if (!is_node_free(h)) return;
		auto &o = observations[Row(h)];
		if (o.handle != h || o.stamp) return;
		if (enabled) o.mask |= bit;
		else o.mask &= ~bit;
	}
	void set_observed_status(Handle h, bool traits, bool dual, bool burn) {
		if (!is_node_free(h)) return;
		auto &o = observations[Row(h)];
		if (o.handle != h || o.stamp) return;
		set_observer(h, hit_traits, traits);
		o.dual = dual;
		o.burn = burn;
	}
	// Valid for just the next synchronous submission. Untracked writes
	// between dispatches can never inherit an earlier clean decision.
	void observe_view(Handle h, uint32_t mask, bool dual, bool burn) {
		if (is_node_free(h) && (table.flags[Row(h)] & td::BORROWED_VIEW))
			observations[Row(h)] = {h, span_stamp + 1, mask, dual, burn};
	}
	uint32_t hit_traits;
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
