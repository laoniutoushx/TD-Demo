#pragma once
#include "combat_table.hpp"
#include <atomic>

namespace td {

// The caller resolves immunities, resistance and the control-duration window
// before acquisition. Only one service may own a given target's modifier set.
// No Node, Variant, resource pointer or callback lives in this store.
class BuffStore {
	using Id = uint32_t;
	static constexpr Id none = UINT32_MAX;
	enum : Id { REFRESH, LONGEST, STACK, STRONGEST, INDEPENDENT };
	enum : Id { REFRESH_ALL = 2, CONSUME = 4, SCRIPT = 16, CUES = 32, SLOW = 64, BURN = 128, DEITY = 256, CURSE = 512 };
	struct Modifier {
		Id attr, op;
		double value;
		bool base;
	};
	struct Spec {
		Id group, policy, cap, control, flags, first, count;
		double duration;
		bool aura, supported;
		uint64_t attrs = 0;
		Id anchor = 0;
	};
	struct List { Id head = none, tail = none; };
	struct Binding {
		bool dual_curse = false;
		Handle owner = 0;
		List incoming, outgoing;
		uint64_t attrs = 0;
		uint32_t controls = 0, saved_control = 0, status = 0, saved_status = 0;
		std::array<double, ATTR_COUNT> base{};
	};
	struct Link { Id prev = none, next = none; };
	struct LeaseOwner { int64_t id, source; };
	struct Claim {
		int64_t token = 0;
		int64_t lease_id = 0, source_id = 0;
		std::vector<LeaseOwner> aliases;
		Handle target = 0, source = 0;
		double end = 0;
		Id spec = 0, position = none, channel = 0;
		Link incoming, outgoing;
		bool alias = false;
	};
	std::vector<Spec> specs;
	std::vector<Modifier> mods;
	std::vector<Binding> rows;
	// The mixed aura controller owns lease identity and callback order.
	// Retain only the inputs needed to restore its disjoint numeric layers.
	// Unlike native Claim, these survive mark_exit until the script release.
	static constexpr std::array<Id, 6> projected = {SPEED, MAX_HP, ARMOR, MAGIC_RESIST, REGEN_PCT, REGEN};
	struct Projection {
		Handle owner = 0;
		uint64_t attrs = 0;
		std::array<Id, projected.size()> spec{};
		std::array<double, projected.size()> base{};
	};
	std::vector<Projection> projections;
	std::vector<Claim> pool;
	std::vector<Id> free_ids, deadlines;
	// Scratch reused only within one synchronous, callback-free reduction.
	std::vector<Id> winners, winner_order;
	double time = 0;
	// Epochs never restart on load or slot reuse. 0 means no new lease.
	inline static std::atomic<uint64_t> epoch{1};

	bool earlier(Id i, Id j) const {
		const auto &a = pool[i], &b = pool[j];
		return a.end == b.end ? a.token < b.token : a.end < b.end;
	}
	void place(Id pos, Id i) {
		deadlines[pos] = i;
		pool[i].position = pos;
	}
	void order(Id pos, Id i) {
		while (pos && earlier(i, deadlines[(pos-1)/2])) {
			place(pos, deadlines[(pos-1)/2]);
			pos = (pos-1)/2;
		}
		while (pos < deadlines.size()/2) {
			Id child = pos*2 + 1;
			if (child+1 < deadlines.size() && earlier(deadlines[child+1], deadlines[child])) ++child;
			if (!earlier(deadlines[child], i)) break;
			place(pos, deadlines[child]);
			pos = child;
		}
		place(pos, i);
	}
	void schedule(Id i, double end) {
		auto &c = pool[i];
		// The session timeline alone queues ordered expiry. Update the
		// numeric claim's deadline without inserting a second heap node.
		if (c.channel == ordered_channel) { c.end = end; return; }
		if (c.position == none) {
			c.position = Id(deadlines.size());
			deadlines.push_back(i);
		} else if (std::abs(c.end - end) <= 1e-7) return;
		c.end = end;
		order(c.position, i);
	}
	void unschedule(Id pos) {
		if (pos == none) return;
		Id tail = deadlines.back();
		deadlines.pop_back();
		if (pos < deadlines.size()) order(pos, tail);
	}
	void append(List &list, Id i, Link Claim::*field) {
		if (list.tail == none) list.head = i;
		else (pool[list.tail].*field).next = i;
		(pool[i].*field).prev = list.tail;
		list.tail = i;
	}
	void erase(List &list, Id i, Link Claim::*field) {
		const auto link = pool[i].*field;
		if (link.prev == none) list.head = link.next;
		else (pool[link.prev].*field).next = link.next;
		if (link.next == none) list.tail = link.prev;
		else (pool[link.next].*field).prev = link.prev;
	}

