#pragma once
#include "combat_grid.hpp"
#include <unordered_map>

namespace td {
// Spatial registration is deliberately separate from spawn and from the
// simulation tie-break. An interrupted spawn cannot become a valid target.
class CombatTargets {
	struct Location { uint32_t cell = 0; int offset = -1; };
	struct Binding { Handle owner = 0; int64_t order = 0, simulation = 0; Location place; };
	struct Rank { Handle handle; double score; int64_t tie, order; };
	std::vector<Binding> bindings;
	std::vector<Rank> ranked;
	// The unordered overlap API observes bucket traversal, including the
	// exact slot taken by a tail swap. Keep the identities only. Positions
	// and all radius predicates remain in the authoritative query stores.
	// Each spatial member already owns its exact slot in the cell. Mark
	// that slot for this query and sort only cells with actual matches.
	struct Slot { int64_t key, match; };
	struct Cell {
		uint64_t serial = 0, query_order = 0;
		bool selected = false;
		std::vector<Slot> members;
	};
	std::unordered_map<uint32_t, Cell> cells;
	std::vector<Cell *> selected_cells;
	std::unordered_map<int64_t, Location> actors;
	uint64_t serial = 0;
	size_t occupied = 0;
	bool by_creation = false, forward = false;
	static uint32_t coordinate(double value) {
		return uint32_t(int64_t(std::fmod(std::floor(value * .125), 65536.)) + 32768) & 65535u;
	}
	void detach(Location &p) {
		if (p.offset < 0) return;
		auto &cell = cells.at(p.cell);
		const auto moved = cell.members.back();
		if (size_t(p.offset + 1) != cell.members.size()) {
			cell.members[p.offset] = moved;
			if (moved.key < 0) actors.at(-moved.key).offset = p.offset;
			else bindings[Row(moved.key)].place.offset = p.offset;
		}
		cell.members.pop_back();
		if (cell.members.empty()) --occupied;
		p.offset = -1;
	}
	void place(Location &p, int64_t key, uint32_t cell_key) {
		if (p.offset >= 0 && p.cell == cell_key) return;
		detach(p);
		auto &cell = cells[cell_key];
		if (cell.members.empty()) { cell.serial = ++serial; ++occupied; }
		p = {cell_key, int(cell.members.size())};
		cell.members.push_back({key, 0});
	}
	void rank_location(const Location &p, int64_t result) {
		if (p.offset < 0) return;
		// Nested loops use x first, then z. Wide queries iterate cells in
		// creation order. Only get_all_units uses a forward bucket walk.
		auto &cell = cells.at(p.cell);
		if (!cell.selected) {
			const uint32_t xz = (p.cell << 16) | (p.cell >> 16);
			cell.query_order = by_creation ? cell.serial : xz;
			cell.selected = true;
			selected_cells.push_back(&cell);
		}
		cell.members[p.offset].match = result;
	}
	static bool before(const Rank &a, const Rank &b) {
		if (a.score != b.score) return a.score < b.score;
		return a.tie == b.tie ? a.order < b.order : a.tie < b.tie;
	}
public:
	void reserve(size_t n) { bindings.reserve(n); ranked.reserve(n); actors.reserve(n); selected_cells.reserve(n); }
	void clear() {
		bindings.clear(); ranked.clear(); selected_cells.clear(); cells.clear(); actors.clear();
		serial = 0; occupied = 0;
	}
	void sync_actor(int64_t id, int64_t key) {
		if (id <= 0) return;
		if (key >= 0) place(actors[id], -id, uint32_t(key));
		else if (auto it = actors.find(id); it != actors.end()) {
			detach(it->second);
			actors.erase(it);
		}
	}
	void move(Handle h, float x, float z) {
		const Row i = Row(h);
		if (i >= bindings.size() || bindings[i].owner != h) return;
		place(bindings[i].place, h, coordinate(x) | (coordinate(z) << 16));
	}
	void begin_buckets(const std::vector<Handle> &hits, double x, double z, double radius, bool all) {
		ranked.clear();
		auto span = [radius](double center) {
			return std::floor((center+radius)*.125) - std::floor((center-radius)*.125) + 1.;
		};
		by_creation = all || span(x) * span(z) > occupied;
		forward = all;
		for (Handle h : hits) {
			const Row i = Row(h);
			if (i < bindings.size() && bindings[i].owner == h) rank_location(bindings[i].place, h);
		}
	}
	void add_actor_hit(int64_t id, int index) {
		const auto it = actors.find(id);
		if (it != actors.end()) rank_location(it->second, -1 - int64_t(index));
	}
	size_t finish_buckets() {
		// No user callbacks between begin/finish. Reset the marks before
		// returning the snapshot, so nested queries can reuse all slots.
		std::sort(selected_cells.begin(), selected_cells.end(), [](const Cell *a, const Cell *b) {
			return a->query_order < b->query_order;
		});
		for (Cell *cell : selected_cells) {
			cell->selected = false;
			auto &slots = cell->members;
			const size_t count = slots.size();
			for (size_t i = 0; i < count; ++i) {
				auto &slot = slots[forward ? i : count - 1 - i];
				if (slot.match) {
					ranked.push_back({slot.match, 0., 0, 0});
					slot.match = 0;
				}
			}
		}
		selected_cells.clear();
		return ranked.size();
	}
	bool add(Handle handle, int64_t order, int64_t simulation) {
		const Row i = Row(handle);
		if (order < 1 || simulation < 1) return false;
		if (i >= bindings.size()) bindings.resize(i+1);
		if (bindings[i].owner == handle) return false;
		detach(bindings[i].place);
		bindings[i] = {handle, order, simulation};
		return true;
	}
	bool remove(Handle handle) {
		const Row i = Row(handle);
		if (handle <= 0 || i >= bindings.size() || bindings[i].owner != handle) return false;
		detach(bindings[i].place);
		bindings[i] = {};
		return true;
	}
	// Modes 0/3 are raw/legacy registration order. FIRST and NEAREST compare
	// the same score and simulation order as Turret. Modes 4 and 5 find the
	// nearest 3D and planar target, both tied by registration. Category 0 is a raw
	// overlap, 1 is targetable, 2 additionally requires magic eligibility.
	size_t collect(const CombatTable &t, const std::vector<Handle> &hits, float x, float y, float z,
			double radius, double low, double high, int64_t excluded_team, int category,
			int mode, size_t limit, double finish) {
		ranked.clear();
		for (const auto h : hits) {
			const Row i = Row(h);
			if (i >= bindings.size() || bindings[i].owner != h || t.team[i] == excluded_team ||
					t.y[i] < low || t.y[i] > high) continue;
			if (category && ((t.flags[i] & IMMUNE) || (t.block_mask(i) & (1u|8u)))) continue;
			if (category == 2 && ((t.flags[i] & MAGIC_IMMUNE) || (t.block_mask(i) & (4u|16u)))) continue;
			const auto &b = bindings[i];
			double score = 0.;
			if (mode == 4) {
				const float dx = t.x[i] - x, dy = t.y[i] - y, dz = t.z[i] - z;
				score = dx * dx + dy * dy + dz * dz;
			} else if (mode) {
				// Turret.can_fire_at uses the engine's real_t distance after
				// SpatialUnitIndex's double-precision containment check.
				const float dx = t.x[i] - x, dz = t.z[i] - z;
				const double distance = dx * dx + dz * dz;
				if (distance > radius * radius) continue;
				if (mode != 3) score = mode == 1 ? std::max(0., finish - t.progress[i]) : distance;
			}
			const Rank rank{h, score, mode == 1 || mode == 2 ? b.simulation : b.order, b.order};
			if (limit != 1 || ranked.empty()) ranked.push_back(rank);
			else if (before(rank, ranked[0])) ranked[0] = rank;
		}
		const size_t count = limit ? std::min(limit, ranked.size()) : ranked.size();
		if (count < ranked.size()) std::partial_sort(ranked.begin(), ranked.begin()+count, ranked.end(), before);
		else if (count > 1) std::sort(ranked.begin(), ranked.end(), before);
		return count;
	}
	Handle at(size_t n) const { return ranked[n].handle; }
};
} // namespace td
