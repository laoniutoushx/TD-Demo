#pragma once
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/variant/packed_float64_array.hpp>
#include <cmath>
#include <algorithm>

namespace godot {
// One reusable numeric emitter per script batch. The script owns rule
// admission and source snapshots, the emitter owns the span wire layout.
// No object reflection and no RNG during compilation.
class TDDamageEmission : public RefCounted {
	GDCLASS(TDDamageEmission, RefCounted)
	struct Source {
		int category;
		double amount, outgoing, penetration, floor, shell, elite;
		bool bypass;
	} source{};
	struct Rolls {
		double chance, multiplier, hit;
		bool pierce;
	} rolls{};
	bool armed = false, rolled = false;
protected:
	static void _bind_methods() {
		ClassDB::bind_method(D_METHOD("projectile","matrix","element","amount","outgoing","pen","floor","shell","elite","hit"), &TDDamageEmission::projectile);
		ClassDB::bind_method(D_METHOD("source_hit","category","amount","outgoing","penetration","floor","shell","elite","bypass"), &TDDamageEmission::source_hit);
		ClassDB::bind_method(D_METHOD("roll_policy","chance","multiplier","hit","pierce"), &TDDamageEmission::roll_policy);
		ClassDB::bind_method(D_METHOD("compile_span","matrix","element","affinity","power","card","tide","melt"), &TDDamageEmission::compile_span);
	}
public:
	// Splash is a secondary unit hit. Inherit the parent's roll, but take
	// penetration, hit chance and elite bonus from the live source.
	PackedFloat64Array projectile(const PackedFloat64Array &matrix, int element, double amount,
			double outgoing, double pen, double floor, double shell, double elite, double hit) {
		source_hit(1, amount, outgoing, pen, floor, shell, elite, false);
		roll_policy(0., 1., hit, false);
		return compile_span(matrix, element, 1., 1., 1., 1., 1.);
	}
	void source_hit(int category, double amount, double outgoing, double penetration,
			double floor, double shell, double elite, bool bypass) {
		source = {category,amount,outgoing,penetration,floor,shell,elite,bypass};
		armed = category >= 1 && category <= 3;
		rolled = false;
	}
	void roll_policy(double chance, double multiplier, double hit, bool pierce) {
		rolls = {chance,multiplier,hit,pierce};
		rolled = true;
	}
	PackedFloat64Array compile_span(const PackedFloat64Array &matrix, int element, double affinity,
			double power, double card, double tide, double melt) {
		const bool ready = armed && rolled;
		armed = rolled = false;
		if (!ready || matrix.size() != 49) return {};
		PackedFloat64Array out;
		out.resize(24);
		double *p = out.ptrw();
		p[0] = source.category; p[1] = source.amount; p[2] = source.outgoing;
		p[3] = affinity * power * card; p[4] = source.penetration; p[5] = source.floor;
		p[6] = source.shell; p[7] = rolls.chance; p[8] = rolls.multiplier;
		p[9] = 0.; p[10] = 1. + std::max(0.,source.elite); p[11] = source.bypass;
		const double *row = element >= 0 && element < 7 ? matrix.ptr() + element * 7 : nullptr;
		for (int i=0; i<7; ++i) p[12+i] = row ? row[i] * affinity * power * card : p[3];
		p[19] = rolls.hit; p[20] = rolls.pierce; p[21] = tide; p[22] = melt; p[23] = 0.;
		for (int i=0; i<24; ++i) if (!std::isfinite(p[i])) return {};
		return out;
	}
};
}
