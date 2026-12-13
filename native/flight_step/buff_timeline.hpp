#pragma once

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
	std::unordered_map<int64_t, size_t> positions;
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
		if (heap[i].expiry) positions[heap[i].id] = i;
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
		ClassDB::bind_method(D_METHOD("insert_stuns", "service", "store", "targets", "durations", "params"), &TDBuffTimeline::insert_stuns);
		ClassDB::bind_method(D_METHOD("schedule", "time", "id", "generation", "expiry", "leases"), &TDBuffTimeline::schedule);
		ClassDB::bind_method(D_METHOD("cancel", "id", "leases"), &TDBuffTimeline::cancel);
		ClassDB::bind_method(D_METHOD("drain", "deadline", "leases", "timed", "expired"), &TDBuffTimeline::drain);
		ClassDB::bind_method(D_METHOD("clear"), &TDBuffTimeline::clear);
		ClassDB::bind_method(D_METHOD("size"), &TDBuffTimeline::size);
		ClassDB::bind_method(D_METHOD("next_time"), &TDBuffTimeline::next_time);
	}
public:
	bool insert_stuns(Object *svc, Object *store, const Array &targets, const PackedFloat64Array &seconds, const Array &params);
	int64_t size() const { return int64_t(heap.size()); }
	double next_time() const { return heap.empty() ? INFINITY : heap[0].time; }
	void clear() { positions.clear(); heap.clear(); }
	bool schedule(double time, int64_t id, int64_t generation, bool expiry, const Dictionary &leases) {
		if (expiry) {
			auto found = positions.find(id);
			if (found != positions.end()) {
				const size_t i = found->second;
				const double old = heap[i].time;
				if (std::abs(old - time) <= 1e-7) return false;
				heap[i] = {time, id, generation, true};
				if (time < old) up(i, leases);
				else down(i, leases);
				return true;
			}
		}
		heap.push_back({time, id, generation, expiry});
		index(heap.size() - 1);
		up(heap.size() - 1, leases);
		return true;
	}
	void cancel(int64_t id, const Dictionary &leases) {
		auto found = positions.find(id);
		if (found != positions.end()) remove(found->second, leases);
	}
	Array drain(double deadline, const Dictionary &leases, const Dictionary &timed, Array expired) {
		Array tick;
		// Stop at each periodic event. Its script may cancel, reschedule or even
		// clear the remaining events before the next call.
		while (!heap.empty() && heap[0].time <= deadline) {
			const Event ev = heap[0];
			remove(0, leases);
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
