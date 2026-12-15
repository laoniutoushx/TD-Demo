#pragma once
// Included after TDCorridor is complete. The world owns all combat
// decisions. The path sampler only provides an ordered commit boundary.
inline Vector2i godot::TDCombatWorld::commit_motion(Object *driver, int last, int first, const Dictionary &eligible,
		Dictionary recovered, double erode, bool crisis) {
	auto *path = Object::cast_to<TDCorridor>(driver);
	if (!path || !open || first < 0 || !std::isfinite(erode) || recovered.is_read_only()) return Vector2i(last,0);
	int healed = 0;
	const int left = path->commit_rows(last, first, [&](int idx, td::Handle h, bool pending) {
		if (!valid(h)) return false;
		const auto i = td::Row(h);
		const bool slowed = (erode > 0. || crisis) && ((table.flags[i] & td::SLOWED) ||
			table.stat[td::SPEED][i] < table.base_speed[i] * .99);
		if (slowed && crisis) return false; // Lease activation may re-enter the resolver.
		if (pending) {
			const int64_t id = eligible.get(idx, int64_t(0));
			if (!id) return false;
			double after;
			if (recovery_step(id, path->step_delta(), after) != h) return false;
			table.hp[i] = after;
			recovered[id] = true;
			++healed;
		}
		if (slowed && erode > 0. && table.stat[td::ARMOR][i] > 0.)
			set_armor(h, std::max(0., table.stat[td::ARMOR][i] - erode));
		return true;
	});
	return Vector2i(left, healed);
}
