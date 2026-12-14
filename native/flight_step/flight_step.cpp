#include <algorithm>
#include <unordered_map>
#include <godot_cpp/classes/ref.hpp>
#include <cmath>
#include <vector>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/utility_functions.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>

#include "aura_roster.hpp"
#include "buff_timeline.hpp"
#include "cohort_insert.hpp"
#include "combat_world.hpp"
#include <godot_cpp/classes/gpu_particles3d.hpp>

using namespace godot;

// Stable slots are shared by movement and VAT. Reject retired bindings on reuse.
class TDEnemyPoses : public RefCounted {
	GDCLASS(TDEnemyPoses, RefCounted)
	std::vector<Transform3D> transforms;
	std::vector<int64_t> generations;
	std::vector<int64_t> revisions;
	std::vector<Vector3> velocities, directions;
	std::vector<double> progress, finish_distance;
	std::vector<Vector3> motion_state;
	enum Control { WALK, HELD, RESUME };
	std::vector<Control> control;
	std::vector<uint8_t> effects;
	std::vector<Vector2> resumed_speed;
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("position_at","slot"), &TDEnemyPoses::position_at);
		ClassDB::bind_method(D_METHOD("velocity_at","slot"), &TDEnemyPoses::velocity_at);
		ClassDB::bind_method(D_METHOD("write_pose","slot","generation","pose","progress","dt"), &TDEnemyPoses::write_pose);
		ClassDB::bind_method(D_METHOD("distance_at","slot"), &TDEnemyPoses::distance_at);
		ClassDB::bind_method(D_METHOD("mark_effects","slot","generation","active"), &TDEnemyPoses::mark_effects);
		ClassDB::bind_method(D_METHOD("hold_range","slot","generation","held"), &TDEnemyPoses::hold_range);
		ClassDB::bind_method(D_METHOD("resumed_speed_at","slot"), &TDEnemyPoses::resumed_speed_at);
		ClassDB::bind_method(D_METHOD("finish_range","slot"), &TDEnemyPoses::finish_range);
		ClassDB::bind_method(D_METHOD("direction","slot"), &TDEnemyPoses::direction);
		ClassDB::bind_method(D_METHOD("pose","slot"), &TDEnemyPoses::pose);
		ClassDB::bind_method(D_METHOD("publish","slot","generation","pose"), &TDEnemyPoses::publish);
	}
public:
	void publish(int index, int64_t generation, Transform3D pose) {
		if (index < 0 || index > 1000000) return;
		if (size_t(index) >= transforms.size()) {
			transforms.resize(index + 1);
			generations.resize(index + 1);
			revisions.resize(index + 1);
			velocities.resize(index + 1);
			directions.resize(index + 1);
			progress.resize(index + 1);
			finish_distance.resize(index + 1, -1.0);
			motion_state.resize(index + 1);
			control.resize(index + 1);
			effects.resize(index + 1);
			resumed_speed.resize(index + 1);
		}
		finish_distance[index] = -1.0;
		++revisions[index];
		control[index] = WALK;
		effects[index] = 0;
		resumed_speed[index] = Vector2(-1, -1);
		transforms[index] = pose;
		generations[index] = generation;
	}
	Transform3D pose(int index) const {
		return index >= 0 && size_t(index) < transforms.size() ? transforms[index] : Transform3D();
	}
	int64_t revision(int index) const {
		return index >= 0 && size_t(index) < revisions.size() ? revisions[index] : -1;
	}
	Vector3 position_at(int index) const {
		return revision(index) >= 0 ? transforms[index].origin : Vector3();
	}
	Vector3 velocity_at(int index) const {
		return revision(index) >= 0 ? velocities[index] : Vector3();
	}
	void write_pose(int index, int64_t generation, Transform3D next, double distance, double dt) {
		if (index < 0 || index > 1000000) return;
		const auto previous = pose(index);
		publish(index, generation, next);
		progress[index] = distance;
		velocities[index] = dt > 0 ? (next.origin - previous.origin) / dt : Vector3();
	}
	double distance_at(int index) const {
		return revision(index) >= 0 ? progress[index] : 0.;
	}
	bool mark_effects(int index, int64_t generation, bool active) {
		if (revision(index) < 0 || generation <= 0 || generations[index] != generation) return false;
		effects[index] = active;
		return true;
	}
	bool needs_effects(int index) const { return effects[index] != 0; }
	bool hold_range(int index, int64_t generation, bool held) {
		if (revision(index) < 0 || generation <= 0 || generations[index] != generation) return false;
		if (!held && control[index] != HELD) return false;
		control[index] = held ? HELD : RESUME;
		motion_state[index].y = 0;
		resumed_speed[index] = Vector2(-1, -1);
		return true;
	}
	bool held(int i) const { return control[i] == HELD; }
	bool resuming(int i) const { return control[i] == RESUME; }
	void resumed(int i, double actual, double desired) {
		control[i] = WALK;
		resumed_speed[i] = Vector2(actual, desired);
	}
	Vector2 resumed_speed_at(int i) const {
		return revision(i) >= 0 ? resumed_speed[i] : Vector2(-1, -1);
	}
	Vector3 finish_range(int index) {
		if (revision(index) < 0) return Vector3();
		control[index] = WALK;
		finish_distance[index] = -1.0;
		++revisions[index];
		return motion_state[index];
	}
	void bind_finish(int index, double distance) { finish_distance[index] = distance; }
	double remaining(int index) const {
		return finish_distance[index] < 0.0 ? -1.0 : std::max(0.0, finish_distance[index] - progress[index]);
	}
	void save_state(int index, double distance, Vector3 state, Vector3 direction) {
		progress[index] = distance;
		motion_state[index] = state;
		directions[index] = direction;
	}
	Vector3 direction(int index) const {
		return index >= 0 && size_t(index) < directions.size() ? directions[index] : Vector3();
	}
	void move(int index, const Transform3D &next, double distance, double dt, Vector3 dir) {
		directions[index] = dir;
		velocities[index] = (next.origin - transforms[index].origin) / dt;
		progress[index] = distance;
		transforms[index] = next;
		++revisions[index];
	}
	bool read(int index, int64_t generation, Transform3D &pose) const {
		if (index < 0 || size_t(index) >= transforms.size() || generation <= 0 || generations[index] != generation) return false;
		pose = transforms[index];
		return true;
	}
};

