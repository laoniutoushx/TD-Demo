#pragma once
#include "combat_vitals.hpp"
#include "buff_timeline.hpp"
#include <godot_cpp/variant/packed_vector2_array.hpp>
#include "combat_grid.hpp"
#include "combat_targets.hpp"
#include "combat_buffs.hpp"
#include "combat_zones.hpp"
#include <godot_cpp/variant/callable.hpp>
#include <godot_cpp/variant/utility_functions.hpp>

namespace godot {
// One world per battle. Existing UnitRuntime clients borrow the exact same
// HP column through TDCombatVitals. Never shadow their damage or advance an
// actor twice: the batch API accepts only rows owned by native simulation.
class TDCombatWorld : public TDCombatVitals {
	GDCLASS(TDCombatWorld, TDCombatVitals)
	td::CombatGrid grid;
	td::CombatTargets targets;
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
	std::vector<td::Handle> deaths;
	uint64_t event_growths = 0;
	bool catalog_loaded = false;
	uint64_t hits = 0, kills = 0, script_hits = 0, rejected = 0, sequence = 0, events = 0;
	int64_t session_id = 0;
	int call_depth = 0;
	bool open = false;
	PackedVector3Array points, rights;
	PackedFloat32Array lengths;
	std::vector<double> lanes, heights;
	using Handle = td::Handle;
	using Row = td::Row;
	bool owns(Handle h) const { return table.living(h) && !(table.flags[Row(h)] & td::HAS_PROXY); }
	static bool finite(const PackedFloat64Array &a) {
		return !a.size() || std::all_of(a.ptr(), a.ptr()+a.size(), [](double n){ return std::isfinite(n); });
	}
	Vector3 sample(double progress, double offset, int *segment = nullptr) const {
		const auto *l = lengths.ptr();
		const int n = points.size();
		const double d = std::clamp(progress, 0., double(l[n-1]));
		const int i = std::clamp(int(std::lower_bound(l+1, l+n, d)-l)-1, 0, n-2);
		if (segment) *segment = i;
		const double span = double(l[i+1])-l[i];
		const double t = span > 0.0001 ? std::clamp((d-l[i])/span, 0., 1.) : 0.;
		const auto side = rights[i].lerp(rights[i+1], t);
		return points[i].lerp(points[i+1], t) + (side.length_squared() > .0001 ? side.normalized() : rights[i]) * offset;
	}
	void write_position(Row i, const Vector3 &p, double delta = 0.) {
		// Same look-ahead and turn as PathCorridorMover. Only standard
		// forward-facing rigs opt into this path. Snap the initial heading.
		int segment = 0;
		auto steer = sample(std::max(0., table.progress[i]) + 1.6, lanes[i], &segment) - p;
		steer.y = 0;
		if (steer.length_squared() <= .0004) {
			steer = points[segment+1] - points[segment];
			steer.y = 0;
			if (steer.length_squared() <= .0001) steer = Vector3(0,0,-1);
		}
		steer.normalize();
		const double target = std::atan2(double(steer.x), double(steer.z));
		const double turn = table.specs[table.definition[i]-1].fields[19];
		table.yaw[i] = delta > 0. ? Math::lerp_angle(table.yaw[i], target, std::min(1., delta * (turn > 0. ? turn : 9.))) : target;
		table.x[i] = p.x; table.y[i] = real_t(p.y + heights[i]); table.z[i] = p.z;
		targets.move(table.units.at(i), p.x, p.z);
		grid.dirty = true;
	}
	struct Observation {
		Handle handle{};
		uint64_t stamp{};
		uint32_t mask{};
		bool dual{}, burn{};
	};
	std::vector<Observation> observations;
	uint64_t span_stamp = 0;
public:
	enum Observer { OBS_TEMP_SHIELD = 1, OBS_DAMAGE_CB = 2, OBS_LEGACY_EVASION = 4, OBS_SIGNAL = 8, OBS_HIT_TRAITS = 16, OBS_RULE_OWNER = 32, OBS_META_IMMUNE = 64 };
	enum Span { SPAN_AUDIO = 1, SPAN_CRIT = 2, SPAN_SHELL = 4, SPAN_INHERITED = 8, SPAN_PRESENT = 16, SPAN_CURSE = 32, SPAN_VIEWS = 64 };
	// Only the proxy pool may opt in to write-through tracking. A bare
	// set_view() remains untrusted, and detach always clears the generation.
	void bind_observers(Handle h, uint32_t mask, bool dual, bool burn) {
		if (is_node_free(h) && (table.flags[Row(h)] & td::BORROWED_VIEW))
			observations[Row(h)] = {h, 0, mask, dual, burn};
	}
	int observer_mask(Handle h) const {
		if (!is_node_free(h)) return -1;
		const auto &o = observations[Row(h)];
		return o.handle == h && !o.stamp ? int(o.mask) : -1;
	}
	void set_observer(Handle h, uint32_t bit, bool enabled) {
		if (!is_node_free(h)) return;
		auto &o = observations[Row(h)];
		if (o.handle != h || o.stamp) return;
		if (enabled) o.mask |= bit;
		else o.mask &= ~bit;
	}
	void set_observed_status(Handle h, bool traits, bool dual, bool burn) {
		if (!is_node_free(h)) return;
		auto &o = observations[Row(h)];
		if (o.handle != h || o.stamp) return;
		set_observer(h, OBS_HIT_TRAITS, traits);
		o.dual = dual;
		o.burn = burn;
	}
	// Valid for just the next synchronous submission. Untracked writes
	// between dispatches can never inherit an earlier clean decision.
	void observe_view(Handle h, uint32_t mask, bool dual, bool burn) {
		if (is_node_free(h) && (table.flags[Row(h)] & td::BORROWED_VIEW))
			observations[Row(h)] = {h, span_stamp + 1, mask, dual, burn};
	}
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("impact_view_valid","handle","session"), &TDCombatWorld::impact_view_valid);
		ClassDB::bind_method(D_METHOD("renew_view_slow","handle","session","token","lid","spec","duration"), &TDCombatWorld::renew_view_slow);
		ClassDB::bind_method(D_METHOD("commit_mixed_slows","targets","start","specs","lids","tokens","duration","leases"), &TDCombatWorld::commit_mixed_slows);
		ClassDB::bind_method(D_METHOD("impact_specs","members","start"), &TDCombatWorld::impact_specs);
		ClassDB::bind_method(D_METHOD("commit_impact","members","start","specs","lids","tokens","generations","duration","now","timeline","leases"), &TDCombatWorld::commit_impact);
		ClassDB::bind_method(D_METHOD("gather_meteor","members","start","origin","radius","half","hits","offsets","compact"), &TDCombatWorld::gather_meteor);
		ClassDB::bind_method(D_METHOD("bind_observers","handle","mask","dual","burn"), &TDCombatWorld::bind_observers);
		ClassDB::bind_method(D_METHOD("observer_mask","handle"), &TDCombatWorld::observer_mask);
		ClassDB::bind_method(D_METHOD("set_observer","handle","bit","enabled"), &TDCombatWorld::set_observer);
		ClassDB::bind_method(D_METHOD("set_observed_status","handle","traits","dual","burn"), &TDCombatWorld::set_observed_status);
		BIND_BITFIELD_FLAG(OBS_TEMP_SHIELD);
		BIND_BITFIELD_FLAG(OBS_DAMAGE_CB);
		BIND_BITFIELD_FLAG(OBS_LEGACY_EVASION);
		BIND_BITFIELD_FLAG(OBS_SIGNAL);
		BIND_BITFIELD_FLAG(OBS_HIT_TRAITS);
		BIND_BITFIELD_FLAG(OBS_RULE_OWNER);
		BIND_BITFIELD_FLAG(OBS_META_IMMUNE);
		BIND_BITFIELD_FLAG(SPAN_AUDIO);
		BIND_BITFIELD_FLAG(SPAN_CRIT);
		BIND_BITFIELD_FLAG(SPAN_SHELL);
		BIND_BITFIELD_FLAG(SPAN_INHERITED);
		BIND_BITFIELD_FLAG(SPAN_PRESENT);
		BIND_BITFIELD_FLAG(SPAN_CURSE);
		BIND_BITFIELD_FLAG(SPAN_VIEWS);
		ClassDB::bind_method(D_METHOD("missing_health_damage","handle","base","ratio"), &TDCombatWorld::missing_health_damage);
		ClassDB::bind_method(D_METHOD("observe_view","handle","mask","dual","burn"), &TDCombatWorld::observe_view);
		ClassDB::bind_method(D_METHOD("register_spatial","handle","order","simulation"), &TDCombatWorld::register_spatial);
		ClassDB::bind_method(D_METHOD("clear_spatial"), &TDCombatWorld::clear_spatial);
		ClassDB::bind_method(D_METHOD("sync_spatial_actor","actor_id","key"), &TDCombatWorld::sync_spatial_actor);
		ClassDB::bind_method(D_METHOD("spatial_buckets","center","radius","planar","actors","all","out"), &TDCombatWorld::spatial_buckets);
		ClassDB::bind_method(D_METHOD("unregister_spatial","handle"), &TDCombatWorld::unregister_spatial);
		ClassDB::bind_method(D_METHOD("query_spatial","center","radius","planar","low","high","excluded_team","category","mode","limit"), &TDCombatWorld::query_spatial);
		ClassDB::bind_method(D_METHOD("remaining_path_distance","handle"), &TDCombatWorld::remaining_path_distance);
		ClassDB::bind_method(D_METHOD("active_lease_count"), &TDCombatWorld::active_lease_count);
		ClassDB::bind_method(D_METHOD("reconcile_aura","source","spec","radius","low","high"), &TDCombatWorld::reconcile_aura);
		ClassDB::bind_method(D_METHOD("reconcile_mixed_aura","source","spec","radius","roster","actors","out"), &TDCombatWorld::reconcile_mixed_aura);
		ClassDB::bind_method(D_METHOD("remove_aura","source","spec"), &TDCombatWorld::remove_aura);
		ClassDB::bind_method(D_METHOD("is_node_free","handle"), &TDCombatWorld::is_node_free);
		ClassDB::bind_method(D_METHOD("submit_mixed_buff_batch","owner","spec","epoch","members","cursor","low","high","admitted"), &TDCombatWorld::submit_mixed_buff_batch);
		ClassDB::bind_method(D_METHOD("submit_mixed_buff_span","owner","spec","epoch","members","cursor","low","high","admitted","quiet_caps"), &TDCombatWorld::submit_mixed_buff_span);
		ClassDB::bind_method(D_METHOD("enter_ordered_zone","roster","epoch","members","cursor","source","spec","duration","out"), &TDCombatWorld::enter_ordered_zone);
		ClassDB::bind_method(D_METHOD("submit_buff_batch","targets","source","spec","duration","ordered"), &TDCombatWorld::submit_buff_batch, DEFVAL(false));
		ClassDB::bind_method(D_METHOD("renew_ordered_buff","token","duration"), &TDCombatWorld::renew_ordered_buff);
		ClassDB::bind_method(D_METHOD("release_ordered_buff","token","expired"), &TDCombatWorld::release_ordered_buff);
		ClassDB::bind_method(D_METHOD("ordered_lease_count"), &TDCombatWorld::ordered_lease_count);
		ClassDB::bind_method(D_METHOD("supports_buff","spec"), &TDCombatWorld::supports_buff);
		ClassDB::bind_method(D_METHOD("enter_handle_aura","target","spec","source"), &TDCombatWorld::enter_handle_aura, DEFVAL(int64_t(0)));
		ClassDB::bind_method(D_METHOD("mixed_lease_count"), &TDCombatWorld::mixed_lease_count);
		ClassDB::bind_method(D_METHOD("leave_handle_aura","target","spec"), &TDCombatWorld::leave_handle_aura);
		ClassDB::bind_method(D_METHOD("leave_handle_aura_batch","handles","count","spec"), &TDCombatWorld::leave_handle_aura_batch);
		ClassDB::bind_method(D_METHOD("release_buff","lease"), &TDCombatWorld::release_buff);
		ClassDB::bind_method(D_METHOD("advance_status","delta"), &TDCombatWorld::advance_status);
		ClassDB::bind_method(D_METHOD("drain_deaths"), &TDCombatWorld::drain_deaths);
		ClassDB::bind_method(D_METHOD("commit_motion","driver","last","first","units","hud","pending","script","heal","erode","crisis"), &TDCombatWorld::commit_motion);
		ClassDB::bind_method(D_METHOD("start_session","session_id","capacity"), &TDCombatWorld::start_session);
		ClassDB::bind_method(D_METHOD("register_specs","schema","enemies","buffs","modifiers"), &TDCombatWorld::register_specs);
		ClassDB::bind_method(D_METHOD("bind_actor","handle","spec","team","elite","boss"), &TDCombatWorld::bind_actor);
		ClassDB::bind_method(D_METHOD("set_path","points","rights","lengths"), &TDCombatWorld::set_path);
		ClassDB::bind_method(D_METHOD("sync_proxy_control","handle","script_mask"), &TDCombatWorld::sync_proxy_control);
		ClassDB::bind_method(D_METHOD("sync_proxy_recovery","handle","maximum","flat","pct","mana"), &TDCombatWorld::sync_proxy_recovery);
		ClassDB::bind_method(D_METHOD("record_script_hit","handle"), &TDCombatWorld::record_script_hit);
		ClassDB::bind_method(D_METHOD("set_regen_affix","handle"), &TDCombatWorld::set_regen_affix);
		ClassDB::bind_method(D_METHOD("sync_burn","handle","active","block","dispel"), &TDCombatWorld::sync_burn);
		ClassDB::bind_method(D_METHOD("step_members","members","last","delta","erosion","burn_blocks","burn_reduction","crisis"), &TDCombatWorld::step_members);
		ClassDB::bind_method(D_METHOD("finish_slow_step","handle","delta","active"), &TDCombatWorld::finish_slow_step);
		ClassDB::bind_method(D_METHOD("loop_member","handle"), &TDCombatWorld::loop_member);
		ClassDB::bind_method(D_METHOD("route_progress","handle"), &TDCombatWorld::route_progress);
		ClassDB::bind_method(D_METHOD("route_length"), &TDCombatWorld::route_length);
		ClassDB::bind_method(D_METHOD("route_lane","handle"), &TDCombatWorld::route_lane);
		ClassDB::bind_method(D_METHOD("route_height","handle"), &TDCombatWorld::route_height);
		ClassDB::bind_method(D_METHOD("route_yaw","handle"), &TDCombatWorld::route_yaw);
		ClassDB::bind_method(D_METHOD("set_route_distance","handle","distance","lane","height"), &TDCombatWorld::set_route_distance);
		ClassDB::bind_method(D_METHOD("spawn_resolved","id","team","fields","base_speed","evasion","start","lane","height"), &TDCombatWorld::spawn_resolved);
		ClassDB::bind_method(D_METHOD("mark_exit","handle"), &TDCombatWorld::mark_exit);
		ClassDB::bind_method(D_METHOD("heal","handle","amount"), &TDCombatWorld::heal);
		ClassDB::bind_method(D_METHOD("step_member","handle","delta"), &TDCombatWorld::step_member);
		ClassDB::bind_method(D_METHOD("spawn_batch","ids","team","progress","lanes"), &TDCombatWorld::spawn_batch);
		ClassDB::bind_method(D_METHOD("advance_motion","delta"), &TDCombatWorld::advance_motion);
		ClassDB::bind_method(D_METHOD("query_radius","center","radius","planar"), &TDCombatWorld::query_radius);
		ClassDB::bind_method(D_METHOD("position_at","handle"), &TDCombatWorld::position_at);
		ClassDB::bind_method(D_METHOD("spec_id","handle"), &TDCombatWorld::spec_id);
		ClassDB::bind_method(D_METHOD("alive","handle"), &TDCombatWorld::alive);
		ClassDB::bind_method(D_METHOD("row_state","handle"), &TDCombatWorld::row_state);
		ClassDB::bind_method(D_METHOD("set_view","handle","attached"), &TDCombatWorld::set_view);
		ClassDB::bind_method(D_METHOD("apply_damage_batch_packed","order","start","args","rng","origin","radius","exclude","quiet","approved","channels","out"), &TDCombatWorld::apply_damage_batch_packed);
		ClassDB::bind_method(D_METHOD("apply_damage_batch_curses","order","start","args","rng","origin","radius","exclude","quiet","approved","channels","out","multipliers","offset"), &TDCombatWorld::apply_damage_batch_curses);
		ClassDB::bind_method(D_METHOD("apply_damage_span","order","start","args","rng","origin","radius","exclude","quiet","approved","channels","out","multipliers","offset","visuals","mode"), &TDCombatWorld::apply_damage_span);
		ClassDB::bind_method(D_METHOD("confirm_lethal","handle"), &TDCombatWorld::confirm_lethal);
		ClassDB::bind_method(D_METHOD("submit_damage_batch","targets","command","rng","on_hit"), &TDCombatWorld::submit_damage_batch);
		ClassDB::bind_method(D_METHOD("retire_batch","handles"), &TDCombatWorld::retire_batch);
		ClassDB::bind_method(D_METHOD("metrics"), &TDCombatWorld::metrics);
		ClassDB::bind_method(D_METHOD("end_session"), &TDCombatWorld::end_session);
	}
