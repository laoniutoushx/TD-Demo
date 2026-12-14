#pragma once
#include "slot_index.hpp"

namespace godot {
// Indexed expiry events share the heap with generation-checked periodic ticks.
// Lease dictionaries belong to the caller and are never retained across calls.
class TDBuffTimeline : public RefCounted {
	GDCLASS(TDBuffTimeline, RefCounted)
	struct Event {
		double time;
		int64_t id, generation;
		bool expiry;
	};
	std::vector<Event> heap;
	struct Binding { Object *actor, *unit; int64_t id; };
	// Scratch capacity belongs to one service. No actor reference survives
	// a call, even after an early return from validation.
	std::vector<Binding> bindings;
	std::vector<uint64_t> seen;
	bool validating = false;
	struct ResetValidation {
		TDBuffTimeline &service;
		~ResetValidation() { service.bindings.clear(); service.validating = false; }
	};
	// Consecutive first-generation control leases with identical deadlines
	// share a heap node. Materialize before changing any member individually.
	using Span = std::pair<int64_t, int64_t>;
	std::vector<Span> spans;
	void add_span(int64_t first, int64_t last) {
		if (spans.size() == spans.capacity()) ++growths;
		// New lease IDs increase monotonically, including after a clear.
		spans.emplace_back(first, last);
	}
	int64_t extra = 0;
	void expand(int64_t id, const Dictionary &leases) {
		auto it = std::upper_bound(spans.begin(), spans.end(), id,
				[](int64_t key, const Span &s) { return key < s.first; });
		if (it == spans.begin()) return;
		--it;
		const auto first = it->first, last = it->second;
		if (id > last) return;
		const double time = heap[*positions.lookup(first)].time;
		spans.erase(it);
		extra -= last - first;
		for (auto row = first + 1; row <= last; ++row) schedule(time, row, 1, true, leases);
	}
	TDSlotIndex<size_t> positions;
	int64_t growths = 0;
	const StringName expire_first{"expire_before_periodic_tick"};

	bool less(size_t a, size_t b, const Dictionary &leases) const {
		const Event &x = heap[a], &y = heap[b];
		if (std::abs(x.time - y.time) > 1e-7) return x.time < y.time;
		if (x.id == y.id && x.expiry != y.expiry) {
			if (leases.has(x.id)) {
				const Dictionary entry = leases[x.id];
				const Variant asset = entry.get("definition", Variant());
				Object *def = asset.get_validated_object();
				if (def && bool(def->get(expire_first))) return x.expiry;
			}
			return !x.expiry;
		}
		return x.time != y.time ? x.time < y.time : x.id < y.id;
	}
	void index(size_t i) {
		if (heap[i].expiry) positions.put(heap[i].id, i);
	}
	void exchange(size_t a, size_t b) {
		std::swap(heap[a], heap[b]);
		index(a);
		index(b);
	}
	void up(size_t i, const Dictionary &leases) {
		while (i && less(i, (i - 1) / 2, leases)) {
			exchange(i, (i - 1) / 2);
			i = (i - 1) / 2;
		}
	}
	void down(size_t i, const Dictionary &leases) {
		while (2 * i + 1 < heap.size()) {
			size_t child = 2 * i + 1;
			if (child + 1 < heap.size() && less(child + 1, child, leases)) ++child;
			if (!less(child, i, leases)) break;
			exchange(child, i);
			i = child;
		}
	}
	void remove(size_t i, const Dictionary &leases) {
		if (heap[i].expiry) positions.erase(heap[i].id);
		heap[i] = heap.back();
		heap.pop_back();
		if (i == heap.size()) return;
		index(i);
		if (i && less(i, (i - 1) / 2, leases)) up(i, leases);
		else down(i, leases);
	}
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("reserve_events", "count"), &TDBuffTimeline::reserve_events);
		ClassDB::bind_method(D_METHOD("event_growths"), &TDBuffTimeline::event_growths);
		ClassDB::bind_method(D_METHOD("reserve_stuns", "count"), &TDBuffTimeline::reserve_stuns);
		ClassDB::bind_method(D_METHOD("insert_stuns_shared", "service", "store", "targets", "durations", "params"), &TDBuffTimeline::insert_stuns);
		ClassDB::bind_method(D_METHOD("schedule", "time", "id", "generation", "expiry", "leases"), &TDBuffTimeline::schedule);
		ClassDB::bind_method(D_METHOD("cancel", "id", "leases"), &TDBuffTimeline::cancel);
		ClassDB::bind_method(D_METHOD("drain", "deadline", "leases", "timed", "expired"), &TDBuffTimeline::drain);
		ClassDB::bind_method(D_METHOD("clear"), &TDBuffTimeline::clear);
		ClassDB::bind_method(D_METHOD("size"), &TDBuffTimeline::size);
		ClassDB::bind_method(D_METHOD("next_time"), &TDBuffTimeline::next_time);
	}
