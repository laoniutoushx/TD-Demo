#pragma once
#include <algorithm>
#include <cstdint>
#include <utility>
#include <vector>

namespace godot {
// Main-thread index for short-lived bindings and heap positions. Keys may
// collide and wrap. Erase closes the probe chain without leaving tombstones.
// Returned pointers are valid only until the next mutation.
template<class T>
class TDSlotIndex {
	struct Entry {
		uint64_t id = 0;
		T data{};
		bool occupied = false;
	};
	std::vector<Entry> slots;
	size_t used = 0;
	int64_t growths = 0;
	static size_t home(uint64_t id, size_t mask) {
		return ((id ^ (id >> 32)) * 0x9e3779b97f4a7c15ULL) & mask;
	}
	size_t probe(uint64_t id) const {
		const size_t mask = slots.size() - 1;
		size_t i = home(id, mask);
		while (slots[i].occupied && slots[i].id != id) i = (i + 1) & mask;
		return i;
	}
public:
	void reserve(size_t count) {
		if (count <= slots.size() / 2) return;
		size_t n = 64;
		while (n / 2 < count) n *= 2;
		std::vector<Entry> old(n);
		old.swap(slots);
		for (auto &b : old) if (b.occupied) slots[probe(b.id)] = std::move(b);
	}
	int64_t capacity_growths() const { return growths; }
	const T *lookup(uint64_t id) const {
		if (!used) return nullptr;
		const auto &entry = slots[probe(id)];
		return entry.occupied ? &entry.data : nullptr;
	}
	void put(uint64_t id, T value) {
		if (used * 2 >= slots.size() && !lookup(id)) {
			++growths;
			reserve(used + 1);
		}
		auto &entry = slots[probe(id)];
		if (!entry.occupied) ++used;
		entry = {id, std::move(value), true};
	}
	void erase(uint64_t id) {
		if (!used) return;
		size_t hole = probe(id);
		if (!slots[hole].occupied) return;
		const size_t mask = slots.size() - 1;
		for (size_t i = (hole + 1) & mask; slots[i].occupied; i = (i + 1) & mask) {
			const size_t origin = home(slots[i].id, mask);
			if (((hole - origin) & mask) < ((i - origin) & mask)) {
				slots[hole] = std::move(slots[i]);
				hole = i;
			}
		}
		slots[hole] = {};
		--used;
	}
	void clear() {
		if (used) std::fill(slots.begin(), slots.end(), Entry{});
		used = 0;
	}
};
} // namespace godot
