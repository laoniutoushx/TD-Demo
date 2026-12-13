#pragma once
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>

namespace godot {
// Preserve the four texture passes and the final untextured bevel pass.
// These vertex lists contain only screen-space geometry, never scene pointers.
class TDHudGeometry : public RefCounted {
	GDCLASS(TDHudGeometry, RefCounted)
	struct Quad { Vector2 pos, size; Color color; float u; };
	std::vector<Quad> base, trail, health, bevel;
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("reset"), &TDHudGeometry::reset);
		ClassDB::bind_method(D_METHOD("add_bar", "origin", "scale", "tint", "ratio", "lag"), &TDHudGeometry::add_bar);
		ClassDB::bind_method(D_METHOD("geometry", "pass_index"), &TDHudGeometry::geometry);
	}
public:
	void reset() {
		base.clear(); trail.clear(); health.clear(); bevel.clear();
	}
	void add_bar(Vector2 origin, double scale, Color tint, double ratio, double lag) {
		base.push_back({origin, Vector2(96, 20) * scale, tint, 1});
		const Vector2 pos = origin + Vector2(20.5, 6.25) * scale;
		const float h = 8 * scale;
		auto fill = [&](std::vector<Quad> &out, double r) {
			r = std::clamp(r, 0.0, 1.0);
			const float w = std::max(71 * scale * r, 1.0);
			out.push_back({pos, Vector2(w, h), Color(1,1,1), float(std::max(r, 1.0 / 284.0))});
			return w;
		};
		if (lag > ratio + 0.005) fill(trail, lag);
		if (ratio <= 0.001) return;
		const float w = fill(health, ratio);
		if (ratio > 0.02 && ratio < 0.96) {
			const float bw = std::max(scale, 1.0);
			const Vector2 cap = pos + Vector2(w - bw * 0.5, 0.5);
			const Vector2 size(bw, h - 1);
			bevel.push_back({cap - Vector2(bw,0), size, Color(1,1,1,0.28), 1});
			bevel.push_back({cap, size, Color(0.02,0.04,0.03,0.72), 1});
		}
	}
	Array geometry(int pass_index) const {
		Array result;
		if (pass_index < 0 || pass_index > 3) return result;
		const auto &rows = pass_index == 0 ? base : pass_index == 1 ? trail : pass_index == 2 ? health : bevel;
		if (rows.empty()) return result;
		PackedVector2Array positions, uvs;
		PackedInt32Array indices;
		PackedColorArray colors;
		const int n = int(rows.size());
		positions.resize(n*4); uvs.resize(n*4); colors.resize(n*4); indices.resize(n*6);
		auto *p = positions.ptrw(); auto *uv = uvs.ptrw();
		auto *c = colors.ptrw(); auto *idx = indices.ptrw();
		for (int i = 0; i < n; ++i) {
			const auto &q = rows[i];
			const int j = i*4;
			p[j] = q.pos; p[j+1] = q.pos + Vector2(q.size.x,0);
			p[j+2] = q.pos + q.size; p[j+3] = q.pos + Vector2(0,q.size.y);
			uv[j] = Vector2(); uv[j+1] = Vector2(q.u,0);
			uv[j+2] = Vector2(q.u,1); uv[j+3] = Vector2(0,1);
			for (int k = 0; k < 4; ++k) c[j+k] = q.color;
			for (int offset : {0,1,2,0,2,3}) *idx++ = j + offset;
		}
		result.append(indices); result.append(positions); result.append(colors); result.append(uvs);
		return result;
	}
};
} // namespace godot
