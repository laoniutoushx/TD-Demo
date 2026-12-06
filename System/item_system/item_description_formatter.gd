class_name ItemDescriptionFormatter
extends RefCounted

const ContentRegistryScript = preload("res://System/combat/content_registry.gd")
const ItemMergeServiceScript = preload("res://System/item_system/item_merge_service.gd")

const RARITY_NAMES := ["凡品·白", "良品·绿", "精品·蓝", "玄品·红", "仙品·紫", "神品·橙"]
const RARITY_SHORT := ["白", "绿", "蓝", "红", "紫", "橙"]
const RARITY_COLORS := ["#E2E8F0", "#4ADE80", "#60A5FA", "#F87171", "#C084FC", "#FBBF24"]

const ATTR_NAMES := {
	&"attack_value": "攻击力",
	&"attack_rate": "攻速",
	&"attack_speed": "攻速",
	&"crit_chance": "暴击率",
	&"crit_multiplier": "暴击伤害",
	&"spell_crit_chance": "法术暴击率",
	&"spell_crit_multiplier": "法术暴击伤害",
	&"hit_chance": "命中率",
	&"damage_dealt_mult": "伤害加成",
	&"shell_damage_mult": "破壳倍率",
	&"splash_radius": "溅射范围",
	&"boss_dmg": "首领增伤",
	&"attack_range": "射程",
	&"cast_range_bonus": "施法范围",
	&"cast_range_scale": "施法范围倍率",
	&"bounce_times": "弹跳次数",
	&"bounce_distance": "弹跳距离",
	&"armor": "护甲",
	&"armor_amount": "护甲",
	&"armor_pen": "护甲穿透",
	&"cooldown_scale": "冷却缩减",
	&"magic_resistance": "魔抗",
	&"magic_pen": "法术穿透",
	&"crit_chance_resist": "抗暴击率",
	&"crit_damage_reduction": "抗暴击伤害",
	&"percent_hp_damage_resist": "抗百分比伤害",
	&"max_hit_hp_ratio": "单次承伤上限",
	&"health_recove_rate_factor": "生命回复",
	&"health_regen_pct": "百分比回血",
	&"mana_recove_rate_factor": "法力回复",
	&"move_speed": "移速",
	&"strength": "力量",
	&"agility": "敏捷",
	&"spirit": "灵性",
	&"constitution": "根骨",
	&"element_power": "五行增幅",
	&"exp_gain_mult": "经验获取倍率",
	&"str": "力量",
	&"agi": "敏捷",
	&"spi": "灵性",
	&"con": "根骨",
}

const PERCENT_KEYS := {
	&"attack_rate": true,
	&"crit_chance": true,
	&"crit_multiplier": true,
	&"spell_crit_chance": true,
	&"spell_crit_multiplier": true,
	&"hit_chance": true,
	&"damage_dealt_mult": true,
	&"shell_damage_mult": true,
	&"boss_dmg": true,
	&"armor_pen": true,
	&"cooldown_scale": true,
	&"magic_resistance": true,
	&"magic_pen": true,
	&"crit_chance_resist": true,
	&"crit_damage_reduction": true,
	&"percent_hp_damage_resist": true,
	&"max_hit_hp_ratio": true,
	&"element_power": true,
	&"exp_gain_mult": true,
	&"cast_range_scale": true,
}


static func get_rarity_tier(item_obj: Variant) -> int:
	if item_obj == null:
		return 0
	var raw: Variant = item_obj.get(&"rarity_tier")
	return clampi(int(raw) if raw != null else 0, 0, 5)


static func get_rarity_name(tier: int) -> String:
	return RARITY_NAMES[clampi(tier, 0, 5)]


static func get_rarity_short(tier: int) -> String:
	return RARITY_SHORT[clampi(tier, 0, 5)]


static func get_rarity_color(tier: int) -> String:
	return RARITY_COLORS[clampi(tier, 0, 5)]


static func get_display_name(item_obj: Variant) -> String:
	if item_obj == null:
		return "未命名装备"
	var t: Variant = item_obj.get(&"title")
	if t != null and not str(t).strip_edges().is_empty():
		return str(t).strip_edges()
	var c: Variant = item_obj.get(&"code")
	if c != null and not str(c).strip_edges().is_empty():
		return str(c).strip_edges()
	return "未命名装备"


