#pragma once
#include <charconv>
#include <godot_cpp/classes/camera3d.hpp>
#include <godot_cpp/classes/viewport.hpp>
#include <godot_cpp/classes/font.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_vector2_array.hpp>

namespace godot {
// Preserve the four texture passes and the final untextured bevel pass.
// These vertex lists contain only screen-space geometry, never scene pointers.
class TDHudGeometry : public RefCounted {
	GDCLASS(TDHudGeometry, RefCounted)
	struct Quad { Vector2 pos, size; Color color; float u, u0 = 0, v0 = 0, v = 1; };
	std::vector<Quad> base, trail, health, bevel;
	// id == 0 means a native row. Copy its numbers at projection time so
	// the render passes never retain a row across combat mutations.
	struct Label {
		int64_t id; Vector2 origin; double scale; int flags; int64_t level;
		double current = 0, maximum = 0;
	};
	struct WorldState {
		td::Handle owner = 0;
		double trail = 1;
		int64_t level = 1;
		bool focused = false;
	};
	std::vector<WorldState> world_states;
	std::vector<td::Row> visible_rows;
	WorldState &state_for(td::Handle handle) {
		const td::Row i = td::Row(handle);
		if (i >= world_states.size()) world_states.resize(i + 1);
		auto &state = world_states[i];
		if (state.owner != handle) state = WorldState{handle};
		return state;
	}
	std::vector<Label> labels;
	const StringName features{"draw_flags"}, anchor{"_cached_health_anchor"}, height{"_head_anchor_offset_y"};
	const StringName hp{"hp_ratio"}, lag{"trail_ratio"}, level{"level_text"}, numbers{"hp_text"};
	const StringName get_pose{"get_world_transform"};
	// Preserve the current Font's fallback, shaping, variation and subpixel placement.
	double digit_width[12][10]{}, ascent[12]{};
	const Color badge = Color::html("f0e5c9"), text = Color::html("f6eed8");
	const Color shadow{0.02, 0.02, 0.01, 0.94};
	// Atlas layout is shared with HudDigitAtlas. Metrics are loaded once
	// from the selected system font, including its actual variation.
	static constexpr int SYMBOLS = 13, PHASES = 4, COLS = 32, ROWS = 16;
	static constexpr int MIN_FONT = 7, MAX_FONT = 11;
	struct Glyph { Vector2 offset, size, first, last; };
	struct Face {
		int phases = 1;
		float ascent = 0;
		float advance[SYMBOLS]{};
		Glyph forms[SYMBOLS][PHASES]{};
	};
	Face faces[MAX_FONT + 1];
	bool atlas_ready = false;
	float sampling = 1;
	int value_lines = 0;
	std::vector<Quad> letters;
	const StringName health_value{"health"}, health_max{"max_health"};

