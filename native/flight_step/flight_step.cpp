#include <algorithm>
#include <godot_cpp/classes/ref.hpp>
#include <cmath>
#include <vector>
#include <godot_cpp/classes/node3d.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>

#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/godot.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/packed_byte_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>

using namespace godot;

// Stable slots are shared by movement and VAT. Reject retired bindings on reuse.
class TDEnemyPoses : public RefCounted {
	GDCLASS(TDEnemyPoses, RefCounted)
	std::vector<Transform3D> transforms;
	std::vector<int64_t> generations;
	std::vector<int64_t> revisions;
	std::vector<Vector3> velocities, directions;
	std::vector<double> progress;
	std::vector<Vector3> motion_state;
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("velocity_at","slot"), &TDEnemyPoses::velocity_at);
		ClassDB::bind_method(D_METHOD("write_pose","slot","generation","pose","progress","dt"), &TDEnemyPoses::write_pose);
		ClassDB::bind_method(D_METHOD("distance_at","slot"), &TDEnemyPoses::distance_at);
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
			motion_state.resize(index + 1);
		}
		++revisions[index];
		transforms[index] = pose;
		generations[index] = generation;
	}
	Transform3D pose(int index) const {
		return index >= 0 && size_t(index) < transforms.size() ? transforms[index] : Transform3D();
	}
	int64_t revision(int index) const {
		return index >= 0 && size_t(index) < revisions.size() ? revisions[index] : -1;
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
	Vector3 finish_range(int index) {
		if (revision(index) < 0) return Vector3();
		++revisions[index];
		return motion_state[index];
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

// Main thread only. Never retain Node pointers across frames.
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
	};
	std::vector<Row> rows;
	PackedFloat32Array data;
	int visible = 0;
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("set_clip","slot","clip","phase","rate"), &TDCrowdBuffer::set_clip);
		ClassDB::bind_method(D_METHOD("set_stunned","slot","stunned"), &TDCrowdBuffer::set_stunned);
		ClassDB::bind_method(D_METHOD("bind_pose","slot","poses","index","generation"), &TDCrowdBuffer::bind_pose);
		ClassDB::bind_method(D_METHOD("allocate","capacity"), &TDCrowdBuffer::allocate);
		ClassDB::bind_method(D_METHOD("update","slot","id","phase","rate","flash"), &TDCrowdBuffer::update);
		ClassDB::bind_method(D_METHOD("pack","clock"), &TDCrowdBuffer::pack);
		ClassDB::bind_method(D_METHOD("count"), &TDCrowdBuffer::count);
	}
public:
	void allocate(int capacity) {
		if (capacity < 0 || capacity > 1000000) return;
		rows.assign(capacity, Row{});
		data.resize(16 * capacity);
		visible = 0;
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
	int count() const { return visible; }
	PackedFloat32Array pack(double clock) {
		auto *out = data.ptrw();
		visible = 0;
		for (const Row &row : rows) {
			if (!row.id) continue;
			Transform3D t;
			if (row.poses.is_valid()) {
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
			const double phase = row.phase + clock * row.rate;
			*out++ = row.stunned == 2 ? std::clamp(phase, 0., 1.) : phase - std::floor(phase);
			*out++ = 0;
			*out++ = row.stunned ? 1 : 0;
			*out++ = row.flash ? 1 : 0;
			++visible;
		}
		return data;
	}
};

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
		double height = 0, turn = 0, finish = 0, emitted = 0;
		double yaw = 0, smooth = 0, next_yaw = 0, next_speed = 0;
		bool front = true, quiet = false, range = false;
		Transform3D next;
	};
	std::vector<Motion> motion;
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
		ClassDB::bind_method(D_METHOD("configure","points","rights","tangents","lengths","total","count"), &TDCorridor::configure);
		ClassDB::bind_method(D_METHOD("sync_row","index","distance","speed","lane","look"), &TDCorridor::sync_row);
		ClassDB::bind_method(D_METHOD("advance","delta"), &TDCorridor::advance);
		ClassDB::bind_method(D_METHOD("commit_range","last","first"), &TDCorridor::commit_range);
		ClassDB::bind_method(D_METHOD("bind_motion","row","store","slot","scale","params","front"), &TDCorridor::bind_motion);
		ClassDB::bind_method(D_METHOD("advance_sparse","delta"), &TDCorridor::advance_sparse);
		ClassDB::bind_method(D_METHOD("commit_quiet","row","revision"), &TDCorridor::commit_quiet);
		ClassDB::bind_method(D_METHOD("sample_row","row"), &TDCorridor::sample_row);
	}
