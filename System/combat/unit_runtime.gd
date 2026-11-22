extends RefCounted

var session_id := 0
var instance_id := 0

var armor_shell_remaining := 0.0
var shield_remaining := 0.0
var health := 0.0
var temporary_shields: Dictionary[int, float] = {}
var shield_expiry: Dictionary[int, Callable] = {}
var legacy_critical_rolls: Dictionary[int, ProbabilityController] = {}
var legacy_critical_multipliers: Dictionary[int, float] = {}
var legacy_evasion_rolls: Dictionary[int, ProbabilityController] = {}


func absorb_temporary_shield_damage(amount: float) -> float:
	var remaining := amount
	for id in temporary_shields.keys():
		if remaining <= 0.0:
			break
		var spent := minf(temporary_shields[id], remaining)
		remaining -= spent
		temporary_shields[id] -= spent
		if temporary_shields[id] <= 0.0:
			temporary_shields.erase(id)
			var expiry: Callable = shield_expiry.get(id, Callable())
			if expiry.is_valid():
				expiry.call_deferred()
	return amount - remaining

var upgrade_tier := 0
var paid_feathers := 0
var attack_counter := 0
var focus_target_id := 0
var focus_elapsed := 0.0
var wave_flags: Dictionary[StringName, int] = {}


func reset_wave_flags() -> void:
	wave_flags.clear()