	static bool bounds(Id a, double &lo, double &hi) {
		// AttributeService stores these limits in Vector2. Preserve the
		// shipped single-precision Godot build's rounded endpoints.
		lo = 0.;
		switch (a) {
			case SPEED: hi = 20.; return true;
			case MAX_HP: lo = 1.; hi = 999999999.f; return true;
			case MAX_MANA: hi = 99999999.f; return true;
			case ARMOR: lo = -60.; hi = 400.; return true;
			case MAGIC_RESIST: lo = -.65f; hi = .90f; return true;
			case CRIT_RESIST: case CRIT_REDUCTION: hi = .75; return true;
			case PERCENT_RESIST: hi = .95f; return true;
			case MAX_HIT: hi = 1.; return true;
			case TAKEN: lo = .2f; hi = 3.; return true;
			case REGEN: hi = 100000.; return true;
			case MANA_REGEN: hi = 10000.; return true;
			case REGEN_PCT: hi = .25; return true;
			default: return false;
		}
	}
	struct Layer {
		double flat = 0, percent = 0, mult = 1;
		void apply(const Modifier &m) {
			if (m.op == 0) flat += m.value;
			else if (m.op == 1) percent += m.value;
			else mult *= m.value;
		}
	};
	static bool stronger(const Modifier &candidate, const Modifier &current) {
		// AttributeService::_is_stronger measures both values against
		// the candidate operation's identity. Equal values retain order.
		const double origin = candidate.op == 2 ? 1. : 0.;
		return std::abs(candidate.value - origin) > std::abs(current.value - origin);
	}
	static double seed(const CombatTable &t, Row i, Id attr) {
		// Enemy._apply_initial_affixes and WaveManager.register_enemy write
		// several current-only bonuses AFTER BaseUnit captures base stats.
		// AttributeService._ensure_base_seeded keeps a positive base intact.
		const auto current = t.stat[attr][i];
		double base = current;
		if (attr == SPEED) base = t.base_speed[i]; // includes swift and haste
		else if (t.definition[i] && t.definition[i] <= t.specs.size()) {
			const auto &fields = t.specs[t.definition[i] - 1].fields;
			if (attr == ARMOR) base = fields[3];
			else if (attr == MAGIC_RESIST) base = fields[4];
			else if (attr == REGEN) base = fields[7];
			else if (attr == REGEN_PCT) base = fields[8];
		}
		return base <= 0. && current > 0. ? current : base;
	}
	static void write_attribute(CombatTable &t, Row i, Id a, double raw) {
		double lo, hi;
		if (!bounds(a, lo, hi)) return;
		const double next = std::clamp(raw, lo, hi);
		const double old = t.stat[a][i];
		t.stat[a][i] = next;
		if (a == MAX_HP && old > 0. && t.hp[i] > 0. && std::abs(next - old) >= 1.e-5 * std::max(1., next))
			t.hp[i] = std::clamp(t.hp[i] * (next / old), 1., next);
		t.dirty[i] |= uint64_t(1) << a;
	}
	// Rebuild only touched attributes in source/lease order, including
	// non-invertible modifiers and clamping. Refresh aliases contribute once.
	void reconcile(CombatTable &t, Row i, uint64_t changed) {
		auto &r = rows[i];
		uint32_t controls = 0, status = 0;
		// Only the threshold matters. Rebuild on writes, never scan on hits.
		Id first_curse = none;
		r.dual_curse = false;
		uint64_t attrs = 0;
		for (Id index = r.incoming.head; index != none; index = pool[index].incoming.next) {
			const auto &c = pool[index];
			if (c.alias) continue;
			const auto &s = specs[c.spec];
			if (s.flags & CURSE) {
				if (first_curse == none) first_curse = s.group;
				else if (s.group != first_curse) r.dual_curse = true;
			}
			controls |= s.control;
			if (s.flags & SLOW) status |= SLOWED;
			if (s.flags & BURN) status |= BURNING;
			if (s.flags & DEITY) status |= FIVE_DEITY_BURN;
			attrs |= s.attrs;
		}
		r.saved_control |= t.control[i] & controls & ~r.controls;
		t.control[i] = (t.control[i] & ~r.controls) | r.saved_control | controls;
		r.saved_control &= controls;
		r.controls = controls;
		for (Id a = 1; changed && a < ATTR_COUNT; ++a) {
			const uint64_t bit = uint64_t(1) << a;
			if (!(changed & bit)) continue;
			changed &= ~bit;
			if (!(r.attrs & bit)) r.base[a] = seed(t, i, a);
			Layer base, bonus;
			for (Id k = r.incoming.head; k != none; k = pool[k].incoming.next) {
				const auto &c = pool[k];
				const auto &s = specs[c.spec];
				if (c.alias || !(s.attrs & bit)) continue;
				if (s.policy == STRONGEST) {
					auto &winner = winners[s.anchor];
					if (winner == none) winner_order.push_back(s.anchor);
					if (winner == none || stronger(mods[s.first], mods[winner]))
						winner = s.first;
					continue;
				}
				for (Id j = s.first; j < s.first + s.count; ++j) {
					const auto &m = mods[j];
					if (m.attr == a) (m.base ? base : bonus).apply(m);
				}
			}
			// AttributeService appends winners after ordinary modifiers in
			// order of first group occurrence. Magnitude ties keep the first.
			for (Id anchor : winner_order) {
				const auto &winner = mods[winners[anchor]];
				(winner.base ? base : bonus).apply(winner);
				winners[anchor] = none;
			}
			winner_order.clear();
			const double white = (r.base[a] + base.flat) * (1. + base.percent) * base.mult;
			write_attribute(t, i, a, (white + white * bonus.percent + bonus.flat) * bonus.mult);
		}
		r.attrs = attrs;
		if ((attrs & (uint64_t(1) << SPEED)) && t.stat[SPEED][i] < t.base_speed[i] * .99) status |= SLOWED;
		r.saved_status |= t.flags[i] & status & ~r.status;
		t.flags[i] = (t.flags[i] & ~r.status) | r.saved_status | status;
		r.saved_status &= status;
		r.status = status;
	}