	// No per-unit strings or shaping. The longest line is two signed
	// 64-bit numbers with a separator. Position is relative to the baseline.
	struct Line {
		int symbols[44];
		float positions[44], width = 0;
		int n = 0;
		void append(const Face &font, int index) {
			positions[n] = width;
			symbols[n++] = index;
			width += font.advance[index];
		}
		void number(const Face &font, int64_t value) {
			char digits[21];
			const auto result = std::to_chars(digits, digits + sizeof(digits), value);
			for (const char *p = digits; p < result.ptr; ++p)
				append(font, *p == '-' ? 12 : *p - '0');
		}
	};
	void write_line(const Line &line, const Face &font, Vector2 pos, Color color) {
		// Match TextServer's quarter/half-pixel raster choice and its
		// integer alignment at 1:1. Scaled canvas items retain fractions.
		const float bias = font.phases > 1 ? .5f / font.phases : 0.f;
		const float y = sampling == 1 ? std::floor(pos.y) : pos.y;
		for (int i = 0; i < line.n; ++i) {
			const int symbol = line.symbols[i];
			if (symbol == 11) continue; // A space advances without a quad.
			const double x = double(pos.x + line.positions[i]) + bias;
			const int phase = int(std::floor(x * font.phases) - std::floor(x) * font.phases);
			const Glyph &g = font.forms[symbol][phase];
			const Vector2 base_pos(sampling == 1 ? std::floor(float(x)) : float(x), y);
			letters.push_back({base_pos + g.offset, g.size, color, g.last.x, g.first.x, g.first.y, g.last.y});
		}
	}
public:
	// Called during warmup or after a font / canvas scale change. Convert
	// the transparent viewport to a white, straight-alpha mask and trim
	// empty margins so overlapping bars don't draw full atlas cells.
	Array install_atlas(const PackedFloat32Array &metrics, int cell, double sample,
			const PackedByteArray &pixels) {
		atlas_ready = false;
		if (metrics.size() != (MAX_FONT - MIN_FONT + 1) * (SYMBOLS + 2)
				|| cell < 16 || cell > 128 || sample < 1 || sample > 4
				|| !std::isfinite(sample) || pixels.size() != cell * cell * COLS * ROWS * 4) return {};
		const int w = cell * COLS;
		const auto *src = pixels.ptr();
		// The staging cells are deliberately loose. Pack their nonempty
		// regions into shorter rows for a small texture and precise UVs.
		struct Copy { Glyph *glyph; int src_x, src_y, x, y, width, height; };
		Copy copies[(MAX_FONT - MIN_FONT + 1) * SYMBOLS * PHASES];
		int width = 128, height = 1, x = 0, y = 0, line = 0, count = 0;
		while (width < 128 * sample) width *= 2;
		sampling = float(sample);
		const float *p = metrics.ptr();
		for (int fs = MIN_FONT; fs <= MAX_FONT; ++fs) {
			Face &font = faces[fs];
			// TextServer scales the FreeType bitmap back from its rounded
			// pixels-per-em before applying viewport oversampling.
			const float ppem = std::round(fs * sampling);
			font.ascent = *p++;
			const float phases = *p++;
			if (phases != 1 && phases != 2 && phases != 4) return {};
			font.phases = int(phases);
			for (int c = 0; c < SYMBOLS; ++c) {
				font.advance[c] = *p++;
				if (c == 11) continue;
				for (int sub = 0; sub < font.phases; ++sub) {
					const int slot = ((fs - MIN_FONT) * SYMBOLS + c) * PHASES + sub;
					const int ox = slot % COLS * cell, oy = slot / COLS * cell;
					int left = cell, top = cell, right = 0, bottom = 0;
					for (int y = 0; y < cell; ++y) {
						const auto *row = src + ((oy + y) * w + ox) * 4;
						for (int x = 0; x < cell; ++x) {
							if (!row[x*4+3]) continue;
							left = std::min(left, x); top = std::min(top, y);
							right = std::max(right, x + 1); bottom = std::max(bottom, y + 1);
						}
					}
					if (left >= right || !left || !top || right == cell || bottom == cell) return {};
					// TextServer pads each glyph with one transparent pixel.
					--left; --top; ++right; ++bottom;
					Glyph &g = font.forms[c][sub];
					g.offset = Vector2(left - cell/4, top - 3*cell/4) * (fs * sampling / ppem) / sampling;
					g.size = Vector2(right-left, bottom-top) * (fs * sampling / ppem) / sampling;
					if (x + right-left > width) { x = 0; y += line; line = 0; }
					copies[count++] = {&g, ox+left, oy+top, x, y, right-left, bottom-top};
					x += right-left;
					line = std::max(line, bottom-top);
				}
			}
		}
		while (height < y + line) height *= 2;
		PackedByteArray mask;
		mask.resize(width * height * 2);
		auto *dst = mask.ptrw();
		for (int i = 0; i < width * height; ++i) {
			dst[2*i] = 255;
			dst[2*i+1] = 0;
		}
		for (int i = 0; i < count; ++i) {
			const auto &b = copies[i];
			b.glyph->first = Vector2(float(b.x)/width, float(b.y)/height);
			b.glyph->last = Vector2(float(b.x+b.width)/width, float(b.y+b.height)/height);
			for (int row = 0; row < b.height; ++row) {
				auto *out = dst + ((b.y+row) * width + b.x) * 2;
				const auto *in = src + ((b.src_y+row) * w + b.src_x) * 4;
				for (int col = 0; col < b.width; ++col) out[col*2+1] = in[col*4+3];
			}
		}
		atlas_ready = true;
		Array result;
		result.append(width); result.append(height); result.append(mask);
		return result;
	}
	Array label_geometry(const Dictionary &states, bool compact) {
		letters.clear();
		value_lines = 0;
		if (!atlas_ready) return {};
		for (const auto &row : labels) {
			const double scale = row.scale;
			const Face &face = faces[std::clamp(int(std::round(10.8 * scale)), 8, 11)];
			Line badge_line;
			badge_line.number(face, row.level);
			const Vector2 center = row.origin + Vector2(11.75, 10) * scale;
			const Vector2 pos(double(center.x) - std::ceil(badge_line.width) * .5, double(center.y) + face.ascent * .36);
			write_line(badge_line, face, pos + Vector2(.8, 1), shadow);
			write_line(badge_line, face, pos, badge);
			if (compact && !(row.flags & 12)) continue;
			auto *state = row.id ? states[row.id].get_validated_object() : nullptr;
			if (row.id && !state) continue;
			const Face &small = faces[std::max(7, int(std::round(7.2 * scale)))];
			Line hp_line;
			hp_line.number(small, std::llround(state ? double(state->get(health_value)) : row.current));
			hp_line.append(small, 11); hp_line.append(small, 10); hp_line.append(small, 11);
			hp_line.number(small, std::llround(state ? double(state->get(health_max)) : row.maximum));
			const Vector2 p(row.origin.x + 20.5 * scale + (71 * scale - std::ceil(hp_line.width)) * .5,
					row.origin.y + 6.25 * scale + 4 * scale + small.ascent * .36);
			write_line(hp_line, small, p + Vector2(-.6, 0), Color(0,0,0,.85));
			write_line(hp_line, small, p + Vector2(.8, .8), Color(0,0,0,.95));
			write_line(hp_line, small, p, text);
			++value_lines;
		}
		return geometry(4);
	}
	Vector2i atlas_counts() const { return Vector2i(int(letters.size()), value_lines); }
	void reset_font() {
		atlas_ready = false;
		for (auto &n : ascent) n = 0;
		for (auto &row : digit_width) for (auto &w : row) w = 0;
	}
	// A draw submission is synchronous. Snapshot the camera once for
	// every row in this pass. Culling uses the camera node's near plane,
	// while the camera transform includes its horizontal/vertical offsets.
	struct HudView {
		Transform3D view;
		Projection projection;
		Vector3 eye, forward;
		Vector2 size;
		real_t near_plane;
		explicit HudView(Camera3D *camera) {
			const auto pose = camera->get_global_transform();
			eye = pose.origin;
			forward = -pose.basis.get_column(2).normalized();
			near_plane = camera->get_near();
			view = camera->get_camera_transform().affine_inverse();
			projection = camera->get_camera_projection();
			size = camera->get_viewport()->get_visible_rect().size;
		}
		bool project(const Vector3 &point, const Rect2 &clip, Vector2 &screen) const {
			if (forward.dot(point - eye) < near_plane) return false;
			const Vector3 local = view.xform(point);
			const Vector4 p = projection.xform(Vector4(local.x, local.y, local.z, 1));
			if (p.w == 0) return false;
			screen = Vector2((p.x / p.w * .5f + .5f) * size.x, (-p.y / p.w * .5f + .5f) * size.y);
			return clip.has_point(screen);
		}
	};
	// Dictionary order is UI overlap order. Only retain IDs and geometry.
	void project(Camera3D *camera, Rect2 rect, const Dictionary &states, const Ref<TDSpatialQuery> &spatial,
			Array enemies, Array allies) {
		if (!camera) return;
		const HudView view(camera);
		const Vector3 eye = view.eye;
		const Array ids = states.keys();
		for (int i = 0; i < ids.size(); ++i) {
			const int64_t id = ids[i];
			const Variant &value = states[id];
			auto *state = value.get_validated_object();
			if (!state) continue;
			const int64_t packed = state->get(features);
			const int flags = int(packed & 15);
			if (!(flags & 1)) continue;
			if (flags & 2) { allies.append(id); continue; }
			auto *actor = Object::cast_to<Node3D>(ObjectDB::get_instance(id));
			if (!actor || !actor->is_visible() || !actor->is_inside_tree()) continue;
			Transform3D pose;
			const bool bound = spatial.is_valid() && spatial->read_transform(id, pose);
			const Variant node = actor->get(anchor);
			auto *head = Object::cast_to<Node3D>(node.get_validated_object());
			Vector3 point;
			if (head && head->is_inside_tree()) {
				point = head->get_global_position();
				if (bound) point = pose.xform(actor->to_local(point));
				else {
					pose = actor->call(get_pose);
					if (pose != actor->get_global_transform()) point = pose.xform(actor->to_local(point));
				}
			} else {
				if (!bound) pose = actor->call(get_pose);
				point = pose.origin + Vector3(0, double(actor->get(height)), 0);
			}
			Vector2 screen;
			if (!view.project(point, rect, screen)) continue;
			const double scale = std::clamp(21. / std::max(1., double(eye.distance_to(point))), 0.78, 1.02);
			const Vector2 origin = (screen - Vector2(48, 20) * scale).round();
			const Color tint = flags & 4 ? Color(1.06,1.04,0.98,1) : Color(1,1,1,1);
			add_bar(origin, scale, tint, state->get(hp), state->get(lag));
			labels.push_back({id, origin, scale, flags, packed >> 4});
			enemies.append(value);
		}
	}
	bool set_world_level(const Ref<TDCombatWorld> &world, int64_t handle, int64_t value) {
		if (!world.is_valid() || !world->is_node_free(handle)) return false;
		state_for(handle).level = value;
		return true;
	}
	int project_world(const Ref<TDCombatWorld> &world, Camera3D *camera, Rect2 rect, double delta,
			int64_t hovered, const PackedInt64Array &selected, const PackedFloat32Array &anchors) {
		if (!camera || !world.is_valid()) return 0;
		const auto &t = world->data();
		const HudView view(camera);
		const Vector3 eye = view.eye;
		visible_rows.clear();
		if (world_states.size() < t.hp.size()) world_states.resize(t.hp.size());
		for (int i = 0; i < selected.size(); ++i) {
			if (world->is_node_free(selected[i])) state_for(selected[i]).focused = true;
		}
		for (td::Row i : t.units.rows()) {
			if ((t.flags[i] & (td::ALIVE | td::HAS_PROXY)) != td::ALIVE || !t.definition[i]) continue;
			const auto h = t.units.at(i);
			auto &s = state_for(h);
			s.focused |= hovered == h;
			const double ratio = std::clamp(t.hp[i] / std::max(.001, t.stat[td::MAX_HP][i]), 0., 1.);
			const double step = std::max(0., delta) * .7;
			s.trail = std::clamp(ratio, s.trail - step, s.trail + step);
			if (s.focused || (t.flags[i] & td::WOUNDED) || t.hp[i] < t.stat[td::MAX_HP][i] - .05
					|| (t.stat[td::MAX_MANA][i] > 0 && t.mana[i] < t.stat[td::MAX_MANA][i] - .05))
				visible_rows.push_back(i);
		}
		// Dense slot order changes on removal. Preserve painter order, even
		// when a new enemy reuses a lower slot in the same tick.
		std::sort(visible_rows.begin(), visible_rows.end(), [&](td::Row a, td::Row b) { return t.birth[a] < t.birth[b]; });
		int count = 0;
		for (td::Row i : visible_rows) {
			auto &s = world_states[i];
			const bool focused = s.focused;
			s.focused = false;
			const auto id = t.definition[i] - 1;
			const Vector3 point(t.x[i], t.y[i] + (id < anchors.size() ? anchors[id] : 1.5f), t.z[i]);
			Vector2 screen;
			if (!view.project(point, rect, screen)) continue;
			const double scale = std::clamp(21. / std::max(1., double(eye.distance_to(point))), 0.78, 1.02);
			const Vector2 origin = (screen - Vector2(48, 20) * scale).round();
			const Color tint = focused ? Color(1.06,1.04,0.98,1) : Color(1,1,1,1);
			const int flags = 1 | (focused ? 4 : 0) | (t.flags[i] & (td::ELITE | td::BOSS) ? 8 : 0);
			add_bar(origin, scale, tint, t.hp[i] / std::max(.001, t.stat[td::MAX_HP][i]), s.trail);
			labels.push_back({0, origin, scale, flags, s.level, t.hp[i], t.stat[td::MAX_HP][i]});
			++count;
		}
		return count;
	}
	void draw_labels(RID canvas, const Ref<Font> &font, const Dictionary &states, bool compact) {
		if (font.is_null()) return;
		for (const auto &row : labels) {
			auto *state = row.id ? states[row.id].get_validated_object() : nullptr;
			if (row.id && !state) continue;
			const double scale = row.scale;
			const int size = std::clamp(int(std::round(10.8 * scale)), 8, 11);
			const String label = state ? String(state->get(level)) : String::num_int64(row.level);
			if (!ascent[size]) ascent[size] = font->get_ascent(size);
			const Vector2 center = row.origin + Vector2(11.75, 10) * scale;
			if (label.length() == 1 && label[0] >= '0' && label[0] <= '9') {
				double &w = digit_width[size][label[0] - '0'];
				if (!w) w = font->get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x;
				const Vector2 p = center + Vector2(-w * .5, ascent[size] * .36);
				font->draw_char(canvas, p + Vector2(.8, 1), label[0], size, shadow);
				font->draw_char(canvas, p, label[0], size, badge);
			} else {
				const double w = font->get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x;
				const Vector2 p(double(center.x) - w * .5, double(center.y) + ascent[size] * .36);
				font->draw_string(canvas, p + Vector2(.8, 1), label, HORIZONTAL_ALIGNMENT_LEFT, -1, size, shadow);
				font->draw_string(canvas, p, label, HORIZONTAL_ALIGNMENT_LEFT, -1, size, badge);
			}
			if (!compact || (row.flags & 12)) {
				const int fs = std::max(7, int(std::round(7.2 * scale)));
				const String line = state ? String(state->get(numbers)) : String::num_int64(std::llround(row.current))
						+ " / " + String::num_int64(std::llround(row.maximum));
				if (!ascent[fs]) ascent[fs] = font->get_ascent(fs);
				const double w = font->get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x;
				const Vector2 p(row.origin.x + 20.5 * scale + (71 * scale - w) * .5,
						row.origin.y + 6.25 * scale + 4 * scale + ascent[fs] * .36);
				font->draw_string(canvas, p + Vector2(-.6, 0), line, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(0,0,0,.85));
				font->draw_string(canvas, p + Vector2(.8, .8), line, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color(0,0,0,.95));
				font->draw_string(canvas, p, line, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, text);
			}
		}
	}
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("reset"), &TDHudGeometry::reset);
		ClassDB::bind_method(D_METHOD("add_bar", "origin", "scale", "tint", "ratio", "lag"), &TDHudGeometry::add_bar);
		ClassDB::bind_method(D_METHOD("geometry", "pass_index"), &TDHudGeometry::geometry);
		ClassDB::bind_method(D_METHOD("project", "camera", "rect", "states", "spatial", "enemies", "allies"), &TDHudGeometry::project);
		ClassDB::bind_method(D_METHOD("project_world", "world", "camera", "rect", "delta", "hovered", "selected", "anchors"), &TDHudGeometry::project_world);
		ClassDB::bind_method(D_METHOD("set_world_level", "world", "handle", "value"), &TDHudGeometry::set_world_level);
		ClassDB::bind_method(D_METHOD("draw_labels", "canvas", "font", "states", "compact"), &TDHudGeometry::draw_labels);
		ClassDB::bind_method(D_METHOD("reset_font"), &TDHudGeometry::reset_font);
		ClassDB::bind_method(D_METHOD("install_atlas", "metrics", "cell", "sample", "pixels"), &TDHudGeometry::install_atlas);
		ClassDB::bind_method(D_METHOD("label_geometry", "states", "compact"), &TDHudGeometry::label_geometry);
		ClassDB::bind_method(D_METHOD("atlas_counts"), &TDHudGeometry::atlas_counts);
	}
public:
	void reset() {
		base.clear(); trail.clear(); health.clear(); bevel.clear(); labels.clear();
		letters.clear(); value_lines = 0;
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
		if (pass_index < 0 || pass_index > 4) return result;
		const auto &rows = pass_index == 0 ? base : pass_index == 1 ? trail : pass_index == 2 ? health : pass_index == 3 ? bevel : letters;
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
			uv[j] = Vector2(q.u0,q.v0); uv[j+1] = Vector2(q.u,q.v0);
			uv[j+2] = Vector2(q.u,q.v); uv[j+3] = Vector2(q.u0,q.v);
			for (int k = 0; k < 4; ++k) c[j+k] = q.color;
			for (int offset : {0,1,2,0,2,3}) *idx++ = j + offset;
		}
		result.append(indices); result.append(positions); result.append(colors); result.append(uvs);
		return result;
	}
};
} // namespace godot