static func get_short_name(item_obj: Variant, max_chars: int = 5) -> String:
	var full := get_display_name(item_obj)
	if full.length() <= max_chars:
		return full
	return full.substr(0, maxi(1, max_chars - 1)) + "…"


static func get_attr_name(attr_key: Variant) -> String:
	var sn := StringName(str(attr_key))
	if ATTR_NAMES.has(sn):
		return str(ATTR_NAMES[sn])
	return str(attr_key)


static func format_attr_value(attr_key: Variant, val: float, op: int = -1) -> String:
	var sn := StringName(str(attr_key))
	var sign_str := "+" if val >= 0.0 else ""
	if op == 1 or PERCENT_KEYS.has(sn) or (sn == &"attack_value" and absf(val) < 2.0):
		return "%s%.1f%%" % [sign_str, val * 100.0]
	if is_equal_approx(val, roundf(val)):
		return "%s%.0f" % [sign_str, val]
	return "%s%.2f" % [sign_str, val]


static func _resolve_item_res(item_obj: Variant) -> Resource:
	if item_obj == null:
		return null
	var ir: Variant = item_obj.get(&"item_res")
	if ir is Resource:
		return ir as Resource
	if item_obj is Resource:
		return item_obj as Resource
	return null


static func format_item_bbcode(item_obj: Variant) -> String:
	if item_obj == null:
		return ""
	var tier := get_rarity_tier(item_obj)
	var color := get_rarity_color(tier)
	var r_name := get_rarity_name(tier)
	var d_name := get_display_name(item_obj)

	var is_growth: bool = item_obj.get(&"is_growth_equip") == true
	var growth_str := ""
	if is_growth:
		var lv := int(item_obj.get(&"equip_level")) if item_obj.get(&"equip_level") != null else 1
		var max_lv := int(item_obj.get(&"equip_max_level")) if item_obj.get(&"equip_max_level") != null else 10
		growth_str = " (成长 Lv.%d/%d · 击杀 %d)" % [lv, max_lv, int(item_obj.get(&"equip_kills"))]
		var code := str(item_obj.get(&"code"))
		if code in ["basher_mace", "storm_crossbow"]:
			var kills := int(item_obj.get(&"equip_kills"))
			var first := "护甲穿透 +5%" if code == "basher_mace" else "攻击速率 +5%"
			var second := "护壳伤害 +10%" if code == "basher_mace" else "暴击率 +3%"
			growth_str += "\n%s %s · %s %s" % ["已解锁" if kills >= 30 else "30 杀", first, "已解锁" if kills >= 100 else "100 杀", second]

	var lines: Array[String] = []
	lines.append("[b][color=%s][%s] %s[/color][/b]%s" % [color, r_name, d_name, growth_str])

	# 2. 【属性加成】(明确区分白字基础与绿字加成)
	var stat_parts: Array[String] = []
	var affixes: Variant = item_obj.get(&"random_affixes")
	if affixes is Dictionary:
		for k in affixes.keys():
			stat_parts.append("[绿字]%s %s" % [get_attr_name(k), format_attr_value(k, float(affixes[k]))])

	var res := _resolve_item_res(item_obj)
	var umods: Variant = res.get(&"unique_modifiers") if res != null else item_obj.get(&"unique_modifiers")
	if umods is Array:
		for um in umods:
			if um != null:
				var um_tag := "[白字]" if um.get(&"affects_base") == true else "[绿字]"
				stat_parts.append("%s%s %s" % [um_tag, get_attr_name(um.get(&"attribute")), format_attr_value(um.get(&"attribute"), float(um.get(&"value")), int(um.get(&"op")))])
	var bundle: Variant = res.get(&"modifier_bundle") if res != null else item_obj.get(&"modifier_bundle")
	if bundle != null:
		var mods: Variant = bundle.get(&"stat_modifiers")
		if mods is Array:
			for m in mods:
				if m != null:
					var m_tag := "[白字]" if m.get(&"affects_base") == true else "[绿字]"
					stat_parts.append("%s%s %s" % [m_tag, get_attr_name(m.get(&"attribute")), format_attr_value(m.get(&"attribute"), float(m.get(&"value")), int(m.get(&"op")))])
	var elem_aff: Variant = res.get(&"element_affinity_bonuses") if res != null else item_obj.get(&"element_affinity_bonuses")
	if elem_aff is Dictionary and not elem_aff.is_empty():
		var elem_names := {1: "金", 2: "木", 3: "水", 4: "火", 5: "土"}
		var ep: Array[String] = []
		for ek in elem_aff.keys():
			ep.append("%s+%.0f" % [str(elem_names.get(int(ek), "五行")), float(elem_aff[ek])])
		stat_parts.append("五行亲和: " + " ".join(ep))
	if is_growth:
		var spl: Variant = item_obj.get(&"stat_per_level")
		if spl is Dictionary and not spl.is_empty():
			var gp: Array[String] = []
			for k in spl.keys():
				gp.append("%s+%.1f/级" % [get_attr_name(k), float(spl[k])])
			stat_parts.append("[绿字成长] " + ", ".join(gp))
	var lvl_up_amt := int(res.get(&"consumable_level_up_amount")) if res != null and res.get(&"consumable_level_up_amount") != null else (int(item_obj.get(&"consumable_level_up_amount")) if item_obj.get(&"consumable_level_up_amount") != null else 0)
	if lvl_up_amt > 0:
		stat_parts.append("左键使用：立即提升可升级塔 +%d 级 [白字成长]" % lvl_up_amt)

	var legacy_val: Variant = item_obj.get(&"value")
	if stat_parts.is_empty() and legacy_val != null and float(legacy_val) != 0.0:
		stat_parts.append("基础数值 +%.1f" % float(legacy_val))

	lines.append("[color=#93C5FD]【基础属性】[/color]" + ("，".join(stat_parts) if not stat_parts.is_empty() else "无基础属性"))

	# 3. 【特效与词条】
	var effect_parts: Array[String] = []
	var raw_desc := str(item_obj.get(&"desc")) if item_obj.get(&"desc") != null else ""
	if not raw_desc.strip_edges().is_empty():
		effect_parts.append(raw_desc.strip_edges())
	if bundle != null:
		var rules: Variant = bundle.get(&"trigger_rules")
		if rules is Array and not rules.is_empty():
			effect_parts.append("触发特效 ×%d" % rules.size())
		if bundle.get(&"aura_buff") != null:
			effect_parts.append("光环效果")
	lines.append("[color=#A7F3D0]【特效与词条】[/color]" + ("；".join(effect_parts) if not effect_parts.is_empty() else "无特殊被动"))

	# 4. 【合成与分解】 / 【敌方/首领武装】
	var is_enemy_only: bool = (res != null and res.get(&"is_enemy_gear") == true) or item_obj.get(&"is_enemy_gear") == true
	if not is_enemy_only and item_obj.get(&"unit") != null:
		var owner_u: Variant = item_obj.get(&"unit")
		if is_instance_valid(owner_u) and owner_u.get(&"player_group") != null and int(owner_u.get(&"player_group")) != 0:
			is_enemy_only = true
	if is_enemy_only:
		lines.append("[color=#F87171]【敌方/首领武装】[/color]敌方单位专属穿戴武装（仅可查看）")
		return "\n".join(lines)
	var path_str := ""
	if tier < 4:
		var next_short := get_rarity_short(tier + 1)
		path_str = "三合一: 同阶×3 -> 随机%s装；定向锻造: 主胚+同阶×2+25尘" % next_short
	elif tier == 4:
		var rec_parts: Array[String] = []
		var recipes := ContentRegistryScript.get_legendary_item_recipes()
		for rid in recipes.keys():
			var rec: Variant = recipes[rid]
			if rec is Resource:
				rec_parts.append("%s(%d尘)" % [str(rec.get(&"title")), int(rec.get(&"dust_cost"))])
		var rec_desc := ("2紫合成橙装: " + " / ".join(rec_parts) + "；") if not rec_parts.is_empty() else ""
		path_str = rec_desc + "三合一: 紫装×3 -> 随机橙装"
	else:
		path_str = "已达最高品阶（神品·橙）"

	var dust_val: int = ItemMergeServiceScript.SALVAGE_DUST[tier]
	lines.append("[color=#FDE68A]【合成与分解】[/color]%s | 分解可得: %d 粉尘" % [path_str, dust_val])
	return "\n".join(lines)
