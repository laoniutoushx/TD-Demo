extends RefCounted

const DEFAULT_PATH := "res://Content/balance_defaults.json"
const PROFILE_PATH := "user://balance_profiles/active.json"
static var scenario_options: Dictionary = {}
static var scenario_override: Dictionary = {}
static var _active: Dictionary = {}
static var _card_rank_values: Dictionary = {}


static func defaults() -> Dictionary:
	return _read(DEFAULT_PATH)


static func _read(path: String) -> Dictionary:
	if not FileAccess.file_exists(path):
		return {}
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(path))
	return data if data is Dictionary else {}


static func load_saved() -> Dictionary:
	for path in [PROFILE_PATH, PROFILE_PATH + ".previous"]:
		var profile := _read(path)
		if validate(profile).is_empty():
			return profile
	return defaults()


static func capture(profile: Dictionary = {}) -> void:
	_active = (profile if not profile.is_empty() else scenario_override if not scenario_override.is_empty() else load_saved()).duplicate(true)

	_card_rank_values.clear()
	var overrides: Dictionary = _active.get("deities", {}).get("card_overrides", {})
	for id in overrides:
		var ranks: Variant = overrides[id].get("rank_values") if overrides[id] is Dictionary else null
		if ranks is Array and not ranks.is_empty():
			_card_rank_values[StringName(id)] = ranks


static func card_rank_values(card_id: StringName, fallback: Array) -> Array:
	if _active.is_empty():
		capture()
	return _card_rank_values.get(card_id, fallback)


static func snapshot() -> Dictionary:
	if _active.is_empty():
		capture()
	return _active.duplicate(true)


static func section(key: String) -> Dictionary:
	if _active.is_empty():
		capture()
	return _active.get(key, {})