// Bucket order and membership belong to SpatialUnitIndex. Bind only
// authoritative rows. Resolve a Node for an unbound row or a final hit.
class TDSpatialQuery : public RefCounted {
	GDCLASS(TDSpatialQuery, RefCounted)
	struct Binding {
		Ref<TDEnemyPoses> poses;
		int slot;
		int64_t generation;
	};
	TDSlotIndex<Binding> bindings;
	std::vector<double> scores;
	std::vector<int64_t> prefix;
	struct OrderKey { int64_t order; int index; };
	std::vector<OrderKey> ordered;
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("reserve_bindings","count"), &TDSpatialQuery::reserve_bindings);
		ClassDB::bind_method(D_METHOD("binding_growths"), &TDSpatialQuery::binding_growths);
		ClassDB::bind_method(D_METHOD("has_binding","id"), &TDSpatialQuery::has_binding);
		ClassDB::bind_method(D_METHOD("bind_row","id","poses","slot","generation"), &TDSpatialQuery::bind_row);
		ClassDB::bind_method(D_METHOD("unbind_row","id"), &TDSpatialQuery::unbind_row);
		ClassDB::bind_method(D_METHOD("collect_aura", "buckets", "center", "r2", "low", "high", "present", "current", "hits", "roster"), &TDSpatialQuery::collect_aura, DEFVAL(Variant()));
		ClassDB::bind_method(D_METHOD("overlap_prefix", "hits", "cursor", "low", "high", "present", "current", "roster"), &TDSpatialQuery::overlap_prefix, DEFVAL(Variant()));
		ClassDB::bind_method(D_METHOD("advance_aura","world","owner","spec","radius","low","high","actors","enter","flush","leave"), &TDSpatialQuery::advance_aura);
		ClassDB::bind_method(D_METHOD("next_mixed_entry", "world", "roster", "epoch", "members", "cursor", "low", "high", "quiet_spec"), &TDSpatialQuery::next_mixed_entry, DEFVAL(0));
		ClassDB::bind_method(D_METHOD("capped_prefix", "hits", "cursor", "low", "high", "present", "current", "state"), &TDSpatialQuery::capped_prefix);
		ClassDB::bind_method(D_METHOD("departures", "present", "current"), &TDSpatialQuery::departures);
		ClassDB::bind_method(D_METHOD("burst_targets","hits","center","radius","excluded_team","script"), &TDSpatialQuery::burst_targets);
		ClassDB::bind_method(D_METHOD("first_candidates","hits","script"), &TDSpatialQuery::first_candidates);
		ClassDB::bind_method(D_METHOD("order_hits","hits","unit_order"), &TDSpatialQuery::order_hits);
		ClassDB::bind_method(D_METHOD("collect","bucket","center","r2","planar","hits"), &TDSpatialQuery::collect);
	}
