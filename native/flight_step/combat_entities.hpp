#pragma once
#include <cstdint>
#include <cstddef>
#include <vector>

namespace td {
using Handle = int64_t;
using Row = uint32_t;

// Entity numbers are private. Public handles include a process-wide positive
// generation stamp so retained projectiles also fail closed across level changes.
class EntityStore {
	std::vector<Handle> handles;
	std::vector<Row> active, order, free_slots;
public:
	uint64_t spawned = 0, retired = 0, reused = 0, growths = 0;
	EntityStore() = default;
	EntityStore(const EntityStore &) = delete;
	EntityStore &operator=(const EntityStore &) = delete;
	void reserve(size_t count);
	Handle create();
	bool destroy(Handle h);
	bool valid(Handle h) const {
		return h > 0 && Row(h) < handles.size() && handles[Row(h)] == h;
	}
	Handle at(Row row) const { return row < handles.size() ? handles[row] : 0; }
	size_t slot_count() const { return handles.size(); }
	const std::vector<Row> &rows() const { return active; }
};
} // namespace td
