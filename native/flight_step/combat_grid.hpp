#pragma once
#include "combat_table.hpp"

namespace td {
// Intrusive lists are rebuilt once after motion. Positions may move within
// a cell; always test the exact radius. No per-bucket vector allocations.
class CombatGrid {
	std::vector<int32_t> heads, next;
	std::vector<int64_t> keys;
	static int32_t cell(double v) { return int32_t(std::clamp(std::floor(v / 8.), -1.e8, 1.e8)); }
	static uint64_t key(int32_t x, int32_t z) { return uint64_t(uint32_t(x)) << 32 | uint32_t(z); }
	size_t bucket(uint64_t k) const { return ((k >> 32) * 73856093u ^ uint32_t(k) * 19349663u) & (heads.size()-1); }
public:
	bool dirty = true;
	std::vector<Handle> results;
	void reserve(size_t n) {
		size_t cap = 64;
		while (cap < n * 2) cap *= 2;
		if (cap > heads.size()) { heads.resize(cap); dirty = true; }
		next.reserve(n); keys.reserve(n); results.reserve(n);
	}
	void rebuild(const CombatTable &t) {
		reserve(t.hp.size());
		std::fill(heads.begin(), heads.end(), -1);
		next.resize(t.hp.size()); keys.resize(t.hp.size());
		for (const auto i : t.units.rows()) {
			if (!t.definition[i] || (t.flags[i] & (ALIVE | HAS_PROXY)) != ALIVE) continue;
			const auto k = key(cell(t.x[i]), cell(t.z[i]));
			auto &head = heads[bucket(k)];
			keys[i] = int64_t(k); next[i] = head; head = int32_t(i);
		}
		dirty = false;
	}
	const std::vector<Handle> &query(const CombatTable &t, double x, double y, double z, double radius, bool planar,
			bool sort_birth = true) {
		results.clear();
		if (!(radius >= 0.) || !std::isfinite(x) || !std::isfinite(y) || !std::isfinite(z)) return results;
		if (dirty) rebuild(t);
		const int32_t x0 = cell(x - radius), x1 = cell(x + radius), z0 = cell(z - radius), z1 = cell(z + radius);
		const double r2 = radius * radius;
		auto test = [&](Row i) {
			if (!t.definition[i] || (t.flags[i] & (ALIVE | HAS_PROXY)) != ALIVE) return;
			const double dx = t.x[i] - x, dy = planar ? 0. : t.y[i] - y, dz = t.z[i] - z;
			if (dx * dx + dz * dz + dy * dy <= r2) results.push_back(t.units.at(i));
		};
		if (uint64_t(x1-x0+1) * (z1-z0+1) > t.units.rows().size()) {
			for (auto i : t.units.rows()) test(i);
		} else {
			for (int32_t a = x0; a <= x1; ++a) for (int32_t b = z0; b <= z1; ++b) {
				const auto k = key(a, b);
				for (auto i = heads[bucket(k)]; i >= 0; i = next[i]) if (uint64_t(keys[i]) == k) test(i);
			}
		}
		if (sort_birth) std::sort(results.begin(), results.end(), [&](Handle a, Handle b) { return t.birth[Row(a)] < t.birth[Row(b)]; });
		return results;
	}
};
} // namespace td