public:
	void reserve_bindings(int64_t count) {
		if (count <= 0 || count > 1000000) return;
		bindings.reserve(count);
		ordered.reserve(count);
		scores.reserve(count);
		prefix.reserve(count);
	}
	int64_t binding_growths() const { return bindings.capacity_growths(); }
	bool read_transform(int64_t id, Transform3D &out) const {
		const auto *binding = bindings.lookup(id);
		return binding && binding->poses->read(binding->slot, binding->generation, out);
	}
	bool read_position(int64_t id, Vector3 &out) const {
		const auto *binding = bindings.lookup(id);
		Transform3D pose;
		if (!binding || !binding->poses->read(binding->slot, binding->generation, pose)) return false;
		out = pose.origin;
		return true;
	}
	bool has_binding(int64_t id) const { return bindings.lookup(id) != nullptr; }
	void bind_row(int64_t id, Ref<TDEnemyPoses> poses, int slot, int64_t generation) {
		if (id && poses.is_valid()) bindings.put(id, {poses, slot, generation});
	}
	void unbind_row(int64_t id) { bindings.erase(id); }
	// Filter an already ordered query before the first damage callback. A custom
	// actor may override a getter, so defer the entire snapshot to script then.
	Variant burst_targets(const Array &hits, Vector3 center, double radius,
			const Variant &excluded_team, const Variant &script) const {
		const StringName alive("_is_logic_alive"), team("player_group");
		const bool exclude = excluded_team.get_type() != Variant::NIL;
		if (exclude && excluded_team.get_type() != Variant::INT) return Variant();
		Array out;
		for (int i = 0; i < hits.size(); ++i) {
			const Variant &unit = hits[i];
			auto *actor = Object::cast_to<Node3D>(unit.get_validated_object());
			if (!actor || actor->get_script() != script) return Variant();
			if (!actor->is_inside_tree() || !bool(actor->get(alive))
					|| (exclude && actor->get(team) == excluded_team)) continue;
			const auto found = bindings.lookup(actor->get_instance_id());
			Vector3 position;
			if (found) {
				const auto &b = *found;
				Transform3D pose;
				if (!b.poses->read(b.slot, b.generation, pose)) return Variant();
				position = pose.origin;
			} else {
				position = actor->get_global_position();
			}
			// Keep Vector3 distance rounding identical at the radius boundary.
			if (position.distance_to(center) <= radius) out.append(unit);
		}
		return out;
	}
	// Keep every actor without a native distance, and every equal leader.
	// Script checks eligibility and sim-order. If the leaders are all blocked,
	// the caller must search the original list.
	Variant first_candidates(const Array &hits, const Variant &script) {
		scores.assign(hits.size(), -1.0);
		double best = INFINITY;
		for (int i = 0; i < hits.size(); ++i) {
			const Variant &unit = hits[i];
			const ObjectID key = unit;
			const auto found = bindings.lookup(uint64_t(key));
			auto *actor = unit.get_validated_object();
			if (!actor || actor->get_script() != script) return Variant();
			if (!found) {
				continue;
			}
			const auto &b = *found;
			Transform3D pose;
			if (!b.poses->read(b.slot, b.generation, pose)) return Variant();
			const double score = b.poses->remaining(b.slot);
			if (score < 0.0) {
				continue;
			}
			scores[i] = score;
			best = std::min(score, best);
		}
		if (!std::isfinite(best)) return Variant();
		Array other;
		for (int i = 0; i < hits.size(); ++i) {
			if (scores[i] < 0.0 || scores[i] == best) other.append(hits[i]);
		}
		Array result;
		result.append(other);
		result.append(best);
		return result;
	}
	// Resolve each registration sequence once. No script calls or persistent Node refs.
	void order_hits(Array hits, const Dictionary &unit_order) {
		const int n = hits.size();
		if (n < 2) return;
		ordered.resize(n);
		for (int i = 0; i < n; ++i) {
			const ObjectID id = hits[i];
			ordered[i] = {int64_t(unit_order.get(int64_t(uint64_t(id)), 0)), i};
		}
		std::sort(ordered.begin(), ordered.end(), [](const OrderKey &a, const OrderKey &b) {
			return a.order == b.order ? a.index < b.index : a.order < b.order;
		});
		// Permute each cycle once, no duplicate Array and no retained actors.
		for (int i = 0; i < n; ++i) {
			if (ordered[i].index == i) continue;
			const Variant first = hits[i];
			int dst = i;
			while (ordered[dst].index != i) {
				const int src = ordered[dst].index;
				hits[dst] = hits[src];
				ordered[dst].index = dst;
				dst = src;
			}
			hits[dst] = first;
			ordered[dst].index = dst;
		}
	}
	// The spatial index owns unique cell membership. Before the first new
	// entrant no callbacks can move another actor, so both tests use one pose.
	// After that point capture only planar hits and let script re-read height.
	bool collect_aura(const Array &buckets, Vector3 center, double r2, double low, double high,
			const Dictionary &present, Dictionary current, Array hits, const Ref<TDAuraRoster> &roster) {
		prefix.clear();
		bool entered = false;
		for (int k = 0; k < buckets.size(); ++k) {
			const Array bucket = buckets[k];
			for (int j = bucket.size() - 1; j >= 0; --j) {
				const Variant &unit = bucket[j];
				const ObjectID key = unit;
				const int64_t id = int64_t(uint64_t(key));
				auto it = bindings.lookup(id);
				Vector3 pos;
				Node3D *node = nullptr;
				if (it) {
					const auto &b = *it;
					Transform3D pose;
					if (!b.poses->read(b.slot, b.generation, pose)) continue;
					pos = pose.origin;
				} else {
					node = Object::cast_to<Node3D>(unit.get_validated_object());
					if (!node || !node->is_inside_tree() || node->is_queued_for_deletion()) continue;
					pos = node->get_global_position();
				}
				const double dx = double(pos.x) - center.x, dz = double(pos.z) - center.z;
				if (!(dx * dx + dz * dz <= r2)) continue;
				if (!node) {
					node = Object::cast_to<Node3D>(unit.get_validated_object());
					if (!node || !node->is_inside_tree() || node->is_queued_for_deletion()) continue;
				}
				if (!entered) {
					if (roster.is_valid()) {
						if (pos.y < low || pos.y > high || roster->visit(id)) continue;
					} else if (present.has(id)) {
						if (pos.y < low || pos.y > high) continue;
						prefix.push_back(id);
						continue;
					}
					entered = true;
				}
				hits.append(unit);
			}
		}
		if (roster.is_valid()) return !entered && roster->complete();
		if (!entered && prefix.size() == size_t(present.size())) return true;
		// Only membership is read during the subsequent departure sweep.
		for (auto id : prefix) current[id] = true;
		return false;
	}

	// The sorted planar snapshot lives in the caller. Inspect height and
	// generation only up to the next enter, since its callbacks may remove
	// the emitter, kill another unit or change an upcoming unit's height.
	Vector3i advance_aura(const Ref<TDCombatWorld> &world, int64_t owner, unsigned spec,
			double radius, double low, double high, const Array &actors, const Callable &enter,
			const Callable &flush, const Callable &leave) const {
		const Vector3i aborted(-1,0,0);
		if (world.is_null() || !enter.is_valid() || !flush.is_valid() || !leave.is_valid()) return aborted;
		auto roster = world->owned_roster(owner, spec);
		Array members, admitted;
		const auto epoch = world->reconcile_mixed_aura(owner, spec, radius, roster, actors, members);
		if (!epoch) return aborted;
		auto valid = [&]() { return roster->mixed_scan_valid(epoch) && world->is_node_free(owner); };
		auto project = [&]() {
			if (admitted.is_empty()) return true;
			const bool ok = bool(flush.call(admitted));
			admitted.clear();
			return ok && valid();
		};
		const int entries = td::CombatZones::scan_mixed(members.size(),
			[&](int cursor, bool quiet) {
				return next_mixed_entry(world,roster,epoch,members,cursor,low,high,quiet ? spec : 0);
			}, [&](int i) {
				if (members[i].get_type() != Variant::INT) return false;
				const int64_t h = members[i];
				if (!world->unborrowed_row(h) || !world->enter_handle_aura(h,spec,owner)) return false;
				admitted.push_back(h);
				return true;
			}, project, [&](int i) {
				const int state = enter.call(members[i]);
				return valid() ? state : -1;
			});
		if (entries < 0) return aborted;
		Array leaving = roster->finish_mixed_scan(epoch);
		auto silent = roster->mixed_silent_counts(epoch);
		if (!leaving.is_empty() && !bool(leave.call(leaving))) return aborted;
		return Vector3i(entries + silent.x, leaving.size() + silent.y, silent.x);
	}
	int next_mixed_entry(const Ref<TDCombatWorld> &world, const Ref<TDAuraRoster> &roster,
			int64_t epoch, const Array &members, int cursor, double low, double high, unsigned quiet_spec) const {
		if (world.is_null() || roster.is_null() || !roster->mixed_scan_valid(epoch) || cursor < 0) return -1;
		const auto &t = world->data();
		for (int i = cursor; i < members.size(); ++i) {
			const Variant &member = members[i];
			int64_t id;
			double y;
			if (member.get_type() == Variant::INT) {
				const int64_t h = member;
				if (!world->is_node_free(h)) continue;
				id = -h;
				y = t.y[td::Row(h)];
			} else if (member.get_type() == Variant::OBJECT) {
				const ObjectID key = member;
				id = int64_t(uint64_t(key));
				auto *node = Object::cast_to<Node3D>(member.get_validated_object());
				if (!node || !node->is_inside_tree() || node->is_queued_for_deletion()) continue;
				Transform3D pose;
				const auto *binding = bindings.lookup(id);
				y = binding && binding->poses->read(binding->slot, binding->generation, pose)
						? pose.origin.y : node->get_global_position().y;
			} else continue;
			if (y >= low && y <= high && roster->touch(id)) {
				// Only a proven silent, unborrowed cap is unobservable.
				// Never inspect the next row across a script boundary.
				if (quiet_spec && id < 0 && world->silent_aura_cap(-id, quiet_spec))
					roster->mark_silent_cap();
				else return i;
			}
		}
		return members.size();
	}

	// Stop before each possible enter. Its callback may modify the height,
	// binding or lifetime of any subsequent actor in this query.
	int overlap_prefix(const Array &hits, int cursor, double low, double high,
			const Dictionary &present, Dictionary current, const Ref<TDAuraRoster> &roster) const {
		const int n = hits.size();
		for (int i = std::max(cursor, 0); i < n; ++i) {
			const Variant &unit = hits[i];
			const ObjectID key = unit;
			const int64_t id = int64_t(uint64_t(key));
			if (roster.is_null() && !present.has(id)) return i;
			const auto found = bindings.lookup(id);
			double height;
			if (found) {
				const auto &b = *found;
				Transform3D pose;
				if (!b.poses->read(b.slot, b.generation, pose)) return i;
				height = pose.origin.y;
			} else {
				auto *node = Object::cast_to<Node3D>(unit.get_validated_object());
				if (!node || !node->is_inside_tree()) return i;
				height = node->get_global_position().y;
			}
			if (height < low || height > high) continue;
			if (roster.is_valid()) {
				if (!roster->visit(id)) return i;
			} else current[id] = unit;
		}
		return n;
	}
	// Only process fully occupied single-stack groups with unobservable updates.
	// No callbacks here. Stop at the first uncertain member so script can perform
	// synchronous changes before the next query row is inspected.
	Vector2i capped_prefix(const Array &hits, int cursor, double low, double high,
			Dictionary present, Dictionary current, const Dictionary &state) const {
		if (cursor < 0 || cursor >= hits.size() || state.is_empty()) return Vector2i(cursor, 0);
		if (!state.has("members")) return Vector2i(cursor, 0);
		const Ref<TDAuraRoster> roster = state.get("roster", Variant());
		const bool initial = state.has("initial") && bool(state["initial"]);
		const Dictionary members = state["members"];
		const Dictionary active = state["active"], selected = state["selected"];
		const Dictionary handles = state["handles"];
		Dictionary traits = state["traits"], burns = state["burns"];
		const Variant script = state["script"], group_key = state["key"];
		const int64_t team = state["team"];
		const String suffix = String(":") + String(StringName(group_key));
		const StringName alive("_is_logic_alive"), owner("player_owner_idx"), immune("immune_tags");
		int applied = 0;
		for (; cursor < hits.size(); ++cursor) {
			const Variant &unit = hits[cursor];
			const ObjectID key = unit;
			const int64_t id = int64_t(uint64_t(key));
			const auto found = bindings.lookup(id);
			double height;
			if (found) {
				const auto &b = *found;
				Transform3D pose;
				if (!b.poses->read(b.slot, b.generation, pose)) break;
				height = pose.origin.y;
			} else {
				// Newly spawned and near-camera enemies use the scene transform
				// until the spatial index attaches their authoritative pose slot.
				auto *node = Object::cast_to<Node3D>(unit.get_validated_object());
				if (!node || !node->is_inside_tree() || node->get_script() != script) break;
				height = node->get_global_position().y;
			}
			if (height < low || height > high) continue;
			if (roster.is_valid() ? !roster->visit(id) : !present.has(id)) {
				if (selected.has(id) || active.has(id) || !members.has(id)) break;
				if (!handles.is_empty() && handles.has(String::num_int64(id) + suffix)) break;
				Object *actor = unit.get_validated_object();
				if (!actor || actor->get_script() != script || actor->is_queued_for_deletion()
						|| !bool(actor->get(alive)) || int64_t(actor->get(owner)) != team
						|| !Array(actor->get(immune)).is_empty()) break;
				if (roster.is_valid()) roster->touch(id);
				else present[id] = members[id];
				traits.erase(id);
				burns.erase(id);
				++applied;
			}
			if (!initial && roster.is_null()) current[id] = unit;
		}
		return Vector2i(cursor, applied);
	}

	Array departures(const Dictionary &present, const Dictionary &current) const {
		const Array keys = present.keys();
		Array out;
		for (int i = 0; i < keys.size(); ++i) {
			if (!current.has(keys[i])) out.append(keys[i]);
		}
		return out;
	}
	void collect(const Array &bucket, Vector3 center, double r2, bool planar, Array hits) const {
		for (int i = bucket.size() - 1; i >= 0; --i) {
			const Variant &unit = bucket[i];
			const ObjectID id = unit;
			const auto found = bindings.lookup(uint64_t(id));
			Vector3 pos;
			Node3D *node = nullptr;
			if (found) {
				const auto &b = *found;
				Transform3D pose;
				if (!b.poses->read(b.slot, b.generation, pose)) continue;
				pos = pose.origin;
			} else {
				node = Object::cast_to<Node3D>(unit.get_validated_object());
				if (!node || !node->is_inside_tree() || node->is_queued_for_deletion()) continue;
				pos = node->get_global_position();
			}
			const double dx = double(pos.x) - center.x, dz = double(pos.z) - center.z;
			const double dy = planar ? 0. : double(pos.y) - center.y;
			if (!(dx*dx + dz*dz + dy*dy <= r2)) continue;
			if (!node) {
				node = Object::cast_to<Node3D>(unit.get_validated_object());
				if (!node || !node->is_inside_tree() || node->is_queued_for_deletion()) continue;
			}
			hits.append(unit);
		}
	}
};

