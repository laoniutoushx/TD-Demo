#pragma once

namespace godot {
// One contiguous segment between two observable damage calls. No actor
// references survive a call. Never consume a roll for the fallback row.
inline PackedFloat64Array TDCombatVitals::spell_prefix(const Array &targets, int start,
		const Dictionary &cfg, const Ref<RandomNumberGenerator> &rng) {
	PackedFloat64Array amounts;
	if (start < 0 || start >= targets.size() || !cfg.has("enemy")) return amounts;
	Object *trait_cache = cfg.get("trait_cache", Variant()).get_validated_object();
	const StringName lookup("hit_traits_for_damage");
	const bool shield_span = cfg.get("shield_span", false);
	const int mana_shield = cfg.get("mana_shield", -1);
	const StringName mana("mana"), shell_key("armor_shell_remaining"), shield_key("shield_remaining");
	const Variant enemy = cfg["enemy"], resource = cfg["definition"], runtime_script = cfg["runtime"];
	const Dictionary groups = cfg["groups"], traits = cfg["traits"], text = cfg["text"];
	const Dictionary scoped = cfg["scoped"], hud = cfg["hud"];
	const bool require_hud = cfg["require_hud"];
	const int64_t blocked = cfg["blocked"], audio = cfg["audio"], trauma = cfg["trauma"];
	const int element = cfg["element"], group = cfg["team"];
	const double factor = cfg["factor"], base = cfg["damage"], outgoing = cfg["outgoing"];
	const double chance = cfg["chance"], multiplier = cfg["multiplier"], pen = cfg["pen"], elite = cfg["elite"];
	const bool allow_critical = cfg["allow_critical"];
	if (chance > 0 && rng.is_null()) return amounts;
	const StringName alive("_is_logic_alive"), mask("_control_block_mask"), magic_flag("magic_immune");
	const StringName immune("invulnerable"), rage("_boss_enraged_flag"), clazz("clazz"), boss("is_boss");
	const StringName team("player_group"), weight("population_weight"), defense("defense_element_type"), callbacks("take_damage_callback_list");
	const StringName health_changed("health_changed"), changed("hud_state_changed"), runtime("runtime");
	const StringName shields("temporary_shields"), defense_mask("defense_mask"), store("vitals"), handle("vitals_handle");
	const StringName reduction("crit_damage_reduction"), resistance("crit_chance_resist"), maximum("max_health");
	const StringName incoming("damage_taken_mult"), raw("magic_resistance"), layered("use_layered_defense"), ratio("max_hit_hp_ratio");
	auto *clock = Time::get_singleton();
	for (int i = start; i < targets.size(); ++i) {
		spell_stop = 11;
		auto *actor = Object::cast_to<Node>(targets[i].get_validated_object());
		if (!actor || actor->get_script() != enemy || !actor->is_inside_tree() || actor->is_queued_for_deletion()) break;
		const int64_t id = actor->get_instance_id();
		const int64_t now = clock->get_ticks_msec();
		if (audio >= 0 && now >= audio) { spell_stop = 1; break; }
		if (text.has(id)) { spell_stop = 2; break; }
		if (scoped.has(id) || (require_hud && !hud.has(id))) { spell_stop = 3; break; }
		if (groups.has(id)) {
			int flags = traits.get(id, -1);
			// The built-in BuffService lookup reads leases and fills the same
			// cache as the scalar resolver. It never dispatches or rolls RNG.
			if (flags < 0 && trait_cache) flags = int(trait_cache->call(lookup, id));
			if (flags && !(shield_span && flags == mana_shield && double(actor->get(mana)) <= 0)) {
				spell_stop = flags < 0 ? 4 : 12;
				break;
			}
		}
		if (int(actor->get(defense)) != element || int(actor->get(team)) != group) { spell_stop = 5; break; }
		spell_stop = 6;
		if (!bool(actor->get(alive)) || bool(actor->get(rage))
				|| (int64_t(actor->get(mask)) & blocked) || actor->has_meta(immune) || actor->has_meta(magic_flag)
				|| actor->has_connections(health_changed) || actor->has_connections(changed)
				|| !Array(actor->get(callbacks)).is_empty()) break;
		spell_stop = 7;
		Object *definition = actor->get(clazz);
		Object *state = actor->get(runtime);
		if (!definition || definition->get_script() != resource || bool(definition->get(boss)) || !state
				|| state->get_script() != runtime_script || state->get(store).get_validated_object() != this
				|| !Dictionary(state->get(shields)).is_empty()) break;
		const int layers = state->get(defense_mask);
		if (layers && !shield_span) { spell_stop = 13; break; }
		spell_stop = 8;
		const int64_t h = state->get(handle);
		if (!valid(h)) break;
		auto &health = hp[uint32_t(h)];
		const double max_hp = actor->get(maximum);
		if (!(health > 0.0 && health <= max_hp)) break;
		const double roll = chance - std::clamp(double(actor->get(resistance)), 0.0, 0.75);
		const uint64_t previous = roll > 0 ? rng->get_state() : 0;
		const bool critical = roll > 0 && rng->randf() < roll;
		if (critical && (!allow_critical || now >= trauma)) {
			spell_stop = 9;
			rng->set_state(previous);
			break;
		}
		const double hit = critical ? base * (1.0 + std::max(0.0, multiplier - 1.0)
				* (1.0 - std::clamp(double(actor->get(reduction)), 0.0, 0.75))) : base;
		double value = std::max(hit, 0.0) * outgoing * std::max(0.0, double(actor->get(incoming))) * factor;
		if (int(definition->get(weight)) >= 2) value *= elite;
		const double resist_value = actor->get(raw);
		if (std::abs(resist_value) >= 0.00001 || bool(actor->get(layered))) {
			const double effective = resist_value >= 0.0 ? resist_value * (1.0 - std::clamp(pen, 0.0, 0.85)) : resist_value;
			value *= std::clamp(1.0 - std::clamp(effective, -0.65, 0.90), 0.10, 1.65);
		}
		const double limit = actor->get(ratio);
		if (limit > 0.0) value = std::min(value, limit * max_hp);
		// A shell break must run its event at the original sequence position.
		// Delay writes until we know the remaining HP hit is non-lethal.
		double shell = 0.0, shield = 0.0, absorbed = 0.0, blocked_hp = 0.0;
		if (layers && bool(actor->get(layered))) {
			shell = state->get(shell_key);
			shield = state->get(shield_key);
			if (shell > 0 && value >= shell) {
				spell_stop = 14;
				if (roll > 0) rng->set_state(previous);
				break;
			}
			absorbed = std::min(value, shell);
			blocked_hp = std::min(value - absorbed, shield);
		}
		const double remainder = value - absorbed - blocked_hp;
		if (!(value > 0.0 && remainder < health && (remainder == 0.0 || remainder > 0.000011 * std::max(1.0, health)))) {
			spell_stop = 10;
			if (roll > 0) rng->set_state(previous);
			break;
		}
		spell_stop = 0;
		if (absorbed > 0) state->set(shell_key, shell - absorbed);
		if (blocked_hp > 0) state->set(shield_key, shield - blocked_hp);
		health -= remainder;
		amounts.append(critical ? -value : value);
	}
	return amounts;
}
} // namespace godot
