class_name TargetSelector
extends Resource

@export var team: CombatTypes.TeamFilter = CombatTypes.TeamFilter.ENEMY
@export var exclude_source: bool = true
@export var require_alive: bool = true
@export var required_tags: Array[StringName] = []
@export var max_targets: int = 0


func matches(source_team: int, source_id: int, candidate: Object) -> bool:
	if not is_instance_valid(candidate):
		return false
	if exclude_source and candidate.get_instance_id() == source_id:
		return false
	if require_alive and candidate.has_method(&"is_alive") and not candidate.call(&"is_alive"):
		return false

	var cand_team_val: Variant = candidate.get(&"player_owner_idx")
	if cand_team_val == null:
		cand_team_val = candidate.get(&"player_group")
	if cand_team_val != null and team != CombatTypes.TeamFilter.ANY:
		var cand_team: int = int(cand_team_val)
		if team == CombatTypes.TeamFilter.ENEMY and cand_team == source_team:
			return false
		if team == CombatTypes.TeamFilter.ALLY and cand_team != source_team:
			return false

	if not required_tags.is_empty():
		var cand_tags: Variant = candidate.get(&"tags")
		var syn_tags: Variant = candidate.get(&"synergy_tags")
		var clazz: Variant = candidate.get(&"clazz")
		var res_tags: Variant = clazz.get(&"tags") if clazz != null else null
		for tag in required_tags:
			var has_tag: bool = (cand_tags is Array and tag in cand_tags) \
				or (syn_tags is Array and tag in syn_tags) \
				or (res_tags is Array and tag in res_tags)
			if not has_tag:
				return false

	return true


func select(source: Object, candidates: Array) -> Array:
	var result: Array = []
	var source_team := 0
	var source_id := 0
	if is_instance_valid(source):
		source_id = source.get_instance_id()
		var st: Variant = source.get(&"player_owner_idx")
		if st == null:
			st = source.get(&"player_group")
		if st != null:
			source_team = int(st)
	for cand in candidates:
		if matches(source_team, source_id, cand):
			result.append(cand)
			if max_targets > 0 and result.size() >= max_targets:
				break
	return result