// Main thread only. Never retain Node pointers across frames.
#include "hud_geometry.hpp"
#include "spell_prefix.hpp"

class TDCrowdBuffer : public RefCounted {
	GDCLASS(TDCrowdBuffer, RefCounted)
	struct Row {
		uint64_t id = 0;
		double phase = 0;
		double rate = 0;
		bool flash = false;
		int stunned = 0;
		Ref<TDEnemyPoses> poses;
		int index = -1;
		int64_t generation = 0;
		td::Handle handle = 0;
	};
	struct Playback {
		Vector3 scale;
		double walk = 0, previous = 0, idle_start = 0, flash_end = 0;
		uint64_t hit_serial = 0;
	};
	// A model bank can mix actor-backed rows and generation-checked
	// combat handles. Frozen death rows keep just their final transform.
	Ref<TDCombatWorld> world;
	std::vector<Playback> playback;
	std::vector<Transform3D> frozen;
	double idle_duration = 0;
	bool hold_last = false;
	std::vector<Row> rows;
	PackedFloat32Array data;
	int visible = 0;
	static Transform3D pose(const td::CombatTable &t, td::Row i, const Vector3 &scale) {
		return Transform3D(Basis::from_euler(Vector3(0, t.yaw[i], 0)).scaled(scale), Vector3(t.x[i],t.y[i],t.z[i]));
	}
	bool read_visual(int index, Row &row, Transform3D &out, double clock, double &phase) {
		if (row.stunned == 3 && !frozen.empty()) {
			out = frozen[index];
			return true;
		}
		if (world.is_null() || !world->is_node_free(row.handle) || playback.empty()) return false;
		const auto &t = world->data();
		const td::Row i = td::Row(row.handle);
		auto &p = playback[index];
		out = pose(t, i, p.scale);
		if (p.hit_serial != t.hit_serial[i]) {
			p.hit_serial = t.hit_serial[i];
			p.flash_end = clock + .1;
		}
		row.flash = clock < p.flash_end;
		if ((t.block_mask(i) & 32u) && idle_duration > 0) {
			if (!row.stunned) p.idle_start = clock;
			row.stunned = hold_last ? 2 : 1;
			phase = (clock - p.idle_start) / idle_duration;
		} else {
			row.stunned = 0;
			const double speed = t.base_speed[i] > .001 ? std::max(.35, t.stat[td::SPEED][i]/t.base_speed[i]) : 1.;
			p.walk += std::max(0., clock - p.previous) * row.rate * speed;
			phase = p.walk;
		}
		p.previous = clock;
		return true;
	}
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("reserve_visuals", "idle_seconds", "hold", "death"), &TDCrowdBuffer::reserve_visuals);
		ClassDB::bind_method(D_METHOD("grow", "capacity", "cursor"), &TDCrowdBuffer::grow);
		ClassDB::bind_method(D_METHOD("register_handle", "slot", "world", "handle", "scale", "clock", "rate"), &TDCrowdBuffer::register_handle);
		ClassDB::bind_method(D_METHOD("retire_handle", "slot", "handle"), &TDCrowdBuffer::retire_handle);
		ClassDB::bind_method(D_METHOD("snapshot_death", "slot", "handle", "sink", "destination", "clock", "duration"), &TDCrowdBuffer::snapshot_death);
		ClassDB::bind_method(D_METHOD("strike_span", "targets", "start", "page", "context", "recipients"), &TDCrowdBuffer::strike_span);
		ClassDB::bind_method(D_METHOD("resume_stuns_shared", "due", "start", "store", "service", "crowd", "schema"), &TDCrowdBuffer::resume_stuns);
		ClassDB::bind_method(D_METHOD("distance_scores", "eye", "units"), &TDCrowdBuffer::distance_scores);
		ClassDB::bind_method(D_METHOD("pack_shadows"), &TDCrowdBuffer::pack_shadows);
		ClassDB::bind_method(D_METHOD("set_clip","slot","clip","phase","rate"), &TDCrowdBuffer::set_clip);
		ClassDB::bind_method(D_METHOD("hold_clip","slot","id","index","generation","clip","rate"), &TDCrowdBuffer::hold_clip);
		ClassDB::bind_method(D_METHOD("set_stunned","slot","stunned"), &TDCrowdBuffer::set_stunned);
		ClassDB::bind_method(D_METHOD("bind_pose","slot","poses","index","generation"), &TDCrowdBuffer::bind_pose);
		ClassDB::bind_method(D_METHOD("allocate","capacity"), &TDCrowdBuffer::allocate);
		ClassDB::bind_method(D_METHOD("update","slot","id","phase","rate","flash"), &TDCrowdBuffer::update);
		ClassDB::bind_method(D_METHOD("pack","clock"), &TDCrowdBuffer::pack);
		ClassDB::bind_method(D_METHOD("count"), &TDCrowdBuffer::count);
	}
