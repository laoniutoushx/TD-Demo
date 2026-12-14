#pragma once
#include "combat_vitals_core.hpp"

namespace godot {
template<class Adapter> void bind_vitals() {
	ClassDB::bind_method(D_METHOD("sync_defense","handle","layered","element","taken","resist","crit_resist","crit_reduction","percent","ratio","mana"), &Adapter::sync_defense);
	ClassDB::bind_method(D_METHOD("set_defense_stat","handle","key","value"), &Adapter::set_defense_stat);
	ClassDB::bind_method(D_METHOD("layers","handle"), &Adapter::layers);
	ClassDB::bind_method(D_METHOD("shell_at","handle"), &Adapter::shell_at);
	ClassDB::bind_method(D_METHOD("shield_at","handle"), &Adapter::shield_at);
	ClassDB::bind_method(D_METHOD("set_shell","handle","value"), &Adapter::set_shell);
	ClassDB::bind_method(D_METHOD("set_shield","handle","value"), &Adapter::set_shield);
	ClassDB::bind_method(D_METHOD("set_armor","handle","value"), &Adapter::set_armor);
	ClassDB::bind_method(D_METHOD("armor_at","handle"), &Adapter::armor_at);
	ClassDB::bind_method(D_METHOD("set_slow_group","handle","active"), &Adapter::set_slow_group);
	ClassDB::bind_method(D_METHOD("sync_speed","handle","speed","base"), &Adapter::sync_speed);
	ClassDB::bind_method(D_METHOD("reserve_rows", "capacity"), &Adapter::reserve_rows);
	ClassDB::bind_method(D_METHOD("capacity_growths"), &Adapter::capacity_growths);
	ClassDB::bind_method(D_METHOD("sync_recovery","handle","id","maximum","flat","pct","mana"), &Adapter::sync_recovery);
	ClassDB::bind_method(D_METHOD("attach", "health"), &Adapter::attach);
	ClassDB::bind_method(D_METHOD("valid", "handle"), &Adapter::valid);
	ClassDB::bind_method(D_METHOD("health", "handle"), &Adapter::health);
	ClassDB::bind_method(D_METHOD("set_health", "handle", "value"), &Adapter::set_health);
	ClassDB::bind_method(D_METHOD("retire", "handle"), &Adapter::retire);
	ClassDB::bind_method(D_METHOD("set_magic", "handle", "taken", "resist", "cap"), &Adapter::set_magic);
	ClassDB::bind_method(D_METHOD("magic", "handle", "base", "element", "bonus", "curse", "pen"), &Adapter::magic);
	ClassDB::bind_method(D_METHOD("spell", "handle", "damage", "outgoing", "element", "bonus", "curse",
			"pen", "crit_chance", "crit_multiplier", "crit_resist", "crit_reduction", "rng", "context", "critical_type"),
			&Adapter::spell);
	ClassDB::bind_method(D_METHOD("spell_counts"), &Adapter::spell_counts);
	ClassDB::bind_method(D_METHOD("spell_stop_reason"), &Adapter::spell_stop_reason);
	ClassDB::bind_method(D_METHOD("spell_prefix", "targets", "start", "config", "rng"), &Adapter::spell_prefix);
	ClassDB::bind_method(D_METHOD("commit_prefix", "handles", "damage"), &Adapter::commit_prefix);
}

class TDCombatVitals : public RefCounted {
	GDCLASS(TDCombatVitals, RefCounted)
	CombatVitals vitals{this};
protected:
	static void _bind_methods() { bind_vitals<TDCombatVitals>(); }
public:
	CombatVitals &vital_store() { return vitals; }
	void reserve_rows(int64_t count) { vitals.reserve_rows(count); }
	int64_t capacity_growths() const { return vitals.capacity_growths(); }
	int64_t attach(double initial) { return vitals.attach(initial); }
	bool valid(int64_t handle) const { return vitals.valid(handle); }
	double health(int64_t handle) const { return vitals.health(handle); }
	void sync_defense(td::Handle h, bool layered, int element, double mult, double resistance,
			double crit, double reduction, double percent, double ratio, double mana) { vitals.sync_defense(h, layered, element, mult, resistance, crit, reduction, percent, ratio, mana); }
	void set_defense_stat(td::Handle h, int key, double value) { vitals.set_defense_stat(h, key, value); }
	int layers(td::Handle h) const { return vitals.layers(h); }
	double shell_at(td::Handle h) const { return vitals.shell_at(h); }
	double shield_at(td::Handle h) const { return vitals.shield_at(h); }
	void set_shell(td::Handle h, double value) { vitals.set_shell(h, value); }
	void set_shield(td::Handle h, double value) { vitals.set_shield(h, value); }
	double armor_at(td::Handle h) const { return vitals.armor_at(h); }
	void set_armor(td::Handle h, double value) { vitals.set_armor(h, value); }
	void set_slow_group(td::Handle h, bool active) { vitals.set_slow_group(h, active); }
	void sync_speed(td::Handle h, double speed, double base) { vitals.sync_speed(h, speed, base); }
	bool set_health(int64_t handle, double value) { return vitals.set_health(handle, value); }
	bool retire(int64_t handle) { return vitals.retire(handle); }
	bool sync_recovery(int64_t handle, int64_t id, double maximum, double flat, double pct, double mana) { return vitals.sync_recovery(handle, id, maximum, flat, pct, mana); }
	int64_t quiet_hit_handle(int64_t id) const { return vitals.quiet_hit_handle(id); }
	int64_t recovery_step(int64_t id, double delta, double &after) const { return vitals.recovery_step(id, delta, after); }
	bool set_magic(int64_t handle, double incoming, double resistance, double limit) { return vitals.set_magic(handle, incoming, resistance, limit); }
	double magic(int64_t handle, double base, double element, double bonus, double curse, double pen) const { return vitals.magic(handle, base, element, bonus, curse, pen); }
	double spell(int64_t handle, double damage, double outgoing, double element, double bonus, double curse,
			double pen, double crit_chance, double crit_multiplier, double crit_resist, double crit_reduction,
			const Ref<RandomNumberGenerator> &rng, Object *context, int critical_type) const { return vitals.spell(handle, damage, outgoing, element, bonus, curse, pen, crit_chance, crit_multiplier, crit_resist, crit_reduction, rng, context, critical_type); }
	int spell_stop_reason() const { return vitals.spell_stop_reason(); }
	Vector2i spell_counts() const { return vitals.spell_counts(); }
	PackedFloat64Array spell_prefix(const Array &targets, int start, const Dictionary &config,
			const Ref<RandomNumberGenerator> &rng) { return vitals.spell_prefix(targets, start, config, rng); }
	int64_t commit_prefix(const PackedInt64Array &handles, const PackedFloat64Array &damage) { return vitals.commit_prefix(handles, damage); }
};
} // namespace godot
