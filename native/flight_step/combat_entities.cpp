#include "combat_entities.hpp"
#include <atomic>
#include <mutex>

namespace td {
// Preserve historical handles on the fast path. Reserve the upper half
// of positive stamps for per-slot generations in long-running processes.
// Gameplay order is CombatTable::birth, independent of handle values.
static uint64_t allocate_stamp(Row slot) {
	static std::atomic<uint64_t> serial{1};
	constexpr uint64_t split = uint64_t{1} << 30;
	const auto next = serial.fetch_add(1, std::memory_order_relaxed);
	if (next < split) return next;
	static std::mutex guard;
	static std::vector<uint32_t> generations;
	std::lock_guard<std::mutex> lock(guard);
	if (slot >= generations.size()) generations.resize(size_t(slot) + 1, split);
	auto &stamp = generations[slot];
	return stamp > INT32_MAX ? 0 : stamp++;
}
void EntityStore::reserve(size_t n) {
	handles.reserve(n);
	active.reserve(n);
	order.reserve(n);
	free_slots.reserve(n);
}

Handle EntityStore::create() {
	Row slot;
	uint64_t birth;
	do {
		if (free_slots.empty()) {
			if (handles.size() >= UINT32_MAX) return 0;
			slot = Row(handles.size());
			if (handles.size() == handles.capacity()) ++growths;
			handles.push_back(0);
			order.push_back(0);
		} else {
			slot = free_slots.back();
			free_slots.pop_back();
			++reused;
		}
		// An exhausted slot is never pushed onto the free list again.
		birth = allocate_stamp(slot);
	} while (!birth);
	order[slot] = Row(active.size());
	active.push_back(slot);
	++spawned;
	return handles[slot] = Handle((birth << 32) | slot);
}

bool EntityStore::destroy(Handle h) {
	if (!valid(h)) return false;
	const Row slot = Row(h), last = active.back();
	// Same swap-removal order as EnemySimulationManager, independent of
	// slot reuse order. Query registration order is tracked separately.
	active[order[slot]] = last;
	order[last] = order[slot];
	active.pop_back();
	handles[slot] = 0;
	free_slots.push_back(slot);
	++retired;
	return true;
}
} // namespace td