public:
	const td::CombatTable &data() const { return table; }
	Vector2i commit_motion(Object *driver, int last, int first, const Array &units, const Dictionary &states,
			Dictionary dirty, const Variant &script, bool heal, double erode, bool crisis);
	bool start_session(int64_t id, int capacity) {
		if (open || table.units.spawned || capacity < 1 || capacity > 1000000) return false;
		open = true; session_id = id;
		reserve_rows(capacity);
		targets.reserve(capacity); mixed.resize(capacity + 1); observations.assign(capacity + 1, Observation{});
		lanes.reserve(capacity); heights.reserve(capacity); grid.reserve(capacity);
		deaths.reserve(capacity);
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
	Handle attach(double initial) override {
		return open && std::isfinite(initial) ? TDCombatVitals::attach(initial) : 0;
	}
	bool retire(Handle h) override {
		if (!valid(h)) return false;
		targets.remove(h);
		release_mixed(h);
		buffs.forget_handle_auras(h);
		zones.retire(table, buffs, h);
		buffs.clear(table, h);
		grid.dirty = true;
		return TDCombatVitals::retire(h);
	}
	bool is_node_free(Handle h) const { return open && owns(h) && table.definition[Row(h)]; }
	bool reconcile_aura(Handle h, unsigned spec, double radius, double low, double high) {
		if (!is_node_free(h)) return false;
		const Row i = Row(h);
		return zones.reconcile(table, grid, buffs, h, spec, table.x[i], table.y[i], table.z[i], radius, low, high);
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
	bool impact_view_valid(Handle h, int64_t session) const {
		return open && session == session_id && is_node_free(h) && alive(h) &&
			(table.flags[Row(h)] & td::BORROWED_VIEW);
	}
	bool renew_view_slow(Handle h, int64_t session, int64_t token, int64_t lid, int spec, double duration) {
		return impact_view_valid(h, session) && observer_mask(h)==0 && lid>0 && spec>0 &&
			!(table.flags[Row(h)] & (td::IMMUNE | td::MAGIC_IMMUNE | td::BOSS)) &&
			!(table.block_mask(Row(h)) & (1u | 4u)) && duration>0 && std::isfinite(duration) &&
			buffs.matches_ordered(token,h,lid,spec) && buffs.renew_ordered(token,duration);
	}
	// Commit only the callback-free prefix. Script publishes all deadlines in
	// input order, including those of new claims that have no lease entry yet.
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
	PackedInt64Array drain_deaths() {
		PackedInt64Array out;
		if (!deaths.empty()) {
			out.resize(deaths.size());
			std::copy(deaths.begin(), deaths.end(), out.ptrw());
			deaths.clear();
		}
		return out;
	}
	bool bind_actor(Handle h, unsigned id, int team, bool elite, bool boss) {
		if (!open || !valid(h) || id > table.specs.size()) return false;
		const Row i = Row(h);
		// Runtime layers may already include suppression or a campaign bonus.
		const double shell = table.shell[i], shield = table.shield[i];
		if (id) table.configure(h, id, team, true);
		table.shell[i] = shell; table.shield[i] = shield;
		table.flags[i] |= td::HAS_PROXY | (elite ? td::ELITE : 0) | (boss ? td::BOSS : 0);
		table.team[i] = team;
		grid.dirty = true;
		return true;
	}
	bool set_path(PackedVector3Array p, PackedVector3Array r, PackedFloat32Array l) {
		if (!open || p.size() < 2 || p.size() != r.size() || p.size() != l.size() || l[0] != 0) return false;
		for (int i = 0; i < p.size(); ++i) if (!p[i].is_finite() || !r[i].is_finite() || !std::isfinite(l[i]) ||
				(i && l[i] < l[i-1])) return false;
		if (l[l.size()-1] <= 0) return false;
		points = p; rights = r; lengths = l;
		return true;
	}
	// Apply campaign values without mutating the resource shared by other waves.
	Handle spawn_resolved(int id, int team, const PackedFloat64Array &fields, double base_speed,
			double evasion, double start, double lane, double height) {
		if (!open || lengths.is_empty() || id < 1 || size_t(id) > table.specs.size() ||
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
		place(i, start, lane, height);
		return h;
	}
	void place(Row i, double start, double lane, double height) {
		if (i >= lanes.size()) { lanes.resize(i+1); heights.resize(i+1); }
		lanes[i] = lane; heights[i] = height; table.progress[i] = start;
		write_position(i, sample(start, lane));
	}
	bool mark_exit(Handle h) {
		if (!is_node_free(h)) return false;
		table.flags[Row(h)] &= ~td::ALIVE;
		grid.dirty = true;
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
		if (!open || lengths.is_empty() || ids.size()!=start.size() || ids.size()!=offset.size() ||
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
			place(Row(h), start[k], offset[k], 0.);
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
		++script_hits;
		++table.hit_serial[Row(h)];
		table.flags[Row(h)] |= td::WOUNDED;
	}
	void loop_member(Handle h) {
		if (!is_node_free(h)) return;
		const Row i = Row(h);
		place(i, 0., lanes[i], heights[i]);
	}
	double route_progress(Handle h) const { return valid(h) ? table.progress[Row(h)] : 0.; }
	double route_length() const { return lengths.is_empty() ? 0. : lengths[lengths.size()-1]; }
	double route_lane(Handle h) const { return is_node_free(h) ? lanes[Row(h)] : 0.; }
	double route_height(Handle h) const { return is_node_free(h) ? heights[Row(h)] : 0.; }
	double route_yaw(Handle h) const { return valid(h) ? table.yaw[Row(h)] : 0.; }
	// A spell can move a member between two queries in the same tick.
	// Reuse place() so targeting buckets and the radius grid see it at once.
	bool set_route_distance(Handle h, double distance, double lane, double height) {
		if (!is_node_free(h) || lengths.is_empty() || !std::isfinite(distance) ||
				!std::isfinite(lane) || !std::isfinite(height)) return false;
		place(Row(h), std::max(0., distance), lane, height);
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
			if (move_row(i, delta)) return {k, 0};
		}
		return {-1, 0};
	}
	bool finish_slow_step(Handle h, double delta, bool active) {
		if (!is_node_free(h)) return false;
		if (active) table.flags[Row(h)] |= td::CRISIS_SLOW;
		else table.flags[Row(h)] &= ~td::CRISIS_SLOW;
		return move_row(Row(h), delta);
	}
	bool step_row(Row i, double delta, bool burn_blocks = false, double reduction = 0.) {
		recover(i, delta, burn_blocks, reduction);
		return move_row(i, delta);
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
	bool move_row(Row i, double delta) {
		if (table.block_mask(i) & 32u) return false;
		table.progress[i] += delta * std::max({0., table.stat[td::SPEED][i], table.base_speed[i] * .35});
		write_position(i, sample(table.progress[i], lanes[i]), delta);
		return table.progress[i] / lengths[lengths.size()-1] >= .98;
	}
	bool step_member(Handle h, double delta) {
		return is_node_free(h) && delta > 0 && std::isfinite(delta) && step_row(Row(h),delta);
	}
	PackedInt64Array advance_motion(double delta) {
		PackedInt64Array finished;
		if (!open || !(delta > 0) || !std::isfinite(delta) || lengths.is_empty()) return finished;
		const auto &rows = table.units.rows();
		for (size_t k = rows.size(); k-- > 0;) {
			const Row i = rows[k];
			if ((table.flags[i] & (td::ALIVE | td::HAS_PROXY)) != td::ALIVE || !table.definition[i]) continue;
			if (step_row(i, delta)) finished.append(table.units.at(i));
		}
		return finished;
	}
	bool register_spatial(Handle h, int64_t order, int64_t simulation) {
		if (!is_node_free(h) || !targets.add(h, order, simulation)) return false;
		targets.move(h, table.x[Row(h)], table.z[Row(h)]);
		return true;
	}
	void clear_spatial() { targets.clear(); }
	void sync_spatial_actor(int64_t id, int64_t key) {
		if (open) targets.sync_actor(id, key);
	}
	void spatial_buckets(Vector3 center, double radius, bool planar, const Array &actors, bool all, Array out) {
		if (!open || !center.is_finite() || !(radius >= 0.)) return;
		const auto &hits = grid.query(table, center.x, center.y, center.z, radius, planar, false);
		targets.begin_buckets(hits, center.x, center.z, radius, all);
		for (int i = 0; i < actors.size(); ++i) {
			const ObjectID id = actors[i];
			targets.add_actor_hit(int64_t(uint64_t(id)), i);
		}
		const int count = int(targets.finish_buckets());
		out.resize(count);
		for (int i = 0; i < count; ++i) {
			const auto key = targets.at(i);
			out[i] = key < 0 ? actors[int(-1-key)] : Variant(key);
		}
	}
	bool unregister_spatial(Handle h) { return targets.remove(h); }
	double remaining_path_distance(Handle h) const {
		return valid(h) && !lengths.is_empty() ? std::max(0., lengths[lengths.size()-1] * .98 - table.progress[Row(h)]) : INFINITY;
	}
	PackedInt64Array query_spatial(Vector3 center, double radius, bool planar, double low, double high,
			int64_t excluded_team, int category, int mode, int limit) {
		PackedInt64Array out;
		if (!open || !center.is_finite() || !(radius >= 0.) || !(low <= high) || lengths.is_empty()
				|| category < 0 || category > 2 || mode < 0 || mode > 5 || limit < 0) return out;
		const auto &hits = grid.query(table, center.x, center.y, center.z, radius, planar, false);
		const size_t count = targets.collect(table, hits, center.x, center.y, center.z, radius, low, high,
				excluded_team, category, mode, limit, lengths[lengths.size()-1] * .98);
		if (count) {
			out.resize(count);
			auto *p = out.ptrw();
			for (size_t i = 0; i < count; ++i) p[i] = targets.at(i);
		}
		return out;
	}
	PackedInt64Array query_radius(Vector3 center, double radius, bool planar) {
		PackedInt64Array out;
		if (!open || !center.is_finite() || !std::isfinite(radius)) return out;
		const auto &v = grid.query(table, center.x, center.y, center.z, radius, planar);
		if (!v.empty()) { out.resize(v.size()); std::copy(v.begin(), v.end(), out.ptrw()); }
		return out;
	}
	bool alive(Handle h) const { return open && table.living(h); }
	int spec_id(Handle h) const { return valid(h) ? int(table.definition[Row(h)]) : 0; }
	Vector3 position_at(Handle h) const {
		if (!valid(h)) return {};
		const Row i = Row(h);
		return Vector3(table.x[i], table.y[i], table.z[i]);
	}
	PackedFloat64Array row_state(Handle h) const {
		PackedFloat64Array out;
		if (!valid(h)) return out;
		const Row i = Row(h);
		const double values[] = {table.hp[i],table.stat[td::MAX_HP][i],table.mana[i],table.shell[i],table.shield[i],
			table.stat[td::ARMOR][i],table.stat[td::MAGIC_RESIST][i],table.stat[td::SPEED][i],table.progress[i],
			double(table.flags[i]),double(table.block_mask(i)),table.stat[td::TAKEN][i],
			table.stat[td::REGEN][i],table.stat[td::REGEN_PCT][i]};
		out.resize(14); std::copy_n(values, 14, out.ptrw());
		return out;
	}
	// Category is DamageCtx.DamageCategory (AUTO must be resolved at source).
	// Keep handles, amounts and ordering separate. Callable is optional; when
	// present it runs at the original hit, before even looking up the next row.
	int submit_damage_batch(PackedInt64Array targets, PackedFloat64Array args,
			const Ref<RandomNumberGenerator> &rng, const Callable &on_hit) {
		return run_damage(targets, args, rng, on_hit);
	}
	double missing_health_damage(Handle h, double base, double ratio) const {
		if (!is_node_free(h)) return -1.;
		const Row i = Row(h);
		if (table.flags[i] & (td::BOSS | td::BORROWED_VIEW)) return -1.;
		const double missing = std::max(0., table.stat[td::MAX_HP][i] - table.hp[i]);
		return base + missing * ratio * (1. - std::clamp(table.stat[td::PERCENT_RESIST][i], 0., .95));
	}
	void set_view(Handle h, bool attached) {
		if (!valid(h)) return;
		auto &f = table.flags[Row(h)];
		// Conservatively treat the entire lifetime of a view as script-owned:
		// timed overlays and aliases can change without a native lease write.
		observations[Row(h)] = {};
		constexpr uint32_t view_bits = td::BORROWED_VIEW | td::HAS_SCRIPT_CURSE;
		if (attached) f |= view_bits;
		else f &= ~view_bits;
	}
	// No callback can observe a later target or advance RNG beyond a
	// boundary. Return [quiet_count, blocked_handle] plus at most one
	// [handle, hp, shell, shield, critical, broken, outcome, rolled, lethal].
	int apply_damage_batch_packed(const Array &order, int start, const PackedFloat64Array &args,
			const Ref<RandomNumberGenerator> &rng, Vector3 origin, double radius, Handle exclude,
			bool quiet, Handle approved, const Dictionary &channels, Array out) {
		return apply_damage_batch_curses(order, start, args, rng, origin, radius, exclude, quiet,
				approved, channels, out, PackedFloat64Array(), 0);
	}
	// A script dispatch ends the captured prefix. Multipliers describe only
	// this prefix, indexed by membership position, never by recycled slot.
	int apply_damage_batch_curses(const Array &order, int start, const PackedFloat64Array &args,
			const Ref<RandomNumberGenerator> &rng, Vector3 origin, double radius, Handle exclude,
			bool quiet, Handle approved, const Dictionary &channels, Array out,
			const PackedFloat64Array &multipliers, int offset) {
		return apply_damage_span(order,start,args,rng,origin,radius,exclude,quiet,approved,channels,
				out,multipliers,offset,Array(),0);
	}
	int apply_damage_span(const Array &order, int start, const PackedFloat64Array &args,
			const Ref<RandomNumberGenerator> &rng, Vector3 origin, double radius, Handle exclude,
			bool quiet, Handle approved, const Dictionary &channels, Array out,
			const PackedFloat64Array &multipliers, int offset, Array visuals, int mode) {
		++span_stamp;
		if (visuals.is_typed() || visuals.is_read_only() || UtilityFunctions::is_same(visuals, order)
				|| UtilityFunctions::is_same(visuals, out)) return -1;
		visuals.clear();
		bool audio = mode & SPAN_AUDIO;
		const bool native_curses = mode & SPAN_CURSE;
		if (native_curses && multipliers.size() != 2) return -1;
		if (offset < 0 || offset > start || (!native_curses && multipliers.size() > order.size() - offset)) return -1;
		const int end = native_curses || multipliers.is_empty() ? order.size() : offset + multipliers.size();
		if (start >= end) return -1;
		for (double m : multipliers) if (!std::isfinite(m) || m < 1.) return -1;
		if (start < 0 || start >= order.size() || (args.size() != 21 && args.size() != 24 && args.size() != 25) || !std::isfinite(radius)
				|| !origin.is_finite() || out.is_read_only() || out.is_typed() || UtilityFunctions::is_same(out, order)) return -1;
		const bool extended = args.size() == 21 || args.size() >= 24;
		if (!open || (!extended && args.size()!=12) || !finite(args) || args[0]<1 || args[0]>3 ||
				args[0]!=std::floor(args[0]) || args[3]<0 || ((args[7]>0 || (extended && args[19]>=0)) && rng.is_null())) return -1;
		td::Hit command{td::Category(int(args[0])-1), args[1], args[2], args[3], args[4], args[5],
				args[6], args[7], args[8], args[9], args[10], args[11]!=0};
		if (extended) {
			for (int j=12; j<=18; ++j) if (args[j] < 0.) return -1;
			command.factors = args.ptr()+12;
			command.hit_chance = args[19];
			command.pierce_magic = args[20] != 0.;
		}
		out.clear();
		out.push_back(0);
		out.push_back(int64_t(0));
		if (args.size() >= 24) {
			if (args.size() == 25) {
				if (args[24] < 0. || args[9] < 0.) return -1;
				command.pre_percent_spirit = args[24];
			}
			command.tide = args[21];
			command.melt = args[22];
		}
		int count = 0, silent = 0;
		for (int k=start; k<end; ++k) {
			if (order[k].get_type() != Variant::INT) break;
			const Handle h = int64_t(order[k]);
			if (h == exclude || !is_node_free(h)) { ++count; continue; }
			const Row i = Row(h);
			if (radius >= 0. && ((table.flags[i] & td::IMMUNE) || (table.block_mask(i) & (1u | 8u))
					|| position_at(h).distance_to(origin) > radius)) { ++count; continue; }
			const auto &obs = observations[i];
			const bool checked = (mode & SPAN_VIEWS) && obs.handle == h && (!obs.stamp || obs.stamp == span_stamp) && !obs.mask;
			if ((table.flags[i] & td::BORROWED_VIEW) && !checked && (k != start || h != approved)) {
				out[1] = int64_t(h);
				break;
			}
			if (native_curses) {
				command.curse_multiplier = (table.flags[i] & td::HAS_SCRIPT_CURSE)
						? (checked ? (obs.dual ? multipliers[0] : 1.) : multipliers[1]) : (buffs.dual_curse(i) ? multipliers[0] : 1.);
			} else command.curse_multiplier = multipliers.is_empty() ? 1. : multipliers[k-offset];
			command.script_deity_burn = checked ? obs.burn : args.size() >= 24 && k == start && approved == h && args[23] != 0.;
			const auto r = table.resolve(h, command, [&]() { return rng->randf(); }, true);
			++count; ++events; ++sequence;
			if (r.delivered() > 0.) ++hits;
			const bool crit = r.critical || (mode & SPAN_INHERITED);
			const bool silent_hit = quiet && !crit && !r.broken && !channels.has(-int64_t(h));
			const bool present = (mode & SPAN_PRESENT) && (!crit || (mode & SPAN_CRIT))
					&& (!r.broken || (!crit && (mode & SPAN_SHELL) && !(table.flags[i] & td::BORROWED_VIEW)));
			if (!r.outcome && !r.killed && (silent_hit || present)) {
				// Ordinal includes silent rows, so event serials stay in order.
				if (!silent_hit || audio) {
					visuals.push_back(silent);
					visuals.push_back(int64_t(h));
					visuals.push_back(r.delivered());
					visuals.push_back(int(audio) | (int(crit)<<1) | (int(r.broken)<<2));
					audio = false;
				}
				table.hp[i] = std::clamp(table.hp[i] - r.hp, 0., table.stat[td::MAX_HP][i]);
				++silent;
				continue;
			}
			out.push_back(int64_t(h));
			out.push_back(r.hp); out.push_back(r.shell); out.push_back(r.shield);
			out.push_back(r.critical); out.push_back(r.broken); out.push_back(r.outcome);
			out.push_back(r.rolled); out.push_back(r.killed);
			break;
		}
		out[0] = silent;
		return count;
	}
	void confirm_lethal(Handle h) {
		if (!table.living(h)) ++kills;
	}
	int run_damage(const PackedInt64Array &targets, const PackedFloat64Array &args,
			const Ref<RandomNumberGenerator> &rng, const Callable &on_hit) {
		const bool extended = args.size() == 21;
		if (!open || (!extended && args.size()!=12) || !finite(args) || args[0]<1 || args[0]>3 ||
				args[0]!=std::floor(args[0]) || args[3]<0 || ((args[7]>0 || (extended && args[19]>=0)) && rng.is_null()) ||
				(!on_hit.is_null() && !on_hit.is_valid())) return -1;
		td::Hit command{td::Category(int(args[0])-1), args[1], args[2], args[3], args[4], args[5],
				args[6], args[7], args[8], args[9], args[10], args[11]!=0};
		if (extended) {
			for (int j=12; j<=18; ++j) if (args[j] < 0.) return -1;
			command.factors = args.ptr()+12;
			command.hit_chance = args[19];
			command.pierce_magic = args[20] != 0.;
		}
		int count = 0;
		++call_depth;
		for (int k = 0; open && k < targets.size(); ++k) {
			const Handle h = targets[k];
			if (!is_node_free(h)) {
				++rejected;
				continue;
			}
			const auto r = table.resolve(h, command, [&]() { return rng->randf(); }, false);
			if (r.delivered() > 0.) { ++count; ++hits; }
			else if (!extended) continue;
			++sequence;
			if (r.killed) {
				++kills; grid.dirty = true;
				// Expire source auras now. Physical slot reuse waits for the
				// consumer, so death callbacks may still inspect the snapshot.
				zones.retire(table, buffs, h);
				buffs.clear(table, h);
				if (deaths.size() == deaths.capacity()) ++event_growths;
				deaths.push_back(h);
			}
			if (on_hit.is_valid()) {
				++events;
				if (extended) on_hit.call(h, int64_t(sequence), r.hp, r.shell, r.shield, r.critical, r.broken, r.killed, r.outcome);
				else on_hit.call(h, int64_t(sequence), r.hp, r.shell, r.shield, r.critical, r.broken, r.killed);
			}
		}
		--call_depth;
		return count;
	}
	int retire_batch(const PackedInt64Array &dead) {
		int count = 0;
		for (int k = 0; k < dead.size(); ++k) {
			const auto h = dead[k];
			if (!valid(h) || (table.flags[Row(h)] & td::HAS_PROXY)) continue;
			if (retire(h)) ++count;
		}
		if (count) grid.dirty = true;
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
		d["growths"] = capacity_growths() + int64_t(event_growths + buffs.growths + zones.growths);
		d["projected_batch_entries"] = int64_t(projected_batch_entries);
		d["zones"] = int64_t(zones.active() + mixed_count); d["zone_scans"] = int64_t(zones.scans + mixed_scans);
		d["zone_enter"] = int64_t(zones.entries); d["zone_exit"] = int64_t(zones.exits);
		d["zone_stay"] = int64_t(zones.stays); d["zone_capped"] = int64_t(zones.capped);
		d["leases"] = int64_t(buffs.leases);
		d["ordered_leases"] = int64_t(buffs.ordered_leases());
		d["mixed_leases"] = mixed_lease_count();
		d["active_leases"] = int64_t(buffs.active());
		d["expirations"] = int64_t(buffs.expirations);
		d["spec_count"] = int64_t(table.specs.size());
		d["script_hits"] = int64_t(script_hits); d["hits"] = int64_t(hits); d["kills"] = int64_t(kills); d["events"] = int64_t(events);
		d["rejected"] = int64_t(rejected);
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
		deaths.clear();
		while (!table.units.rows().empty()) retire(table.units.at(table.units.rows().back()));
		grid.dirty = true;
	}
};
} // namespace godot

VARIANT_BITFIELD_CAST(godot::TDCombatWorld::Observer);

VARIANT_BITFIELD_CAST(godot::TDCombatWorld::Span);
