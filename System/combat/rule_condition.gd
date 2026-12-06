class_name RuleCondition
extends Resource

enum Kind {
	TARGET_HAS_TAG,
	TARGET_SHELL_BROKEN,
	EVENT_STREAK_EQUALS,
	BUFF_HAS_TAG,
	MIN_AFFECTED_COUNT,
	SOURCE_FOCUS_FULL,
	NOT_FROM_ULT,
	TARGET_IS_ELITE_OR_BOSS,
	ATTACK_ROUND_MULTIPLE,
	IS_CRITICAL,
	TARGET_HP_BELOW_RATIO,
	TARGET_HAS_BUFF_GROUP,
	TARGET_CURSE_COUNT_AT_LEAST,
	IS_SPELL_CRITICAL,
	TARGET_IS_SLOWED,
}

@export var kind: Kind = Kind.TARGET_HAS_TAG
@export var tag_value: StringName = &""
@export var int_value: int = 0
@export var bool_value: bool = true
@export var float_value: float = 0.3


func evaluate(payload: CombatEventPayload, _owner: Object = null) -> bool:
	if payload == null:
		return false
	match kind:
		Kind.TARGET_IS_SLOWED:
			return is_instance_valid(payload.target) and float(payload.target.move_speed) < float(payload.target.base_move_speed)
		Kind.TARGET_HAS_TAG:
			if not is_instance_valid(payload.target):
				return false
			var target_tags: Variant = payload.target.get(&"synergy_tags")
			if target_tags is Array and tag_value in target_tags:
				return true
			var clazz: Variant = payload.target.get(&"clazz")
			if clazz != null:
				var res_tags: Variant = clazz.get(&"tags")
				if res_tags is Array and tag_value in res_tags:
					return true
			return false
		Kind.TARGET_SHELL_BROKEN:
			if payload.damage_result != null and "shell_broken" in payload.damage_result:
				return bool(payload.damage_result.shell_broken) == bool_value
			if is_instance_valid(payload.target):
				var shell: Variant = payload.target.get(&"armor_shell_remaining")
				return (shell != null and float(shell) <= 0.0) == bool_value
			return false
		Kind.EVENT_STREAK_EQUALS:
			return int(payload.meta.get("streak", 0)) == int_value
		Kind.BUFF_HAS_TAG:
			var tags: Variant = payload.meta.get("tags", [])
			return tags is Array and tag_value in tags
		Kind.MIN_AFFECTED_COUNT:
			return int(payload.meta.get("affected_count", 0)) >= int_value
		Kind.SOURCE_FOCUS_FULL:
			if not is_instance_valid(payload.source):
				return false
			var rt: Variant = payload.source.get(&"runtime")
			var focused: bool = rt != null and float(rt.focus_elapsed) >= 2.0
			return focused == bool_value
		Kind.NOT_FROM_ULT:
			var from_ult: bool = bool(payload.meta.get("from_ult", false))
			if payload.damage_ctx != null:
				from_ult = from_ult or payload.damage_ctx.from_ult
			return (not from_ult) == bool_value
		Kind.TARGET_IS_ELITE_OR_BOSS:
			if not is_instance_valid(payload.target):
				return false
			var clazz: Variant = payload.target.get(&"clazz")
			if clazz == null:
				return false
			var is_boss: bool = clazz.get(&"is_boss") == true
			var pop_w: Variant = clazz.get(&"population_weight")
			var is_elite: bool = pop_w != null and int(pop_w) >= 2
			return (is_boss or is_elite) == bool_value
		Kind.ATTACK_ROUND_MULTIPLE:
			var attack_round := int(payload.meta.get("attack_round", 0))
			return attack_round > 0 and int_value > 0 and attack_round % int_value == 0
		Kind.IS_CRITICAL:
			var is_c: bool = payload.damage_ctx != null and (payload.damage_ctx.damage_type == 1 or payload.damage_ctx.damage_type == 6)
			if payload.damage_result != null and "critical" in payload.damage_result:
				is_c = is_c or bool(payload.damage_result.critical)
			return is_c == bool_value
		Kind.IS_SPELL_CRITICAL:
			var is_sc: bool = payload.damage_ctx != null and (payload.damage_ctx.damage_type == 6 or payload.damage_ctx.is_spell_crit)
			if payload.damage_result != null and "spell_critical" in payload.damage_result:
				is_sc = is_sc or bool(payload.damage_result.spell_critical)
			return is_sc == bool_value
		Kind.TARGET_HP_BELOW_RATIO:
			if not is_instance_valid(payload.target):
				return false
			var hp: Variant = payload.target.get(&"health")
			var mhp: Variant = payload.target.get(&"max_health")
			if hp == null or mhp == null or float(mhp) <= 0.0:
				return false
			return ((float(hp) / float(mhp)) <= float_value) == bool_value
		Kind.TARGET_HAS_BUFF_GROUP:
			if not is_instance_valid(payload.target) or tag_value == &"":
				return false
			var bs := _resolve_buff_service()
			var has_g: bool = bs != null and bs.has_active_group(payload.target, tag_value)
			return has_g == bool_value
		Kind.TARGET_CURSE_COUNT_AT_LEAST:
			if not is_instance_valid(payload.target):
				return false
			var bs2 := _resolve_buff_service()
			var c_cnt: int = bs2.count_distinct_curse_groups(payload.target) if bs2 != null else 0
			return c_cnt >= int_value
	return false


func _resolve_buff_service() -> BuffService:
	var loop := Engine.get_main_loop()
	if loop is SceneTree:
		var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		if is_instance_valid(su) and su.get(&"buff_system") != null:
			return su.get(&"buff_system").get(&"buff_service") as BuffService
	return null
