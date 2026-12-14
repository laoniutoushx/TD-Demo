#pragma once
#include <godot_cpp/variant/vector2i.hpp>

namespace godot {
// One roster per sustained emitter. Positive keys are complete Node IDs,
// negative keys are the negated birth-stamped TDCombatWorld handles. The hash
// locates a dense row, never controls callback order. Epoch stamps distinguish
// staying members from departures without rebuilding a dictionary per scan.
class TDAuraRoster : public RefCounted {
	GDCLASS(TDAuraRoster, RefCounted)
	struct Member { int64_t id; uint64_t seen; bool silent = false; };
	std::vector<Member> rows;
	std::vector<int> index;
	uint64_t epoch = 0;
	int64_t marked = 0;
	Vector2i silent_counts;

	size_t probe(int64_t id) const {
		const size_t mask = index.size() - 1;
		const uint64_t value = uint64_t(id);
		size_t slot = ((value ^ (value >> 32)) * 0x9e3779b97f4a7c15ULL) & mask;
		while (index[slot] >= 0 && rows[index[slot]].id != id) slot = (slot + 1) & mask;
		return slot;
	}
	void reindex(size_t capacity) {
		index.assign(capacity, -1);
		for (size_t i = 0; i < rows.size(); ++i) index[probe(rows[i].id)] = int(i);
	}
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("begin_scan"), &TDAuraRoster::begin_scan);
		ClassDB::bind_method(D_METHOD("begin_mixed_scan"), &TDAuraRoster::begin_mixed_scan);
		ClassDB::bind_method(D_METHOD("mixed_scan_valid", "epoch"), &TDAuraRoster::mixed_scan_valid);
		ClassDB::bind_method(D_METHOD("finish_mixed_scan", "epoch"), &TDAuraRoster::finish_mixed_scan);
		ClassDB::bind_method(D_METHOD("mixed_silent_counts", "epoch"), &TDAuraRoster::mixed_silent_counts);
		ClassDB::bind_method(D_METHOD("touch", "id"), &TDAuraRoster::touch);
		ClassDB::bind_method(D_METHOD("finish_scan"), &TDAuraRoster::finish_scan);
		ClassDB::bind_method(D_METHOD("clear"), &TDAuraRoster::clear);
	}
public:
	int64_t begin_scan() {
		++epoch;
		marked = 0;
		silent_counts = {};
		return int64_t(rows.size());
	}
	int64_t begin_mixed_scan() {
		begin_scan();
		return int64_t(epoch);
	}
	bool mixed_scan_valid(int64_t token) const {
		return token != 0 && uint64_t(token) == epoch;
	}
	Array finish_mixed_scan(int64_t token) {
		return mixed_scan_valid(token) ? finish_scan() : Array();
	}
	Vector2i mixed_silent_counts(int64_t token) const {
		return mixed_scan_valid(token) ? silent_counts : Vector2i();
	}
	// Called only immediately after a successful touch. A losing cap
	// never acquires a lease, even when the winning source later exits.
	void mark_silent_cap() {
		rows.back().silent = true;
		++silent_counts.x;
	}
	bool complete() const { return marked == int64_t(rows.size()); }
	bool visit(int64_t id) {
		if (rows.empty()) return false;
		const int row = index[probe(id)];
		if (row < 0) return false;
		if (rows[row].seen != epoch) {
			rows[row].seen = epoch;
			++marked;
		}
		return true;
	}
	bool touch(int64_t id) {
		if (visit(id)) return false;
		if (rows.size() * 2 >= index.size()) {
			const auto capacity = std::max<size_t>(32, index.size() * 2);
			rows.reserve(capacity / 2);
			reindex(capacity);
		}
		index[probe(id)] = int(rows.size());
		rows.push_back({id, epoch});
		++marked;
		return true;
	}
	Array finish_scan() {
		Array leaving;
		if (complete()) return leaving;
		size_t write = 0;
		for (size_t i = 0; i < rows.size(); ++i) {
			if (rows[i].seen == epoch) rows[write++] = rows[i];
			else if (rows[i].silent) ++silent_counts.y;
			else leaving.append(rows[i].id);
		}
		rows.resize(write);
		reindex(index.size());
		return leaving;
	}
	void clear() {
		++epoch;
		rows.clear();
		std::fill(index.begin(), index.end(), -1);
		marked = 0;
	}
};
} // namespace godot
