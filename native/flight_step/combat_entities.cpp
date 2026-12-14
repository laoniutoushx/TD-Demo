#include "combat_entities.hpp"
#include <atomic>
#include <mutex>
#define ENTT_NOEXCEPTION
#include "third_party/entt/entt.hpp"

namespace td {
enum class Entity : uint64_t {};
struct EntityStore::Impl {
	entt::basic_registry<Entity> registry;
	std::vector<Entity> tokens;
};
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
EntityStore::EntityStore() : impl(new Impl) {}
EntityStore::~EntityStore() = default;

void EntityStore::reserve(size_t n) {
	if (n <= handles.capacity()) return;
	handles.reserve(n);
	active.reserve(n);
	order.reserve(n);
	impl->tokens.reserve(n);
	auto &reg = impl->registry;
	reg.storage<Entity>().reserve(n);
	// Exercise the sparse pages before combat. Never destroy a live entity
	// while growing the reserve, even if its slot is in the middle.
	if (!handles.empty()) return;
	for (size_t i = 0; i < n; ++i) impl->tokens.push_back(reg.create());
	for (size_t i = n; i-- > 0;) reg.destroy(impl->tokens[i]);
	impl->tokens.clear();
}

Handle EntityStore::create() {
	// Never recycle an exhausted slot: an old callback may still hold it.
	auto token = impl->registry.create();
	Row slot = Row(entt::to_entity(token));
	uint64_t birth = allocate_stamp(slot);
	while (!birth) {
		token = impl->registry.create();
		slot = Row(entt::to_entity(token));
		birth = allocate_stamp(slot);
	}
	if (slot >= handles.size()) {
		if (slot >= handles.capacity()) ++growths;
		handles.resize(slot + 1);
		order.resize(slot + 1);
		impl->tokens.resize(slot + 1);
	} else ++reused;
	impl->tokens[slot] = token;
	order[slot] = Row(active.size());
	active.push_back(slot);
	++spawned;
	return handles[slot] = Handle((birth << 32) | slot);
}

bool EntityStore::destroy(Handle h) {
	if (!valid(h)) return false;
	const Row slot = Row(h), last = active.back();
	// Same swap-removal order as EnemySimulationManager, independent of
	// registry view order. Query registration order is tracked separately.
	active[order[slot]] = last;
	order[last] = order[slot];
	active.pop_back();
	handles[slot] = 0;
	impl->registry.destroy(impl->tokens[slot]);
	++retired;
	return true;
}
} // namespace td