	// A mixed lease has a script-visible ID for notification ordering,
	// but only the native claim owns its numeric layer and source links.
	static constexpr Id mixed_channel = none;
	static constexpr Id ordered_channel = none - 1;
	size_t ordered_active = 0;
	size_t mixed_active = 0;
	Id mixed_claim(Handle h, Id spec) const {
		const Row row = Row(h);
		if (!h || row >= rows.size() || rows[row].owner != h) return none;
		for (Id i = rows[row].incoming.head; i != none; i = pool[i].incoming.next)
			if (pool[i].channel == mixed_channel && pool[i].spec == spec) return i;
		return none;
	}
	void detach(CombatTable &t, Id i, bool update) {
		auto &c = pool[i];
		auto &target = rows[Row(c.target)];
		const auto &s = specs[c.spec];
		unschedule(c.position);
		erase(target.incoming, i, &Claim::incoming);
		if (s.aura && c.channel != ordered_channel) erase(rows[Row(c.source)].outgoing, i, &Claim::outgoing);
		// A terminal split reads the restored parent attributes before
		// retire(). Only this generation may still receive a mixed release.
		const bool live = update && !c.alias && (t.living(c.target) ||
				((c.channel == mixed_channel || c.channel == ordered_channel) && t.units.valid(c.target)));
		if (live && s.policy <= LONGEST) {
			for (Id k = target.incoming.head; k != none; k = pool[k].incoming.next) {
				if (specs[pool[k].spec].group != s.group) continue;
				pool[k].alias = false;
				break;
			}
		}
		if (live) reconcile(t, Row(c.target), s.attrs);
		if (c.channel == mixed_channel) --mixed_active;
		if (c.channel == ordered_channel) --ordered_active;
		c = Claim{};
		free_ids.push_back(i);
	}
	void bind(CombatTable &t, Handle h) {
		const Row i = Row(h);
		if (i >= rows.size()) {
			++growths;
			rows.resize(std::max<size_t>(i+1, rows.size()*2));
		}
		auto &r = rows[i];
		if (r.owner == h) return;
		if (r.owner) clear(t, r.owner);
		r.owner = h;
	}
	void grow(size_t count) {
		if (count <= pool.capacity()) return;
		pool.reserve(count);
		free_ids.reserve(count);
		deadlines.reserve(count);
	}
	static bool index(double v) {
		return v >= 0 && v < none && std::trunc(v) == v;
	}
	bool compatible(const Spec &a, const Spec &b) const {
		if (a.policy != b.policy) return false;
		if (a.aura != b.aura && !(a.policy == STRONGEST && (a.flags & SLOW) && (b.flags & SLOW))) return false;
		if (a.policy == STRONGEST) {
			const auto &x = mods[a.first], &y = mods[b.first];
			// Near-equal values compare equal in the script's definition
			// change check, so retain script ownership for ambiguous groups.
			const bool similar = std::abs(x.value - y.value) < 1.e-5 * std::max({1., std::abs(x.value), std::abs(y.value)});
			const bool mixed_slow = (a.flags & SLOW) && x.attr == SPEED && x.op && y.op;
			return x.attr == y.attr && (x.op == y.op || mixed_slow) && x.base == y.base && a.flags == b.flags
					&& a.control == b.control && (x.value == y.value || !similar);
		}
		if (a.policy > LONGEST) return true;
		if (a.count != b.count || a.control != b.control || a.flags != b.flags) return false;
		for (Id i = 0; i < a.count; ++i) {
			const auto &x = mods[a.first+i], &y = mods[b.first+i];
			if (x.attr != y.attr || x.op != y.op || x.value != y.value || x.base != y.base) return false;
		}
		return true;
	}

public:
	bool dual_curse(Row i) const { return i < rows.size() && rows[i].dual_curse; }
	uint64_t leases = 0, expirations = 0, growths = 0;
	void reserve(size_t count, size_t claim_count) {
		if (count > rows.size()) rows.resize(count);
		if (count > projections.size()) projections.resize(count);
		grow(claim_count);
	}
	bool owns_mixed(Handle h) const {
		const Row i = Row(h);
		if (i >= rows.size() || rows[i].owner != h) return false;
		for (Id k = rows[i].incoming.head; k != none; k = pool[k].incoming.next)
			if (pool[k].channel == mixed_channel || pool[k].channel == ordered_channel) return true;
		return false;
	}
	size_t ordered_leases() const { return ordered_active; }
	size_t mixed_leases() const { return mixed_active; }
	size_t active() const { return pool.size() - free_ids.size(); }
	// Lengths are element counts, not bytes or row counts. Reject malformed
	// catalogs atomically. Well-formed script-only groups stay unsupported.
	bool configure(const double *data, size_t n, const double *values, size_t m) {
		if (active() || n%10 || m%4 || (n && !data) || (m && !values) || n/10 >= none || m/4 >= none)
			return false;
		for (const auto &p : projections) if (p.attrs) return false;
		std::vector<Modifier> next_mods;
		std::vector<Spec> next_specs(1);
		next_mods.reserve(m/4);
		next_specs.reserve(n/10 + 1);
		for (size_t i = 0; i < m; i += 4) {
			const auto *v = values+i;
			if (!index(v[0]) || !index(v[1]) || v[1] > 2 || !std::isfinite(v[2]) || !index(v[3]) || v[3] > 1)
				return false;
			next_mods.push_back({Id(v[0]), Id(v[1]), v[2], bool(v[3])});
		}
		for (size_t i = 0; i < n; i += 10) {
			const auto *d = data+i;
			for (int f : {0,1,4,5,6,7,8,9}) if (!index(d[f])) return false;
			if (!d[0] || !std::isfinite(d[2]) || d[2] < 0. || !std::isfinite(d[3]) || d[3] < 0 || d[4] > 4 ||
					!d[5] || d[6] > 255 || d[7] > 1023 || d[8]+d[9] > m/4 ||
					(d[1] > 1 && (d[1] != 2 || !(Id(d[7]) & SCRIPT))))
				return false;
			Spec s{Id(d[0]), Id(d[4]), Id(d[5]), Id(d[6]), Id(d[7]), Id(d[8]), Id(d[9]), d[2],
					d[1] == 1, d[3] == 0 && (d[4] != STRONGEST || d[9] == 1)
						&& !(Id(d[7]) & (CONSUME|SCRIPT|CUES))};
			for (Id j = s.first; j < s.first + s.count; ++j) {
				const Id a = next_mods[j].attr;
				double lo, hi;
				if (bounds(a, lo, hi)) s.attrs |= uint64_t(1) << a;
				else s.supported = false;
			}
			next_specs.push_back(s);
		}
		specs.swap(next_specs);
		mods.swap(next_mods);
		winners.assign(specs.size(), none);
		winner_order.reserve(specs.size());
		// Incompatible definitions in one group must not split ownership.
		for (Id i = 1; i < specs.size(); ++i) {
			specs[i].anchor = i;
			for (Id j = 1; j < i; ++j) {
				if (specs[i].group != specs[j].group) continue;
				specs[i].anchor = specs[j].anchor;
				if (!specs[i].supported || !specs[j].supported || !compatible(specs[i], specs[j])) {
					specs[specs[j].anchor].supported = specs[i].supported = specs[j].supported = false;
				}
			}
		}
		for (Id i = 1; i < specs.size(); ++i)
			specs[i].supported = specs[specs[i].anchor].supported;
		time = 0.;
		return true;
	}
	bool supports(unsigned id) const {
		return id && id < specs.size() && specs[id].supported;
	}
	bool supports_aura(unsigned id) const { return supports(id) && specs[id].aura; }
	// Only an exact passive projection proves that this generation owns
	// the requested cap. A shared attribute or a script lease never does.
	bool has_handle_aura(Handle h, unsigned id) const {
		const Row i = Row(h);
		if (mixed_claim(h, id) != none) return true;
		if (!id || i >= projections.size()) return false;
		const auto &p = projections[i];
		return p.owner == h && std::find(p.spec.begin(), p.spec.end(), id) != p.spec.end();
	}
	// Script admission checks observers, ownership of script modifiers and
	// the exact group. Refuse unknown layouts before changing any column.
	bool enter_handle_aura(CombatTable &t, Handle h, unsigned id, Handle source = 0) {
		if (!t.living(h) || !supports_aura(id)) return false;
		const auto &s = specs[id];
		const Row i = Row(h);
		if (s.policy != STACK || s.cap != 1 || s.control || s.flags || !s.count || s.count > 2 ||
				(!source && i < rows.size() && rows[i].owner == h && (rows[i].attrs & s.attrs))) return false;
		uint64_t pending = s.attrs;
		for (Id a : projected) pending &= ~(uint64_t(1) << a);
		if (pending) return false;
		for (Id k = s.first; k < s.first + s.count; ++k)
			if (mods[k].base) return false;
		if (source) {
			if (mixed_claim(h, id) != none) return false;
			if (!acquire_channel(t, h, source, id, -1., mixed_channel)) return false;
			++mixed_active;
			return true;
		}
		if (i >= projections.size()) {
			++growths;
			projections.resize(std::max<size_t>(i+1, projections.size()*2));
		}
		auto &p = projections[i];
		if (p.owner != h) { p = Projection{}; p.owner = h; }
		if (p.attrs & s.attrs) return false;
		p.attrs |= s.attrs;
		for (size_t j = 0; j < projected.size(); ++j) {
			const Id a = projected[j];
			if (!(s.attrs & (uint64_t(1) << a))) continue;
			Layer bonus;
			for (Id k = s.first; k < s.first + s.count; ++k)
				if (mods[k].attr == a) bonus.apply(mods[k]);
			p.spec[j] = id;
			const double base = p.base[j] = seed(t, i, a);
			write_attribute(t, i, a, (base + base * bonus.percent + bonus.flat) * bonus.mult);
		}
		return true;
	}
	bool leave_handle_aura(CombatTable &t, Handle h, unsigned id) {
		const Id index = mixed_claim(h, id);
		if (index != none) return release(t, pool[index].token);
		const Row i = Row(h);
		if (!t.units.valid(h) || !supports_aura(id) || i >= projections.size()) return false;
		auto &p = projections[i];
		if (p.owner != h || !(p.attrs & specs[id].attrs)) return false;
		for (size_t j = 0; j < projected.size(); ++j)
			if ((specs[id].attrs & (uint64_t(1) << projected[j])) && p.spec[j] != id) return false;
		for (size_t j = 0; j < projected.size(); ++j) {
			if (p.spec[j] != id) continue;
			write_attribute(t, i, projected[j], p.base[j]);
			p.spec[j] = 0;
		}
		p.attrs &= ~specs[id].attrs;
		return true;
	}
	void forget_handle_auras(Handle h) {
		const Row i = Row(h);
		if (i < projections.size() && projections[i].owner == h) projections[i] = Projection{};
	}
	// Numeric ownership for a script-observable timer. The global timeline
	// retains its serial relative to periodic effects and alias promotions.
	int64_t acquire_ordered(CombatTable &t, Handle target, unsigned id, double duration, Handle source) {
		if (!supports(id) || !t.living(target)) return 0;
		const auto &s = specs[id];
		if (s.aura ? !(s.flags & SLOW) || !source : duration <= 0.) return 0;
		const Row i = Row(target);
		if (i < rows.size() && rows[i].owner == target) {
			for (Id k = rows[i].incoming.head; k != none; k = pool[k].incoming.next)
				if (specs[pool[k].spec].group == s.group &&
						(s.policy != STRONGEST || pool[k].source == source)) return 0;
		}
		const auto token = acquire_channel(t, target, source, id, duration, ordered_channel);
		if (token) ++ordered_active;
		return token;
	}
	// A recycled pool slot must never inherit the old public lease.
	bool bind_ordered(int64_t token, int64_t lid, int64_t source_id) {
		const Id i = Id(token);
		if (lid <= 0 || i >= pool.size() || pool[i].token != token || pool[i].channel != ordered_channel) return false;
		auto &c = pool[i];
		if (!c.lease_id) {
			c.lease_id = lid;
			c.source_id = source_id;
			return true;
		}
		if (specs[c.spec].policy > LONGEST || lid <= c.lease_id ||
				(!c.aliases.empty() && lid <= c.aliases.back().id)) return false;
		c.aliases.push_back({lid, source_id});
		return true;
	}
	// Expired aliases are removed before the primary. Preserve survivor
	// order, including a same-tick cancellation inside an expiry callback.
	int64_t remove_ordered_owner(int64_t token, int64_t lid) {
		const Id i = Id(token);
		if (lid <= 0 || i >= pool.size() || pool[i].token != token || pool[i].channel != ordered_channel) return -1;
		auto &c = pool[i];
		if (lid == c.lease_id) {
			if (c.aliases.empty()) return 0; // numeric release follows the expiry hook
			c.lease_id = c.aliases.front().id;
			c.source_id = c.aliases.front().source;
			c.aliases.erase(c.aliases.begin());
		} else {
			auto it = std::lower_bound(c.aliases.begin(), c.aliases.end(), lid,
					[](const LeaseOwner &v, int64_t key) { return v.id < key; });
			if (it == c.aliases.end() || it->id != lid) return -1;
			c.aliases.erase(it);
		}
		return c.lease_id;
	}
	int64_t ordered_id(int64_t token) const {
		const Id i = Id(token);
		return i < pool.size() && pool[i].token == token ? pool[i].lease_id : 0;
	}
	size_t queued_deadlines() const { return deadlines.size(); }
	bool matches_ordered(int64_t token, Handle h, Handle source, unsigned spec) const {
		const Id i = Id(token);
		return i < pool.size() && pool[i].token == token && pool[i].target == h &&
			pool[i].lease_id == int64_t(source) && pool[i].spec == spec && pool[i].channel == ordered_channel;
	}
	// Only the sole, primary source of an ordered slow may use the span.
	bool impact_allowed(const CombatTable &t, Handle h, int64_t token, int64_t lid,
			int64_t source, unsigned spec, double duration) const {
		const Id i = Id(token);
		if (!source || lid <= 0 || !t.living(h) || !supports(spec) || i >= pool.size()
				|| !(duration > 0.) || !std::isfinite(time + duration)) return false;
		const auto &c = pool[i];
		const auto &s = specs[spec];
		if (c.token != token || c.target != h || c.channel != ordered_channel || c.spec != spec
				|| c.lease_id != lid || c.source_id != source || !c.aliases.empty()
				|| s.policy != STRONGEST || !(s.flags & SLOW) || s.aura || s.duration != duration
				|| (t.flags[Row(h)] & (IMMUNE | MAGIC_IMMUNE))) return false;
		for (Id j = rows[Row(h)].incoming.head; j != none; j = pool[j].incoming.next)
			if (j != i && specs[pool[j].spec].group == s.group) return false;
		return true;
	}
	bool renew_ordered(int64_t token, double duration) {
		const Id i = Id(token);
		if (i >= pool.size() || pool[i].token != token || pool[i].channel != ordered_channel
				|| duration < 0. || !std::isfinite(time + duration)) return false;
		schedule(i, time + duration);
		return true;
	}
	int64_t acquire(CombatTable &t, Handle target, Handle source, unsigned id, double duration = -1.) {
		return acquire_channel(t, target, source, id, duration, 0);
	}
	// Each emitter owns a separate source token even if two emitters on
	// the same enemy share one stacking group. Death still uses its handle.
	int64_t enter_aura(CombatTable &t, Handle target, Handle source, unsigned id) {
		return supports_aura(id) ? acquire_channel(t, target, source, id, -1., id) : 0;
	}
private:
	int64_t acquire_channel(CombatTable &t, Handle target, Handle source, unsigned id, double duration, Id channel) {
		if (!supports(id) || !t.living(target) || !std::isfinite(duration)) return 0;
		const auto &s = specs[id];
		const auto row = Row(target);
		if (row < projections.size() && projections[row].owner == target && (projections[row].attrs & s.attrs)) return 0;
		if (s.aura && channel != ordered_channel && !t.living(source)) return 0;
		if (duration < 0) duration = s.duration;
		const double end = time + std::max(0., duration);
		if (!std::isfinite(end)) return 0;
		bind(t, target);
		if (s.aura && channel != ordered_channel) bind(t, source);
		auto &target_list = rows[Row(target)].incoming;
		Id primary = none, existing = none, earliest = none, count = 0;
		if (s.policy != INDEPENDENT) {
			for (Id i = target_list.head; i != none; i = pool[i].incoming.next) {
				auto &c = pool[i];
				if (specs[c.spec].group != s.group) continue;
				++count;
				if (primary == none) primary = i;
				if (c.source == source && c.channel == channel) existing = i;
				if (earliest == none || c.end < pool[earliest].end) earliest = i;
				if (s.policy == STACK && !s.aura && (s.flags & REFRESH_ALL))
					schedule(i, std::max(end, c.end));
			}
		}
		if (s.policy == STRONGEST && existing != none) {
			auto &c = pool[existing];
			if (!s.aura) schedule(existing, end);
			if (mods[specs[c.spec].first].value != mods[s.first].value ||
					mods[specs[c.spec].first].op != mods[s.first].op) {
				// A changed source reacquires its attribute at the tail.
				erase(target_list, existing, &Claim::incoming);
				c.incoming = Link{};
				append(target_list, existing, &Claim::incoming);
				c.spec = id;
				reconcile(t, Row(target), s.attrs);
			}
			return c.token;
		}
		if (s.policy == STACK && count >= s.cap) {
			if (!s.aura) schedule(earliest, std::max(end, pool[earliest].end));
			return 0; // Existing stack refreshed. No lease belongs to the new source.
		}
		const bool alias = s.policy <= LONGEST && primary != none;
		if (alias) {
			if (!s.aura) {
				auto renew = [&](Id i) { schedule(i, s.policy == LONGEST ? std::max(pool[i].end, end) : end); };
				renew(primary);
				if (existing != none && existing != primary) renew(existing);
			}
			if (existing != none) return pool[existing].token;
		}
		const auto stamp = epoch.fetch_add(1, std::memory_order_relaxed);
		if (stamp > INT32_MAX) return 0;
		Id i;
		if (free_ids.empty()) {
			if (pool.size() >= none) return 0;
			if (pool.size() >= pool.capacity()) {
				++growths;
				grow(std::max<size_t>(64, pool.size()*2));
			}
			i = Id(pool.size());
			pool.emplace_back();
		} else {
			i = free_ids.back();
			free_ids.pop_back();
		}
		auto &c = pool[i];
		c.target = target;
		c.source = source;
		c.spec = id;
		c.channel = channel;
		c.alias = alias;
		c.token = int64_t((stamp << 32) | i);
		append(target_list, i, &Claim::incoming);
		if (!s.aura) schedule(i, end);
		else if (channel != ordered_channel) append(rows[Row(source)].outgoing, i, &Claim::outgoing);
		if (!alias) reconcile(t, Row(target), s.attrs);
		++leases;
		return c.token;
	}
public:
	bool release(CombatTable &t, int64_t token, bool expired = false) {
		const Id i = Id(token);
		if (token <= 0 || i >= pool.size() || pool[i].token != token) return false;
		if (expired && pool[i].channel == ordered_channel && pool[i].end <= time + 1.e-6) ++expirations;
		detach(t, i, true);
		return true;
	}
	void clear(CombatTable &t, Handle target) {
		if (!target || Row(target) >= rows.size()) return;
		auto &r = rows[Row(target)];
		if (r.owner != target) return;
		while (r.incoming.head != none) detach(t, r.incoming.head, false);
		if (t.living(target)) reconcile(t, Row(target), r.attrs);
		while (r.outgoing.head != none) detach(t, r.outgoing.head, true);
		r = Binding{};
	}
	void advance(CombatTable &t, double delta) {
		if (delta < 0 || !std::isfinite(time+delta)) return;
		time += delta;
		while (!deadlines.empty() && pool[deadlines.front()].end <= time + 1.e-6) {
			detach(t, deadlines.front(), true);
			++expirations;
		}
	}
};
} // namespace td
