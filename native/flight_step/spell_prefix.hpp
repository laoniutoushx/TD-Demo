#pragma once

namespace godot {
// One contiguous segment between two observable damage calls. No actor
// references survive a call. Never consume a roll for the fallback row.
inline PackedFloat64Array CombatVitals::spell_prefix(const Array &targets, int start,
		const Dictionary &cfg, const Ref<RandomNumberGenerator> &rng) {
	PackedFloat64Array amounts;
	span_counts = Vector2i();
	wounded.clear();
	const bool audit = cfg.get("audit", true);
	Dictionary hud_dirty = cfg.get("hud_dirty", Dictionary());
	const StringName touched("has_taken_damage"), wake("_system_vitals_changed");
	if (start < 0 || start >= targets.size() || !cfg.has("enemy")) return amounts;
	Object *trait_cache = cfg.get("trait_cache", Variant()).get_validated_object();
	const StringName lookup("hit_traits_for_damage");
	const bool pure = cfg.has("pure_ratio");
	const double fraction = cfg.get("pure_ratio", 0.0);
	const double spirit = cfg.get("spirit", 1.0);
	const bool area = cfg.has("center");
	const bool physical = cfg.has("primary");
	const int64_t primary = cfg.get("primary", int64_t(0));
	const bool physical_crit = cfg.get("physical_crit", false);
	const Vector3 splash_center = cfg.get("splash_center", Vector3());
	const double armor_min = cfg.get("armor_min", 0.0);
	const double shell_mult = cfg.get("shell_multiplier", 1.0);
	const StringName evasion("evasion_chance"), rolls("legacy_evasion_rolls");
	auto *spatial = Object::cast_to<TDSpatialQuery>(cfg.get("spatial", Variant()).get_validated_object());
	const Vector3 center = cfg.get("center", Vector3());
	const double radius = cfg.get("radius", 0.0);
	Dictionary visited = cfg.get("visited", Dictionary());
	const StringName position("get_world_position"), bounds("_transformed_aabb");
	const bool shield_span = cfg.get("shield_span", false);
	const int mana_shield = cfg.get("mana_shield", -1);
	const StringName mana("mana");
	const Variant enemy = cfg["enemy"], resource = cfg["definition"], runtime_script = cfg["runtime"];
	const Dictionary groups = cfg["groups"], traits = cfg["traits"], text = cfg["text"];
	const Dictionary scoped = cfg["scoped"], hud = cfg["hud"];
	const bool require_hud = cfg["require_hud"];
	const int64_t blocked = cfg["blocked"], audio = cfg["audio"], trauma = cfg["trauma"];
	const int element = cfg["element"], group = cfg["team"];
	const double factor = cfg["factor"], base = cfg["damage"], outgoing = cfg["outgoing"];
	const double chance = cfg["chance"], multiplier = cfg["multiplier"], pen = cfg["pen"], elite = cfg["elite"];
	const bool allow_critical = cfg["allow_critical"];
	const int normal_channel = cfg.get("normal_channel", -1);
	const int critical_channel = cfg.get("critical_channel", -1);
	if ((pure && (chance != 0 || area)) || (chance > 0 && rng.is_null())) return amounts;
	const StringName alive("_is_logic_alive"), mask("_control_block_mask"), magic_flag(physical ? "physical_immune" : "magic_immune");
	const StringName immune("invulnerable"), rage("_boss_enraged_flag"), clazz("clazz"), boss("is_boss");
	const StringName team("player_group"), weight("population_weight"), callbacks("take_damage_callback_list");
	const StringName health_changed("health_changed"), changed("hud_state_changed"), runtime("runtime");
	const StringName shields("temporary_shields"), store("vitals"), handle("vitals_handle");
	auto *clock = Time::get_singleton();
	for (int i = start; i < targets.size(); ++i) {
		spell_stop = 11;
		auto *actor = Object::cast_to<Node>(targets[i].get_validated_object());
		if (!actor || actor->get_script() != enemy || !actor->is_inside_tree() || actor->is_queued_for_deletion()) break;
		const int64_t id = actor->get_instance_id();
		const int64_t now = clock->get_ticks_msec();
		if (audio >= 0 && now >= audio) { spell_stop = 1; break; }
		// Existing floating text can merge only in the channel selected
		// by this hit. Test after the roll and rewind on any fallback.
		Object *display = require_hud ? hud.get(id, Variant()).get_validated_object() : nullptr;
		if (scoped.has(id) || (require_hud && !display)) { spell_stop = 3; break; }
		if (groups.has(id)) {
			int flags = traits.get(id, -1);
			// The built-in BuffService lookup reads leases and fills the same
			// cache as the scalar resolver. It never dispatches or rolls RNG.
			if (flags < 0 && trait_cache) flags = int(trait_cache->call(lookup, id));
			if (flags && !(!physical && shield_span && flags == mana_shield && double(actor->get(mana)) <= 0)) {
				spell_stop = flags < 0 ? 4 : 12;
				break;
			}
		}
		if (int(actor->get(team)) != group) { spell_stop = 5; break; }
		spell_stop = 6;
		if (!bool(actor->get(alive)) || bool(actor->get(rage))
				|| (int64_t(actor->get(mask)) & blocked) || actor->has_meta(immune) || actor->has_meta(magic_flag)
				|| actor->has_connections(health_changed) || actor->has_connections(changed)
				|| !Array(actor->get(callbacks)).is_empty()) break;
		if (physical && (id == primary || double(actor->get(evasion)) > 0.0)) break;
		if ((area || physical) && i != start) {
			spell_stop = 15;
			if (visited.has(id)) break;
			Vector3 point;
			if (!spatial || !spatial->read_position(id, point)) point = actor->call(position);
			if (physical) {
				if (point.distance_to(splash_center) > radius) break;
			} else {
				if (std::abs(double(point.x) - center.x) > radius + 3.0 || std::abs(double(point.z) - center.z) > radius + 3.0) break;
				const Vector3 half = AABB(actor->get(bounds)).size * 0.5f;
				const Vector3 offset = (point - center).abs();
				const Vector2 edge(std::max(0.f, offset.x - half.x), std::max(0.f, offset.z - half.z));
				if (!(edge.length_squared() <= radius * radius)) break;
			}
		}
		spell_stop = 7;
		Object *definition = actor->get(clazz);
		Object *state = actor->get(runtime);
		if (!definition || definition->get_script() != resource || bool(definition->get(boss)) || !state
				|| state->get_script() != runtime_script || state->get(store).get_validated_object() != identity
				|| !Dictionary(state->get(shields)).is_empty()) break;
		if (physical && !Dictionary(state->get(rolls)).is_empty()) break;
		spell_stop = 8;
		const int64_t h = state->get(handle);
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
		if (int(definition->get(weight)) >= 2) value *= elite;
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
		if (health == max_hp && remainder > 0.0) wounded.push_back(i);
		health -= remainder;
		if (display) {
			display->set(touched, true);
			hud_dirty[id] = true;
		}
		if (area) visited[id] = true;
		++span_counts.x;
		span_counts.y += int(critical);
		if (audit) {
			const double delivered = absorbed + blocked_hp + remainder;
			amounts.append(critical ? -delivered : delivered);
		}
	}
	for (int i : wounded) {
		auto *unit = targets[i].get_validated_object();
		if (unit) unit->emit_signal(wake, unit);
	}
	return amounts;
}
} // namespace godot
