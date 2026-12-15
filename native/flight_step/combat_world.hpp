#pragma once
#include "combat_vitals.hpp"
#include "buff_timeline.hpp"
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include "spatial_index.hpp"
#include "combat_buffs.hpp"
#include "combat_zones.hpp"
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

#include "combat_movement.hpp"
#include "combat_events.hpp"
#include "combat_observers.hpp"
#include "combat_damage.hpp"

namespace godot {
class TDCombatWorld : public RefCounted {
	GDCLASS(TDCombatWorld, RefCounted)
	CombatVitals vitals;
	td::CombatTable &table = vitals.table;
	td::SpatialIndex spatial;
	td::BuffStore buffs;
	td::CombatZones zones;
	// Mixed formations include Boss actors. Keep one roster per source and
	// preserve spatial swap order instead of running a second native sweep.
	struct MixedZone { td::Handle owner{}; unsigned spec{}; Ref<TDAuraRoster> roster; };
	std::vector<MixedZone> mixed;
	size_t mixed_count = 0;
	uint64_t mixed_scans = 0;
	void release_mixed(td::Handle h, unsigned spec = 0) {
		if (Row(h) >= mixed.size()) return;
		auto &z = mixed[Row(h)];
		if (z.owner && z.owner == h && (!spec || z.spec == spec)) {
			z = MixedZone{};
			--mixed_count;
		}
	}
	bool catalog_loaded = false;
	int64_t session_id = 0;
	bool open = false;
	using Handle = td::Handle;
	using Row = td::Row;
	bool owns(Handle h) const { return table.living(h) && !(table.flags[Row(h)] & td::HAS_PROXY); }
	static bool finite(const PackedFloat64Array &a) {
		return !a.size() || std::all_of(a.ptr(), a.ptr()+a.size(), [](double n){ return std::isfinite(n); });
	}
public:
	enum Observer { OBS_TEMP_SHIELD = 1, OBS_DAMAGE_CB = 2, OBS_LEGACY_EVASION = 4, OBS_SIGNAL = 8, OBS_HIT_TRAITS = 16, OBS_RULE_OWNER = 32, OBS_META_IMMUNE = 64 };
	using Span = DamageResolver::Span;
	static constexpr auto SPAN_AUDIO = DamageResolver::SPAN_AUDIO;
	static constexpr auto SPAN_CRIT = DamageResolver::SPAN_CRIT;
	static constexpr auto SPAN_SHELL = DamageResolver::SPAN_SHELL;
	static constexpr auto SPAN_INHERITED = DamageResolver::SPAN_INHERITED;
	static constexpr auto SPAN_PRESENT = DamageResolver::SPAN_PRESENT;
	static constexpr auto SPAN_CURSE = DamageResolver::SPAN_CURSE;
	static constexpr auto SPAN_VIEWS = DamageResolver::SPAN_VIEWS;
private:
	MovementSystem motion{table, spatial};
	ObserverRegistry registry{table, {}, 0, OBS_HIT_TRAITS};
	EventBuffer log;
	DamageResolver resolver{table, buffs, zones, registry, log, open, session_id};
protected:
	static void _bind_methods();
public:
	CombatVitals &vital_store() { return vitals; }
	void reserve_rows(int64_t count) { vitals.reserve_rows(count); }
	int64_t capacity_growths() const { return vitals.capacity_growths(); }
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
	bool sync_recovery(int64_t handle, int64_t id, double maximum, double flat, double pct, double mana) { return vitals.sync_recovery(handle, id, maximum, flat, pct, mana); }
	int64_t quiet_hit_handle(int64_t id) const { return vitals.quiet_hit_handle(id); }
	int64_t recovery_step(int64_t id, double delta, double &after) const { return vitals.recovery_step(id, delta, after); }
	bool set_magic(int64_t handle, double incoming, double resistance, double limit) { return vitals.set_magic(handle, incoming, resistance, limit); }
	double magic(int64_t handle, double base, double element, double bonus, double curse, double pen) const { return vitals.magic(handle, base, element, bonus, curse, pen); }
	double spell(int64_t handle, double damage, double outgoing, double element, double bonus, double curse,
			double pen, double crit_chance, double crit_multiplier, double crit_resist, double crit_reduction,
			const Ref<RandomNumberGenerator> &rng, Dictionary result) const { return vitals.spell(handle, damage, outgoing, element, bonus, curse, pen, crit_chance, crit_multiplier, crit_resist, crit_reduction, rng, result); }
	int spell_stop_reason() const { return vitals.spell_stop_reason(); }
	Vector2i spell_counts() const { return vitals.spell_counts(); }
	PackedFloat64Array spell_prefix(const Array &targets, int start, const Dictionary &config,
			const Ref<RandomNumberGenerator> &rng) { return vitals.spell_prefix(targets, start, config, rng); }
	int64_t commit_prefix(const PackedInt64Array &handles, const PackedFloat64Array &damage) { return vitals.commit_prefix(handles, damage); }
	void bind_observers(Handle h, int64_t proxy, uint32_t mask, bool dual, bool burn) { registry.bind_observers(h, proxy, mask, dual, burn); }
	bool bind_view_inputs(Handle h, int64_t session, int64_t proxy, const Array &callbacks,
			const Dictionary &shields, const Dictionary &evasion) {
		return impact_view_valid(h, session) && registry.bind_inputs(h, proxy, callbacks, shields, evasion);
	}
	int observer_mask(Handle h) const { return registry.observer_mask(h); }
	void set_observer(Handle h, uint32_t bit, bool enabled) { registry.set_observer(h, bit, enabled); }
	void set_observed_status(Handle h, bool traits, bool dual, bool burn) { registry.set_observed_status(h, traits, dual, burn); }
	bool observe_view(const Ref<TDDamageSpanRequest> &request, Handle h, int64_t session,
			int64_t proxy, uint32_t mask, bool dual, bool burn) {
		if (request.is_null()) return false;
		request->observation = {};
		if (!impact_view_valid(h, session) || !proxy || mask || request->approved != h) return false;
		const auto &o = registry.observations[Row(h)];
		if (o.handle != h || o.proxy != proxy || !o.inputs || o.mask) return false;
		request->observation = {h, session, proxy, o.revision, resolver.submission + 1, dual, burn};
		return true;
	}
	void set_view(Handle h, bool attached) { registry.set_view(h, attached); }
	PackedInt64Array drain_deaths() { return log.drain_deaths(); }
	int resolve_span(const Ref<TDDamageSpanRequest> &request, const Ref<TDDamageSpanResult> &result) {
		return resolver.resolve_span(request, result);
	}
	void confirm_lethal(Handle h) { resolver.confirm_lethal(h); }
	bool set_path(PackedVector3Array p, PackedVector3Array r, PackedFloat32Array l) {
		return open && motion.set_path(p, r, l);
	}
	const td::CombatTable &data() const { return table; }
	Vector2i commit_motion(Object *driver, int last, int first, const Dictionary &eligible,
			Dictionary recovered, double erode, bool crisis);
	bool start_session(int64_t id, int capacity) {
		if (open || table.units.spawned || capacity < 1 || capacity > 1000000) return false;
		open = true; session_id = id;
		reserve_rows(capacity);
		spatial.reserve(capacity); mixed.resize(capacity + 1); registry.observations.resize(capacity + 1);
		motion.lanes.reserve(capacity); motion.heights.reserve(capacity);
		log.deaths.reserve(capacity);
		zones.reserve(capacity, std::min<size_t>(size_t(capacity) * 16, 65536));
		buffs.reserve(capacity, std::min<size_t>(size_t(capacity) * 12, 65536));
		return true;
	}
	bool register_specs(int schema, const PackedFloat64Array &enemies,
			const PackedFloat64Array &buffs, const PackedFloat64Array &modifiers) {
		constexpr int n = td::EnemySpec::stride;
		if (!open || schema != 1 || catalog_loaded || enemies.size() % n ||
				!finite(enemies) || !finite(buffs) || !finite(modifiers) || buffs.size() % 10 || modifiers.size() % 4) return false;
		for (int i = 0; i < enemies.size(); i += n) {
			if (enemies[i] <= 0 || enemies[i+1] < 0 || enemies[i+5] < 0 || enemies[i+6] < 0 ||
					enemies[i+14] < INT32_MIN || enemies[i+14] > INT32_MAX || enemies[i+15] < 1) return false;
		}
		if (!this->buffs.configure(buffs.ptr(), buffs.size(), modifiers.ptr(), modifiers.size())) return false;
		catalog_loaded = true;
		table.specs.resize(enemies.size()/n);
		for (size_t i = 0; i < table.specs.size(); ++i)
			std::copy_n(enemies.ptr()+n*i, n, table.specs[i].fields.begin());
		return true;
	}
	Handle attach(double initial) {
		if (!open || !std::isfinite(initial)) return 0;
		const auto h = vitals.attach(initial);
		if (h) registry.prepare(Row(h));
		return h;
	}
	bool retire(Handle h) {
		if (!valid(h)) return false;
		registry.prepare(Row(h));
		spatial.remove(h);
		release_mixed(h);
		buffs.forget_handle_auras(h);
		zones.retire(table, buffs, h);
		buffs.clear(table, h);
		return vitals.retire(h);
	}
	bool is_node_free(Handle h) const { return open && owns(h) && table.definition[Row(h)]; }
	bool reconcile_aura(Handle h, unsigned spec, double radius, double low, double high) {
		if (!is_node_free(h)) return false;
		const Row i = Row(h);
		return zones.reconcile(table, spatial, buffs, h, spec, table.x[i], table.y[i], table.z[i], radius, low, high);
	}
	Ref<TDAuraRoster> owned_roster(Handle owner, unsigned spec) const {
		Ref<TDAuraRoster> result;
		if (!is_node_free(owner) || Row(owner) >= mixed.size()) return result;
		const auto &z = mixed[Row(owner)];
		if (!z.owner) result.instantiate();
		else if (z.owner == owner && z.spec == spec) result = z.roster;
		return result;
	}
	// Return the first unscanned input. An interrupted batch resumes immediately
	// after its last committed hit, rechecking all later geometry and observers.
	int gather_meteor(const Array &members, int start, Vector3 origin, double radius,
			const PackedVector2Array &half, Array hits_out, Array offsets, bool compact) const {
		if (start < 0 || start >= members.size() || !origin.is_finite() || !std::isfinite(radius) || radius < 0 ||
				hits_out.is_read_only() || offsets.is_read_only() || hits_out.is_typed() || offsets.is_typed() ||
				UtilityFunctions::is_same(hits_out, offsets) || UtilityFunctions::is_same(hits_out, members) ||
				UtilityFunctions::is_same(offsets, members)) return -1;
		hits_out.clear();
		offsets.clear();
		int i = start;
		for (; i < members.size() && hits_out.size() < 64; ++i) {
			if (members[i].get_type() != Variant::INT) break;
			const Handle h = int64_t(members[i]);
			if (!is_node_free(h) || !alive(h)) break;
			const int spec = spec_id(h);
			if (spec < 1 || spec > half.size()) break;
			// This list is geometry only. A cached mask may stop a scan, never
			// authorize a hit. resolve_span still needs a fresh observation.
			if (!unborrowed_row(h) && observer_mask(h) != 0) break;
			const auto extent = half[spec-1];
			const auto d = (position_at(h) - origin).abs();
			const Vector2 edge(MAX(d.x-extent.x,0.f), MAX(d.z-extent.y,0.f));
			if (d.x > radius + 3. || d.z > radius + 3. || edge.length_squared() > radius * radius) {
				if (!compact) break;
				continue;
			}
			hits_out.push_back(int64_t(h));
			offsets.push_back(i+1);
		}
		return i;
	}
	bool impact_view_clear(Handle h, int64_t session, int64_t proxy) const {
		if (!impact_view_valid(h, session)) return false;
		const auto &view = registry.observations[Row(h)];
		return proxy == view.proxy && registry.clear_now(h, view);
	}
	bool impact_view_valid(Handle h, int64_t session) const {
		return open && session == session_id && is_node_free(h) && alive(h) &&
			(table.flags[Row(h)] & td::BORROWED_VIEW);
	}
	PackedInt64Array commit_mixed_slows(const Array &targets, int start, const PackedInt32Array &specs,
			const PackedInt64Array &lids, const PackedInt64Array &tokens, double duration, const Dictionary &leases) {
		PackedInt64Array out;
		const int n=specs.size();
		if (!open || n<1 || n>64 || start<0 || start>targets.size()-n || lids.size()!=n ||
				tokens.size()!=n || !(duration>0) || !std::isfinite(duration)) return out;
		Handle seen[64];
		for (int i=0;i<n;++i) {
			if (targets[start+i].get_type()!=Variant::INT || lids[i]<=0 || specs[i]<=0) break;
			const Handle h=int64_t(targets[start+i]);
			if (!slow_candidate(h)) break;
			for (int k=0;k<i;++k) if (seen[k]==h || lids[k]==lids[i]) return out;
			seen[i]=h;
			auto token=tokens[i];
			if (token) {
				if (!leases.has(lids[i]) || !buffs.matches_ordered(token,h,lids[i],specs[i]) ||
						!buffs.renew_ordered(token,duration)) break;
			} else {
				if (leases.has(lids[i])) break;
				token=buffs.acquire_ordered(table,h,specs[i],duration,lids[i]);
				if (!token) break;
			}
			out.push_back(token);
		}
		return out;
	}
	bool slow_candidate(Handle h) const {
		return unborrowed_row(h) && alive(h) &&
			!(table.flags[Row(h)] & (td::IMMUNE | td::MAGIC_IMMUNE | td::BOSS)) &&
			!(table.block_mask(Row(h)) & (1u | 4u));
	}
	PackedInt32Array impact_specs(const Array &targets, int start) const {
		PackedInt32Array out;
		if (start < 0) return out;
		for (int i=start; i<targets.size() && i-start<64; ++i) {
			if (targets[i].get_type()!=Variant::INT) break;
			const Handle h = int64_t(targets[i]);
			if (!slow_candidate(h)) break;
			out.push_back(spec_id(h));
		}
		return out;
	}
	// A run contains either new claims or renewals. Never schedule a renewal
	// ahead of the preceding new claim's script-side installation.
	PackedInt64Array commit_impact(const Array &targets, int start, const PackedInt32Array &specs,
			const PackedInt64Array &lids, const PackedInt64Array &tokens, const PackedInt64Array &generations,
			double duration, double now, const Ref<TDBuffTimeline> &timeline, const Dictionary &leases) {
		PackedInt64Array out;
		const int n = specs.size();
		const bool renew = !tokens.is_empty();
		if (!open || timeline.is_null() || n<1 || n>64 || start<0 || start>targets.size()-n ||
				lids.size()!=n || (renew && (tokens.size()!=n || generations.size()!=n)) ||
				!(duration>0) || !std::isfinite(now+duration)) return out;
		for (int j=0;j<n;++j) {
			if (targets[start+j].get_type()!=Variant::INT || lids[j]<=0) break;
			const Handle h = int64_t(targets[start+j]);
			if (!slow_candidate(h)) break;
			if (renew) {
				if (generations[j]<=0 || !leases.has(lids[j]) ||
						!buffs.matches_ordered(tokens[j],h,lids[j],specs[j]) ||
						!buffs.renew_ordered(tokens[j],duration)) break;
				out.push_back(timeline->schedule(now+duration,lids[j],generations[j],true,leases)
						? generations[j] : 0);
			} else {
				if (leases.has(lids[j])) break;
				const auto token = buffs.acquire_ordered(table,h,specs[j],duration,lids[j]);
				if (!token) break;
				out.push_back(token);
			}
		}
		return out;
	}
	bool unborrowed_row(Handle h) const {
		return is_node_free(h) && !(table.flags[Row(h)] & td::BORROWED_VIEW);
	}
	int64_t reconcile_mixed_aura(Handle h, unsigned spec, double radius,
			Ref<TDAuraRoster> roster, const Array &actors, Array out) {
		out.clear();
		if (!is_node_free(h) || !buffs.supports(spec) || roster.is_null()
				|| !std::isfinite(radius) || radius <= 0 || Row(h) >= mixed.size()) return 0;
		auto &z = mixed[Row(h)];
		if (!z.owner) {
			z = {h, spec, roster};
			++mixed_count;
		}
		if (z.owner != h || z.spec != spec || z.roster != roster) return 0;
		++mixed_scans;
		auto epoch = z.roster->begin_mixed_scan();
		spatial_buckets(position_at(h), radius, true, actors, false, out);
		return epoch;
	}
	void remove_aura(Handle h, unsigned spec) {
		release_mixed(h, spec);
		if (open) zones.remove(table, buffs, h, spec);
	}
	int64_t mixed_lease_count() const { return int64_t(buffs.mixed_leases()); }
	int64_t active_lease_count() const { return int64_t(buffs.active()); }
	bool supports_buff(unsigned spec) const { return buffs.supports(spec); }
	bool bind_ordered_lease(int64_t token, int64_t lid, int64_t source) {
		return open && buffs.bind_ordered(token, lid, source);
	}
	int64_t remove_ordered_owner(int64_t token, int64_t lid) {
		return open ? buffs.remove_ordered_owner(token, lid) : -1;
	}
	int64_t ordered_lease_id(int64_t token) const { return open ? buffs.ordered_id(token) : 0; }
	bool renew_ordered_buff(int64_t token, double duration) { return open && buffs.renew_ordered(token, duration); }
	bool release_ordered_buff(int64_t token, bool expired) { return open && buffs.release(table, token, expired); }
	int64_t ordered_lease_count() const { return int64_t(buffs.ordered_leases()); }
	// Commit only unobserved first entries. A zero token consumes membership
	// but not a lease ID. The caller settles it before inspecting more rows.
	int enter_ordered_zone(const Ref<TDAuraRoster> &roster, int64_t epoch, const Array &members,
			int cursor, int64_t source, unsigned spec, double duration, Array out) {
		if (out.is_typed() || out.is_read_only() || UtilityFunctions::is_same(members, out)) return -1;
		out.clear();
		if (!open || roster.is_null() || !roster->mixed_scan_valid(epoch) || cursor < 0 ||
				!source || !supports_buff(spec) || !std::isfinite(duration) || duration <= 0.) return -1;
		while (cursor < members.size() && members[cursor].get_type() == Variant::INT) {
			const Handle h = int64_t(members[cursor]);
			if (!is_node_free(h)) { ++cursor; continue; }
			const Row i = Row(h);
			if ((table.flags[i] & (td::BORROWED_VIEW | td::IMMUNE | td::MAGIC_IMMUNE))
					|| (table.block_mask(i) & (1u | 4u | 8u | 16u))) break;
			++cursor;
			if (!roster->touch(-int64_t(h))) continue;
			const auto token = buffs.acquire_ordered(table, h, spec, duration, source);
			out.push_back(int64_t(h));
			out.push_back(token);
			if (!token) break;
		}
		return cursor;
	}
	PackedInt64Array submit_buff_batch(const PackedInt64Array &targets, Handle source, unsigned spec, double duration, bool ordered) {
		PackedInt64Array out;
		if (!open || !supports_buff(spec) || !std::isfinite(duration) || (!ordered && source && !table.living(source))) return out;
		out.resize(targets.size());
		for (int i = 0; i < targets.size(); ++i) {
			const auto h = targets[i];
			out.set(i, !is_node_free(h) ? 0 : ordered ? buffs.acquire_ordered(table, h, spec, duration, source)
					: buffs.acquire(table, h, source, spec, duration));
		}
		return out;
	}
	// Membership and projection are one ordered operation. Stop before
	// touching any cap, view or actor whose listeners may mutate the scan.
	int submit_mixed_buff_batch(Handle owner, unsigned spec, int64_t epoch, const Array &members,
			int cursor, double low, double high, Array admitted) {
		return submit_mixed_buff_span(owner,spec,epoch,members,cursor,low,high,admitted,false);
	}
	int submit_mixed_buff_span(Handle owner, unsigned spec, int64_t epoch, const Array &members,
			int cursor, double low, double high, Array admitted, bool quiet_caps) {
		if (!open || !owner || Row(owner) >= mixed.size() || cursor < 0 || cursor > members.size()
				|| admitted.is_read_only() || admitted.is_typed() || UtilityFunctions::is_same(members, admitted))
			return cursor;
		admitted.clear();
		auto &z = mixed[Row(owner)];
		if (z.owner != owner || z.spec != spec || !z.roster->mixed_scan_valid(epoch)) return cursor;
		for (; cursor < members.size(); ++cursor) {
			if (members[cursor].get_type() != Variant::INT) break;
			const Handle h = int64_t(members[cursor]);
			if (!is_node_free(h)) continue;
			const Row i = Row(h);
			if (table.y[i] < low || table.y[i] > high) continue;
			if (table.flags[i] & td::BORROWED_VIEW) break;
			if (buffs.has_handle_aura(h, spec)) {
				if (!quiet_caps) break;
				// A capped entry owns membership, never a lease. Preserve its
				// position in the entry counters without crossing a callback.
				if (z.roster->touch(-int64_t(h))) admitted.push_back(int64_t(0));
				continue;
			}
			if (!z.roster->touch(-int64_t(h))) continue;
			if (!enter_handle_aura(h, spec, owner)) {
				// Already touched. Hand this member back for scalar settlement.
				admitted.push_back(-int64_t(h));
				break;
			}
			admitted.push_back(int64_t(h));
			++projected_batch_entries;
		}
		return cursor;
	}
	uint64_t projected_batch_entries = 0;
	bool enter_handle_aura(Handle h, unsigned spec, Handle owner) {
		if (owner && (Row(owner) >= mixed.size() || mixed[Row(owner)].owner != owner
				|| mixed[Row(owner)].spec != spec)) return false;
		return is_node_free(h) && buffs.enter_handle_aura(table, h, spec, owner);
	}
	bool leave_handle_aura(Handle h, unsigned spec) {
		return valid(h) && buffs.leave_handle_aura(table, h, spec);
	}
	// TDSpatialQuery already validated membership and height. A facade
	// can have listeners, immunities or a custom script attribute layer.
	bool silent_aura_cap(Handle h, unsigned spec) const {
		return !(table.flags[Row(h)] & td::BORROWED_VIEW) && buffs.has_handle_aura(h, spec);
	}
	void leave_handle_aura_batch(const PackedInt64Array &handles, int count, unsigned spec) {
		if (!open || count < 1 || count > handles.size()) return;
		const auto *values = handles.ptr();
		for (int j = 0; j < count; ++j) leave_handle_aura(values[j], spec);
	}
	bool release_buff(Handle lease) { return open && buffs.release(table, lease); }
	void advance_status(double delta) { if (open) buffs.advance(table, delta); }
	bool bind_actor(Handle h, unsigned id, int team, bool elite, bool boss) {
		if (!open || !valid(h) || id > table.specs.size()) return false;
		const Row i = Row(h);
		// Runtime layers may already include suppression or a campaign bonus.
		const double shell = table.shell[i], shield = table.shield[i];
		if (id) table.configure(h, id, team, true);
		table.shell[i] = shell; table.shield[i] = shield;
		table.flags[i] |= td::HAS_PROXY | (elite ? td::ELITE : 0) | (boss ? td::BOSS : 0);
		table.team[i] = team;
		return true;
	}
	// Apply campaign values without mutating the resource shared by other waves.
	Handle spawn_resolved(int id, int team, const PackedFloat64Array &fields, double base_speed,
			double evasion, double start, double lane, double height) {
		if (!open || motion.lengths.is_empty() || id < 1 || size_t(id) > table.specs.size() ||
				fields.size() != td::EnemySpec::stride || !finite(fields) ||
				!std::isfinite(start) || !std::isfinite(lane) || !std::isfinite(height) ||
				!std::isfinite(base_speed) || !std::isfinite(evasion) || start < 0. ||
				fields[0] <= 0 || fields[1] < 0 || fields[5] < 0 || fields[6] < 0 ||
				fields[17] || table.specs[id-1].fields[17]) return 0;
		for (int k = 14; k <= 19; ++k)
			if (fields[k] != table.specs[id-1].fields[k]) return 0;
		const auto h = attach(fields[0]);
		if (!h) return 0;
		const Row i = Row(h);
		table.apply_definition(h, id, team, false, fields.ptr());
		table.base_speed[i] = base_speed;
		table.evasion[i] = evasion;
		motion.place(i, start, lane, height);
		return h;
	}
	bool mark_exit(Handle h) {
		if (!is_node_free(h)) return false;
		table.flags[Row(h)] &= ~td::ALIVE;
		zones.retire(table, buffs, h);
		// The mixed emitter disposes in ordered script membership order
		// after loot and before logical death. retire() is its final guard.
		if ((Row(h) >= mixed.size() || mixed[Row(h)].owner != h) && !buffs.owns_mixed(h)) buffs.clear(table,h);
		return true;
	}
	double heal(Handle h, double amount) {
		if (!is_node_free(h) || !(amount > 0.) || !std::isfinite(amount)) return 0;
		const Row i = Row(h);
		const double before = table.hp[i];
		table.hp[i] = std::min(before + amount, table.stat[td::MAX_HP][i]);
		return table.hp[i] - before;
	}
	PackedInt64Array spawn_batch(const PackedInt32Array &ids, int team, const PackedFloat64Array &start, const PackedFloat64Array &offset) {
		PackedInt64Array out;
		if (!open || motion.lengths.is_empty() || ids.size()!=start.size() || ids.size()!=offset.size() ||
				!finite(start) || !finite(offset)) return out;
		for (int k = 0; k < ids.size(); ++k) {
			if (ids[k] < 1 || size_t(ids[k]) > table.specs.size() || table.specs[ids[k]-1].fields[17]) return out;
		}
		out.resize(ids.size());
		for (int k = 0; k < ids.size(); ++k) {
			const auto h = attach(table.specs[ids[k]-1].fields[0]);
			if (!h) {
				for (int j = 0; j < k; ++j) retire(out[j]);
				return {};
			}
			table.configure(h, ids[k], team, false);
			motion.place(Row(h), start[k], offset[k], 0.);
			out.set(k, h);
		}
		return out;
	}
	void set_regen_affix(Handle h) {
		if (is_node_free(h)) table.flags[Row(h)] |= td::REGEN_AFFIX;
	}
	void sync_burn(Handle h, bool active, bool block, bool dispel) {
		if (!is_node_free(h)) return;
		auto &flags = table.flags[Row(h)];
		flags &= ~(td::SCRIPT_BURN | td::BURN_BLOCK | td::DISPEL_REGEN);
		if (active) flags |= td::SCRIPT_BURN;
		if (block) flags |= td::BURN_BLOCK;
		if (dispel) flags |= td::DISPEL_REGEN;
	}
	void sync_proxy_control(Handle h, uint32_t mask) {
		if (is_node_free(h)) table.script_control[Row(h)] = mask;
	}
	void sync_proxy_recovery(Handle h, double maximum, double flat, double pct, double mana) {
		if (!is_node_free(h)) return;
		const Row i = Row(h);
		table.stat[td::MAX_HP][i] = maximum;
		table.stat[td::REGEN][i] = flat;
		table.stat[td::REGEN_PCT][i] = pct;
		table.stat[td::MANA_REGEN][i] = mana;
	}
	void record_script_hit(Handle h) {
		if (!is_node_free(h)) return;
		++log.script_hits;
		++table.hit_serial[Row(h)];
		table.flags[Row(h)] |= td::WOUNDED;
	}
	void loop_member(Handle h) {
		if (!is_node_free(h)) return;
		const Row i = Row(h);
		motion.place(i, 0., motion.lanes[i], motion.heights[i]);
	}
	double route_progress(Handle h) const { return valid(h) ? table.progress[Row(h)] : 0.; }
	double route_length() const { return motion.lengths.is_empty() ? 0. : motion.lengths[motion.lengths.size()-1]; }
	double route_lane(Handle h) const { return is_node_free(h) ? motion.lanes[Row(h)] : 0.; }
	double route_height(Handle h) const { return is_node_free(h) ? motion.heights[Row(h)] : 0.; }
	double route_yaw(Handle h) const { return valid(h) ? table.yaw[Row(h)] : 0.; }
	// A spell can move a member between two queries in the same tick.
	// Reuse motion.place() so all spatial queries see it at once.
	bool set_route_distance(Handle h, double distance, double lane, double height) {
		if (!is_node_free(h) || motion.lengths.is_empty() || !std::isfinite(distance) ||
				!std::isfinite(lane) || !std::isfinite(height)) return false;
		motion.place(Row(h), std::max(0., distance), lane, height);
		return true;
	}
	// Stop at the next observable boundary. If the member finished its
	// route it is already advanced, and the caller processes its leak now.
	// A script callback can swap the tail, so never retain the Array here.
	// Return the interrupting actor or leak. For a crisis transition,
	// x is the exact row to resume, y=1 means regen has already run.
	Vector2i step_members(const Array &members, int last, double delta, double erosion,
			bool burn_blocks, double burn_reduction, bool crisis) {
		if (!open || !(delta > 0.) || !std::isfinite(delta)) return {-1, 0};
		for (int k = std::min(last, int(members.size())-1); k >= 0; --k) {
			if (members[k].get_type() != Variant::INT) return {k, 0};
			const Handle h = members[k];
			if (!is_node_free(h)) return {k, 0};
			const Row i = Row(h);
			recover(i, delta, burn_blocks, burn_reduction);
			const bool slowed = (table.flags[i] & td::SLOWED) || table.stat[td::SPEED][i] < table.base_speed[i]*.99;
			if ((crisis && slowed) || (table.flags[i] & td::CRISIS_SLOW)) return {k, 1};
			if (slowed && erosion > 0. && table.stat[td::ARMOR][i] > 0.)
				table.stat[td::ARMOR][i] = std::max(0., table.stat[td::ARMOR][i] - erosion);
			if (motion.move_row(i, delta)) return {k, 0};
		}
		return {-1, 0};
	}
	bool finish_slow_step(Handle h, double delta, bool active) {
		if (!is_node_free(h)) return false;
		if (active) table.flags[Row(h)] |= td::CRISIS_SLOW;
		else table.flags[Row(h)] &= ~td::CRISIS_SLOW;
		return motion.move_row(Row(h), delta);
	}
	bool step_row(Row i, double delta, bool burn_blocks = false, double reduction = 0.) {
		recover(i, delta, burn_blocks, reduction);
		return motion.move_row(i, delta);
	}
	void recover(Row i, double delta, bool burn_blocks, double reduction) {
		if (table.stat[td::MANA_REGEN][i] > 0. && table.mana[i] < table.stat[td::MAX_MANA][i])
			table.mana[i] = std::min(table.stat[td::MAX_MANA][i], table.mana[i] + table.stat[td::MANA_REGEN][i] * delta);
		double &health = table.hp[i];
		const double max_hp = table.stat[td::MAX_HP][i];
		const double regen = table.stat[td::REGEN][i] + max_hp * std::max(0., table.stat[td::REGEN_PCT][i]);
		const auto flags = table.flags[i];
		const bool burn = flags & (td::BURNING | td::SCRIPT_BURN);
		if (!(flags & td::DISPEL_REGEN) && !(burn && (burn_blocks || (flags & td::BURN_BLOCK)))) {
			if (regen > 0. && health < max_hp) health = std::min(max_hp, health + regen * delta);
			// The affix is a second heal. Do not reassociate floating point terms.
			if (flags & td::REGEN_AFFIX) {
				const auto factor = burn ? 1. - std::clamp(reduction, 0., .95) : 1.;
				health = std::min(max_hp, health + max_hp * .025 * delta * factor);
			}
		}
	}
	bool step_member(Handle h, double delta) {
		return is_node_free(h) && delta > 0 && std::isfinite(delta) && step_row(Row(h),delta);
	}
	PackedInt64Array advance_motion(double delta) {
		PackedInt64Array finished;
		if (!open || !(delta > 0) || !std::isfinite(delta) || motion.lengths.is_empty()) return finished;
		const auto &rows = table.units.rows();
		for (size_t k = rows.size(); k-- > 0;) {
			const Row i = rows[k];
			if ((table.flags[i] & (td::ALIVE | td::HAS_PROXY)) != td::ALIVE || !table.definition[i]) continue;
			if (step_row(i, delta)) finished.append(table.units.at(i));
		}
		return finished;
	}
	bool register_spatial(Handle h, int64_t order, int64_t simulation) {
		if (!is_node_free(h) || !spatial.add(h, order, simulation)) return false;
		spatial.move(h, table.x[Row(h)], table.z[Row(h)]);
		return true;
	}
	void clear_spatial() { spatial.clear(); }
	Dictionary actor_cells(Vector3 center, double radius) const {
		Dictionary buckets;
		if (open) spatial.visit_actors(center.x, center.z, radius, [&](uint32_t key, const auto &ids) {
			Array actors;
			for (auto id : ids)
				if (auto *unit = ObjectDB::get_instance(id)) actors.append(unit);
			buckets[int64_t(key)] = actors;
		});
		return buckets;
	}
	void sync_spatial_actor(int64_t id, int64_t key) {
		if (open) spatial.sync_actor(id, key);
	}
	void spatial_buckets(Vector3 center, double radius, bool planar, const Array &actors, bool all, Array out) {
		if (!open || !center.is_finite() || !(radius >= 0.)) return;
		const auto &hits = spatial.query(table, center.x, center.y, center.z, radius, planar, false);
		spatial.begin_buckets(hits, center.x, center.z, radius, all);
		for (int i = 0; i < actors.size(); ++i) {
			const ObjectID id = actors[i];
			spatial.add_actor_hit(int64_t(uint64_t(id)), i);
		}
		const int count = int(spatial.finish_buckets());
		out.resize(count);
		for (int i = 0; i < count; ++i) {
			const auto key = spatial.at(i);
			out[i] = key < 0 ? actors[int(-1-key)] : Variant(key);
		}
	}
	bool unregister_spatial(Handle h) { return spatial.remove(h); }
	double remaining_path_distance(Handle h) const {
		return valid(h) && !motion.lengths.is_empty() ? std::max(0., motion.lengths[motion.lengths.size()-1] * .98 - table.progress[Row(h)]) : INFINITY;
	}
	PackedInt64Array query_spatial(Vector3 center, double radius, bool planar, double low, double high,
			int64_t excluded_team, int category, int mode, int limit) {
		PackedInt64Array out;
		if (!open || !center.is_finite() || !(radius >= 0.) || !(low <= high) || motion.lengths.is_empty()
				|| category < 0 || category > 2 || mode < 0 || mode > 5 || limit < 0) return out;
		const auto &hits = spatial.query(table, center.x, center.y, center.z, radius, planar, false);
		const size_t count = spatial.collect(table, hits, center.x, center.y, center.z, radius, low, high,
				excluded_team, category, mode, limit, motion.lengths[motion.lengths.size()-1] * .98);
		if (count) {
			out.resize(count);
			auto *p = out.ptrw();
			for (size_t i = 0; i < count; ++i) p[i] = spatial.at(i);
		}
		return out;
	}
	PackedInt64Array query_radius(Vector3 center, double radius, bool planar) {
		PackedInt64Array out;
		if (!open || !center.is_finite() || !std::isfinite(radius)) return out;
		const auto &v = spatial.query(table, center.x, center.y, center.z, radius, planar);
		if (!v.empty()) { out.resize(v.size()); std::copy(v.begin(), v.end(), out.ptrw()); }
		return out;
	}
	bool alive(Handle h) const { return open && table.living(h); }
	// Status eligibility is synchronous. Do not materialize a full
	// presentation snapshot merely to validate a timed modifier.
	int status_target_spec(Handle h, bool needs_movement) const {
		if (!open || !is_node_free(h)) return 0;
		const auto i = Row(h);
		const auto blocked = table.block_mask(i);
		if (!(table.hp[i] > 0.) || (table.flags[i] & (td::IMMUNE | td::MAGIC_IMMUNE)) ||
				(blocked & (1u | 4u)) || (needs_movement && (blocked & 32u))) return 0;
		return int(table.definition[i]);
	}
	int spec_id(Handle h) const { return valid(h) ? int(table.definition[Row(h)]) : 0; }
	Vector3 position_at(Handle h) const {
		if (!valid(h)) return {};
		const Row i = Row(h);
		return Vector3(table.x[i], table.y[i], table.z[i]);
	}
	int64_t control_mask(Handle h) const { return valid(h) ? table.block_mask(Row(h)) : 0; }
	double speed_at(Handle h) const { return valid(h) ? table.stat[td::SPEED][Row(h)] : 0.; }
	Dictionary snapshot(Handle h) const {
		Dictionary out;
		if (!valid(h)) return out;
		const Row i = Row(h);
		out["hp"] = table.hp[i];
		out["max_hp"] = table.stat[td::MAX_HP][i];
		out["mana"] = table.mana[i];
		out["shell"] = table.shell[i];
		out["shield"] = table.shield[i];
		out["armor"] = table.stat[td::ARMOR][i];
		out["magic_resistance"] = table.stat[td::MAGIC_RESIST][i];
		out["speed"] = table.stat[td::SPEED][i];
		out["progress"] = table.progress[i];
		out["flags"] = table.flags[i];
		out["taken"] = table.stat[td::TAKEN][i];
		out["regen"] = table.stat[td::REGEN][i];
		out["regen_pct"] = table.stat[td::REGEN_PCT][i];
		out["control_mask"] = int64_t(table.block_mask(i));
		return out;
	}
	int submit_damage_batch(PackedInt64Array targets, const Ref<TDDamageCommand> &command,
			const Ref<RandomNumberGenerator> &rng, const Callable &on_hit) {
		return resolver.run_damage(targets, command, rng, on_hit);
	}
	double missing_health_damage(Handle h, double base, double ratio) const {
		if (!is_node_free(h)) return -1.;
		const Row i = Row(h);
		if (table.flags[i] & (td::BOSS | td::BORROWED_VIEW)) return -1.;
		const double missing = std::max(0., table.stat[td::MAX_HP][i] - table.hp[i]);
		return base + missing * ratio * (1. - std::clamp(table.stat[td::PERCENT_RESIST][i], 0., .95));
	}
	int retire_batch(const PackedInt64Array &dead) {
		int count = 0;
		for (int k = 0; k < dead.size(); ++k) {
			const auto h = dead[k];
			if (!valid(h) || (table.flags[Row(h)] & td::HAS_PROXY)) continue;
			if (retire(h)) ++count;
		}

		return count;
	}
	Dictionary metrics() const {
		Dictionary d;
		const auto &u = table.units;
		d["session"] = session_id;
		d["slot_count"] = int64_t(u.slot_count());
		d["free_rows"] = int64_t(u.slot_count() - u.rows().size());
		d["spawned"] = int64_t(u.spawned); d["live"] = int64_t(u.rows().size());
		d["reused"] = int64_t(u.reused); d["retired"] = int64_t(u.retired);
		d["growths"] = capacity_growths() + int64_t(log.event_growths + buffs.growths + zones.growths);
		d["projected_batch_entries"] = int64_t(projected_batch_entries);
		d["zones"] = int64_t(zones.active() + mixed_count); d["zone_scans"] = int64_t(zones.scans + mixed_scans);
		d["zone_enter"] = int64_t(zones.entries); d["zone_exit"] = int64_t(zones.exits);
		d["zone_stay"] = int64_t(zones.stays); d["zone_capped"] = int64_t(zones.capped);
		d["leases"] = int64_t(buffs.leases);
		d["standalone_deadlines"] = int64_t(buffs.queued_deadlines());
		d["ordered_leases"] = int64_t(buffs.ordered_leases());
		d["mixed_leases"] = mixed_lease_count();
		d["active_leases"] = int64_t(buffs.active());
		d["expirations"] = int64_t(buffs.expirations);
		d["spec_count"] = int64_t(table.specs.size());
		d["script_hits"] = int64_t(log.script_hits); d["hits"] = int64_t(log.hits); d["kills"] = int64_t(log.kills); d["events"] = int64_t(log.events);
		d["rejected"] = int64_t(log.rejected);
		int ordinary = 0, detached = 0;
		for (const auto i : u.rows()) {
			if (!(table.flags[i] & td::ALIVE) || (table.flags[i] & (td::BOSS | td::ELITE))) continue;
			++ordinary;
			if (!(table.flags[i] & td::HAS_PROXY)) ++detached;
		}
		// Ordinary permanent actors are a real compatibility cost. They
		// must remain visible to the coverage gate during the migration.
		d["fallbacks"] = ordinary - detached;
		d["ordinary"] = ordinary;
		d["node_free"] = detached;
		return d;
	}
	void end_session() {
		open = false;
		log.deaths.clear();
		while (!table.units.rows().empty()) retire(table.units.at(table.units.rows().back()));
	}
};
} // namespace godot

VARIANT_BITFIELD_CAST(godot::TDCombatWorld::Observer);

VARIANT_BITFIELD_CAST(godot::TDCombatWorld::Span);

#include "combat_bindings.hpp"
