#pragma once
#include "combat_buffs.hpp"
#include "spatial_index.hpp"

namespace td {
// One passive, friendly cylinder per (source handle, buff spec). Geometry
// and update cadence belong to the emitter. A single membership pool stores
// both directions so retirement touches only the retiring unit's links.
class CombatZones {
	using Id = uint32_t;
	static constexpr Id none = UINT32_MAX;
	struct List { Id head = none, tail = none; };
	struct Binding {
		Handle owner = 0;
		List emitted, received;
		Id previous = none; // One non-reentrant scan at a time.
	};
	struct Link { Id prev = none, next = none; };
	struct Member {
		Handle source = 0, target = 0;
		int64_t lease = 0; // A capped entry stays in the roster without a lease.
		unsigned spec = 0;
		Link emitted, received;
	};
	std::vector<Binding> rows;
	std::vector<Member> members;
	std::vector<Id> free_ids;

	void push(List &list, Id i, Link Member::*field) {
		if (list.tail == none) list.head = i;
		else (members[list.tail].*field).next = i;
		(members[i].*field).prev = list.tail;
		list.tail = i;
	}
	void erase(List &list, Id i, Link Member::*field) {
		const auto link = members[i].*field;
		if (link.prev == none) list.head = link.next;
		else (members[link.prev].*field).next = link.next;
		if (link.next == none) list.tail = link.prev;
		else (members[link.next].*field).prev = link.prev;
	}
	void leave(CombatTable &t, BuffStore &buffs, Id i) {
		auto &member = members[i];
		auto &binding = rows[Row(member.target)];
		if (binding.previous == i) binding.previous = none;
		erase(binding.received, i, &Member::received);
		erase(rows[Row(member.source)].emitted, i, &Member::emitted);
		if (member.lease) buffs.release(t, member.lease);
		member = Member{};
		free_ids.push_back(i);
		++exits;
	}
	void bind(CombatTable &t, BuffStore &buffs, Handle h) {
		auto &binding = rows[Row(h)];
		if (binding.owner == h) return;
		if (binding.owner) retire(t, buffs, binding.owner);
		binding.owner = h;
	}
	void enter(CombatTable &t, BuffStore &buffs, Handle source, unsigned spec, Handle target) {
		Id i;
		if (free_ids.empty()) {
			if (members.size() == members.capacity()) {
				++growths;
				reserve(rows.size(), std::max<size_t>(64, members.size() * 2));
			}
			i = Id(members.size());
			members.emplace_back();
		} else {
			i = free_ids.back();
			free_ids.pop_back();
		}
		auto &member = members[i];
		member.source = source;
		member.target = target;
		member.spec = spec;
		member.lease = buffs.enter_aura(t, target, source, spec);
		if (!member.lease) ++capped;
		push(rows[Row(source)].emitted, i, &Member::emitted);
		push(rows[Row(target)].received, i, &Member::received);
		++entries;
	}

public:
	// Keep the query snapshot in spatial order. After a script boundary,
	// revalidate both the owner and listeners before admitting another run.
	enum class Admission { projected, proxy, actor, invalid };
	template<class Next, class Admit, class Flush, class Boundary>
	static int scan_mixed(int count, Next next, Admit admit, Flush flush, Boundary boundary, bool quiet = false) {
		int cursor = 0, entries = 0;
		while (cursor < count) {
			const int i = next(cursor, quiet);
			if (i < 0) return -1;
			if (i == count) break;
			cursor = i + 1;
			++entries;
			if (quiet) {
				const auto state = admit(i);
				if (state == Admission::projected) continue;
				if (state == Admission::invalid) { --entries; continue; }
			}
			if (!flush()) return -1;
			const int state = boundary(i);
			if (state < 0) return -1;
			quiet = state > 0;
		}
		return flush() ? entries : -1;
	}

	uint64_t scans = 0, entries = 0, stays = 0, exits = 0, capped = 0, growths = 0;
	void reserve(size_t count, size_t memberships) {
		if (count > rows.size()) rows.resize(count);
		members.reserve(memberships);
		free_ids.reserve(memberships);
	}
	size_t active() const { return members.size() - free_ids.size(); }
	// The owner must also clear the unit's non-zone buffs. This method is
	// safe after logical death and ignores late requests from old generations.
	void retire(CombatTable &t, BuffStore &buffs, Handle h) {
		if (!h || Row(h) >= rows.size()) return;
		auto &binding = rows[Row(h)];
		if (binding.owner != h) return;
		while (binding.received.head != none) leave(t, buffs, binding.received.head);
		while (binding.emitted.head != none) leave(t, buffs, binding.emitted.head);
		binding = Binding{};
	}
	void remove(CombatTable &t, BuffStore &buffs, Handle source, unsigned spec) {
		if (!source || Row(source) >= rows.size() || rows[Row(source)].owner != source) return;
		for (Id i = rows[Row(source)].emitted.head; i != none;) {
			const Id next = members[i].emitted.next;
			if (members[i].spec == spec) leave(t, buffs, i);
			i = next;
		}
	}
	bool reconcile(CombatTable &t, SpatialIndex &spatial, BuffStore &buffs, Handle source, unsigned spec,
			double x, double y, double z, double radius, double low, double high) {
		if (!t.living(source) || (t.flags[Row(source)] & HAS_PROXY)) {
			retire(t, buffs, source);
			return false;
		}
		if (!buffs.supports_aura(spec) || !std::isfinite(x) || !std::isfinite(y) || !std::isfinite(z)
				|| !std::isfinite(radius) || radius < 0. || !std::isfinite(low) || !std::isfinite(high) || low > high)
			return false;
		if (t.hp.size() > rows.size()) {
			++growths;
			rows.resize(std::max(t.hp.size(), rows.size() * 2));
		}
		bind(t, buffs, source);
		auto &list = rows[Row(source)].emitted;
		size_t unmatched = 0;
		for (Id i = list.head; i != none; i = members[i].emitted.next) {
			const auto &member = members[i];
			if (member.spec != spec) continue;
			rows[Row(member.target)].previous = i;
			++unmatched;
		}
		// Grid rebuilds only when dirty but exact coordinates are always
		// tested. Unchanged cell keys never imply unchanged cylinder overlap.
		++scans;
		const auto team = t.team[Row(source)];
		for (Handle target : spatial.query(t, x, y, z, radius, true)) {
			const Row row = Row(target);
			if (t.team[row] != team || !(t.y[row] >= low && t.y[row] <= high)) continue;
			bind(t, buffs, target);
			auto &binding = rows[row];
			if (binding.previous != none) {
				binding.previous = none;
				--unmatched;
				++stays;
			} else {
				enter(t, buffs, source, spec, target);
			}
		}
		// Enter in grid birth order, then exit in original insertion order.
		// A saturated source never retries until a genuine exit and re-entry.
		if (unmatched) {
			for (Id i = list.head; i != none;) {
				const Id next = members[i].emitted.next;
				if (rows[Row(members[i].target)].previous == i) leave(t, buffs, i);
				i = next;
			}
		}
		return true;
	}
};
} // namespace td
