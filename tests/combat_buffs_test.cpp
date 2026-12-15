// Standalone C++17 contract test. Link combat_entities.cpp, no Godot needed.
#include "combat_zones.hpp"
#include <cassert>
#include <cstdio>
#include <cstdlib>
#include <new>
#ifdef NDEBUG
#error Run this test with assertions enabled
#endif

// Count actual C++ allocations in the pre-reserved combat loop separately
// from the store's explicit capacity counters.
static size_t allocations = 0;
void *operator new(std::size_t bytes) {
	++allocations;
	if (auto *p = std::malloc(bytes ? bytes : 1)) return p;
	std::abort();
}
void *operator new[](std::size_t n) { return ::operator new(n); }
void operator delete(void *p) noexcept { std::free(p); }
void operator delete(void *p, std::size_t) noexcept { ::operator delete(p); }
void operator delete[](void *p) noexcept { ::operator delete(p); }
void operator delete[](void *p, std::size_t) noexcept { ::operator delete(p); }

using namespace td;
namespace {
enum Id : unsigned {
	STUN = 1, SLOW, ARMOR_AURA, VULNERABLE, BASE_AND_BONUS, HEALTH, SOURCE_REGEN, STACK_BURN,
	STACK_REFRESH, INDEPENDENT_REGEN, MAGIC, UNSUPPORTED_HOOK, STRONGEST, LEGACY_SHIELD,
	INCOMPATIBLE_A, INCOMPATIBLE_B, SCRIPT_ATTR, CUE, PERIODIC
};
constexpr double modifiers[] = {
	SPEED, 2, .5, 0,
	ARMOR, 0, 8, 0,
	TAKEN, 1, .3, 0,
	SPEED, 1, 1, 1,
	SPEED, 0, 1, 1,
	SPEED, 0, 2, 0,
	SPEED, 1, .25, 0,
	MAX_HP, 0, 100, 0,
	REGEN, 0, 5, 0,
	ARMOR, 0, -5, 0,
	0, 1, 1, 0
};
// group, lifetime, duration, period, policy, cap, controls, flags, offset, count
constexpr double catalog[] = {
	1, 0, 2, 0, 1, 1, 96,   0, 0, 0,
	2, 0, 1, 0, 0, 1,  0,  64, 0, 1,
	3, 1, 0, 0, 2, 2,  0,   0, 1, 1,
	4, 0, 1, 0, 0, 1,  0,   0, 2, 1,
	5, 0, 3, 0, 0, 1,  0,   0, 3, 4,
	6, 0, 1, 0, 0, 1,  0,   0, 7, 1,
	7, 1, 0, 0, 0, 1,  0,   0, 8, 1,
	8, 0, 1, 0, 2, 2,  0, 128, 9, 1,
	9, 0, 1, 0, 2, 2,  0,   2, 9, 1,
	10,0, 1, 0, 4, 1,  0,   0, 8, 1,
	11,0, 1, 0, 0, 1,  4,   0, 0, 0,
	12,0, 1, 0, 0, 1,  0,  16, 0, 0,
	13,0, 1, 0, 3, 1,  0,   0, 0, 0,
	14,2, 0, 0, 0, 1,  0,  16, 0, 0,
	15,0, 1, 0, 0, 1,  0,   0, 1, 1,
	15,0, 1, 0, 0, 1,  0,   0, 0, 1,
	16,0, 1, 0, 0, 1,  0,  16,10, 1,
	17,0, 1, 0, 0, 1,  0,  32, 0, 0,
	18,0, 1, 1, 0, 1,  0,   0, 0, 0,
};

void prepare(BuffStore &s, CombatTable &t, size_t n) {
	s.reserve(n, n * 4);
	t.reserve(n);
	assert(s.configure(catalog, std::size(catalog), modifiers, std::size(modifiers)));
}
Handle create(CombatTable &t) {
	auto h = t.create(100);
	assert(t.living(h));
	t.definition[Row(h)] = 1;
	t.base_speed[Row(h)] = t.stat[SPEED][Row(h)] = 4;
	return h;
}
void spatial_order() {
	CombatTable t;
	SpatialIndex index;
	index.reserve(16);
	const auto a = create(t), b = create(t), c = create(t);
	const uint32_t origin = 32768u | (32768u << 16);
	assert(index.add(a, 2, 12));
	index.move(a, 0, 0);
	index.sync_actor(a, origin); // Same bits, different member type.
	assert(index.add(b, 1, 11));
	index.move(b, 0, 0);
	index.sync_actor(99, origin);
	auto check = [&](std::vector<Handle> expected) {
		const auto &hits = index.query(t, 0, 0, 0, 0, true, false);
		index.begin_buckets(hits, 0, 0, 0, false);
		index.add_actor_hit(a, 0);
		index.add_actor_hit(99, 1);
		assert(index.finish_buckets() == expected.size());
		for (size_t i = 0; i < expected.size(); ++i) assert(index.at(i) == expected[i]);
	};
	check({-2, b, -1, a});
	index.sync_actor(a, -1);
	check({b, -2, a});
	assert(index.remove(b));
	check({-2, a});
	assert(index.query(t, 0, 0, 0, 0, false) == std::vector<Handle>({a, b, c}));
	t.x[Row(a)] = -8.f;
	t.y[Row(a)] = 3.f;
	index.move(a, -8, 0);
	assert(index.query(t, -8, 0, 0, 0, true, false) == std::vector<Handle>({a}));
	assert(index.query(t, -8, 0, 0, 0, false, false).empty());
	const auto &at_edge = index.query(t, -8, 0, 0, 3, false);
	assert(at_edge.size() == 1 && at_edge.front() == a);
	assert(index.query(t, 0, 0, 0, NAN, true).empty());
}
void validation() {
	CombatTable t;
	BuffStore s;
	prepare(s, t, 4);
	assert(!s.supports(0) && !s.supports(PERIODIC + 1));
	for (unsigned id = STUN; id <= PERIODIC; ++id)
		assert(s.supports(id) == (id <= MAGIC));
	assert(!s.configure(nullptr, 10, nullptr, 0));
	assert(!s.configure(catalog, 5, nullptr, 0));
	assert(!s.configure(catalog, 10, nullptr, 4));
	assert(!s.configure(catalog, 10, modifiers, 3));
	double row[] = {1, 0, 1, 0, 1, 1, 0, 0, 0, 0};
	// DEITY (256) and CURSE (512) are valid protocol flags.
	BuffStore flag_check;
	row[7] = 256 | 512;
	assert(flag_check.configure(row, 10, nullptr, 0));
	row[7] = 0;
	double invalid[] = {0, 2, -1, -1, 5, 0, 256, 1024, .5, 1};
	for (size_t k = 0; k < std::size(row); ++k) {
		std::swap(row[k], invalid[k]);
		assert(!s.configure(row, 10, nullptr, 0));
		std::swap(row[k], invalid[k]);
	}
	double mod[] = {SPEED, 0, NAN, 0};
	assert(!s.configure(row, 10, mod, 4));
	mod[2] = 0;
	mod[3] = 2;
	assert(!s.configure(row, 10, mod, 4));
	// A bad catalog must leave the previous one intact.
	const auto h = create(t);
	assert(!s.acquire(t, h, 0, UNSUPPORTED_HOOK));
	assert(!s.acquire(t, h, 0, STUN, NAN));
	assert(!s.acquire(t, h, 0, SOURCE_REGEN));
	assert(!s.acquire(t, 0, h, STUN));
	assert(s.acquire(t, h, 0, STUN));
	assert(!s.configure(nullptr, 0, nullptr, 0));
	s.clear(t, h);
	assert(s.configure(nullptr, 0, nullptr, 0) && !s.supports(STUN));
}
void renewal() {
	CombatTable t;
	BuffStore s;
	prepare(s, t, 4);
	const auto h = create(t), a = create(t), b = create(t);
	const Row i = Row(h);
	t.control[i] = 32;
	const auto stun = s.acquire(t, h, a, STUN);
	assert(stun && t.control[i] == 96);
	assert(s.acquire(t, h, b, MAGIC));
	assert(!t.accepts(h, MAGICAL) && t.accepts(h, PHYSICAL));
	s.advance(t, .5);
	assert(s.acquire(t, h, a, STUN, .1) == stun); // longest keeps 2 s
	s.advance(t, .5);
	assert(t.control[i] == 96 && t.accepts(h, MAGICAL));
	s.advance(t, 1);
	assert(t.control[i] == 32 && !s.release(t, stun) && s.active() == 0 && s.expirations == 2);

	const auto primary = s.acquire(t, h, a, VULNERABLE);
	const auto alias = s.acquire(t, h, b, VULNERABLE);
	assert(primary && alias && alias != primary && t.stat[TAKEN][i] == 1.3);
	assert(s.acquire(t, h, b, VULNERABLE, 2) == alias);
	assert(s.acquire(t, h, a, VULNERABLE, .5) == primary); // primary expires first
	s.advance(t, .5);
	assert(!s.release(t, primary) && s.active() == 1 && t.stat[TAKEN][i] == 1.3);
	s.advance(t, 1.5);
	assert(!s.release(t, alias) && s.active() == 0 && t.stat[TAKEN][i] == 1);

	const auto both = s.acquire(t, h, a, BASE_AND_BONUS);
	assert(t.stat[SPEED][i] == 14.5);
	const auto slow = s.acquire(t, h, b, SLOW);
	assert(t.stat[SPEED][i] == 7.25 && (t.flags[i] & SLOWED));
	assert(s.release(t, both) && t.stat[SPEED][i] == 2);
	assert(s.release(t, slow) && t.stat[SPEED][i] == 4 && !(t.flags[i] & SLOWED));
	t.hp[i] = 25;
	assert(s.acquire(t, h, b, HEALTH) && t.stat[MAX_HP][i] == 200 && t.hp[i] == 50);
	t.hp[i] = 30;
	s.advance(t, 1);
	assert(t.stat[MAX_HP][i] == 100 && t.hp[i] == 15);
}
void stacks_and_aura() {
	CombatTable t;
	BuffStore s;
	prepare(s, t, 4);
	const auto h = create(t), a = create(t), b = create(t);
	const Row i = Row(h);
	const auto first = s.acquire(t, h, a, STACK_BURN);
	assert(first && s.acquire(t, h, a, STACK_BURN, 2));
	assert(!s.acquire(t, h, b, STACK_BURN, 3)); // cap, renewed earliest only
	assert((t.flags[i] & BURNING) && t.stat[ARMOR][i] == -10);
	s.advance(t, 2);
	assert(s.active() == 1 && t.stat[ARMOR][i] == -5 && (t.flags[i] & BURNING));
	assert(s.release(t, first) && !(t.flags[i] & BURNING));
	assert(s.acquire(t, h, a, STACK_REFRESH));
	assert(s.acquire(t, h, a, STACK_REFRESH, 2));
	assert(!s.acquire(t, h, a, STACK_REFRESH, 3));
	s.advance(t, 2);
	assert(s.active() == 2 && t.stat[ARMOR][i] == -10);
	s.advance(t, 1);
	assert(s.active() == 0 && t.stat[ARMOR][i] == 0);
	assert(s.acquire(t, h, a, SOURCE_REGEN));
	assert(s.acquire(t, h, b, SOURCE_REGEN));
	assert(s.acquire(t, h, a, ARMOR_AURA) && s.acquire(t, h, b, ARMOR_AURA));
	assert(!s.acquire(t, h, h, ARMOR_AURA));
	s.advance(t, 50);
	assert(s.active() == 4 && t.stat[REGEN][i] == 5 && t.stat[ARMOR][i] == 16);
	s.clear(t, a);
	assert(s.active() == 2 && t.stat[REGEN][i] == 5 && t.stat[ARMOR][i] == 8);
	s.clear(t, b);
	assert(s.active() == 0 && t.stat[REGEN][i] == 0 && t.stat[ARMOR][i] == 0);
	assert(s.acquire(t, h, h, SOURCE_REGEN));
	assert(s.acquire(t, h, 0, INDEPENDENT_REGEN));
	assert(s.acquire(t, h, 0, INDEPENDENT_REGEN));
	assert(t.stat[REGEN][i] == 15);
	s.clear(t, h); // self-owned aura must unlink exactly once
	assert(s.active() == 0 && t.stat[REGEN][i] == 0 && !s.growths);
}

void reuse() {
	CombatTable t;
	BuffStore s;
	prepare(s, t, 4);
	const auto h = create(t), a = create(t);
	const auto aura = s.acquire(t, h, a, ARMOR_AURA);
	assert(aura && t.units.destroy(a)); // force stale source, without normal clear
	const auto replacement = create(t);
	assert(Row(a) == Row(replacement) && a != replacement);
	assert(s.acquire(t, replacement, 0, SLOW));
	assert(!s.release(t, aura) && t.stat[ARMOR][Row(h)] == 0);
	const auto old = s.acquire(t, h, a, STUN, .5);
	assert(old && t.units.destroy(h));
	const auto respawn = create(t);
	assert(Row(h) == Row(respawn) && h != respawn);
	const auto live = s.acquire(t, respawn, 0, STUN, 3);
	assert(live && old != live && !s.release(t, old));
	s.clear(t, h);
	s.advance(t, 1);
	assert(s.active() == 1 && t.control[Row(h)] == 96);
	assert(s.release(t, live) && t.control[Row(h)] == 0 && !s.growths);
	CombatTable t2;
	BuffStore s2;
	prepare(s2, t2, 4);
	const auto fresh = create(t2);
	assert(s2.acquire(t2, fresh, 0, STUN));
	assert(!s2.release(t2, live) && !s2.release(t2, aura) && !s2.release(t2, old));
}

void spawn_base_layers() {
	CombatTable t;
	BuffStore s;
	prepare(s, t, 4);
	double spec[] = {1,1,0,0,2,1,0,0,0,4};
	double mods[] = {SPEED,1,.25,0, ARMOR,0,5,0, MAGIC_RESIST,0,.25,0, REGEN_PCT,0,.01,0};
	assert(s.configure(spec, std::size(spec), mods, std::size(mods)));
	t.specs.resize(1);
	t.specs[0].fields[3] = 25.;
	t.specs[0].fields[4] = .25;
	const auto h = create(t);
	const Row i = Row(h);
	t.stat[SPEED][i] = 4. * 1.15; // current-only charge
	t.stat[ARMOR][i] = 45.; // armored
	t.stat[MAGIC_RESIST][i] = .35;
	t.stat[REGEN_PCT][i] = .01; // zero base gets seeded
	assert(s.acquire(t, h, h, 1));
	assert(t.stat[SPEED][i] == 5. && t.stat[ARMOR][i] == 30.);
	assert(t.stat[MAGIC_RESIST][i] == .5 && t.stat[REGEN_PCT][i] == .02);
	s.clear(t, h);
	assert(t.stat[SPEED][i] == 4. && t.stat[ARMOR][i] == 25.);
	assert(t.stat[MAGIC_RESIST][i] == .25 && t.stat[REGEN_PCT][i] == .01);
}

void clamp_limits() {
	CombatTable t;
	BuffStore s;
	prepare(s, t, 4);
	double spec[] = {1,0,1,0,0,1,0,0,0,4};
	double mods[] = {TAKEN,0,-100,0, MANA_REGEN,0,1.e6,0, MAGIC_RESIST,0,5.,0, PERCENT_RESIST,0,5.,0};
	assert(s.configure(spec, std::size(spec), mods, std::size(mods)));
	const auto h = create(t);
	const Row i = Row(h);
	assert(s.acquire(t, h, 0, 1));
	assert(t.stat[TAKEN][i] == double(.2f) && t.stat[MANA_REGEN][i] == 10000.);
	assert(t.stat[MAGIC_RESIST][i] == double(.9f) && t.stat[PERCENT_RESIST][i] == double(.95f));
	s.advance(t, 1.);
	assert(t.stat[TAKEN][i] == 1. && t.stat[MANA_REGEN][i] == 0.);
}

void strongest_slow() {
	// Authored gonggong_chill and gonggong_resonance have the same
	// group and buff_id, distinct magnitudes and duration.
	double slows[] = {
		1,0,3,0,3,5,0,64,0,1,
		1,0,4,0,3,1,0,64,1,1,
		2,1,0,0,2,1,0, 0,2,1,
	};
	double changes[] = {SPEED,1,-.16,0, SPEED,1,-.22,0, SPEED,1,.25,0};
	CombatTable t;
	BuffStore s;
	prepare(s, t, 4);
	assert(s.configure(slows, std::size(slows), changes, std::size(changes)));
	assert(s.supports(1) && s.supports(2));
	const auto h = create(t), a = create(t), b = create(t);
	const Row i = Row(h);
	const auto initial = allocations;
	const auto ordered = s.acquire_ordered(t, h, 1, 3., 42);
	assert(ordered && s.bind_ordered(ordered, 42, 17));
	assert(s.impact_allowed(t, h, ordered, 42, 17, 1, 3.));
	assert(!s.impact_allowed(t, h, ordered, 42, 18, 1, 3.));
	assert(!s.impact_allowed(t, h, ordered, 42, 17, 1, 4.));
	const auto mixed = s.acquire_ordered(t, h, 2, 4., 43);
	assert(mixed && !s.impact_allowed(t, h, ordered, 42, 17, 1, 3.));
	assert(s.release(t, mixed) && s.release(t, ordered));
	assert(!s.impact_allowed(t, h, ordered, 42, 17, 1, 3.));
	const auto first = s.acquire(t, h, a, 1);
	const auto second = s.acquire(t, h, b, 2, 1.);
	assert(first && second && first != second && t.stat[SPEED][i] == 4. + 4. * -.22);
	s.advance(t, 1.);
	assert(s.active() == 1 && t.stat[SPEED][i] == 4. + 4. * -.16 && (t.flags[i] & SLOWED));
	assert(first == s.acquire(t, h, a, 2));
	assert(s.acquire(t, h, a, 3));
	assert(s.active() == 2 && t.stat[SPEED][i] == 4. + 4. * (.25 - .22));
	s.advance(t, 4.);
	assert(s.active() == 1 && t.stat[SPEED][i] == 5. && !(t.flags[i] & SLOWED));
	s.clear(t, a);
	assert(!s.active() && t.stat[SPEED][i] == 4.);
	assert(allocations == initial && !s.growths);
	changes[5] = 2; // Mixed percentage and multiplier slows are supported.
	assert(s.configure(slows, std::size(slows), changes, std::size(changes)));
	assert(s.supports(1) && s.supports(2) && s.supports(3));
	changes[5] = 0; // Mixing additive and relative modifiers is ambiguous.
	assert(s.configure(slows, std::size(slows), changes, std::size(changes)));
	assert(!s.supports(1) && !s.supports(2) && s.supports(3));
}

// Passive emitters match the authored same-team, include-source selector.
// Each member must retain its lease state, including saturated entries.
void zones() {
	CombatTable t;
	BuffStore s;
	SpatialIndex grid;
	CombatZones zones;
	prepare(s, t, 12);
	grid.reserve(12);
	zones.reserve(12, 60);
	const auto a = create(t), b = create(t), target = create(t);
	const auto foreign = create(t), proxy = create(t), upper = create(t), lower = create(t);
	t.x[Row(a)] = t.x[Row(b)] = 80;
	t.x[Row(target)] = 4;
	t.team[Row(foreign)] = 1;
	t.flags[Row(proxy)] |= HAS_PROXY;
	t.y[Row(upper)] = 1; t.y[Row(lower)] = -1;
	// IDs 1 and 2 share a homogeneous refresh group. A different spec
	// from the very same owner must retain its own emitter claim.
	double config[] = {
		1,1,0,0,0,1,0,0,0,1, 1,1,0,0,0,1,0,0,0,1,
		2,1,0,0,2,1,0,0,1,1, 3,0,1,0,2,1,0,0,1,1,
		4,1,0,0,2,1,0,0,1,1, 4,1,0,0,2,1,0,0,2,1,
	};
	double mods[] = {SPEED,1,.25,0, ARMOR,0,4,0, ARMOR,0,9,0};
	assert(s.configure(config, std::size(config), mods, std::size(mods)));
	auto scan = [&](Handle src, unsigned spec, double radius = 4.) {
		return zones.reconcile(t, grid, s, src, spec, 0, 0, 0, radius, -1, 1);
	};
	auto speed = [&](Handle h) { return t.stat[SPEED][Row(h)]; };
	auto armor = [&](Handle h) { return t.stat[ARMOR][Row(h)]; };
	assert(!scan(a, 4) && !scan(a, 999) && !scan(a, 1, NAN));
	assert(!zones.reconcile(t, grid, s, a, 1, 0, 0, 0, 4, 2, 1));
	assert(scan(a, 1) && zones.active() == 3 && zones.entries == 3);
	assert(speed(target) == 5 && speed(upper) == 5 && speed(lower) == 5);
	assert(speed(foreign) == 4 && speed(proxy) == 4 && speed(a) == 4);
	assert(scan(a, 1) && zones.stays == 3 && s.leases == 3);
	// Move past both exact boundaries without crossing an XZ cell.
	t.x[Row(target)] = std::nextafter(4.f, 5.f);
	t.y[Row(upper)] = std::nextafter(1.f, 2.f);
	assert(scan(a, 1));
	assert(zones.active() == 1 && zones.exits == 2 && speed(target) == 4 && speed(upper) == 4);
	t.x[Row(target)] = 4; t.y[Row(upper)] = 1;
	assert(scan(a, 1) && scan(a, 2));
	assert(zones.active() == 6 && s.active() == 6 && speed(target) == 5);
	zones.remove(t, s, a, 1);
	assert(zones.active() == 3 && s.active() == 3 && speed(target) == 5);
	zones.remove(t, s, a, 2);
	assert(!zones.active() && !s.active() && speed(target) == 4);

	// The first emitter wins the one-stack cap. Removing it must not
	// cause a held-over saturated entry to be silently promoted.
	assert(scan(b, 6) && scan(a, 5) && armor(target) == 9 && zones.capped == 3);
	zones.retire(t, s, b);
	assert(scan(a, 5) && armor(target) == 0 && s.active() == 0 && zones.active() == 3);
	assert(scan(a, 5, 3.) && scan(a, 5) && armor(target) == 4 && s.active() == 1);
	assert(scan(b, 6) && armor(target) == 4 && zones.capped == 4);
	t.flags[Row(b)] &= ~ALIVE;
	assert(!scan(b, 6) && zones.active() == 3 && armor(upper) == 0);
	t.flags[Row(a)] &= ~ALIVE;
	zones.retire(t, s, a);
	assert(!zones.active() && armor(target) == 0 && !s.active());
	assert(zones.entries == zones.exits && !s.growths && !zones.growths);
}

void zone_reuse() {
	CombatTable t;
	BuffStore s;
	SpatialIndex grid;
	CombatZones zones;
	prepare(s, t, 4);
	zones.reserve(4, 8);
	grid.reserve(4);
	const auto a = create(t), b = create(t);
	auto scan = [&](Handle source) {
		return zones.reconcile(t, grid, s, source, ARMOR_AURA, 0, 0, 0, 0, 0, 0);
	};
	assert(scan(a) && scan(b) && zones.active() == 4 && s.active() == 4);
	assert(t.units.destroy(b)); // Simulate a late retire callback.
	const auto replacement = create(t);
	assert(Row(replacement) == Row(b) && b != replacement);
	assert(scan(a) && zones.active() == 2 && s.active() == 2);
	assert(t.stat[ARMOR][Row(a)] == 8 && t.stat[ARMOR][Row(replacement)] == 8);
	assert(scan(replacement) && zones.active() == 4);
	zones.retire(t, s, b);
	s.clear(t, b);
	assert(!scan(b) && zones.active() == 4 && t.stat[ARMOR][Row(replacement)] == 16);
	zones.retire(t, s, replacement);
	zones.retire(t, s, a);
	assert(zones.entries == zones.exits && !zones.active() && !s.active());
}

void zone_mass_exits() {
	constexpr size_t n = 1000;
	CombatTable t;
	BuffStore s;
	SpatialIndex grid;
	CombatZones zones;
	prepare(s, t, n);
	grid.reserve(n);
	zones.reserve(n, n * 3);
	std::array<Handle, n> targets;
	for (auto &h : targets) h = create(t);
	const auto initial = allocations;
	for (int cycle = 0; cycle < 4; ++cycle) {
		for (int pass = 0; pass < 3; ++pass) {
			for (size_t j = 0; j < 3; ++j) {
				const double x = pass == 2 ? 40. : 0.;
				assert(zones.reconcile(t, grid, s, targets[j], ARMOR_AURA, x, 0, 0, 5, -1, 1));
			}
			if (pass == 2) assert(!zones.active() && !s.active());
			else assert(zones.active() == n * 3 && s.active() == n * 2);
		}
	}
	assert(allocations == initial && !zones.growths && !s.growths);
	assert(zones.entries == n*12 && zones.stays == n*12 && zones.capped == n*4 && zones.exits == n*12);
	for (auto h : targets) assert(t.stat[ARMOR][Row(h)] == 0);
	std::printf("zone_entries=%llu stays=%llu capped=%llu exits=%llu new_calls=%zu\n",
			static_cast<unsigned long long>(zones.entries), static_cast<unsigned long long>(zones.stays),
			static_cast<unsigned long long>(zones.capped), static_cast<unsigned long long>(zones.exits),
			allocations - initial);
}

void handle_aura_projection() {
	// The same seven modifiers and group layouts as the five authored
	// campaign auras. The script holds identity, cap results and death order.
	constexpr double values[] = {
		SPEED, 1, .25, 0, MAX_HP, 1, .28, 0, ARMOR, 0, 18, 0,
		ARMOR, 1, .20, 0, MAGIC_RESIST, 0, .18, 0,
		REGEN_PCT, 0, .035, 0, REGEN, 0, 12, 0, TAKEN, 1, .10, 0
	};
	constexpr double specs[] = {
		1, 1, 0, 0, 2, 1, 0, 0, 0, 1,
		2, 1, 0, 0, 2, 1, 0, 0, 1, 1,
		3, 1, 0, 0, 2, 1, 0, 0, 2, 2,
		4, 1, 0, 0, 2, 1, 0, 0, 4, 1,
		5, 1, 0, 0, 2, 1, 0, 0, 5, 2,
		6, 1, 0, 0, 2, 1, 0, 0, 0, 1,
		7, 1, 0, 0, 2, 1, 0, 0, 7, 1,
		8, 1, 0, 0, 2, 2, 0, 0, 1, 1,
		9, 1, 0, 0, 2, 1, 1, 0, 1, 1
	};
	constexpr size_t count = 1000;
	CombatTable t;
	t.reserve(count);
	t.specs.resize(1);
	auto &f = t.specs[0].fields;
	f[0] = 100; f[2] = 4; f[3] = 12.5; f[4] = .30; f[7] = 3; f[8] = .02;
	BuffStore s;
	s.reserve(count, count);
	assert(s.configure(specs, std::size(specs), values, std::size(values)));
	std::array<Handle, count> members;
	for (auto &h : members) {
		h = t.create(100);
		assert(t.configure(h, 1, 1, false));
		const auto i = Row(h);
		t.stat[MAX_HP][i] = 2336.7;
		t.hp[i] = 100.;
		t.base_speed[i] = 5.;
		t.stat[SPEED][i] = 5.75;
		t.stat[ARMOR][i] += 20.;
		t.stat[MAGIC_RESIST][i] += .10;
		t.stat[REGEN_PCT][i] += .01;
	}
	const auto first = members.front();
	for (unsigned id : {0, 7, 8, 9, 10}) assert(!s.enter_handle_aura(t, first, id));
	const auto other = s.enter_aura(t, first, members.back(), 1);
	assert(other && !s.enter_handle_aura(t, first, 1));
	assert(s.release(t, other));
	const auto initial = allocations;
	for (auto h : members) {
		const Row i = Row(h);
		for (unsigned id = 1; id <= 5; ++id) {
			assert(!s.has_handle_aura(h, id));
			assert(s.enter_handle_aura(t, h, id));
			assert(s.has_handle_aura(h, id));
			assert(!s.enter_handle_aura(t, h, id));
		}
		assert(!s.has_handle_aura(h, 0) && !s.has_handle_aura(h, 6));
		assert(!s.enter_handle_aura(t, h, 6) && !s.leave_handle_aura(t, h, 6));
		assert(!s.enter_aura(t, h, first, 1));
		assert(t.stat[SPEED][i] == 6.25 && t.stat[ARMOR][i] == 33.);
		assert(t.stat[MAGIC_RESIST][i] == .30 + .18);
		assert(t.stat[REGEN][i] == 15. && t.stat[REGEN_PCT][i] == .02 + .035);
		assert(t.stat[MAX_HP][i] == 2336.7 + 2336.7*.28);
		assert(t.hp[i] == 100.*(t.stat[MAX_HP][i]/2336.7));
	}
	assert(!s.active() && !s.configure(specs, std::size(specs), values, std::size(values)));
	for (auto h : members) {
		const Row i = Row(h);
		t.hp[i] = 0.;
		t.flags[i] &= ~ALIVE;
		s.clear(t, h); // mark_exit must not perform script cleanup early
		assert(t.stat[SPEED][i] == 6.25 && t.stat[MAX_HP][i] > 2336.7);
		for (unsigned id : {2, 3, 1, 5, 4}) {
			assert(s.leave_handle_aura(t, h, id));
			assert(!s.has_handle_aura(h, id));
			assert(!s.leave_handle_aura(t, h, id));
		}
		assert(t.stat[MAX_HP][i] == 2336.7 && t.hp[i] == 0.);
		assert(t.stat[SPEED][i] == 5. && t.stat[ARMOR][i] == 12.5);
		assert(t.stat[MAGIC_RESIST][i] == .30 && t.stat[REGEN_PCT][i] == .02 && t.stat[REGEN][i] == 3.);
	}
	assert(allocations == initial && !s.growths);
	std::printf("handle_auras=5000 exits=5000 new_calls=%zu\n", allocations - initial);
	t.flags[Row(first)] |= ALIVE;
	assert(s.enter_handle_aura(t, first, 2));
	assert(t.units.destroy(first));
	const auto next = t.create(150);
	assert(Row(first) == Row(next) && s.enter_handle_aura(t, next, 2));
	assert(!s.has_handle_aura(first, 2) && s.has_handle_aura(next, 2));
	s.forget_handle_auras(first);
	assert(!s.leave_handle_aura(t, first, 2) && s.leave_handle_aura(t, next, 2));
	assert(t.stat[MAX_HP][Row(next)] == 150);
	assert(s.enter_handle_aura(t, next, 2));
	s.forget_handle_auras(next);
	assert(!s.leave_handle_aura(t, next, 2));
}

void no_allocations() {
	constexpr size_t n = 1000;
	CombatTable t;
	BuffStore s;
	prepare(s, t, n);
	std::array<Handle, n> targets;
	std::array<int64_t, n> tokens;
	for (auto &h : targets) h = create(t);
	const auto initial = allocations;
	for (int k = 0; k < 10; ++k) {
		for (size_t i = 0; i < n; ++i) {
			const auto h = targets[i], source = targets[(i+1) % n];
			tokens[i] = s.acquire(t, h, 0, STUN, 2.);
			assert(tokens[i] && s.acquire(t, h, source, SLOW, double(i % 4 + 1)));
			assert(s.acquire(t, h, source, ARMOR_AURA));
			assert(s.acquire(t, h, source, STACK_BURN));
		}
		for (size_t i = n; i-- > 0;) {
			const auto h = targets[i], source = targets[(i+1) % n];
			assert(s.acquire(t, h, source, SLOW, 2.)); // re-order deadlines both ways
			if (i % 2 == 0) assert(s.release(t, tokens[i]));
		}
		s.advance(t, 1);
		assert(s.active() == n*5/2);
		s.advance(t, 1);
		assert(s.active() == n);
		for (auto h : targets) s.clear(t, h);
		assert(!s.active());
	}
	assert(allocations == initial && !s.growths);
	assert(s.leases == 40000 && s.expirations == 25000);
	std::printf("leases=%llu expirations=%llu growths=%llu new_calls=%zu\n",
			static_cast<unsigned long long>(s.leases), static_cast<unsigned long long>(s.expirations),
			static_cast<unsigned long long>(s.growths), allocations - initial);
}
} // namespace

int main() {
	spatial_order();
	validation();
	renewal();
	stacks_and_aura();
	reuse();
	spawn_base_layers();
	clamp_limits();
	strongest_slow();
	handle_aura_projection();
	no_allocations();
	std::puts("M4_COMBAT_BUFFS_OK");
	zones();
	zone_reuse();
	zone_mass_exits();
	std::puts("M4_COMBAT_ZONES_OK");
}
