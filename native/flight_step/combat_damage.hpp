#pragma once
namespace godot {
struct DamageResolver {
	using Handle = td::Handle;
	using Row = td::Row;
	td::CombatTable &table;
	td::BuffStore &buffs;
	td::CombatZones &zones;
	td::CombatGrid &grid;
	ObserverRegistry &registry;
	EventBuffer &log;
	const bool &open;
	bool is_node_free(Handle h) const { return open && registry.is_node_free(h); }
	static bool finite(const PackedFloat64Array &a) {
		return !a.size() || std::all_of(a.ptr(), a.ptr()+a.size(), [](double n){ return std::isfinite(n); });
	}
	enum Span { SPAN_AUDIO = 1, SPAN_CRIT = 2, SPAN_SHELL = 4, SPAN_INHERITED = 8, SPAN_PRESENT = 16, SPAN_CURSE = 32, SPAN_VIEWS = 64 };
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
		++registry.span_stamp;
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
					|| Vector3(table.x[i], table.y[i], table.z[i]).distance_to(origin) > radius)) { ++count; continue; }
			const auto &obs = registry.observations[i];
			const bool checked = (mode & SPAN_VIEWS) && obs.handle == h && (!obs.stamp || obs.stamp == registry.span_stamp) && !obs.mask;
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
			++count; ++log.events; ++log.sequence;
			if (r.delivered() > 0.) ++log.hits;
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
		if (!table.living(h)) ++log.kills;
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

		for (int k = 0; open && k < targets.size(); ++k) {
			const Handle h = targets[k];
			if (!is_node_free(h)) {
				++log.rejected;
				continue;
			}
			const auto r = table.resolve(h, command, [&]() { return rng->randf(); }, false);
			if (r.delivered() > 0.) { ++count; ++log.hits; }
			else if (!extended) continue;
			++log.sequence;
			if (r.killed) {
				++log.kills; grid.dirty = true;
				// Expire source auras now. Physical slot reuse waits for the
				// consumer, so death callbacks may still inspect the snapshot.
				zones.retire(table, buffs, h);
				buffs.clear(table, h);
				log.enqueue_death(h);
			}
			if (on_hit.is_valid()) {
				++log.events;
				if (extended) on_hit.call(h, int64_t(log.sequence), r.hp, r.shell, r.shield, r.critical, r.broken, r.killed, r.outcome);
				else on_hit.call(h, int64_t(log.sequence), r.hp, r.shell, r.shield, r.critical, r.broken, r.killed);
			}
		}

		return count;
	}
};
}