public:
	Vector4i strike_span(const Array &targets, int start, Object *page, Dictionary ctx, Array recipients);
	int resume_stuns(const Array &due, int start, Object *store, Object *service, Object *crowd, const Array &schema);
	void allocate(int capacity) {
		if (capacity < 0 || capacity > 1000000) return;
		rows.assign(capacity, Row{});
		playback.clear(); frozen.clear(); world.unref();
		data.resize(16 * capacity);
		visible = 0;
	}
	void reserve_visuals(double idle_seconds, bool hold, bool death) {
		idle_duration = idle_seconds;
		hold_last = hold;
		if (death) frozen.resize(rows.size());
		else playback.resize(rows.size());
	}
	bool grow(int capacity, int cursor) {
		if (capacity <= int(rows.size()) || capacity > 1000000 || cursor < 0 || cursor >= int(rows.size())) return false;
		auto extend = [&](auto &v) {
			if (cursor) std::rotate(v.begin(), v.begin()+cursor, v.end());
			v.resize(capacity);
		};
		extend(rows);
		if (!playback.empty()) extend(playback);
		if (!frozen.empty()) extend(frozen);
		return true;
	}
	bool register_handle(int slot, const Ref<TDCombatWorld> &source, td::Handle handle,
			Vector3 scale, double clock, double rate) {
		if (slot < 0 || size_t(slot) >= rows.size() || source.is_null() || !source->is_node_free(handle)
				|| rows[slot].id || rows[slot].handle || !scale.is_finite() || !std::isfinite(rate)
				|| !std::isfinite(clock) || (world.is_valid() && world != source)) return false;
		world = source;
		if (!playback.empty()) playback[slot] = Playback{scale, 0., clock};
		auto &row = rows[slot];
		row = Row{};
		row.handle = handle;
		row.rate = rate;
		return true;
	}
	bool retire_handle(int slot, td::Handle handle) {
		if (slot < 0 || size_t(slot) >= rows.size() || !handle || rows[slot].handle != handle) return false;
		rows[slot] = Row{};
		return true;
	}
	bool snapshot_death(int slot, td::Handle handle, const Ref<TDCrowdBuffer> &sink, int dst,
			double clock, double duration) const {
		if (slot < 0 || size_t(slot) >= playback.size() || !handle || rows[slot].handle != handle ||
				world.is_null() || !world->valid(handle) || sink.is_null() || dst < 0 ||
				size_t(dst) >= sink->frozen.size() || !(duration > 0)) return false;
		auto &target = sink->rows[dst];
		if (target.id || target.handle) return false;
		sink->frozen[dst] = pose(world->data(), td::Row(handle), playback[slot].scale);
		target.handle = handle;
		sink->set_clip(dst, 3, -clock / duration, 1. / duration);
		return true;
	}
	void update(int slot, int64_t id, double phase, double rate, bool flash) {
		if (slot < 0 || size_t(slot) >= rows.size()) return;
		rows[slot] = {uint64_t(id), phase, rate, flash};
	}
	void set_clip(int slot, int clip, double phase, double rate) {
		if (slot < 0 || size_t(slot) >= rows.size()) return;
		auto &row = rows[slot];
		row.stunned = clip;
		row.phase = phase;
		row.rate = rate;
	}
	bool hold_clip(int slot, int64_t id, int index, int64_t generation, int clip, Vector2 rate) {
		if (slot < 0 || size_t(slot) >= rows.size()) return false;
		auto &row = rows[slot];
		if (row.id != uint64_t(id) || row.index != index || row.generation != generation ||
				row.poses.is_null() || !row.poses->hold_range(index, generation, true)) return false;
		set_clip(slot, clip, rate.x, rate.y);
		return true;
	}
	void set_stunned(int slot, int stunned) {
		if (slot >= 0 && size_t(slot) < rows.size()) rows[slot].stunned = stunned;
	}
	void bind_pose(int slot, Ref<TDEnemyPoses> poses, int index, int64_t generation) {
		if (slot < 0 || size_t(slot) >= rows.size()) return;
		auto &row = rows[slot];
		row.poses = poses;
		row.index = index;
		row.generation = generation;
	}
	// Match Vector3.distance_squared_to in the engine. Script retains ownership
	// of liveness, the near-tier bias and actors without a bound range.
	PackedFloat64Array distance_scores(Vector3 eye, const Array &units) const {
		PackedFloat64Array result;
		if (size_t(units.size()) != rows.size()) return result;
		result.resize(rows.size());
		double *out = result.ptrw();
		for (size_t i = 0; i < rows.size(); ++i) {
			const auto &row = rows[i];
			out[i] = -1.0;
			if (!row.id || row.poses.is_null()) continue;
			const ObjectID id = units[i];
			Transform3D pose;
			if (uint64_t(id) == row.id && row.poses->read(row.index, row.generation, pose)
					&& row.poses->remaining(row.index) >= 0) {
				out[i] = eye.distance_squared_to(pose.origin);
			}
		}
		return result;
	}
	int count() const { return visible; }
	// A shadow buffer is independent of VAT clip data. Radius is supplied
	// by the director in the rate field when a visual is registered.
	PackedFloat32Array pack_shadows() {
		data.resize(12 * rows.size());
		auto *out = data.ptrw();
		visible = 0;
		for (const Row &row : rows) {
			Transform3D t;
			if (row.handle) {
				if (world.is_null() || !world->is_node_free(row.handle)) continue;
				t.origin = world->position_at(row.handle);
			} else if (!row.id) continue;
			else if (row.poses.is_valid()) {
				if (!row.poses->read(row.index, row.generation, t)) continue;
			} else {
				auto *node = Object::cast_to<Node3D>(ObjectDB::get_instance(row.id));
				if (!node || !node->is_inside_tree() || !node->is_visible()) continue;
				t = node->get_global_transform();
			}
			auto *r = out + 12 * visible++;
			r[0] = r[10] = row.rate;
			r[5] = 1;
			r[1] = r[2] = r[4] = r[6] = r[8] = r[9] = 0;
			r[3] = t.origin.x;
			r[7] = t.origin.y + 0.04;
			r[11] = t.origin.z;
		}
		return data;
	}
	PackedFloat32Array pack(double clock) {
		data.resize(16 * rows.size());
		auto *out = data.ptrw();
		visible = 0;
		for (int i = 0; i < int(rows.size()); ++i) {
			auto &row = rows[i];
			if (!row.handle && !row.id) continue;
			double phase = row.phase + clock * row.rate;
			Transform3D t;
			if (row.handle) {
				if (!read_visual(i, row, t, clock, phase)) continue;
			} else if (row.poses.is_valid()) {
				if (!row.poses->read(row.index, row.generation, t)) continue;
			} else {
				auto *node = Object::cast_to<Node3D>(ObjectDB::get_instance(row.id));
				if (!node || !node->is_inside_tree()) continue;
				t = node->get_global_transform();
			}
			for (int axis = 0; axis < 3; ++axis) {
				for (int col = 0; col < 3; ++col) *out++ = t.basis[axis][col];
				*out++ = t.origin[axis];
			}
			*out++ = row.stunned >= 2 ? std::clamp(phase, 0., 1.) : phase - std::floor(phase);
			*out++ = 0;
			*out++ = row.stunned == 3 ? 2 : (row.stunned ? 1 : 0);
			*out++ = row.flash ? 1 : 0;
			++visible;
		}
		return data;
	}
};