public:
	void reserve_events(int64_t count) {
		if (count <= 0 || count > 1000000) return;
		heap.reserve(count);
		positions.reserve(count);
		spans.reserve(count / 2);
	}
	int64_t event_growths() const { return growths + positions.capacity_growths(); }
	void reserve_stuns(int64_t count) {
		if (validating || count <= 0 || count > 1000000) return;
		bindings.reserve(count);
		size_t size = 32;
		while (size < size_t(count) * 2) size *= 2;
		if (seen.size() < size) seen.resize(size);
	}
	bool insert_stuns(Object *svc, Object *store, const Array &targets, const PackedFloat64Array &seconds, const Array &params);
	int64_t size() const { return int64_t(heap.size()) + extra; }
	double next_time() const { return heap.empty() ? INFINITY : heap[0].time; }
	void clear() { positions.clear(); heap.clear(); spans.clear(); extra = 0; }
	bool schedule(double time, int64_t id, int64_t generation, bool expiry, const Dictionary &leases) {
		if (!spans.empty()) expand(id, leases);
		if (expiry) {
			const auto *found = positions.lookup(id);
			if (found) {
				const size_t i = *found;
				const double old = heap[i].time;
				if (std::abs(old - time) <= 1e-7) return false;
				heap[i] = {time, id, generation, true};
				if (time < old) up(i, leases);
				else down(i, leases);
				return true;
			}
		}
		if (heap.size() == heap.capacity()) ++growths;
		heap.push_back({time, id, generation, expiry});
		index(heap.size() - 1);
		up(heap.size() - 1, leases);
		return true;
	}
	void cancel(int64_t id, const Dictionary &leases) {
		if (!spans.empty()) expand(id, leases);
		const auto *found = positions.lookup(id);
		if (found) remove(*found, leases);
	}
	Array drain(double deadline, const Dictionary &leases, const Dictionary &timed, Array expired) {
		Array tick;
		// Stop at each periodic event. Its script may cancel, reschedule or even
		// clear the remaining events before the next call.
		while (!heap.empty() && heap[0].time <= deadline) {
			const Event ev = heap[0];
			remove(0, leases);
			if (ev.expiry && !spans.empty()) {
				auto run = std::lower_bound(spans.begin(), spans.end(), ev.id,
						[](const Span &s, int64_t key) { return s.first < key; });
				if (run != spans.end() && run->first == ev.id) {
					for (auto id = ev.id; id <= run->second; ++id) {
						if (timed.has(id) || (leases.has(id) && int64_t(Dictionary(leases[id]).get("expire_gen", -1)) == 1))
							expired.append(id);
					}
					extra -= run->second - ev.id;
					spans.erase(run);
					continue;
				}
			}
			if (timed.has(ev.id)) {
				expired.append(ev.id);
				continue;
			}
			if (!leases.has(ev.id)) continue;
			const Dictionary entry = leases[ev.id];
			if (ev.expiry) {
				if (int64_t(entry.get("expire_gen", -1)) == ev.generation) expired.append(ev.id);
				continue;
			}
			tick.append(ev.time);
			tick.append(ev.id);
			tick.append(ev.generation);
			break;
		}
		return tick;
	}
};
} // namespace godot
