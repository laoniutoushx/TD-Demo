#pragma once
#include "combat_table.hpp"
#include <godot_cpp/classes/random_number_generator.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>

namespace godot {
// Native types are loaded after GDScript parsing. Expose named properties
// through ClassDB so callers need no static extension dependency.
#define TD_FIELD(type, field, initial) \
	type field = initial; \
	type get_##field() const { return field; } \
	void set_##field(type value) { field = value; }
#define TD_BIND(kind, field) \
	ClassDB::bind_method(D_METHOD("get_" #field), &Self::get_##field); \
	ClassDB::bind_method(D_METHOD("set_" #field, "value"), &Self::set_##field); \
	ADD_PROPERTY(PropertyInfo(Variant::kind, #field), "set_" #field, "get_" #field)
#define TD_READ(kind, field) \
	ClassDB::bind_method(D_METHOD("get_" #field), &Self::get_##field); \
	ADD_PROPERTY(PropertyInfo(Variant::kind, #field), "", "get_" #field)

class TDDamageCommand : public RefCounted {
	GDCLASS(TDDamageCommand, RefCounted)
	using Self = TDDamageCommand;
public:
	TD_FIELD(int64_t, category, 0)
	TD_FIELD(double, base, 0.)
	TD_FIELD(double, outgoing, 1.)
	TD_FIELD(double, fallback_element, 1.)
	TD_FIELD(double, penetration, 0.)
	TD_FIELD(double, armor_floor, 0.)
	TD_FIELD(double, shell_multiplier, 1.)
	TD_FIELD(double, crit_chance, 0.)
	TD_FIELD(double, crit_multiplier, 1.)
	TD_FIELD(double, percent, 0.)
	TD_FIELD(double, elite_multiplier, 1.)
	TD_FIELD(bool, bypass, false)
	TD_FIELD(double, hit_chance, -1.)
	TD_FIELD(bool, pierce_magic, false)
	TD_FIELD(double, tide, 1.)
	TD_FIELD(double, melt, 1.)
	TD_FIELD(bool, script_deity_burn, false)
	TD_FIELD(bool, percent_before_crit, false)
	TD_FIELD(double, spirit, 1.)
	TD_FIELD(PackedFloat64Array, elements, {})

	bool valid() const {
		if (category < 1 || category > 3 || fallback_element < 0 || percent < 0 || spirit < 0 ||
				tide < 0 || melt < 0 || (hit_chance < 0 && hit_chance != -1.) ||
				(elements.size() && elements.size() != 7)) return false;
		for (double x : {base, outgoing, fallback_element, penetration, armor_floor, shell_multiplier,
				crit_chance, crit_multiplier, percent, elite_multiplier, hit_chance, tide, melt, spirit})
			if (!std::isfinite(x)) return false;
		for (double x : elements) if (!std::isfinite(x) || x < 0.) return false;
		return true;
	}

	// Hold a COW reference for the entire call, including recursive callbacks.
	bool snapshot(td::Hit &hit, PackedFloat64Array &factors, const Ref<RandomNumberGenerator> &rng) const {
		if (!valid() || ((crit_chance > 0 || hit_chance >= 0) && rng.is_null())) return false;
		hit.category = td::Category(category-1);
		hit.base = base;
		hit.outgoing = outgoing;
		hit.factor = fallback_element;
		hit.penetration = penetration;
		hit.armor_floor = armor_floor;
		hit.shell_multiplier = shell_multiplier;
		hit.crit_chance = crit_chance;
		hit.crit_multiplier = crit_multiplier;
		hit.percent = percent;
		hit.elite_multiplier = elite_multiplier;
		hit.bypass = bypass;
		hit.hit_chance = hit_chance;
		hit.pierce_magic = pierce_magic;
		hit.tide = tide;
		hit.melt = melt;
		hit.script_deity_burn = script_deity_burn;
		hit.pre_percent_spirit = percent_before_crit ? spirit : -1.;
		factors = elements;
		hit.factors = factors.is_empty() ? nullptr : factors.ptr();
		return true;
	}
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("valid"), &Self::valid);
		TD_BIND(INT, category);
		TD_BIND(FLOAT, base);
		TD_BIND(FLOAT, outgoing);
		TD_BIND(FLOAT, fallback_element);
		TD_BIND(FLOAT, penetration);
		TD_BIND(FLOAT, armor_floor);
		TD_BIND(FLOAT, shell_multiplier);
		TD_BIND(FLOAT, crit_chance);
		TD_BIND(FLOAT, crit_multiplier);
		TD_BIND(FLOAT, percent);
		TD_BIND(FLOAT, elite_multiplier);
		TD_BIND(BOOL, bypass);
		TD_BIND(FLOAT, hit_chance);
		TD_BIND(BOOL, pierce_magic);
		TD_BIND(FLOAT, tide);
		TD_BIND(FLOAT, melt);
		TD_BIND(BOOL, script_deity_burn);
		TD_BIND(BOOL, percent_before_crit);
		TD_BIND(FLOAT, spirit);
		TD_BIND(PACKED_FLOAT64_ARRAY, elements);
	}
};

// A grant belongs to the first member of one contiguous submission.
// Only World can issue it. Preparing or resuming a request discards it.
struct TDObservationBatch {
	td::Handle handle{};
	int64_t session{}, proxy{};
	uint64_t revision{}, submission{};
	bool dual{}, burn{};
};

class TDDamageSpanRequest : public RefCounted {
	GDCLASS(TDDamageSpanRequest, RefCounted)
public:
	TDObservationBatch observation;
	Ref<TDDamageCommand> command;
	Ref<RandomNumberGenerator> rng;
	Array order;
	Dictionary channels;
	Vector3 origin;
	double radius = -1.;
	td::Handle exclude = 0, approved = 0;
	int start = 0, mode = 0, offset = 0;
	bool quiet = false;
	PackedFloat64Array multipliers;
	double dual_curse = 1., approved_curse = 1.;
	bool use_dual_curse = false;

	void prepare(const Ref<TDDamageCommand> &input, const Ref<RandomNumberGenerator> &random,
			const Array &members, const Dictionary &buckets) {
		observation = {};
		command = input; rng = random; order = members; channels = buckets;
		origin = Vector3(); radius = -1.; exclude = approved = 0;
		start = mode = offset = 0; quiet = false;
		use_dual_curse = false; multipliers.clear();
	}
	void area(Vector3 center, double distance, td::Handle excluded) {
		origin = center; radius = distance; exclude = excluded;
	}
	void dual_curses(double dual, double view) {
		use_dual_curse = true;
		dual_curse = dual; approved_curse = view;
	}
	void curses(const PackedFloat64Array &weights, int first) {
		multipliers = weights; offset = first;
	}
	void resume(int cursor, bool silent, td::Handle view, int options) {
		observation = {};
		start = cursor; quiet = silent; approved = view; mode = options;
	}
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("prepare","command","rng","members","channels"), &TDDamageSpanRequest::prepare);
		ClassDB::bind_method(D_METHOD("area","origin","radius","exclude"), &TDDamageSpanRequest::area);
		ClassDB::bind_method(D_METHOD("dual_curses","dual_multiplier","approved_multiplier"), &TDDamageSpanRequest::dual_curses);
		ClassDB::bind_method(D_METHOD("curses","multipliers","offset"), &TDDamageSpanRequest::curses);
		ClassDB::bind_method(D_METHOD("resume","cursor","quiet","approved","mode"), &TDDamageSpanRequest::resume);
	}
};

class TDHitVisualBuffer : public RefCounted {
	GDCLASS(TDHitVisualBuffer, RefCounted)
	struct Visual { int ordinal; td::Handle handle; double damage; int flags; };
	std::vector<Visual> rows;
public:
	void clear() { rows.clear(); }
	void append(int ordinal, td::Handle h, double damage, int flags) {
		rows.push_back({ordinal, h, damage, flags});
	}
	int size() const { return int(rows.size()); }
	int ordinal(int i) const { ERR_FAIL_INDEX_V(i,size(),-1); return rows[i].ordinal; }
	int64_t handle(int i) const { ERR_FAIL_INDEX_V(i,size(),0); return rows[i].handle; }
	double damage(int i) const { ERR_FAIL_INDEX_V(i,size(),0.); return rows[i].damage; }
	int flags(int i) const { ERR_FAIL_INDEX_V(i,size(),0); return rows[i].flags; }
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("size"), &TDHitVisualBuffer::size);
		ClassDB::bind_method(D_METHOD("ordinal","index"), &TDHitVisualBuffer::ordinal);
		ClassDB::bind_method(D_METHOD("handle","index"), &TDHitVisualBuffer::handle);
		ClassDB::bind_method(D_METHOD("damage","index"), &TDHitVisualBuffer::damage);
		ClassDB::bind_method(D_METHOD("flags","index"), &TDHitVisualBuffer::flags);
	}
};

class TDDamageSpanResult : public RefCounted {
	GDCLASS(TDDamageSpanResult, RefCounted)
	using Self = TDDamageSpanResult;
public:
	int quiet_count = 0;
	td::Handle blocked = 0, handle = 0;
	td::Result hit;
	Ref<TDHitVisualBuffer> visuals;
	TDDamageSpanResult() { visuals.instantiate(); }
	void reset() {
		quiet_count = 0; blocked = handle = 0; hit = {}; visuals->clear();
	}
	Ref<TDHitVisualBuffer> get_visuals() const { return visuals; }
	int get_quiet_count() const { return quiet_count; }
	td::Handle get_blocked() const { return blocked; }
	td::Handle get_handle() const { return handle; }
	bool get_has_hit() const { return handle != 0; }
	double get_hp() const { return hit.hp; }
	double get_shell() const { return hit.shell; }
	double get_shield() const { return hit.shield; }
	bool get_critical() const { return hit.critical; }
	bool get_broken() const { return hit.broken; }
	int64_t get_outcome() const { return hit.outcome; }
	double get_rolled() const { return hit.rolled; }
	bool get_killed() const { return hit.killed; }
protected:
	static void _bind_methods() {
		TD_READ(OBJECT, visuals);
		TD_READ(INT, quiet_count);
		TD_READ(INT, blocked);
		TD_READ(INT, handle);
		TD_READ(BOOL, has_hit);
		TD_READ(FLOAT, hp);
		TD_READ(FLOAT, shell);
		TD_READ(FLOAT, shield);
		TD_READ(BOOL, critical);
		TD_READ(BOOL, broken);
		TD_READ(INT, outcome);
		TD_READ(FLOAT, rolled);
		TD_READ(BOOL, killed);
	}
};
#undef TD_FIELD
#undef TD_BIND
#undef TD_READ
} // namespace godot