#include "cohort_resume.hpp"
#include "strike_span.hpp"

// Persistent shared corridor. Results are predictions; gameplay commits each
// row in simulation order only if its inputs still match after callbacks.
class TDCorridor : public RefCounted {
	GDCLASS(TDCorridor, RefCounted)
	PackedVector3Array points, rights, tangents, output;
	PackedFloat32Array lengths;
	PackedFloat64Array distance, speed, lane, look;
	int64_t count = 0;
	double total = 0;
	// Quiet rows are staged without touching the published pose. A callback
	// may still teleport, unregister or stop a later row in this same tick.
	struct Motion {
		Ref<TDEnemyPoses> store;
		int slot = -1;
		int64_t revision = -1;
		Vector3 scale;
		double height = 0, turn = 0, finish = 0, emitted = 0, desired = 0;
		uint64_t mover_id = 0, scene_id = 0;
		td::Handle actor_handle = 0;
		bool notify = false, scene_vector_height = false;
		double yaw = 0, smooth = 0, next_yaw = 0, next_speed = 0;
		bool front = true, quiet = false, range = false, held = false, resume = false;
		Transform3D next;
	};
	std::vector<Motion> motion;
	int64_t reserved_rows = 0;
	double elapsed = 0;
	Vector3 sample(double d, double offset, int64_t &i) const {
		const auto *l = lengths.ptr();
		i = std::max<int64_t>(0, std::lower_bound(l + 1, l + points.size(), d) - l - 1);
		i = std::min<int64_t>(i, points.size() - 2);
		const double span = double(l[i+1]) - l[i];
		const double t = span > 0.0001 ? std::clamp((d-l[i])/span, 0., 1.) : 0.;
		Vector3 r = rights[i].lerp(rights[i+1], t);
		return points[i].lerp(points[i+1], t) + (r.length_squared() > 0.0001 ? r.normalized() : rights[i]) * offset;
	}
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("runtime_abi"), &TDCorridor::runtime_abi);
		ClassDB::bind_method(D_METHOD("bind_actor","row","handle"), &TDCorridor::bind_actor);
		ClassDB::bind_method(D_METHOD("configure","points","rights","tangents","lengths","total","count"), &TDCorridor::configure);
		ClassDB::bind_method(D_METHOD("reserve_rows","capacity"), &TDCorridor::reserve_rows);
		ClassDB::bind_method(D_METHOD("append_row","index"), &TDCorridor::append_row);
		ClassDB::bind_method(D_METHOD("remove_row","index","last"), &TDCorridor::remove_row);
		ClassDB::bind_method(D_METHOD("sync_row","index","distance","speed","lane","look"), &TDCorridor::sync_row);
		ClassDB::bind_method(D_METHOD("advance","delta"), &TDCorridor::advance);
		ClassDB::bind_method(D_METHOD("commit_after_effects", "row"), &TDCorridor::commit_after_effects);
		ClassDB::bind_method(D_METHOD("commit_range","last","first"), &TDCorridor::commit_range);
		ClassDB::bind_method(D_METHOD("bind_motion","row","store","slot","scale","params","front","sink","scene"), &TDCorridor::bind_motion, DEFVAL(Variant()), DEFVAL(Variant()));
		ClassDB::bind_method(D_METHOD("event_reason","row"), &TDCorridor::event_reason);
		ClassDB::bind_method(D_METHOD("advance_sparse","delta"), &TDCorridor::advance_sparse);
		ClassDB::bind_method(D_METHOD("commit_quiet","row","revision"), &TDCorridor::commit_quiet);
		ClassDB::bind_method(D_METHOD("sample_row","row"), &TDCorridor::sample_row);
	}
