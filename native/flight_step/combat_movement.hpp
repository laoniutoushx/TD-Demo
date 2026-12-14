#pragma once
namespace godot {
struct MovementSystem {
	using Row = td::Row;
	td::CombatTable &table;
	td::CombatTargets &targets;
	td::CombatGrid &grid;
	PackedVector3Array points, rights;
	PackedFloat32Array lengths;
	std::vector<double> lanes, heights;
	Vector3 sample(double progress, double offset, int *segment = nullptr) const {
		const auto *l = lengths.ptr();
		const int n = points.size();
		const double d = std::clamp(progress, 0., double(l[n-1]));
		const int i = std::clamp(int(std::lower_bound(l+1, l+n, d)-l)-1, 0, n-2);
		if (segment) *segment = i;
		const double span = double(l[i+1])-l[i];
		const double t = span > 0.0001 ? std::clamp((d-l[i])/span, 0., 1.) : 0.;
		const auto side = rights[i].lerp(rights[i+1], t);
		return points[i].lerp(points[i+1], t) + (side.length_squared() > .0001 ? side.normalized() : rights[i]) * offset;
	}
	void write_position(Row i, const Vector3 &p, double delta = 0.) {
		// Same look-ahead and turn as PathCorridorMover. Only standard
		// forward-facing rigs opt into this path. Snap the initial heading.
		int segment = 0;
		auto steer = sample(std::max(0., table.progress[i]) + 1.6, lanes[i], &segment) - p;
		steer.y = 0;
		if (steer.length_squared() <= .0004) {
			steer = points[segment+1] - points[segment];
			steer.y = 0;
			if (steer.length_squared() <= .0001) steer = Vector3(0,0,-1);
		}
		steer.normalize();
		const double target = std::atan2(double(steer.x), double(steer.z));
		const double turn = table.specs[table.definition[i]-1].fields[19];
		table.yaw[i] = delta > 0. ? Math::lerp_angle(table.yaw[i], target, std::min(1., delta * (turn > 0. ? turn : 9.))) : target;
		table.x[i] = p.x; table.y[i] = real_t(p.y + heights[i]); table.z[i] = p.z;
		targets.move(table.units.at(i), p.x, p.z);
		grid.dirty = true;
	}
	bool set_path(PackedVector3Array p, PackedVector3Array r, PackedFloat32Array l) {
		if (p.size() < 2 || p.size() != r.size() || p.size() != l.size() || l[0] != 0) return false;
		for (int i = 0; i < p.size(); ++i) if (!p[i].is_finite() || !r[i].is_finite() || !std::isfinite(l[i]) ||
				(i && l[i] < l[i-1])) return false;
		if (l[l.size()-1] <= 0) return false;
		points = p; rights = r; lengths = l;
		return true;
	}
	void place(Row i, double start, double lane, double height) {
		if (i >= lanes.size()) { lanes.resize(i+1); heights.resize(i+1); }
		lanes[i] = lane; heights[i] = height; table.progress[i] = start;
		write_position(i, sample(start, lane));
	}
	bool move_row(Row i, double delta) {
		if (table.block_mask(i) & 32u) return false;
		table.progress[i] += delta * std::max({0., table.stat[td::SPEED][i], table.base_speed[i] * .35});
		write_position(i, sample(table.progress[i], lanes[i]), delta);
		return table.progress[i] / lengths[lengths.size()-1] >= .98;
	}
};
}