public:
	bool configure(PackedVector3Array p, PackedVector3Array r, PackedVector3Array t, PackedFloat32Array l, double end, int64_t n) {
		if (p.size()<2 || r.size()!=p.size() || t.size()<p.size()-1 || l.size()!=p.size() || n<1 || n>1000000) return false;
		motion.clear();
		points=p; rights=r; tangents=t; lengths=l; total=end; count=n;
		distance.resize(n); speed.resize(n); lane.resize(n); look.resize(n); output.resize(n*3);
		return true;
	}
	void sync_row(int64_t i, double d, double s, double x, double a) {
		if (i<0 || i>=count) return;
		distance.set(i,d); speed.set(i,s); lane.set(i,x); look.set(i,a);
	}
	int64_t bind_motion(int i, Ref<TDEnemyPoses> store, int slot, Vector3 scale, PackedFloat64Array args, bool front) {
		if (i < 0 || i >= count || store.is_null() || store->revision(slot) < 0 || (args.size() != 6 && args.size() != 10)) return -1;
		if (motion.empty()) motion.resize(count);
		auto &m = motion[i];
		m.store = store;
		m.slot = slot;
		m.revision = store->revision(slot);
		m.scale = scale;
		m.height = args[0];
		m.turn = args[1];
		m.finish = args[2];
		m.emitted = args[3];
		m.yaw = args[4];
		m.smooth = args[5];
		m.front = front;
		m.range = args.size() == 10;
		if (m.range) {
			store->save_state(slot, distance[i], Vector3(m.yaw, m.smooth, args[6]), Vector3(args[7], args[8], args[9]));
		}
		m.quiet = false;
		return m.revision;
	}
	PackedInt32Array advance_sparse(double dt) {
		advance(dt);
		elapsed = dt;
		PackedInt32Array events;
		for (int i = 0; i < count; ++i) {
			if (!motion.empty()) {
				auto &m = motion[i];
				m.quiet = false;
				if (dt > 0 && m.store.is_valid() && m.revision == m.store->revision(m.slot)
						&& total > 0.001 && std::clamp(distance[i] / total, 0., 1.) < m.finish) {
					const auto prev = m.store->pose(m.slot).origin;
					auto pos = output[3*i];
					pos.y += m.height;
					const auto dir = output[3*i+1];
					const double target = m.front ? std::atan2(double(dir.x), double(dir.z)) : std::atan2(-double(dir.x), -double(dir.z));
					m.next_yaw = Math::lerp_angle(m.yaw, target, std::clamp(dt*m.turn, 0., 1.));
					double raw = Vector2(pos.x-prev.x, pos.z-prev.z).length() / dt;
					if (raw > std::max(speed[i], 10.) * 4) raw = speed[i];
					m.next_speed = m.smooth <= .001 && raw > .001 ? raw : m.smooth + (raw-m.smooth)*std::clamp(dt*20.,0.,1.);
					if (std::abs(m.next_speed-m.emitted) <= .15 &&
							std::floor(pos.x/8) == std::floor(prev.x/8) && std::floor(pos.z/8) == std::floor(prev.z/8)) {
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
	int commit_range(int last, int first) {
		if (first < 0 || last < first || size_t(last) >= motion.size()) return last;
		while (last >= first) {
			auto &m = motion[last];
			if (!m.range || !m.quiet || m.store->revision(m.slot) != m.revision) break;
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
		}
	});
	init.register_terminator([](ModuleInitializationLevel) {});
	init.set_minimum_library_initialization_level(MODULE_INITIALIZATION_LEVEL_SCENE);
	return init.init();
}
