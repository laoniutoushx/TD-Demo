#pragma once

namespace godot {
// One contiguous segment between two observable damage calls. No actor
// references survive a call. Never consume a roll for the fallback row.
inline PackedFloat64Array CombatVitals::spell_prefix(const Array &targets, int start,
		const Dictionary &cfg, const Ref<RandomNumberGenerator> &rng) {
	PackedFloat64Array amounts;
	span_counts = Vector2i();
	PackedInt32Array wounded;
	const bool audit = cfg.get("audit", true);
	if (!cfg.has("handles") || !cfg.has("elites") || !cfg.has("output")) return amounts;
	Dictionary output = cfg["output"];
	if (output.is_read_only()) return amounts;
	const PackedInt64Array handles = cfg["handles"];
	const PackedByteArray elites = cfg["elites"];
	if (start < 0 || start >= targets.size() || handles.size()!=targets.size() || elites.size()!=targets.size()) return amounts;
	const bool pure = cfg.has("pure_ratio");
	const double fraction = cfg.get("pure_ratio", 0.0);
	const double spirit = cfg.get("spirit", 1.0);
	const bool physical = cfg.has("primary");
	const bool physical_crit = cfg.get("physical_crit", false);
	const double armor_min = cfg.get("armor_min", 0.0);
	const double shell_mult = cfg.get("shell_multiplier", 1.0);
	const bool shield_span = cfg.get("shield_span", false);
	const Dictionary text = cfg["text"];
	const int64_t audio = cfg["audio"], trauma = cfg["trauma"];
	const int element = cfg["element"];
	const double factor = cfg["factor"], base = cfg["damage"], outgoing = cfg["outgoing"];
	const double chance = cfg["chance"], multiplier = cfg["multiplier"], pen = cfg["pen"], elite = cfg["elite"];
	const bool allow_critical = cfg["allow_critical"];
	const int normal_channel = cfg.get("normal_channel", -1);
	const int critical_channel = cfg.get("critical_channel", -1);
	if ((pure && (chance != 0 || bool(cfg.get("area", false)))) || (chance > 0 && rng.is_null())) return amounts;
	auto *clock = Time::get_singleton();
	for (int i = start; i < targets.size(); ++i) {
		const int64_t id = targets[i];
		const int64_t now = clock->get_ticks_msec();
		if (audio >= 0 && now >= audio) { spell_stop = 1; break; }
		spell_stop = 8;
		const int64_t h = handles[i];
		if (!valid(h)) break;
		const auto slot = td::Row(h);
		if (configured[slot] != 2 || recovery[slot].id != id) break;
		const bool has_layers = table.shell[slot] != 0. || table.shield[slot] != 0.;
		if (has_layers && !shield_span) { spell_stop = 13; break; }
		if (table.element[slot] != element) { spell_stop = 5; break; }
		auto &health = hp[slot];
		const bool layered = table.flags[slot] & td::LAYERED;
		const double max_hp = table.stat[td::MAX_HP][slot];
		if (!(health > 0.0 && health <= max_hp)) break;
		const double roll = physical ? 0.0 : chance - std::clamp(table.stat[td::CRIT_RESIST][slot], 0., .75);
		const uint64_t previous = roll > 0 ? rng->get_state() : 0;
		const bool critical = physical_crit || (roll > 0 && rng->randf() < roll);
		if (int(text.get(id, 0)) & (critical ? critical_channel : normal_channel)) {
			spell_stop = 2;
			if (roll > 0) rng->set_state(previous);
			break;
		}
		if (critical && (!allow_critical || now >= trauma)) {
			spell_stop = 9;
			if (roll > 0) rng->set_state(previous);
			break;
		}
		double hit = critical && !physical ? base * (1.0 + std::max(0.0, multiplier - 1.0)
				* (1.0 - std::clamp(table.stat[td::CRIT_REDUCTION][slot], 0., .75))) : base;
		if (pure) {
			const double percent = std::clamp(table.stat[td::PERCENT_RESIST][slot], 0.0, 0.95);
			hit = (base + max_hp * fraction * (1.0 - percent)) * spirit;
		}
		double value = std::max(hit, 0.0) * outgoing * std::max(0., taken[slot]) * factor;
		if (elites[i]) value *= elite;
		const double resist_value = resist[slot];
		if (physical && layered) {
			value = td::physical_after_armor(value, table.stat[td::ARMOR][slot], pen, armor_min);
		} else if (!physical && !pure && (layered || std::abs(resist_value) >= .00001) && resist_value != 0.0) {
			value = td::magic_after_resistance(value, resist_value, pen);
		}
		const double maximum = table.stat[td::MAX_HIT][slot] * max_hp;
		if (maximum > 0.0) value = std::min(value, maximum);
		// A shell break must run its event at the original sequence position.
		// Delay writes until we know the remaining HP hit is non-lethal.
		double shell = 0.0, shield = 0.0, absorbed = 0.0, blocked_hp = 0.0;
		if (has_layers && layered) {
			shell = pure ? 0.0 : table.shell[slot];
			shield = table.shield[slot];
			if (shell > 0 && value * shell_mult >= shell) {
				spell_stop = 14;
				if (roll > 0) rng->set_state(previous);
				break;
			}
			absorbed = std::min(value * shell_mult, shell);
			blocked_hp = std::min(std::max(0.0, value - absorbed / shell_mult), shield);
		}
		const double remainder = std::max(0.0, value - absorbed / shell_mult) - blocked_hp;
		if (!(value > 0.0 && remainder < health && (remainder == 0.0 || remainder > 0.000011 * std::max(1.0, health)))) {
			spell_stop = 10;
			if (roll > 0) rng->set_state(previous);
			break;
		}
		spell_stop = 0;
		if (absorbed > 0) table.shell[slot] -= absorbed;
		if (blocked_hp > 0) table.shield[slot] -= blocked_hp;
		// Only full -> wounded can add a row to the sparse recovery set.
		// All public observers were excluded above. The private movement
		// listener is flushed in order before returning to the next hit.
		if (health == max_hp && remainder > 0.0) wounded.append(i);
		health -= remainder;
		++span_counts.x;
		span_counts.y += int(critical);
		if (audit) {
			const double delivered = absorbed + blocked_hp + remainder;
			amounts.append(critical ? -delivered : delivered);
		}
	}
	output["wounded"] = wounded;
	return amounts;
}
} // namespace godot
