class_name Campaign20WaveFactory
extends RefCounted

const ContentRegistryScript = preload("res://System/combat/content_registry.gd")
const DEFAULT_CAMPAIGN_ID := &"stage_01_campaign_20"


static func get_campaign_definition(campaign_id: StringName = DEFAULT_CAMPAIGN_ID) -> Resource:
	return ContentRegistryScript.get_campaign(campaign_id)


static func build_eastern_tower_roster(campaign_id: StringName = DEFAULT_CAMPAIGN_ID) -> Dictionary:
	var roster: Dictionary = {}
	var camp: Resource = ContentRegistryScript.get_campaign(campaign_id)
	if camp != null:
		var towers: Array = camp.get(&"towers")
		for t in towers:
			if t is TurretResource:
				roster[StringName((t as TurretResource).clz_name)] = t
		if not roster.is_empty():
			return roster
	return ContentRegistryScript.get_towers()


static func build_western_boss_roster(campaign_id: StringName = DEFAULT_CAMPAIGN_ID) -> Dictionary:
	var bosses: Dictionary = {}
	var camp: Resource = ContentRegistryScript.get_campaign(campaign_id)
	if camp != null:
		var boss_list: Array = camp.get(&"bosses")
		for b in boss_list:
			if b is EnemyResource:
				bosses[StringName((b as EnemyResource).clz_name)] = b
		if not bosses.is_empty():
			return bosses
	return ContentRegistryScript.get_bosses()


static func build_20_wave_campaign(
	enemy_model_path: PackedScene = null,
	boss_model_path: PackedScene = null,
	campaign_id: StringName = DEFAULT_CAMPAIGN_ID
) -> Array[WaveResource]:
	var camp: Resource = ContentRegistryScript.get_campaign(campaign_id)
	var result: Array[WaveResource] = []
	if camp == null:
		return result
	var src_waves: Array = camp.get(&"waves")
	var settings: Dictionary = ItemSystem.Balance.section("waves").get(String(campaign_id), {})
	for raw_w in src_waves:
		if not (raw_w is WaveResource):
			continue
		var patch: Dictionary = settings.get(str(result.size() + 1), {})
		if enemy_model_path == null and boss_model_path == null and patch.is_empty():
			result.append(raw_w as WaveResource)
		else:
			# Clone wave/spawner/enemy definitions when callers inject custom scene overrides,
			# keeping static .tres definitions in ContentRegistry immutable.
			var w_copy: WaveResource = (raw_w as WaveResource).duplicate(false) as WaveResource
			w_copy.start_delay = float(patch.get("start_delay", w_copy.start_delay))
			w_copy.next_wave_delay = float(patch.get("next_wave_delay", w_copy.next_wave_delay))
			var sp_copies: Array[EnemySpawnerResource] = []
			for sp in (raw_w as WaveResource).enemy_spawner_resource:
				if sp == null:
					continue
				var sp_copy: EnemySpawnerResource = sp.duplicate(false) as EnemySpawnerResource
				sp_copy.enemy_amount = maxi(1, roundi(sp_copy.enemy_amount * float(patch.get("count_scale", 1.0))))
				if sp.enemy_resource != null:
					var e_copy: EnemyResource = sp.enemy_resource.duplicate(false) as EnemyResource
					e_copy.max_health *= float(patch.get("health_scale", 1.0))
					if e_copy.is_boss and boss_model_path != null:
						e_copy.model_path = boss_model_path
					elif not e_copy.is_boss and enemy_model_path != null:
						e_copy.model_path = enemy_model_path
					sp_copy.enemy_resource = e_copy
				sp_copies.append(sp_copy)
			w_copy.enemy_spawner_resource = sp_copies
			result.append(w_copy)
	return result
