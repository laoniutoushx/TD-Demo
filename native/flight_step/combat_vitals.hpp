#pragma once

#include <cstdint>
#include <godot_cpp/classes/time.hpp>
#include <godot_cpp/classes/node.hpp>
#include <godot_cpp/classes/random_number_generator.hpp>
#include "slot_index.hpp"
#include "combat_table.hpp"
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
protected:
	td::CombatTable table;
	std::vector<double> &hp = table.hp;
	std::vector<double> &taken = table.stat[td::TAKEN];
	std::vector<double> &resist = table.stat[td::MAGIC_RESIST];
	std::vector<double> cap; // absolute cap for the legacy set_magic API
	// Keyed by the actor's full ObjectID. No scene pointer survives the call.
	struct Recovery {
		int64_t id = 0;
		double maximum = 0.0, rate = 0.0;
		bool mana_tick = false;
	};
	TDSlotIndex<int64_t> owners;
	std::vector<Recovery> recovery;
	std::vector<uint8_t> configured;
	int spell_stop = 0;
	Vector2i span_counts;
	std::vector<int> wounded;

protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("sync_defense","handle","layered","element","taken","resist","crit_resist","crit_reduction","percent","ratio","mana"), &TDCombatVitals::sync_defense);
		ClassDB::bind_method(D_METHOD("set_defense_stat","handle","key","value"), &TDCombatVitals::set_defense_stat);
		ClassDB::bind_method(D_METHOD("layers","handle"), &TDCombatVitals::layers);
		ClassDB::bind_method(D_METHOD("shell_at","handle"), &TDCombatVitals::shell_at);
		ClassDB::bind_method(D_METHOD("shield_at","handle"), &TDCombatVitals::shield_at);
		ClassDB::bind_method(D_METHOD("set_shell","handle","value"), &TDCombatVitals::set_shell);
		ClassDB::bind_method(D_METHOD("set_shield","handle","value"), &TDCombatVitals::set_shield);
		ClassDB::bind_method(D_METHOD("set_armor","handle","value"), &TDCombatVitals::set_armor);
		ClassDB::bind_method(D_METHOD("armor_at","handle"), &TDCombatVitals::armor_at);
		ClassDB::bind_method(D_METHOD("set_slow_group","handle","active"), &TDCombatVitals::set_slow_group);
		ClassDB::bind_method(D_METHOD("sync_speed","handle","speed","base"), &TDCombatVitals::sync_speed);
		ClassDB::bind_method(D_METHOD("reserve_rows", "capacity"), &TDCombatVitals::reserve_rows);
		ClassDB::bind_method(D_METHOD("capacity_growths"), &TDCombatVitals::capacity_growths);
		ClassDB::bind_method(D_METHOD("sync_recovery","handle","id","maximum","flat","pct","mana"), &TDCombatVitals::sync_recovery);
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
		ClassDB::bind_method(D_METHOD("spell_counts"), &TDCombatVitals::spell_counts);
		ClassDB::bind_method(D_METHOD("spell_stop_reason"), &TDCombatVitals::spell_stop_reason);
		ClassDB::bind_method(D_METHOD("spell_prefix", "targets", "start", "config", "rng"), &TDCombatVitals::spell_prefix);
		ClassDB::bind_method(D_METHOD("commit_prefix", "handles", "damage"), &TDCombatVitals::commit_prefix);
	}
