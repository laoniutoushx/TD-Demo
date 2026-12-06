class_name SaveProfileService
extends RefCounted

const DEFAULT_UNLOCKED_TOWERS: Array[String] = [
	"zhu_xian_crossbow",
	"jiu_xiao_thunder",
	"zhen_yue_cannon",
	"nan_ming_furnace",
	"xuan_ming_array",
	"tai_ji_stele",
	"ba_gua_aura",
	"ju_bao_shrine",
]

var save_dir: String = "user://saves"
var active_slot_id: int = 1
var profile: Dictionary = {}


func _init(custom_dir: String = "") -> void:
	if not custom_dir.is_empty():
		save_dir = custom_dir
	DirAccess.make_dir_recursive_absolute(save_dir)
	load_slot(active_slot_id)


func _slot_path(slot_id: int) -> String:
	return "%s/slot_%d.json" % [save_dir, slot_id]


const SCHEMA_VERSION: int = 1
const MAX_STASH_SIZE: int = 24
const MAX_LOADOUT_SLOTS: int = 2


func _default_profile(slot_id: int, p_name: String = "") -> Dictionary:
	return {
		"schema_version": SCHEMA_VERSION,
		"slot_id": slot_id,
		"profile_name": p_name if not p_name.is_empty() else "档案 %d" % slot_id,
		"unlocked_towers": DEFAULT_UNLOCKED_TOWERS.duplicate(),
		"unlocked_stages": [1],
		"achievements": [],
		"stash_items": [],
		"total_kills": 0,
		"total_clears": 0,
	}


func _sanitize_profile(raw: Dictionary, slot_id: int) -> Dictionary:
	var def := _default_profile(slot_id)
	var out := def.duplicate(true)
	out["schema_version"] = int(raw.get("schema_version", SCHEMA_VERSION))
	out["slot_id"] = slot_id
	if raw.get("profile_name") is String and not str(raw["profile_name"]).is_empty():
		out["profile_name"] = str(raw["profile_name"])
	if raw.get("unlocked_towers") is Array:
		var t_arr: Array = []
		for t in raw["unlocked_towers"]:
			if t is String or t is StringName:
				t_arr.append(str(t))
		for base_t in DEFAULT_UNLOCKED_TOWERS:
			if not (base_t in t_arr):
				t_arr.append(base_t)
		out["unlocked_towers"] = t_arr
	if raw.get("unlocked_stages") is Array:
		var s_arr: Array = []
		for s in raw["unlocked_stages"]:
			if s is int or s is float:
				s_arr.append(int(s))
		if not (1 in s_arr):
			s_arr.append(1)
		out["unlocked_stages"] = s_arr
	if raw.get("achievements") is Array:
		var a_arr: Array = []
		for a in raw["achievements"]:
			if a is String or a is StringName:
				a_arr.append(str(a))
		out["achievements"] = a_arr
	if raw.get("stash_items") is Array:
		var st_arr: Array = []
		for st in raw["stash_items"]:
			if st is Dictionary:
				st_arr.append(st)
		out["stash_items"] = st_arr
	if raw.get("total_kills") is int or raw.get("total_kills") is float:
		out["total_kills"] = maxi(0, int(raw["total_kills"]))
	if raw.get("total_clears") is int or raw.get("total_clears") is float:
		out["total_clears"] = maxi(0, int(raw["total_clears"]))
	return out


func load_slot(slot_id: int) -> Dictionary:
	active_slot_id = clampi(slot_id, 1, 3)
	var path := _slot_path(active_slot_id)
	var bak_path := "%s.bak" % path
	for cand in [path, bak_path]:
		if FileAccess.file_exists(cand):
			var txt := FileAccess.get_file_as_string(cand)
			var parsed: Variant = JSON.parse_string(txt)
			if parsed is Dictionary:
				profile = _sanitize_profile(parsed as Dictionary, active_slot_id)
				return profile
	if FileAccess.file_exists(path):
		var corrupt_path := "%s.corrupt.bak" % path
		DirAccess.copy_absolute(ProjectSettings.globalize_path(path), ProjectSettings.globalize_path(corrupt_path))
	profile = _default_profile(active_slot_id)
	save_active()
	return profile


