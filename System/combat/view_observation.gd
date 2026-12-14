extends RefCounted
## Snapshot once per generation. Subsequent changes publish only their own bit.
static var bits := {}

static func bind() -> Dictionary:
	if bits.is_empty():
		if not ClassDB.class_exists(&"TDCombatWorld") or not ClassDB.class_has_integer_constant(&"TDCombatWorld", &"SPAN_VIEWS"):
			return {}
		for key in ['OBS_TEMP_SHIELD', 'OBS_DAMAGE_CB', 'OBS_LEGACY_EVASION', 'OBS_SIGNAL', 'OBS_HIT_TRAITS', 'OBS_RULE_OWNER', 'OBS_META_IMMUNE', 'SPAN_AUDIO', 'SPAN_CRIT', 'SPAN_SHELL', 'SPAN_INHERITED', 'SPAN_PRESENT', 'SPAN_CURSE', 'SPAN_VIEWS']:
			bits[key] = ClassDB.class_get_integer_constant(&"TDCombatWorld", key)
	return bits


static func mask(unit: BaseUnit, buffs: Object, rules: Object) -> int:
	var result := 0
	if not unit.runtime.temporary_shields.is_empty():
		result |= int(bits.OBS_TEMP_SHIELD)
	if not unit.take_damage_callback_list.is_empty():
		result |= int(bits.OBS_DAMAGE_CB)
	if not unit.runtime.legacy_evasion_rolls.is_empty():
		result |= int(bits.OBS_LEGACY_EVASION)
	if unit.health_changed.has_connections() or unit.hud_state_changed.has_connections():
		result |= int(bits.OBS_SIGNAL)
	if buffs.hit_traits_for_damage(unit.get_instance_id()) != 0:
		result |= int(bits.OBS_HIT_TRAITS)
	if rules.has_damage_owner(unit.get_instance_id()):
		result |= int(bits.OBS_RULE_OWNER)
	if unit.has_meta(&"invulnerable") or unit.has_meta(&"physical_immune") or unit.has_meta(&"magic_immune"):
		result |= int(bits.OBS_META_IMMUNE)
	return result
