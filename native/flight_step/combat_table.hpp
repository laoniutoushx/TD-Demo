#pragma once
#include "combat_entities.hpp"
#include <array>
#include <cmath>
#include <algorithm>
#include <limits>

namespace td {
// All public indices are generation checked. Row indices are only valid
// inside one synchronous operation and never escape to script.
enum Attribute : unsigned {
	SPEED = 1, MAX_HP = 5, MAX_MANA = 6, TAKEN = 8, ARMOR = 24, MAGIC_RESIST = 25,
	CRIT_RESIST = 27, CRIT_REDUCTION = 28, PERCENT_RESIST = 29, MAX_HIT = 30,
	REGEN = 31, REGEN_PCT = 32, MANA_REGEN = 33, ATTR_COUNT = 34
};
enum Status : uint32_t {
	ALIVE = 1, LAYERED = 2, BOSS = 4, ELITE = 8, IMMUNE = 16, MAGIC_IMMUNE = 32,
	PHYSICAL_IMMUNE = 64, BURNING = 128, SLOWED = 256, HAS_PROXY = 512, WOUNDED = 1024,
	REGEN_AFFIX = 2048, SCRIPT_BURN = 4096, BURN_BLOCK = 8192, DISPEL_REGEN = 16384, BORROWED_VIEW = 32768, CRISIS_SLOW = 65536, FIVE_DEITY_BURN = 131072, HAS_SCRIPT_CURSE = 262144
};
enum Category : uint8_t { PHYSICAL, MAGICAL, PURE };
struct EnemySpec {
	static constexpr int stride = 20;
	std::array<double, stride> fields{};
};
struct Hit {
	Category category = PHYSICAL;
	double base = 0, outgoing = 1, factor = 1, penetration = 0, armor_floor = 0, shell_multiplier = 1;
	double crit_chance = 0, crit_multiplier = 1, percent = 0, elite_multiplier = 1;
	bool bypass = false;
	const double *factors = nullptr;
	double hit_chance = -1;
	bool pierce_magic = false;
	double tide = 1., melt = 1.;
	bool script_deity_burn = false;
	double curse_multiplier = 1.;
	double pre_percent_spirit = -1.;
};
struct Result {
	double shell = 0, shield = 0, hp = 0, rolled = 0;
	bool critical = false, broken = false, killed = false;
	int outcome = 0; // 1 miss, 2 immune, 3 zero
	double delivered() const { return shell + shield + hp; }
};

inline double physical_after_armor(double amount, double armor, double pen, double minimum) {
	const double eff = armor >= 0 ? armor * (1.0 - std::clamp(pen, 0.0, 0.85)) : armor;
	return amount * (eff < 0.0 ? std::min(1.75, 2.0 - std::pow(0.94, std::abs(eff)))
			: std::max(minimum, 1.0 / (1.0 + 0.06 * eff)));
}
inline double magic_after_resistance(double amount, double resist, double pen) {
	const double eff = resist >= 0 ? resist * (1.0 - std::clamp(pen, 0.0, 0.85)) : resist;
	return amount * std::clamp(1.0 - std::clamp(eff, -0.65, 0.90), 0.10, 1.65);
}

struct CombatTable {
	EntityStore units;
	std::vector<double> hp, mana, shell, shield, progress, base_speed, yaw, evasion;
	std::vector<float> x, y, z;
	std::vector<uint32_t> flags, control, script_control, definition;
	std::vector<int32_t> team, element;
	std::vector<uint64_t> birth, dirty, hit_serial;
	std::array<std::vector<double>, ATTR_COUNT> stat;
	std::vector<EnemySpec> specs;
	template<class Fn> void columns(Fn fn) {
		fn(hp); fn(mana); fn(shell); fn(shield); fn(progress); fn(base_speed); fn(evasion);
		fn(x); fn(y); fn(z); fn(flags); fn(control); fn(script_control); fn(definition); fn(team); fn(element);
		fn(birth); fn(dirty); fn(yaw); fn(hit_serial);
		for (auto &col : stat) fn(col);
	}
	void reserve(size_t n) {
		units.reserve(n);
		columns([n](auto &col) { col.reserve(n); });
	}
	Handle create(double initial) {
		const auto h = units.create();
		if (!h) return 0;
		const Row i = Row(h);
		if (i >= hp.size()) columns([i](auto &col) { col.resize(i + 1); });
		else columns([i](auto &col) { col[i] = 0; });
		birth[i] = units.spawned;
		hp[i] = stat[MAX_HP][i] = initial;
		stat[TAKEN][i] = 1;
		flags[i] = ALIVE;
		return h;
	}
	bool configure(Handle h, unsigned id, int owner, bool proxy) {
		if (!units.valid(h) || !id || id > specs.size()) return false;
		return apply_definition(h, id, owner, proxy, specs[id-1].fields.data());
	}
	bool apply_definition(Handle h, unsigned id, int owner, bool proxy, const double *a) {
		const Row i = Row(h);
		definition[i] = id;
		team[i] = owner;
		flags[i] = ALIVE | (a[16] ? LAYERED : 0u) | (a[17] ? BOSS : 0u)
				| (a[15] >= 2 ? ELITE : 0u) | (proxy ? HAS_PROXY : 0u);
		stat[MAX_HP][i] = a[0];
		stat[MAX_MANA][i] = mana[i] = a[1];
		stat[SPEED][i] = base_speed[i] = a[2];
		stat[ARMOR][i] = a[3];
		stat[MAGIC_RESIST][i] = a[4];
		shell[i] = a[5]; shield[i] = a[6];
		stat[REGEN][i] = a[7]; stat[REGEN_PCT][i] = a[8]; stat[MANA_REGEN][i] = a[9];
		stat[CRIT_RESIST][i] = a[10]; stat[CRIT_REDUCTION][i] = a[11];
		stat[PERCENT_RESIST][i] = a[12]; stat[MAX_HIT][i] = a[13];
		element[i] = int(a[14]);
		return true;
	}
	uint32_t block_mask(Row i) const { return control[i] | script_control[i]; }
	bool living(Handle h) const { return units.valid(h) && (flags[Row(h)] & ALIVE); }
	bool accepts(Handle h, Category cat, bool pierce_magic = false) const {
		if (cat == MAGICAL && pierce_magic) cat = PURE;
		if (!living(h)) return false;
		const uint32_t block = IMMUNE | (cat == MAGICAL ? MAGIC_IMMUNE : cat == PHYSICAL ? PHYSICAL_IMMUNE : 0u);
		const uint32_t denied = 1 | (cat == PHYSICAL ? 2 : cat == MAGICAL ? 4 : 0);
		return !(flags[Row(h)] & block) && !(block_mask(Row(h)) & denied);
	}
	// Commands arrive after source modifiers. Roll lazily in target order.
	// A reentrant callback can retire or modify the next target.
	template<typename Roll>
	Result resolve(Handle h, const Hit &c, Roll &&roll, bool defer_health = false) {
		Result r;
		if (!living(h)) return r;
		const Row i = Row(h);
		double damage = c.base;
		if (c.pre_percent_spirit >= 0.) {
			damage += std::max(0., stat[MAX_HP][i]) * c.percent * (1. - std::clamp(stat[PERCENT_RESIST][i], 0., .95));
			damage *= c.pre_percent_spirit;
		}
		const double chance = c.crit_chance - std::clamp(stat[CRIT_RESIST][i], 0., .75);
		if (chance > 0 && roll() < chance) {
			r.critical = true;
			damage *= 1. + std::max(0., c.crit_multiplier - 1.) * (1. - std::clamp(stat[CRIT_REDUCTION][i], 0., .75));
		}
		r.rolled = damage;
		// The standard Enemy has no can_move() override. Stun does not
		// suppress its evasion. Crit and miss precede immunity checks.
		if (c.hit_chance >= 0.) {
			const double miss = std::clamp(evasion[i] + (1. - c.hit_chance), 0., 1.);
			if (miss > 0. && roll() < miss) { r.critical = false; r.outcome = 1; return r; }
		}
		if (!accepts(h, c.category, c.pierce_magic)) { r.critical = false; r.outcome = 2; return r; }
		double element_factor = c.factors && element[i] >= 0 && element[i] < 7 ? c.factors[element[i]] : c.factor;
		if (stat[SPEED][i] < base_speed[i]) element_factor *= c.tide;
		if (c.script_deity_burn || (flags[i] & FIVE_DEITY_BURN)) element_factor *= c.melt;
		if (c.percent > 0 && c.pre_percent_spirit < 0.) damage += stat[MAX_HP][i] * c.percent * (1. - std::clamp(stat[PERCENT_RESIST][i], 0., .95));
		double value = std::max(0., damage) * std::max(0., c.outgoing) * std::max(0., stat[TAKEN][i]) * element_factor;
		if (flags[i] & ELITE) value *= c.elite_multiplier;
		value *= c.curse_multiplier;
		const bool layered = flags[i] & LAYERED;
		const bool defense = !c.bypass && c.category != PURE;
		if (defense && c.category == MAGICAL && (layered || std::abs(stat[MAGIC_RESIST][i]) >= 0.00001))
			value = magic_after_resistance(value, stat[MAGIC_RESIST][i], c.penetration);
		if (defense && c.category == PHYSICAL && layered)
			value = physical_after_armor(value, stat[ARMOR][i], c.penetration, c.armor_floor);
		if (stat[MAX_HIT][i] > 0. && stat[MAX_HP][i] > 0.)
			value = std::min(value, stat[MAX_HIT][i] * stat[MAX_HP][i]);
		if (layered) {
			if (defense) {
				const double mult = std::max(c.shell_multiplier, .001);
				r.shell = std::min(shell[i], value * mult);
				shell[i] -= r.shell;
				value = std::max(0., value - r.shell / mult);
				r.broken = r.shell > 0. && shell[i] <= 0.;
			}
			r.shield = std::min(shield[i], value);
			shield[i] -= r.shield;
			value -= r.shield;
		}
		r.hp = std::min(value, std::max(0., hp[i]));
		// An observing script applies the health write at its historical
		// signal boundary. Shell and shield columns have already settled.
		r.killed = r.hp > 0 && hp[i] <= r.hp;
		if (!defer_health) {
			hp[i] -= r.hp;
			if (r.killed) flags[i] &= ~ALIVE;
		}
		if (r.delivered() > 0.) {
			flags[i] |= WOUNDED;
			++hit_serial[i];
		} else r.outcome = 3;
		return r;
	}
};
} // namespace td