public:
	double step_delta() const { return elapsed; }
	int runtime_abi() const { return 12; }
	void bind_actor(int i, td::Handle h) {
		if (i >= 0 && size_t(i) < motion.size()) motion[i].actor_handle = h;
	}
	void reserve_rows(int64_t capacity) {
		if (capacity <= reserved_rows || capacity > 1000000) return;
		reserved_rows = capacity;
		motion.reserve(capacity);
		if (capacity > distance.size()) {
			distance.resize(capacity); speed.resize(capacity); lane.resize(capacity);
			look.resize(capacity); output.resize(capacity * 3);
		}
	}
	bool configure(PackedVector3Array p, PackedVector3Array r, PackedVector3Array t, PackedFloat32Array l, double end, int64_t n) {
		if (p.size()<2 || r.size()!=p.size() || t.size()<p.size()-1 || l.size()!=p.size() || n<1 || n>1000000) return false;
		motion.clear();
		points=p; rights=r; tangents=t; lengths=l; total=end; count=n;
		const int64_t capacity = std::max(n, reserved_rows);
		distance.resize(capacity); speed.resize(capacity); lane.resize(capacity);
		look.resize(capacity); output.resize(capacity * 3);
		return true;
	}
	// Only sparse callers use variable occupancy. Keep spare storage out of
	// the simulation loop and release references when a row is retired.
	bool append_row(int64_t index) {
		if (index != count || count >= 1000000 || points.is_empty()) return false;
		if (count >= distance.size()) {
			int64_t capacity = std::min<int64_t>(1000000, std::max<int64_t>(64, count * 2));
			distance.resize(capacity);
			speed.resize(capacity);
			lane.resize(capacity);
			look.resize(capacity);
			output.resize(capacity * 3);
		}
		if (!motion.empty()) motion.resize(count + 1);
		++count;
		sync_row(index, 0, 0, 0, 0);
		return true;
	}
	bool remove_row(int64_t i, int64_t last) {
		if (last != count - 1 || i < 0 || i > last) return false;
		if (i != last) {
			sync_row(i, distance[last], speed[last], lane[last], look[last]);
			if (!motion.empty()) motion[i] = motion[last];
		}
		if (!motion.empty()) motion.pop_back();
		--count;
		return true;
	}
	void sync_row(int64_t i, double d, double s, double x, double a) {
		if (i<0 || i>=count) return;
		distance.set(i,d); speed.set(i,s); lane.set(i,x); look.set(i,a);
	}
	int64_t bind_motion(int i, Ref<TDEnemyPoses> store, int slot, Vector3 scale, PackedFloat64Array args, bool front, Object *sink, Node3D *scene) {
		if (i < 0 || i >= count || store.is_null() || store->revision(slot) < 0 || (args.size() != 6 && args.size() != 10)) return -1;
		if (motion.empty()) motion.resize(count);
		auto &m = motion[i];
		m.store = store;
		m.actor_handle = 0;
		m.slot = slot;
		m.revision = store->revision(slot);
		m.scale = scale;
		m.height = args[0];
		m.turn = args[1];
		m.finish = args[2];
		m.emitted = args[3];
		m.desired = speed[i];
		m.mover_id = sink ? sink->get_instance_id() : 0;
		m.scene_id = scene ? scene->get_instance_id() : 0;
		m.scene_vector_height = scene && int(scene->get(actor_flags)) == 0;
		m.yaw = args[4];
		m.smooth = args[5];
		m.front = front;
		m.range = args.size() == 10;
		if (m.range) {
			store->bind_finish(slot, total * m.finish);
			store->save_state(slot, distance[i], Vector3(m.yaw, m.smooth, args[6]), Vector3(args[7], args[8], args[9]));
		}
		m.quiet = false;
		return m.revision;
	}
	// Diagnostic query. Classify one rejected prediction without imposing
	// a counter or a second pass on normal physics frames.
	int event_reason(int i) const {
		if (i < 0 || size_t(i) >= motion.size()) return 0;
		const auto &m = motion[i];
		if (!m.range || m.store.is_null() || m.store->revision(m.slot) != m.revision) return 0;
		if (total <= 0.001 || std::clamp(distance[i] / total, 0., 1.) >= m.finish) return 1;
		const auto &pos = output[3*i];
		const auto prev = m.store->position_at(m.slot);
		if (std::floor(pos.x/8) != std::floor(prev.x/8) || std::floor(pos.z/8) != std::floor(prev.z/8)) return 2;
		return 3;
	}
	PackedInt32Array advance_sparse(double dt) {
		advance(dt);
		elapsed = dt;
		PackedInt32Array events;
		for (int i = 0; i < count; ++i) {
			if (!motion.empty()) {
				auto &m = motion[i];
				m.quiet = false;
				m.notify = false;
				m.held = m.range && m.store.is_valid() && m.store->revision(m.slot) == m.revision && m.store->held(m.slot);
				m.resume = m.range && m.store.is_valid() && m.store->revision(m.slot) == m.revision && m.store->resuming(m.slot);
				if (m.held) {
					distance.set(i, m.store->distance_at(m.slot));
					m.quiet = true;
					continue;
				}
				if (dt > 0 && m.store.is_valid() && m.revision == m.store->revision(m.slot)
						&& total > 0.001 && std::clamp(distance[i] / total, 0., 1.) < m.finish) {
					const auto prev = m.store->pose(m.slot).origin;
					auto pos = output[3*i];
					const auto dir = output[3*i+1];
					const double target = m.front ? std::atan2(double(dir.x), double(dir.z)) : std::atan2(-double(dir.x), -double(dir.z));
					m.next_yaw = Math::lerp_angle(m.yaw, target, std::clamp(dt*m.turn, 0., 1.));
					double raw = Vector2(pos.x-prev.x, pos.z-prev.z).length() / dt;
					if (raw > std::max(speed[i], 10.) * 4) raw = speed[i];
					const double smooth = m.resume ? 0. : m.smooth;
					m.next_speed = smooth <= .001 && raw > .001 ? raw : smooth + (raw-smooth)*std::clamp(dt*20.,0.,1.);
					// The VAT animation sink ignores speed while the rig is detached.
					// Preserve the new emitted values and check listeners again at
					// commit, after any synchronous callbacks from preceding rows.
					m.notify = std::abs(m.next_speed-m.emitted) > .15 || std::abs(speed[i]-m.desired) > .15;
					if ((m.resume || !m.notify || m.mover_id != 0) &&
							std::floor(pos.x/8) == std::floor(prev.x/8) && std::floor(pos.z/8) == std::floor(prev.z/8)) {
						// The ordered script uses an already rounded Vector3 offset
						// for ordinary scene rows and notifications. A full step
						// (elite or a new speed) instead adds a double to y.
						const bool vector_height = m.scene_vector_height ||
								(m.notify && !m.resume && !m.scene_id && m.desired == speed[i]);
						if (vector_height) pos.y += real_t(m.height);
						else pos.y += m.height;
						m.next = Transform3D(Basis::from_euler(Vector3(0, m.next_yaw, 0)).scaled(m.scale), pos);
						m.quiet = true;
						continue;
					}
				}
			}
			events.push_back(i);
		}
		return events;
	}
	Vector3 commit_quiet(int i, int64_t revision) {
		if (i < 0 || size_t(i) >= motion.size()) return Vector3(0, 0, -1);
		auto &m = motion[i];
		if (!m.quiet || m.revision != revision || m.store->revision(m.slot) != revision) return Vector3(0, 0, -1);
		m.quiet = false;
		m.store->move(m.slot, m.next, distance[i], elapsed, output[3*i+1]);
		m.yaw = m.next_yaw;
		m.smooth = m.next_speed;
		++m.revision;
		return Vector3(m.yaw, m.smooth, output[3*i+2].x);
	}
	// Commit only the contiguous suffix before the next gameplay boundary.
	// Each slot can be invalidated synchronously by a previous callback.
	const StringName locomotion_signal{"locomotion_updated"}, actor_flags{"_enemy_flags"};
	int commit_range(int last, int first) {
		return commit_rows(last, first, [](int, td::Handle, bool pending) { return !pending; });
	}
	bool commit_after_effects(int row) {
		return row >= 0 && commit_rows(row, row, [](int, td::Handle, bool) { return true; }) < row;
	}
	template<class Apply>
	int commit_rows(int last, int first, Apply apply) {
		if (first < 0 || last < first || size_t(last) >= motion.size()) return last;
		while (last >= first) {
			auto &m = motion[last];
			if (!m.range || !m.quiet || m.store->revision(m.slot) != m.revision) break;
			// A callback between prediction and commit may change a later row.
			if (m.held != m.store->held(m.slot) || m.resume != m.store->resuming(m.slot)) break;
			Node3D *scene = nullptr;
			if (!m.held && m.scene_id) {
				scene = Object::cast_to<Node3D>(ObjectDB::get_instance(m.scene_id));
				// A teleport, reparent or new local-transform observer returns
				// immediately to the original, ordered script path.
				if (!scene || !scene->is_inside_tree() || scene->is_queued_for_deletion() ||
						scene->is_local_transform_notification_enabled() ||
						scene->get_global_position() != m.store->position_at(m.slot)) break;
			}
			if (!m.held && (m.resume || m.notify) && m.mover_id) {
				auto *sink = ObjectDB::get_instance(m.mover_id);
				if (!sink || sink->has_connections(locomotion_signal)) break;
			}
			if (!apply(last, m.actor_handle, m.store->needs_effects(m.slot))) break;
			if (m.held) {
				--last;
				continue;
			}
			if (m.resume || m.notify) {
				m.emitted = m.next_speed;
				m.desired = speed[last];
				m.store->resumed(m.slot, m.emitted, m.desired);
			}
			if (scene) scene->set_global_transform(m.next);
			const auto state = commit_quiet(last, m.revision);
			m.store->save_state(m.slot, distance[last], state, output[3*last+1]);
			--last;
		}
		return last;
	}
	PackedVector3Array sample_row(int i) const {
		PackedVector3Array result;
		if (i >= 0 && i < count) {
			for (int k = 0; k < 3; ++k) result.push_back(output[3*i+k]);
		}
		return result;
	}
	PackedVector3Array advance(double dt) {
		if (!count) return {};
		auto *out=output.ptrw();
		auto *progress=distance.ptrw();
		for (int64_t i=0;i<count;++i) {
			progress[i]+=dt*speed[i];
			const double d=std::clamp(progress[i],0.,total);
			int64_t j,k;
			Vector3 pos=sample(d,lane[i],j);
			Vector3 dir=sample(std::min(d+std::max(look[i],0.25),total),lane[i],k)-pos;
			dir.y=0;
			if (dir.length_squared()<=0.0004) { dir=tangents[k]; dir.y=0; }
			out[3*i]=pos;
			out[3*i+1]=dir.length_squared()>0.0001 ? dir.normalized() : Vector3(0,0,-1);
			out[3*i+2]=Vector3(j,0,0);
		}
		return output;
	}
};

