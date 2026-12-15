#pragma once

namespace godot {
class TDImpactRefreshRequest : public RefCounted {
	GDCLASS(TDImpactRefreshRequest, RefCounted)
	friend class TDCombatWorld;
	struct Target { int64_t handle, proxy, lease, token; };
	std::vector<Target> rows;
	int64_t session = 0, source = 0;
	unsigned spec = 0;
	double duration = 0, now = 0;
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("begin", "session", "source", "spec", "duration", "now"), &TDImpactRefreshRequest::begin);
		ClassDB::bind_method(D_METHOD("append_target", "handle", "proxy", "lease", "token"), &TDImpactRefreshRequest::append_target);
	}
public:
	void begin(int64_t id, int64_t src, unsigned definition, double delay, double clock) {
		rows.clear();
		session = id;
		source = src;
		spec = definition;
		duration = delay;
		now = clock;
	}
	void append_target(int64_t h, int64_t proxy, int64_t lid, int64_t token) {
		rows.push_back({h, proxy, lid, token});
	}
};

class TDImpactRefreshResult : public RefCounted {
	GDCLASS(TDImpactRefreshResult, RefCounted)
	friend class TDCombatWorld;
	struct Deadline { double time; int64_t generation; };
	std::vector<Deadline> deadlines;
	StringName reason;
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("committed"), &TDImpactRefreshResult::committed);
		ClassDB::bind_method(D_METHOD("blocked_at"), &TDImpactRefreshResult::blocked_at);
		ClassDB::bind_method(D_METHOD("blocked_reason"), &TDImpactRefreshResult::blocked_reason);
		ClassDB::bind_method(D_METHOD("deadline", "index"), &TDImpactRefreshResult::deadline);
		ClassDB::bind_method(D_METHOD("generation", "index"), &TDImpactRefreshResult::generation);
	}
public:
	int committed() const { return int(deadlines.size()); }
	int blocked_at() const { return reason == StringName() ? -1 : committed(); }
	StringName blocked_reason() const { return reason; }
	double deadline(int i) const { return unsigned(i) < deadlines.size() ? deadlines[i].time : 0.; }
	int64_t generation(int i) const { return unsigned(i) < deadlines.size() ? deadlines[i].generation : 0; }
};
}