static func validate(profile: Dictionary) -> String:
	if profile.get("schema_version") != 1:
		return "配置版本须为 1"
	for key in defaults():
		if key != "schema_version" and not profile.get(key) is Dictionary:
			return "缺少参数表 %s" % key
	var economy: Dictionary = profile.economy
	for key in ["starting_wood", "wave_gold_base", "wave_gold_step", "wave_wood"]:
		if not _number(economy.get(key), 0, 100000):
			return "经济 %s 须为非负数" % key
	if not _number(economy.get("wood_reward_every", 1), 1, 40) or not _number(economy.get("sell_refund"), 0, 1):
		return "木材奖励间隔或出售返还比例无效"
	for key in ["starting_gold", "wave_overrides"]:
		if not economy.get(key, {}) is Dictionary:
			return "经济 %s 须为 JSON 对象" % key
	for amount in economy.get("starting_gold", {}).values():
		if not _number(amount, 0, 100000):
			return "开局金币须为非负数"
	for reward in economy.get("wave_overrides", {}).values():
		if not reward is Dictionary:
			return "波次经济覆盖须为 JSON 对象"
		for value in reward.values():
			if not _number(value, 0, 100000):
				return "波次经济覆盖须为非负数"
	var recovery: Dictionary = profile.recovery
	for key in ["costs", "ranges"]:
		if not recovery.get(key) is Array or recovery[key].size() != 3:
			return "回收 %s 须包含三级参数" % key
		for value in recovery[key]:
			if not (value is float or value is int) or not is_finite(float(value)) or (key == "costs" and value < 0):
				return "回收 %s 包含无效数值" % key
	if not _number(recovery.get("grace"), 0, 120) or not _number(recovery.get("flight_seconds"), 0.01, 120):
		return "回收等待或飞行时间无效"
	var drops: Dictionary = profile.drops
	if not _number(drops.get("pity_after"), 0, 10000):
		return "掉落保底次数无效"
	for key in ["normal_rate", "pity_bonus"]:
		var value: Variant = drops.get(key)
		if not (value is float or value is int) or value < 0 or value > 1:
			return "掉率 %s 须在 0 到 1 之间" % key
	for key in profile.ordinary:
		var data: Variant = profile.ordinary[key]
		if not data is Dictionary or not (data.get("step") is float or data.get("step") is int) or not (data.get("max_level") is float or data.get("max_level") is int) or data.step < 0 or data.max_level < 1:
			return "普通卡 %s 参数无效" % key
	for key in ["costs", "ranges"]:
		var values: Array = recovery[key]
		for index in values.size():
			if key == "ranges" and ((index < 2 and values[index] <= 0) or (index == 2 and values[index] != -1)):
				return "回收范围前两级须为正数，第三级须为 -1"
	for key in ["elite_rates", "boss_tiers"]:
		var values: Variant = drops.get(key)
		if not values is Array or values.size() != 3:
			return "掉落 %s 须包含三个数值" % key
		for value in values:
			if not _number(value, 0, 1 if key == "elite_rates" else 5):
				return "掉落 %s 包含无效范围" % key
	for key in ["normal_weights", "elite_weights"]:
		var tiers: Variant = drops.get(key, {})
		if not tiers is Dictionary:
			return "掉落品质权重须按波次填写"
		for wave in tiers:
			var values: Variant = tiers[wave]
			if not String(wave).is_valid_int() or not values is Array or values.size() != 6:
				return "每波品质权重必须有六项"
			var total := 0.0
			for value in values:
				if not _number(value, 0, 100000):
					return "品质权重必须为非负数"
				total += float(value)
			if total <= 0:
				return "品质权重之和须大于 0"
	for key in ["affix_scale_by_tier", "salvage_dust"]:
		var values: Variant = profile.equipment.get(key)
		if not values is Array or values.size() != 6:
			return "装备 %s 须有六档" % key
		for value in values:
			if not _number(value, 0, 100000):
				return "装备 %s 包含无效数值" % key
	for key in ["affix_caps", "affix_counts", "affix_bounds"]:
		if not profile.equipment.get(key, {}) is Dictionary:
			return "装备 %s 需为 JSON 对象" % key
	for k in profile.equipment.get("affix_caps", {}):
		if not _number(profile.equipment.affix_caps[k], 0, 10000):
			return "词条上限须为非负数"
	for pair in profile.equipment.get("affix_bounds", {}).values():
		if not pair is Dictionary or not _number(pair.get("min"), 0, 10000) or not _number(pair.get("max"), float(pair.min), 10000):
			return "词条最小和最大值无效"
	var conflicts: Variant = profile.equipment.get("exclusive_affixes", [])
	if not conflicts is Array:
		return "互斥词条需分组填写"
	for group in conflicts:
		if not group is Array:
			return "互斥词条组必须是数组"
		for value in group:
			if not value is String:
				return "互斥词条必须使用词条 ID"
	for key in ["offense_cap", "defense_cap"]:
		if not _number(profile.deities.get(key), 0, 0.95):
			return "五行加成上限须处于 0 到 0.95"
	for key in ["offense_half", "defense_half"]:
		if not _number(profile.deities.get(key), 0.01, 100000):
			return "五行半饱和值须大于 0"
	var cards: Variant = profile.deities.get("card_overrides", {})
	if not cards is Dictionary:
		return "祝福覆盖项须为 JSON 对象"
	for entry in cards.values():
		if not entry is Dictionary:
			return "每张祝福的覆盖须为 JSON 对象"
		if entry.has("rank_values"):
			if not entry.rank_values is Array or entry.rank_values.size() != 3:
				return "祝福每项须提供三档等级值"
			for value in entry.rank_values:
				if not _number(value, -100000, 100000):
					return "祝福等级值无效"
		if entry.has("min_wave") and not _number(entry.min_wave, 0, 40):
			return "祝福开放波次无效"
	var early_groups := [
		["leizhenzi_chain", "leizhenzi_arc", "lei_wen", "leizhenzi_crit_arc"],
		["qing_teng", "sheng_xi", "gen_mai", "feng_nian"],
		["gonggong_chill", "gonggong_erode", "hui_lan", "gonggong_tide"],
		["zhurong_ember", "zhurong_melt", "huo_shi"],
		["houtu_armor_corrode", "houtu_shell", "houtu_steadfast", "houtu_suppress"],
	]
	for group in early_groups:
		var opening_count := 0
		for key in group:
			if int(cards.get(key, {}).get("min_wave", 0)) == 0:
				opening_count += 1
		if opening_count < 3:
			return "每位神明需要至少三项开局可选祝福"
	var strategies: Variant = profile.simulation.get("strategy_overrides", {})
	if not strategies is Dictionary:
		return "塔组策略覆盖项须为 JSON 对象"
	for entry in strategies.values():
		if not entry is Dictionary:
			return "塔组覆盖项须为 JSON 对象"
		for key in ["roster", "subcells", "card_preference"]:
			if entry.has(key) and not entry[key] is Array:
				return "塔组 %s 须为列表" % key
	for section_key in ["towers", "waves"]:
		for entry in profile[section_key].values():
			if not entry is Dictionary:
				return "%s 的覆盖项须为 JSON 对象" % section_key
			if section_key == "waves":
				for wave in entry:
					if not String(wave).is_valid_int() or not entry[wave] is Dictionary:
						return "波次覆盖须使用正整数波次键"
					for value in entry[wave].values():
						if not _number(value, 0, 100000):
							return "波次覆盖参数无效"
			else:
				for value in entry.values():
					if not _number(value, 0, 100000):
						return "塔属性覆盖参数无效"
	return ""


static func _number(value: Variant, minimum: float, maximum: float) -> bool:
	return (value is float or value is int) and is_finite(float(value)) and float(value) >= minimum and float(value) <= maximum


static func save(profile: Dictionary, destination := PROFILE_PATH) -> Error:
	if not validate(profile).is_empty():
		return ERR_INVALID_DATA
	var path := ProjectSettings.globalize_path(destination)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var output := FileAccess.open(path + ".tmp", FileAccess.WRITE)
	if output == null:
		return FileAccess.get_open_error()
	output.store_string(JSON.stringify(profile, "  "))
	output.close()
	if FileAccess.file_exists(path):
		DirAccess.copy_absolute(path, path + ".previous")
	return DirAccess.rename_absolute(path + ".tmp", path)