#include "combat_step.hpp"

class TDNativeFlightStep : public RefCounted {
	GDCLASS(TDNativeFlightStep, RefCounted)

protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("step", "origins", "targets", "progress", "speeds", "arcs", "delta"), &TDNativeFlightStep::step);
	}

public:
	Array step(const PackedVector3Array &origins, const PackedVector3Array &targets,
			const PackedFloat64Array &progress, const PackedFloat64Array &speeds,
			const PackedFloat64Array &arcs, double delta) const {
		const auto count = origins.size();
		if (targets.size() != count || progress.size() != count || speeds.size() != count || arcs.size() != count) {
			return {};
		}
		PackedVector3Array positions;
		PackedFloat64Array advances;
		PackedByteArray arrivals;
		positions.resize(count);
		advances.resize(count);
		arrivals.resize(count);
		auto *position_out = positions.ptrw();
		auto *progress_out = advances.ptrw();
		auto *arrival_out = arrivals.ptrw();
		for (int64_t index = 0; index < count; ++index) {
			const Vector3 &origin = origins[index];
			const Vector3 &target = targets[index];
			const double distance = std::max<double>(origin.distance_to(target), 0.001);
			const double amount = std::min(1.0, progress[index] + delta * speeds[index] / distance);
			const Vector3 lift = Vector3(0, 1, 0) * arcs[index] * amount * (1.0 - amount);
			position_out[index] = origin.lerp(target, amount) + lift;
			progress_out[index] = amount;
			arrival_out[index] = amount >= 1.0 || target.distance_squared_to(position_out[index]) < 1.0;
		}
		Array result;
		result.append(positions);
		result.append(advances);
		result.append(arrivals);
		return result;
	}
};

// One call per due source, retaining the exact emitter, material and main
// thread emission order. The RNG is private to presentation.
class TDStrikeStream : public RefCounted {
	GDCLASS(TDStrikeStream, RefCounted)
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("submit","emitter","origin","rng","sphere","start","interval","now","cursor","count"), &TDStrikeStream::submit);
	}
public:
	int submit(GPUParticles3D *emitter, const Transform3D &origin, const Ref<RandomNumberGenerator> &rng,
			double sphere, double start, double interval, double now, int cursor, int count) {
		if (!emitter || !rng.is_valid() || cursor < 0 || count > emitter->get_amount()) return cursor;
		while (cursor < count && start + cursor * interval <= now + 1e-7) {
			Transform3D xform = origin;
			if (sphere >= 0) {
				const double z = rng->randf_range(-1, 1);
				const double angle = double(rng->randf()) * 6.28318530717958647692;
				const double xy = std::sqrt(std::max(0., 1. - z * z));
				const double radius = sphere * std::pow(double(rng->randf()), 1. / 3.);
				xform = xform.translated_local(Vector3(xy * std::cos(angle), xy * std::sin(angle), z) * radius);
			}
			emitter->emit_particle(xform, Vector3(), Color(1,1,1,1), Color(1,1,1,0),
					GPUParticles3D::EMIT_FLAG_POSITION | GPUParticles3D::EMIT_FLAG_ROTATION_SCALE);
			++cursor;
		}
		return cursor;
	}
};

extern "C" GDExtensionBool GDE_EXPORT td_native_flight_init(
		GDExtensionInterfaceGetProcAddress get_proc_address,
		const GDExtensionClassLibraryPtr library,
		GDExtensionInitialization *initialization) {
	GDExtensionBinding::InitObject init(get_proc_address, library, initialization);
	init.register_initializer([](ModuleInitializationLevel level) {
		if (level == MODULE_INITIALIZATION_LEVEL_SCENE) {
			ClassDB::register_class<TDNativeFlightStep>();
			ClassDB::register_class<TDCorridor>();
			ClassDB::register_class<TDEnemyPoses>();
			ClassDB::register_class<TDCrowdBuffer>();
			ClassDB::register_class<TDAuraRoster>();
			ClassDB::register_class<TDSpatialQuery>();
			ClassDB::register_class<TDHudGeometry>();
			ClassDB::register_class<TDBuffTimeline>();
			ClassDB::register_class<TDCombatVitals>();
			ClassDB::register_class<TDDamageEmission>();
			ClassDB::register_class<TDCombatWorld>();
			ClassDB::register_class<TDStrikeStream>();
		}
	});
	init.register_terminator([](ModuleInitializationLevel) {});
	init.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init.init();
}
