#pragma once

#include <cstdint>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/classes/node.hpp>
#include <godot_cpp/classes/random_number_generator.hpp>
#include <vector>
#include <cmath>
#include <algorithm>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_int64_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>

namespace godot {

// One store per simulation. Handles are meaningful only with their owning store.
// No scene references survive a call. A recycled row always gets a new generation.
class TDCombatVitals : public RefCounted {
	GDCLASS(TDCombatVitals, RefCounted)
	std::vector<double> hp, taken, resist, cap;
	std::vector<uint8_t> configured;
	std::vector<uint32_t> generation, available;
	uint32_t serial = 0;
	int spell_stop = 0;

protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("attach", "health"), &TDCombatVitals::attach);
		ClassDB::bind_method(D_METHOD("valid", "handle"), &TDCombatVitals::valid);
		ClassDB::bind_method(D_METHOD("health", "handle"), &TDCombatVitals::health);
		ClassDB::bind_method(D_METHOD("set_health", "handle", "value"), &TDCombatVitals::set_health);
		ClassDB::bind_method(D_METHOD("retire", "handle"), &TDCombatVitals::retire);
		ClassDB::bind_method(D_METHOD("set_magic", "handle", "taken", "resist", "cap"), &TDCombatVitals::set_magic);
		ClassDB::bind_method(D_METHOD("magic", "handle", "base", "element", "bonus", "curse", "pen"), &TDCombatVitals::magic);
		ClassDB::bind_method(D_METHOD("spell", "handle", "damage", "outgoing", "element", "bonus", "curse",
				"pen", "crit_chance", "crit_multiplier", "crit_resist", "crit_reduction", "rng", "context", "critical_type"),
				&TDCombatVitals::spell);
		ClassDB::bind_method(D_METHOD("spell_stop_reason"), &TDCombatVitals::spell_stop_reason);
		ClassDB::bind_method(D_METHOD("spell_prefix", "targets", "start", "config", "rng"), &TDCombatVitals::spell_prefix);
		ClassDB::bind_method(D_METHOD("commit_prefix", "handles", "damage"), &TDCombatVitals::commit_prefix);
	}
public:
	int64_t attach(double initial) {
		if (serial == INT32_MAX || hp.size() >= UINT32_MAX) return 0;
		uint32_t slot = static_cast<uint32_t>(hp.size());
		if (!available.empty()) {
			slot = available.back();
			available.pop_back();
		} else {
			hp.push_back(0);
			taken.push_back(0);
			resist.push_back(0);
			cap.push_back(0);
			configured.push_back(0);
			generation.push_back(0);
		}
		configured[slot] = 0;
		hp[slot] = initial;
		generation[slot] = ++serial;
		return (int64_t(serial) << 32) | slot;
	}
	bool valid(int64_t handle) const {
		const auto slot = uint32_t(handle);
		return handle >= (int64_t(1) << 32) && slot < generation.size()
				&& generation[slot] == uint32_t(handle >> 32);
	}
	double health(int64_t handle) const {
		return valid(handle) ? hp[uint32_t(handle)] : 0.0;
	}
	bool set_health(int64_t handle, double value) {
		if (!valid(handle)) return false;
		hp[uint32_t(handle)] = value;
		return true;
	}
	bool retire(int64_t handle) {
		if (!valid(handle)) return false;
		const auto slot = uint32_t(handle);
		generation[slot] = 0;
		available.push_back(slot);
		return true;
	}
	bool set_magic(int64_t handle, double incoming, double resistance, double limit) {
		if (!valid(handle)) return false;
		const auto slot = uint32_t(handle);
		taken[slot] = std::max(incoming, 0.0);
		resist[slot] = resistance;
		cap[slot] = limit;
		configured[slot] = 1;
		return true;
	}
	// No precombined coefficients. Match the scalar order of multiplication,
	// including negative resistances and the post-resistance health cap.
	double magic(int64_t handle, double base, double element, double bonus, double curse, double pen) const {
		const auto slot = uint32_t(handle);
		if (!valid(handle) || !configured[slot]) return -1.0;
		double amount = base * taken[slot] * element * bonus * curse;
		const double raw = resist[slot];
		const double effective = raw >= 0.0 ? raw * (1.0 - std::clamp(pen, 0.0, 0.85)) : raw;
		amount *= std::clamp(1.0 - std::clamp(effective, -0.65, 0.90), 0.10, 1.65);
		return cap[slot] < 0.0 ? amount : std::min(amount, cap[slot]);
	}
	// A rejected row has not consumed RNG. The scratch context escapes on
	// death, shell break or dispatch and must retain its post-roll fields.
	double spell(int64_t handle, double damage, double outgoing, double element, double bonus, double curse,
			double pen, double crit_chance, double crit_multiplier, double crit_resist, double crit_reduction,
			const Ref<RandomNumberGenerator> &rng, Object *context, int critical_type) const {
		if (!valid(handle) || !configured[uint32_t(handle)] || !context) return -1.0;
		const double chance = crit_chance - std::clamp(crit_resist, 0.0, 0.75);
		if (chance > 0.0) {
			if (rng.is_null()) return -1.0;
			if (rng->randf() < chance) {
				damage *= 1.0 + std::max(0.0, crit_multiplier - 1.0) * (1.0 - std::clamp(crit_reduction, 0.0, 0.75));
				const StringName type("damage_type"), critical("is_spell_crit"), value("damage");
				context->set(type, critical_type);
				context->set(critical, true);
				context->set(value, damage);
			}
		}
		return magic(handle, std::max(damage, 0.0) * std::max(outgoing, 0.0), element, bonus, curse, pen);
	}
	int spell_stop_reason() const { return spell_stop; }
	PackedFloat64Array spell_prefix(const Array &targets, int start, const Dictionary &config,
			const Ref<RandomNumberGenerator> &rng);
	// Caller has proved the entire prefix free of callbacks. Duplicates are
	// intentional. Stop BEFORE a lethal hit so script can run death in order.
	int64_t commit_prefix(const PackedInt64Array &handles, const PackedFloat64Array &damage) {
		const auto n = handles.size();
		if (n != damage.size()) return 0;
		const auto *ids = handles.ptr();
		const auto *values = damage.ptr();
		int64_t i = 0;
		for (; i < n; ++i) {
			if (!valid(ids[i]) || !(values[i] > 0.0)) break;
			double &current = hp[uint32_t(ids[i])];
			if (!(current > values[i]) || !std::isfinite(current)) break;
			current -= values[i];
		}
		return i;
	}
};
} // namespace godot