public:
	void reserve_rows(int64_t count) {
		if (count <= 0 || count > 1000000) return;
		table.reserve(count); cap.reserve(count);
		configured.reserve(count); recovery.reserve(count); owners.reserve(count);
		wounded.reserve(count);
	}
	int64_t capacity_growths() const { return table.units.growths + owners.capacity_growths(); }
	virtual int64_t attach(double initial) {
		const auto h = table.create(initial);
		if (!h) return 0;
		const auto slot = td::Row(h);
		if (slot >= configured.size()) {
			recovery.resize(slot+1);
			cap.resize(slot+1);
			configured.resize(slot+1);
		}
		configured[slot] = 0;
		return h;
	}
	bool valid(int64_t handle) const { return table.units.valid(handle); }
	double health(int64_t handle) const {
		return valid(handle) ? hp[uint32_t(handle)] : 0.0;
	}
	// Actor setters publish one changed value. Script reads retain the same
	// public API and never rebuild a per-hit Dictionary of defense values.
	void sync_defense(td::Handle h, bool layered, int element, double mult, double resistance,
			double crit, double reduction, double percent, double ratio, double mana) {
		if (!valid(h)) return;
		const auto i = td::Row(h);
		if (layered) table.flags[i] |= td::LAYERED;
		else table.flags[i] &= ~td::LAYERED;
		table.element[i] = element;
		taken[i] = mult; resist[i] = resistance; table.mana[i] = mana;
		table.stat[td::CRIT_RESIST][i] = crit; table.stat[td::CRIT_REDUCTION][i] = reduction;
		table.stat[td::PERCENT_RESIST][i] = percent; table.stat[td::MAX_HIT][i] = ratio;
		configured[i] = 2;
	}
	void set_defense_stat(td::Handle h, int key, double value) {
		if (!valid(h)) return;
		const auto i = td::Row(h);
		switch (key) {
			case td::TAKEN: case td::MAGIC_RESIST: case td::CRIT_RESIST: case td::CRIT_REDUCTION:
			case td::PERCENT_RESIST: case td::MAX_HIT:
				table.stat[key][i] = value;
				break;
			case -1: table.mana[i] = value; break;
			case -2:
				if (value) table.flags[i] |= td::LAYERED;
				else table.flags[i] &= ~td::LAYERED;
				break;
			case -3:
				if (value >= INT32_MIN && value <= INT32_MAX) table.element[i] = int32_t(value);
				break;
		}
	}
	int layers(td::Handle h) const {
		if (!valid(h)) return 0;
		const auto i = td::Row(h);
		return (table.shell[i] != 0.) | ((table.shield[i] != 0.) << 1);
	}
	double shell_at(td::Handle h) const { return valid(h) ? table.shell[td::Row(h)] : 0.; }
	double shield_at(td::Handle h) const { return valid(h) ? table.shield[td::Row(h)] : 0.; }
	void set_shell(td::Handle h, double value) { if (valid(h)) table.shell[td::Row(h)] = value; }
	void set_shield(td::Handle h, double value) { if (valid(h)) table.shield[td::Row(h)] = value; }
	double armor_at(td::Handle h) const {
		return valid(h) ? table.stat[td::ARMOR][td::Row(h)] : 0.;
	}
	void set_armor(td::Handle h, double value) {
		if (!valid(h)) return;
		const auto i = td::Row(h);
		table.stat[td::ARMOR][i] = value;
	}
	void set_slow_group(td::Handle h, bool active) {
		if (!valid(h)) return;
		auto &flags = table.flags[td::Row(h)];
		if (active) flags |= td::SLOWED;
		else flags &= ~td::SLOWED;
	}
	void sync_speed(td::Handle h, double speed, double base) {
		if (!valid(h)) return;
		table.stat[td::SPEED][td::Row(h)] = speed;
		table.base_speed[td::Row(h)] = base;
	}
	bool set_health(int64_t handle, double value) {
		if (!valid(handle)) return false;
		hp[uint32_t(handle)] = value;
		return true;
	}
	virtual bool retire(int64_t handle) {
		if (!valid(handle)) return false;
		const auto slot = uint32_t(handle);
		if (recovery[slot].id) owners.erase(recovery[slot].id);
		recovery[slot] = {};
		return table.units.destroy(handle);
	}
	bool sync_recovery(int64_t handle, int64_t id, double maximum, double flat, double pct, double mana) {
		if (!id || !valid(handle)) return false;
		auto &r = recovery[uint32_t(handle)];
		if (r.id && r.id != id) return false;
		if (!r.id) {
			if (owners.lookup(id)) return false;
			owners.put(id, handle);
		}
		const td::Row slot = td::Row(handle);
		table.stat[td::MAX_HP][slot] = maximum;
		table.stat[td::REGEN][slot] = flat;
		table.stat[td::REGEN_PCT][slot] = pct;
		table.stat[td::MANA_REGEN][slot] = mana;
		r = {id, maximum, flat + maximum * std::max(0.0, pct), mana > 0.0};
		return true;
	}
	// Resolve the registered actor directly. The caller checks the concrete
	// runtime before accepting a hit. Detach invalidates both the ID and epoch.
	int64_t quiet_hit_handle(int64_t id) const {
		const auto *handle = owners.lookup(id);
		if (!handle || !valid(*handle)) return 0;
		const auto &r = recovery[uint32_t(*handle)];
		if (r.id != id || r.rate > 0.0 || !(r.maximum > 0.0)) return 0;
		return *handle;
	}
	int64_t recovery_step(int64_t id, double delta, double &after) const {
		auto *handle = owners.lookup(id);
		if (!handle || !valid(*handle)) return 0;
		const auto slot = uint32_t(*handle);
		const auto &r = recovery[slot];
		const double before = hp[slot];
		if (r.mana_tick || !(before > 0.0 && r.rate > 0.0)) return 0;
		after = before + r.rate * delta;
		// Reaching maximum changes sparse membership. Let the ordered caller
		// handle the transition and any observable life or HUD notifications.
		if (!(after < r.maximum && after - before > std::max(1., before) * 0.000011)) return 0;
		return *handle;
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
		if (!valid(handle) || configured[slot] != 1) return -1.0;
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
		if (!valid(handle) || configured[uint32_t(handle)] != 1 || !context) return -1.0;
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
	Vector2i spell_counts() const { return span_counts; }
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
