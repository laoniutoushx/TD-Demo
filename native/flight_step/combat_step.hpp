#pragma once
// Included after TDCorridor is complete. The world owns all combat
// decisions. The path sampler only provides an ordered commit boundary.
inline Vector2i godot::TDCombatWorld::commit_motion(Object *driver, int last, int first, const Array &units,
		const Dictionary &states, Dictionary dirty, const Variant &script, bool heal, double erode, bool crisis) {
	auto *path = Object::cast_to<TDCorridor>(driver);
	if (!path || !open || first < 0 || last >= units.size() || !std::isfinite(erode)) return Vector2i(last,0);
	const StringName heal_signal{"health_changed"}, hud_signal{"hud_state_changed"};
	const StringName dispel{"regen_dispelled"}, jammer{"wave_jammer"}, blocks{"burn_blocks_regen"};
	const StringName flags{"_enemy_flags"}, sim{"_sim_active"}, living{"_is_logic_alive"};
	int healed = 0;
	const int left = path->commit_rows(last, first, [&](int idx, td::Handle h, bool pending) {
		if (!valid(h)) return false;
		const auto i = td::Row(h);
		const bool slowed = (erode > 0. || crisis) && ((table.flags[i] & td::SLOWED) ||
			table.stat[td::SPEED][i] < table.base_speed[i] * .99);
		if (slowed && crisis) return false; // Lease activation may re-enter the resolver.
		if (pending) {
			if (!heal) return false;
			auto *actor = Object::cast_to<Node>(units[idx].get_validated_object());
			if (!actor || !actor->is_inside_tree() || actor->is_queued_for_deletion() ||
					actor->get_script() != script || actor->has_connections(heal_signal) ||
					actor->has_connections(hud_signal) || actor->has_meta(dispel) || actor->has_meta(jammer) ||
					(int(actor->get(flags)) & ~4) != 0 || !bool(actor->get(sim)) || !bool(actor->get(living)) ||
					bool(actor->get(blocks))) return false;
			const int64_t id = actor->get_instance_id();
			double after;
			if (recovery_step(id, path->step_delta(), after) != h || !states.has(id)) return false;
			table.hp[i] = after;
			dirty[id] = true;
			++healed;
		}
		if (slowed && erode > 0. && table.stat[td::ARMOR][i] > 0.)
			set_armor(h, std::max(0., table.stat[td::ARMOR][i] - erode));
		return true;
	});
	return Vector2i(left, healed);
}
