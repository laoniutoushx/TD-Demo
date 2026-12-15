#pragma once

// Commit only the contiguous prefix whose pose generation is still live.
inline int TDCrowdBuffer::resume_stuns(const PackedInt64Array &ids, const PackedInt32Array &slots,
		const PackedInt32Array &poses, const PackedVector2Array &rates) {
	const auto count = ids.size();
	if (slots.size() != count || poses.size() != count || rates.size() != count) return 0;
	int n = 0;
	for (; n < count; ++n) {
		const int slot = slots[n];
		if (slot < 0 || size_t(slot) >= rows.size()) break;
		auto &row = rows[slot];
		if (row.id != uint64_t(ids[n]) || !row.poses.is_valid() || row.index != poses[n] ||
				!row.poses->hold_range(row.index, row.generation, false)) break;
		set_clip(slot, 0, rates[n].x, rates[n].y);
	}
	return n;
}