func create_or_reset_slot(slot_id: int, p_name: String = "") -> Dictionary:
	active_slot_id = clampi(slot_id, 1, 3)
	profile = _default_profile(active_slot_id, p_name)
	save_active()
	return profile


func save_active() -> bool:
	var abs_dir := ProjectSettings.globalize_path(save_dir)
	DirAccess.make_dir_recursive_absolute(abs_dir)
	var target := _slot_path(active_slot_id)
	var abs_target := ProjectSettings.globalize_path(target)
	var abs_tmp := "%s.tmp" % abs_target
	var abs_bak := "%s.bak" % abs_target
	var f := FileAccess.open(abs_tmp, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(JSON.stringify(profile, "\t"))
	f.flush()
	f.close()
	if not FileAccess.file_exists(abs_tmp):
		return false
	var had_old := FileAccess.file_exists(abs_target)
	if had_old:
		DirAccess.copy_absolute(abs_target, abs_bak)
		DirAccess.remove_absolute(abs_target)
	var err := DirAccess.rename_absolute(abs_tmp, abs_target)
	if err != OK:
		err = DirAccess.copy_absolute(abs_tmp, abs_target)
		DirAccess.remove_absolute(abs_tmp)
	if err != OK:
		if had_old and FileAccess.file_exists(abs_bak):
			DirAccess.rename_absolute(abs_bak, abs_target)
		return false
	if FileAccess.file_exists(abs_bak):
		DirAccess.remove_absolute(abs_bak)
	return true


func is_tower_unlocked(tower_id: String) -> bool:
	var arr: Array = profile.get("unlocked_towers", DEFAULT_UNLOCKED_TOWERS)
	return tower_id in arr


func is_stage_unlocked(stage_id: int) -> bool:
	var arr: Array = profile.get("unlocked_stages", [1])
	return stage_id in arr or float(stage_id) in arr


func unlock_tower(tower_id: String) -> bool:
	var arr: Array = profile.get("unlocked_towers", DEFAULT_UNLOCKED_TOWERS.duplicate())
	if tower_id in arr:
		return false
	arr.append(tower_id)
	profile["unlocked_towers"] = arr
	return true


func unlock_stage(stage_id: int) -> bool:
	var arr: Array = profile.get("unlocked_stages", [1])
	if stage_id in arr or float(stage_id) in arr:
		return false
	arr.append(stage_id)
	profile["unlocked_stages"] = arr
	return true


func grant_achievement(ach_id: String) -> bool:
	var arr: Array = profile.get("achievements", [])
	if ach_id in arr:
		return false
	arr.append(ach_id)
	profile["achievements"] = arr
	return true


static func serialize_item_resource(item_res: Resource) -> Dictionary:
	if item_res == null:
		return {}
	var affixes: Variant = item_res.get(&"random_affixes")
	var stat_lv: Variant = item_res.get(&"stat_per_level")
	return {
		"code": str(item_res.get(&"code")),
		"title": str(item_res.get(&"title")),
		"desc": str(item_res.get(&"desc")),
		"rarity_tier": int(item_res.get(&"rarity_tier")) if item_res.get(&"rarity_tier") != null else 0,
		"random_affixes": (affixes as Dictionary).duplicate(true) if affixes is Dictionary else {},
		"is_growth_equip": bool(item_res.get(&"is_growth_equip")),
		"equip_level": int(item_res.get(&"equip_level")),
		"equip_exp": float(item_res.get(&"equip_exp")),
		"equip_kills": int(item_res.get(&"equip_kills")),
		"equip_max_level": int(item_res.get(&"equip_max_level")) if item_res.get(&"equip_max_level") != null else 10,
		"stat_per_level": (stat_lv as Dictionary).duplicate(true) if stat_lv is Dictionary else {},
		"element_affinity_bonuses": (item_res.get(&"element_affinity_bonuses") as Dictionary).duplicate(true) if item_res.get(&"element_affinity_bonuses") is Dictionary else {},
		"consumable_level_up_amount": int(item_res.get(&"consumable_level_up_amount")) if item_res.get(&"consumable_level_up_amount") != null else 0,
		"guaranteed_crit_interval": int(item_res.get(&"guaranteed_crit_interval")) if item_res.get(&"guaranteed_crit_interval") != null else 0,
		"growth_recipe_id": str(item_res.get(&"code")),
	}


static func deserialize_item_resource(raw: Dictionary) -> ItemResource:
	var out := ItemResource.new()
	var code_str := str(raw.get("code", ""))
	if code_str == "healing_potion":
		return preload("res://Content/items/healing_potion.tres").duplicate() as ItemResource
	if code_str == "level_up_elixir":
		return preload("res://Content/items/level_up_elixir.tres").duplicate() as ItemResource
	if code_str == "enlightenment_tome":
		return preload("res://Content/items/enlightenment_tome.tres").duplicate() as ItemResource
	if not code_str.is_empty():
		var reg = load("res://System/combat/content_registry.gd")
		var rec: Resource = reg.get_legendary_item_recipe(StringName(code_str)) if reg != null else null
		if rec != null:
			out.title = str(rec.get(&"title"))
			out.desc = str(rec.get(&"desc"))
			out.rarity_tier = 5
			out.is_growth_equip = true
			out.equip_max_level = int(rec.get(&"equip_max_level"))
			var rec_affixes: Variant = rec.get(&"affixes")
			if rec_affixes is Dictionary:
				out.random_affixes = (rec_affixes as Dictionary).duplicate()
			var rec_spl: Variant = rec.get(&"stat_per_level")
			if rec_spl is Dictionary:
				out.stat_per_level = (rec_spl as Dictionary).duplicate()
			var rec_eab: Variant = rec.get(&"element_affinity_bonuses")
			if rec_eab is Dictionary:
				out.element_affinity_bonuses = (rec_eab as Dictionary).duplicate()
			out.guaranteed_crit_interval = int(rec.get(&"guaranteed_crit_interval"))
			var src_mods: Variant = rec.get(&"unique_modifiers")
			if src_mods is Array:
				var umods: Array[AttributeModifierDef] = []
				for um in src_mods:
					if um is AttributeModifierDef:
						umods.append(um)
				out.unique_modifiers = umods
			var b: Variant = rec.get(&"modifier_bundle")
			if b is ModifierBundle:
				out.modifier_bundle = b as ModifierBundle
	out.code = code_str
	if raw.has("title") and not str(raw["title"]).is_empty():
		out.title = str(raw["title"])
	if raw.has("desc") and not str(raw["desc"]).is_empty():
		out.desc = str(raw["desc"])
	if raw.has("rarity_tier"):
		out.rarity_tier = int(raw["rarity_tier"])
	if raw.get("random_affixes") is Dictionary and not (raw["random_affixes"] as Dictionary).is_empty():
		out.random_affixes = (raw["random_affixes"] as Dictionary).duplicate(true)
	if raw.has("is_growth_equip"):
		out.is_growth_equip = bool(raw["is_growth_equip"])
	if raw.has("equip_max_level") and int(raw["equip_max_level"]) > 0:
		out.equip_max_level = int(raw["equip_max_level"])
	if raw.get("element_affinity_bonuses") is Dictionary and not (raw["element_affinity_bonuses"] as Dictionary).is_empty():
		out.element_affinity_bonuses = (raw["element_affinity_bonuses"] as Dictionary).duplicate(true)
	if raw.has("consumable_level_up_amount"):
		out.consumable_level_up_amount = int(raw["consumable_level_up_amount"])
	out.equip_level = clampi(int(raw.get("equip_level", 1)), 1, maxi(1, out.equip_max_level))
	out.equip_exp = maxf(0.0, float(raw.get("equip_exp", 0.0)))
	out.equip_kills = maxi(0, int(raw.get("equip_kills", 0)))
	if raw.get("stat_per_level") is Dictionary and not (raw["stat_per_level"] as Dictionary).is_empty():
		out.stat_per_level = (raw["stat_per_level"] as Dictionary).duplicate(true)
	if raw.has("guaranteed_crit_interval") and int(raw["guaranteed_crit_interval"]) > 0:
		out.guaranteed_crit_interval = int(raw["guaranteed_crit_interval"])
	return out


func get_stash_items() -> Array:
	return (profile.get("stash_items", []) as Array).duplicate(true)


func can_add_stash_item() -> bool:
	return (profile.get("stash_items", []) as Array).size() < MAX_STASH_SIZE


func add_stash_item(item_res: Resource) -> void:
	if item_res == null:
		return
	var stash: Array = profile.get("stash_items", [])
	stash.append(serialize_item_resource(item_res))
	profile["stash_items"] = stash


func stash_item_and_save(item_res: Resource) -> bool:
	if item_res == null or not can_add_stash_item():
		return false
	var prev_profile := profile.duplicate(true)
	add_stash_item(item_res)
	if not save_active():
		profile = prev_profile
		return false
	return true


func remove_stash_item_and_save(index: int) -> bool:
	var stash: Array = profile.get("stash_items", [])
	if index < 0 or index >= stash.size():
		return false
	var prev_profile := profile.duplicate(true)
	stash.remove_at(index)
	profile["stash_items"] = stash
	if not save_active():
		profile = prev_profile
		return false
	return true


func withdraw_stash_indices_and_save(indices: Array) -> Array[ItemResource]:
	var stash: Array = profile.get("stash_items", [])
	var clean: Array[int] = []
	for raw_idx in indices:
		var idx := int(raw_idx)
		if idx >= 0 and idx < stash.size() and not (idx in clean):
			clean.append(idx)
			if clean.size() >= MAX_LOADOUT_SLOTS:
				break
	if clean.is_empty():
		return []
	clean.sort()
	var prev_profile := profile.duplicate(true)
	var out: Array[ItemResource] = []
	for idx in clean:
		var entry: Variant = stash[idx]
		if entry is Dictionary:
			out.append(deserialize_item_resource(entry as Dictionary))
	for k in range(clean.size() - 1, -1, -1):
		stash.remove_at(clean[k])
	profile["stash_items"] = stash
	if not save_active():
		profile = prev_profile
		return []
	return out


func record_stage_clear(stage_id: int, kills: int, campaign_def: Resource = null) -> Dictionary:
	var prev_profile := profile.duplicate(true)
	profile["total_clears"] = int(profile.get("total_clears", 0)) + 1
	profile["total_kills"] = int(profile.get("total_kills", 0)) + maxi(0, kills)
	var rewards := {
		"unlocked_towers": [],
		"unlocked_stages": [],
		"achievements": [],
		"saved": false,
	}
	var camp: Resource = campaign_def
	if camp == null:
		var reg = load("res://System/combat/content_registry.gd")
		if reg != null:
			camp = reg.get_campaign_by_stage(stage_id)
	if camp != null:
		var unlock_towers: Variant = camp.get(&"first_clear_unlock_towers")
		if unlock_towers is Array:
			for raw_tid in unlock_towers:
				var tid := str(raw_tid)
				if not tid.is_empty() and unlock_tower(tid):
					rewards["unlocked_towers"].append(tid)
		var explicit_stages: Variant = camp.get(&"unlock_stage_ids")
		if explicit_stages is Array and not (explicit_stages as Array).is_empty():
			for raw_sid in explicit_stages:
				var target_sid := int(raw_sid)
				if target_sid >= 1 and unlock_stage(target_sid):
					rewards["unlocked_stages"].append(target_sid)
		elif camp.get(&"unlock_next_stage") == null or bool(camp.get(&"unlock_next_stage")):
			if unlock_stage(stage_id + 1):
				rewards["unlocked_stages"].append(stage_id + 1)
		var ach_id := str(camp.get(&"first_clear_achievement_id"))
		if not ach_id.is_empty() and grant_achievement(ach_id):
			var ach_title := str(camp.get(&"first_clear_achievement_title"))
			rewards["achievements"].append(ach_title if not ach_title.is_empty() else ach_id)
	else:
		if unlock_stage(stage_id + 1):
			rewards["unlocked_stages"].append(stage_id + 1)
	if int(profile["total_kills"]) >= 100 and grant_achievement("slayer_100"):
		rewards["achievements"].append("百战破敌")
	var saved := save_active()
	if not saved:
		profile = prev_profile
		return {"unlocked_towers": [], "unlocked_stages": [], "achievements": [], "saved": false}
	rewards["saved"] = true
	return rewards
