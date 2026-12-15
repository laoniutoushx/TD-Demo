#pragma once
#include "damage_protocol.hpp"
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
	const int64_t &session;
	uint64_t submission = 0;
	bool is_node_free(Handle h) const { return open && registry.is_node_free(h); }
	enum Span { SPAN_AUDIO = 1, SPAN_CRIT = 2, SPAN_SHELL = 4, SPAN_INHERITED = 8, SPAN_PRESENT = 16, SPAN_CURSE = 32, SPAN_VIEWS = 64 };
	// A span stops before the first unknown view or immediately after a hit
	// needing script dispatch. No user code runs while the request is borrowed.
	int resolve_span(const Ref<TDDamageSpanRequest> &request, const Ref<TDDamageSpanResult> &result) {
		++submission;
		if (!open || request.is_null() || result.is_null() || request->command.is_null()) return -1;
		const auto &q = *request.ptr();
		const auto &order = q.order;
		const auto &rng = q.rng;
		const auto &multipliers = q.multipliers;
		const int mode = q.mode, start = q.start, offset = q.offset;
		if (mode < 0 || (mode & ~127) || start < 0 || start >= order.size() ||
				!std::isfinite(q.radius) || !q.origin.is_finite() || q.exclude < 0 || q.approved < 0) return -1;
		bool audio = mode & SPAN_AUDIO;
		const bool native_curses = mode & SPAN_CURSE;
		if (native_curses != q.use_dual_curse) return -1;
		if (native_curses && (!multipliers.is_empty() || !std::isfinite(q.dual_curse) ||
				!std::isfinite(q.approved_curse) || q.dual_curse < 1. || q.approved_curse < 1.)) return -1;
		if (offset < 0 || offset > start || (!native_curses && multipliers.size() > order.size() - offset)) return -1;
		const int end = native_curses || multipliers.is_empty() ? order.size() : offset + multipliers.size();
		if (start >= end) return -1;
		for (double m : multipliers) if (!std::isfinite(m) || m < 1.) return -1;
		td::Hit command;
		PackedFloat64Array factors;
		if (!q.command->snapshot(command, factors, rng)) return -1;
		const auto grant = q.observation;
		request->observation = {};
		result->reset();
		int count = 0, silent = 0;
		for (int k=start; k<end; ++k) {
			if (order[k].get_type() != Variant::INT) break;
			const Handle h = int64_t(order[k]);
			if (h == q.exclude || !is_node_free(h)) { ++count; continue; }
			const Row i = Row(h);
			if (q.radius >= 0. && ((table.flags[i] & td::IMMUNE) || (table.block_mask(i) & (1u | 8u))
					|| Vector3(table.x[i], table.y[i], table.z[i]).distance_to(q.origin) > q.radius)) { ++count; continue; }
			const auto &obs = registry.observations[i];
			const bool explicit_grant = k == start && grant.handle == h && grant.session == session &&
					grant.submission == submission && grant.proxy == obs.proxy && grant.revision == obs.revision &&
					obs.handle == h && !obs.mask;
			const bool borrowed = table.flags[i] & td::BORROWED_VIEW;
			// Alias and signal mutations need not publish a revision, even
			// between an explicit preflight and the first hit.
			const bool needs_grant = k == start && q.approved != 0;
			const bool checked = borrowed && (needs_grant ? explicit_grant : (mode & SPAN_VIEWS) != 0)
					&& registry.clear_now(h, obs);
			if (borrowed && !checked) {
				result->blocked = h;
				break;
			}
			if (native_curses) {
				command.curse_multiplier = (table.flags[i] & td::HAS_SCRIPT_CURSE)
						? (checked ? ((explicit_grant ? grant.dual : obs.dual) ? q.dual_curse : 1.) : q.approved_curse) : (buffs.dual_curse(i) ? q.dual_curse : 1.);
			} else command.curse_multiplier = multipliers.is_empty() ? 1. : multipliers[k-offset];
			command.script_deity_burn = checked && (explicit_grant ? grant.burn : obs.burn);
			const auto r = table.resolve(h, command, [&]() { return rng->randf(); }, true);
			++count; ++log.events; ++log.sequence;
			if (r.delivered() > 0.) ++log.hits;
			const bool crit = r.critical || (mode & SPAN_INHERITED);
			const bool can_defer = !checked || (mode & SPAN_VIEWS);
			const bool silent_hit = can_defer && q.quiet && !crit && !r.broken && !q.channels.has(-int64_t(h));
			const bool present = can_defer && (mode & SPAN_PRESENT) && (!crit || (mode & SPAN_CRIT))
					&& (!r.broken || (!crit && (mode & SPAN_SHELL) && !(table.flags[i] & td::BORROWED_VIEW)));
			if (!r.outcome && !r.killed && (silent_hit || present)) {
				// Ordinal includes silent rows, so event serials stay in order.
				if (!silent_hit || audio) {
					result->visuals->append(silent, h, r.delivered(),
							int(audio) | (int(crit)<<1) | (int(r.broken)<<2));
					audio = false;
				}
				table.hp[i] = std::clamp(table.hp[i] - r.hp, 0., table.stat[td::MAX_HP][i]);
				++silent;
				continue;
			}
			result->handle = h;
			result->hit = r;
			break;
		}
		result->quiet_count = silent;
		return count;
	}
	void confirm_lethal(Handle h) {
		if (!table.living(h)) ++log.kills;
	}
	int run_damage(const PackedInt64Array &targets, const Ref<TDDamageCommand> &input,
			const Ref<RandomNumberGenerator> &rng, const Callable &on_hit) {
		td::Hit command;
		PackedFloat64Array factors;
		++submission;
		if (!open || input.is_null() || (!on_hit.is_null() && !on_hit.is_valid()) ||
				!input->snapshot(command, factors, rng)) return -1;
		int count = 0;

		for (int k = 0; open && k < targets.size(); ++k) {
			const Handle h = targets[k];
			if (!is_node_free(h) || (table.flags[Row(h)] & td::BORROWED_VIEW)) {
				++log.rejected;
				continue;
			}
			const auto r = table.resolve(h, command, [&]() { return rng->randf(); }, false);
			if (r.delivered() > 0.) { ++count; ++log.hits; }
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
				on_hit.call(h, int64_t(log.sequence), r.hp, r.shell, r.shield, r.critical, r.broken, r.killed, r.outcome);
			}
		}

		return count;
	}
};
}
