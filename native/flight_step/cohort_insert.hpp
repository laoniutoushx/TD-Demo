#pragma once
namespace godot {
// Validate all rows before publishing a deadline. A grouped deadline still
// owns a consecutive range of ordinary, individually addressable leases.
inline bool TDBuffTimeline::insert_stuns(const PackedInt64Array &ids, const PackedFloat64Array &seconds,
		int n, int64_t first, double now, bool group_deadlines, const Dictionary &leases) {
	if (validating || n <= 0 || n > 1000000 || n > ids.size() || n > seconds.size() ||
			first <= 0 || first > INT64_MAX - n || !std::isfinite(now)) return false;
	reserve_stuns(n);
	validating = true;
	ResetValidation guard{*this};
	std::fill(seen.begin(), seen.end(), uint64_t(0));
	const auto mask = seen.size() - 1;
	for (int i = 0; i < n; ++i) {
		const int64_t id = ids[i];
		if (id <= 0 || seconds[i] < 0. || !std::isfinite(now + seconds[i])) return false;
		const uint64_t key = uint64_t(id);
		size_t probe = ((key ^ (key >> 32)) * 0x9e3779b97f4a7c15ULL) & mask;
		while (seen[probe]) {
			if (seen[probe] == key) return false;
			probe = (probe + 1) & mask;
		}
		seen[probe] = key;
	}
	for (int i = 0; i < n;) {
		int end = i + 1;
		if (group_deadlines)
			while (end < n && seconds[end] == seconds[i]) ++end;
		schedule(now + seconds[i], first + i, 1, true, leases);
		if (end > i + 1) {
			add_span(first + i, first + end - 1);
			extra += end - i - 1;
		}
		i = end;
	}
	return true;
}
} // namespace godot
