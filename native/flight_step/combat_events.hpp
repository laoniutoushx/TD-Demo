#pragma once
namespace godot {
struct EventBuffer {
	std::vector<td::Handle> deaths;
	uint64_t event_growths = 0;
	uint64_t hits = 0, kills = 0, script_hits = 0, rejected = 0, sequence = 0, events = 0;
	void enqueue_death(td::Handle h) {
		if (deaths.size() == deaths.capacity()) ++event_growths;
		deaths.push_back(h);
	}
	PackedInt64Array drain_deaths() {
		PackedInt64Array out;
		if (!deaths.empty()) {
			out.resize(deaths.size());
			std::copy(deaths.begin(), deaths.end(), out.ptrw());
			deaths.clear();
		}
		return out;
	}
};
}
