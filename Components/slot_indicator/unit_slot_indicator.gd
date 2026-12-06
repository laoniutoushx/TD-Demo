class_name UnitSlotIndicator extends BaseSlotIndicator


const ATTACK_ELEMENT_NAMES := {
	0: "普通",
	1: "金",
	2: "木",
	3: "水",
	4: "火",
	5: "土",
	6: "神圣",
}

const DEFENSE_ELEMENT_NAMES := {
	0: "普通",
	1: "金",
	2: "木",
	3: "水",
	4: "火",
	5: "土",
	6: "英雄",
}

const ATTACK_DMG_CAT_NAMES := {
	0: "物理",
	1: "法术",
	2: "纯粹",
}

const MOVE_TYPE_NAMES := ["地面", "飞行", "水行"]
const ARMOR_TYPE_NAMES := ["无敌", "普通", "英雄", "敌方", "友方"]

const CONTROL_LOCK_NAMES := {
	&"CanMove": "禁移",
	&"CanAttack": "缴械",
	&"CanCast": "沉默",
	&"CanTakeDamage": "无敌",
	&"CanTakePhysicalDamage": "物免",
	&"CanTakeMagicDamage": "魔免",
	&"CanBeTargeted": "不可选中",
	&"CanBeTargetedByMagic": "法术不可选",
}


@onready var title: Label = %Title
@onready var level: Label = %Level

@onready var mana: Label = %Mana
@onready var health: Label = %Health
@onready var money_cost: Label = %MoneyCost
@onready var wood_cost: Label = %WoodCost

@onready var desc: RichTextLabel = %Desc

@onready var element_phase: Label = %ElementPhase
@onready var damage: Label = %Damage
@onready var attack_range: Label = %AttackRange
@onready var target_type: Label = %TargetType
@onready var attack_num: Label = %AttackNum
@onready var all_stats: RichTextLabel = %AllStats


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	super._ready()
	_detail_timer = Timer.new()
	_detail_timer.wait_time = 0.15
	add_child(_detail_timer)
	_detail_timer.timeout.connect(_refresh_visible_details)
	visibility_changed.connect(_sync_detail_timer)
	if SystemUtil.buff_system != null and SystemUtil.buff_system.attribute_service != null:
		if not SystemUtil.buff_system.attribute_service.attribute_changed.is_connected(_on_attribute_changed):
			SystemUtil.buff_system.attribute_service.attribute_changed.connect(_on_attribute_changed)


func _on_attribute_changed(target: Object, _attribute: StringName, _effective: float, _base_val: float) -> void:
	if not visible or not is_instance_valid(cur_slot):
		return
	if cur_slot.reference == target:
		refresh_slot_indicator_info(cur_slot)


func refresh_slot_indicator_info(_slot: BaseSlot) -> void:
	if not is_instance_valid(_slot) or not is_instance_valid(_slot.reference):
		return

	if _slot.reference is BaseUnit:
		_slot_info(_slot)


func _decode_bitmask_names(mask: int, names: Array) -> String:
	var parts: PackedStringArray = []
	for i in range(names.size()):
		if (mask & (1 << i)) != 0:
			parts.append(str(names[i]))
	return "、".join(parts) if not parts.is_empty() else "无"


func _join_string_names(arr: Array) -> String:
	var parts: PackedStringArray = []
	for item in arr:
		var s := str(item).strip_edges()
		if not s.is_empty():
			parts.append(s)
	return "、".join(parts) if not parts.is_empty() else "无"


func _get_attr_svc() -> AttributeService:
	if is_instance_valid(SystemUtil.buff_system):
		return SystemUtil.buff_system.attribute_service
	return null


func _get_breakdown(unit: BaseUnit, attr: StringName) -> Dictionary:
	var svc := _get_attr_svc()
	if svc != null:
		return svc.get_attribute_breakdown(unit, attr)
	var v: Variant = unit.get(attr)
	var fv := float(v) if v != null else 0.0
	return {"raw_base": fv, "white": fv, "bonus": 0.0, "effective": fv}


func _fmt_num(val: float, kind: StringName) -> String:
	match kind:
		&"int":
			return "%d" % int(roundf(val))
		&"f0":
			return "%.0f" % val
		&"f1":
			return "%.1f" % val
		&"f2":
			return "%.2f" % val
		&"pct0":
			return "%.0f%%" % (val * 100.0)
		&"pct1":
			return "%.1f%%" % (val * 100.0)
		&"mult2":
			return "×%.2f" % val
	return "%.1f" % val


func _fmt_wc3_bb(unit: BaseUnit, attr: StringName, kind: StringName) -> String:
	var bd := _get_breakdown(unit, attr)
	var white := float(bd["white"])
	var bonus := float(bd["bonus"])
	var w_str := _fmt_num(white, kind)
	if bonus > 0.0005:
		return "%s [color=#4ADE80]+%s[/color]" % [w_str, _fmt_num(bonus, kind)]
	if bonus < -0.0005:
		return "%s [color=#F87171]-%s[/color]" % [w_str, _fmt_num(absf(bonus), kind)]
	return w_str


func _fmt_wc3_plain(unit: BaseUnit, attr: StringName, kind: StringName) -> String:
	var bd := _get_breakdown(unit, attr)
	var white := float(bd["white"])
	var bonus := float(bd["bonus"])
	var w_str := _fmt_num(white, kind)
	if bonus > 0.0005:
		return "%s (+%s)" % [w_str, _fmt_num(bonus, kind)]
	if bonus < -0.0005:
		return "%s (-%s)" % [w_str, _fmt_num(absf(bonus), kind)]
	return w_str


# 依据 base_slot 显示对应提示信息（数据驱动）
func _slot_info(_slot: BaseSlot) -> void:
	var unit := _slot.reference as BaseUnit
	if not is_instance_valid(unit):
		return
	var rt: Variant = unit.get(&"runtime")
	var star := int(rt.get(&"star_level")) if rt != null and rt.get(&"star_level") != null else 1
	var is_enemy := unit.clazz is EnemyResource

	# Header
	var unit_name := str(unit.title).strip_edges()
	if unit_name.is_empty():
		unit_name = str(unit.clz_name).strip_edges()
	if unit_name.is_empty():
		unit_name = str(unit.name)
	if is_enemy:
		var er := unit.clazz as EnemyResource
		title.text = "%s [首领]" % unit_name if er.is_boss else unit_name
	else:
		title.text = "%s (%d★)" % [unit_name, star]
	title.visible = true

	var is_levelable: bool = unit.get(&"can_level_up") != false and (rt == null or rt.get(&"can_level_up") != false)
	var max_u_lv := int(rt.get(&"max_level")) if rt != null and rt.get(&"max_level") != null else int(unit.get(&"max_unit_level"))
	var unit_lv: int = unit.get_unit_level()
	level.text = ("Lv.%d/%d · 可升级" % [unit_lv, max_u_lv]) if is_levelable else "Lv.%d · 不可升级" % unit_lv
	level.visible = true

	# Costs (always shown, 0 when unset)
	money_cost.text = "金币消耗：%.0f" % maxf(0.0, float(unit.money_cost))
	money_cost.visible = true
	wood_cost.text = "木材消耗：%.0f" % maxf(0.0, float(unit.wood_cost))
	wood_cost.visible = true

	# Pools (Health, Armor Shell, Shield, Mana - always shown)
	var total_shield := float(unit.shield_remaining)
	if rt != null and rt.get(&"temporary_shields") is Dictionary:
		for s_val in (rt.get(&"temporary_shields") as Dictionary).values():
			total_shield += float(s_val)
	health.text = "生命：%.0f / %s · 护壳：%.0f · 护盾：%.0f" % [
		maxf(0.0, float(unit.health)),
		_fmt_wc3_plain(unit, &"max_health", &"f0"),
		maxf(0.0, float(unit.armor_shell_remaining)),
		maxf(0.0, total_shield),
	]
	health.visible = true

	mana.text = "魔法：%.0f / %s" % [
		maxf(0.0, float(unit.mana)),
		_fmt_wc3_plain(unit, &"max_mana", &"f0"),
	]
	mana.visible = true

	# Description & Runtime Meta (always show all lines; 0 / 无 when absent)
	var desc_lines: Array[String] = []
	var raw_desc := str(unit.desc).strip_edges()
	desc_lines.append("简介：%s" % (raw_desc if not raw_desc.is_empty() else "无"))

	desc_lines.append("[color=#A7F3D0]四维：力 %s · 敏 %s · 灵 %s · 骨 %s[/color]" % [
		_fmt_wc3_bb(unit, &"strength", &"f1"),
		_fmt_wc3_bb(unit, &"agility", &"f1"),
		_fmt_wc3_bb(unit, &"spirit", &"f1"),
		_fmt_wc3_bb(unit, &"constitution", &"f1"),
	])

	var skill_mult := float(rt.call(&"get_spirit_skill_mult")) if rt != null and rt.has_method(&"get_spirit_skill_mult") else 1.0
	var jam_res := float(rt.call(&"get_jam_resistance")) * 100.0 if rt != null and rt.has_method(&"get_jam_resistance") else 0.0
	var u_exp := float(rt.get(&"unit_exp")) if rt != null and rt.get(&"unit_exp") != null else 0.0
	var req_exp := float(rt.call(&"get_required_exp_for_next_level")) if rt != null and rt.has_method(&"get_required_exp_for_next_level") else 0.0
	var dev_cnt := int(rt.get(&"devour_count")) if rt != null and rt.get(&"devour_count") != null else 0
	var exp_str := ("%.0f/%.0f" % [u_exp, req_exp]) if (is_levelable and req_exp > 0.0) else ("已满级" if is_levelable else "不可升级")
	desc_lines.append("[color=#93C5FD]技能倍率:×%.2f · 抗干扰:%.0f%% · 经验:%s · 经验倍率:%s · 吞噬:%d/3[/color]" % [
		skill_mult, jam_res, exp_str, _fmt_wc3_bb(unit, &"exp_gain_mult", &"pct0"), dev_cnt
	])
	if is_levelable and rt != null and rt.get(&"growth_rates") is Dictionary:
		var gr: Dictionary = rt.get(&"growth_rates")
		var g_str := float(gr.get("str", 0.0))
		var g_agi := float(gr.get("agi", 0.0))
		var g_spi := float(gr.get("spi", 0.0))
		var g_con := float(gr.get("con", 0.0))
		var g_tot := g_str + g_agi + g_spi + g_con
		desc_lines.append("[color=#86EFAC]成长率(每级)：总+%.2f（力+%.2f · 敏+%.2f · 灵+%.2f · 骨+%.2f）[/color]" % [
			g_tot, g_str, g_agi, g_spi, g_con
		])
	else:
		desc_lines.append("[color=#9CA3AF]成长率(每级)：无（不可升级）[/color]")

	var unlocked: int = int(rt.call(&"get_unlocked_item_slots")) if rt != null and rt.has_method(&"get_unlocked_item_slots") else 0
	var max_slots: int = int(rt.call(&"get_max_item_slots")) if rt != null and rt.has_method(&"get_max_item_slots") else 0
	desc_lines.append("[color=#FDE68A]装备槽位: %d / %d (上限 %d)[/color]" % [unit.item_map.size(), unlocked, max_slots])

	var orb_name := "无"
	if rt != null and rt.has_method(&"get_best_enabled_orb"):
		var orb: Variant = rt.call(&"get_best_enabled_orb")
		if orb != null:
			var t_orb := str(orb.get(&"title")).strip_edges()
			orb_name = t_orb if not t_orb.is_empty() else str(orb.get(&"orb_id"))
	desc_lines.append("[color=#C4B5FD]攻击法球: %s[/color]" % orb_name)

	var aff_dict: Dictionary = {}
	if unit.player_group == 0 and is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and is_instance_valid(SOS.main.level_controller._cur_scene):
		var context: Variant = SOS.main.level_controller._cur_scene.get(&"combat_context")
		if context != null and context.draft != null and context.draft.affinity is Dictionary:
			aff_dict = context.draft.affinity
	var aff_values := PackedStringArray()
	var aff_labels := ["金", "木", "水", "火", "土"]
	for i in range(1, 6):
		var u_aff := float(rt.call(&"get_element_affinity", i)) if rt != null and rt.has_method(&"get_element_affinity") else 0.0
		aff_values.append("%s %.0f" % [aff_labels[i - 1], float(aff_dict.get(i, 0)) + u_aff])
	desc_lines.append("[color=#F8DCA2]亲和  %s · 五行增幅：%s[/color]" % [" · ".join(aff_values), _fmt_wc3_bb(unit, &"element_power", &"pct0")])

	var status_flags: PackedStringArray = []
	if unit.is_invulnerable():
		status_flags.append("无敌")
	else:
		if unit.is_physical_immune():
			status_flags.append("物免")
		if unit.is_magic_immune():
			status_flags.append("魔免")
	var ctrl_svc: ControlService = SystemUtil.buff_system.control_service if is_instance_valid(SystemUtil.buff_system) else null
	if ctrl_svc != null:
		for cap in [&"CanMove", &"CanAttack", &"CanCast", &"CanBeTargeted", &"CanBeTargetedByMagic"]:
			if not ctrl_svc.is_allowed(unit, cap):
				var label := str(CONTROL_LOCK_NAMES.get(cap, String(cap)))
				if label not in status_flags:
					status_flags.append(label)
	desc_lines.append("[color=#FCA5A5]当前状态: %s[/color]" % (" · ".join(status_flags) if not status_flags.is_empty() else "无"))

	desc.text = "\n".join(desc_lines)
	desc.visible = true

	# Element & Damage Category (always all 4 items)
	var atk_elem_str := str(ATTACK_ELEMENT_NAMES.get(unit.attack_element_type, "普通"))
	var def_elem_str := str(DEFENSE_ELEMENT_NAMES.get(unit.defense_element_type, "普通"))
	var element_phase_str := str(CommonUtil.bit_set_to_str(unit.element_phase, BaseUnitResource.ELEMENT_PHASE_STR, " | ")) if unit.element_phase != 0 else "无"
	var dmg_cat_str := str(ATTACK_DMG_CAT_NAMES.get((unit.clazz as TurretResource).attack_damage_category, "物理")) if unit.clazz is TurretResource else "无"
	element_phase.text = "攻属：%s · 防属：%s · 五行：%s · 普攻：%s" % [atk_elem_str, def_elem_str, element_phase_str, dmg_cat_str]
	element_phase.visible = true

	# Attack / Rate / DPS (WC3 white + bonus)
	var svc := _get_attr_svc()
	var atk_bd: Dictionary = svc.get_attack_damage_breakdown(unit) if svc != null else {
		"white_min": float(unit.attack_value), "white_max": float(unit.attack_value),
		"white": float(unit.attack_value), "effective": float(unit.attack_value), "bonus": 0.0,
	}
	var w_min := float(atk_bd["white_min"])
	var w_max := float(atk_bd["white_max"])
	var w_atk := float(atk_bd["white"])
	var atk_bonus := float(atk_bd["bonus"])
	var w_atk_str := "%.0f-%.0f" % [w_min, w_max] if (w_max - w_min) >= 0.5 else "%.0f" % w_atk
	var atk_bonus_plain := " (+%.0f)" % atk_bonus if atk_bonus > 0.5 else (" (-%.0f)" % absf(atk_bonus) if atk_bonus < -0.5 else "")
	var atk_bonus_bb := " [color=#4ADE80]+%.0f[/color]" % atk_bonus if atk_bonus > 0.5 else (" [color=#F87171]-%.0f[/color]" % absf(atk_bonus) if atk_bonus < -0.5 else "")
	var eff_atk := float(atk_bd["effective"])
	var rate := float(unit.attack_rate)
	var aspd := float(unit.attack_speed)
	var dps := eff_atk * rate
	damage.text = "攻击：%s%s · 攻速：%s/s (%.2fs) · DPS：%.0f" % [
		w_atk_str, atk_bonus_plain, _fmt_wc3_plain(unit, &"attack_rate", &"f2"), aspd, dps
	]
	damage.visible = true

	attack_num.text = "目标数：%s · 溅射：%sm · 穿透：%s" % [
		_fmt_wc3_plain(unit, &"attack_num", &"int"),
		_fmt_wc3_plain(unit, &"splash_radius", &"f1"),
		_fmt_wc3_plain(unit, &"pierce_count", &"int"),
	]
	attack_num.visible = true

	attack_range.text = "射程：%sm · 移速：%s · 弹道：%.1f" % [
		_fmt_wc3_plain(unit, &"attack_range", &"f1"),
		_fmt_wc3_plain(unit, &"move_speed", &"f1"),
		float(unit.projectile_speed),
	]
	attack_range.visible = true

	var move_str := _decode_bitmask_names(unit.unit_move_type, MOVE_TYPE_NAMES)
	var armor_type_str := _decode_bitmask_names(unit.armor_type, ARMOR_TYPE_NAMES)
	target_type.text = "移动：%s · 护甲类型：%s" % [move_str, armor_type_str]
	target_type.visible = true

	# Full Categorized Attributes (WC3 白字 + 绿字/红字, unconditionally shown)
	var stat_lines: Array[String] = []
	stat_lines.append("[color=#9CA3AF]格式：白字(基础) [color=#4ADE80]+绿字(加成)[/color] / [color=#F87171]-红字(减益)[/color][/color]")
	stat_lines.append("[color=#FDE68A]【基础与输出】[/color]")
	stat_lines.append("攻击力：%s%s · 攻速：%s/s" % [w_atk_str, atk_bonus_bb, _fmt_wc3_bb(unit, &"attack_rate", &"f2")])
	stat_lines.append("最大生命：%s · 最大法力：%s" % [
		_fmt_wc3_bb(unit, &"max_health", &"f0"),
		_fmt_wc3_bb(unit, &"max_mana", &"f0"),
	])
	stat_lines.append("射程：%sm · 施法范围修正：%sm · 施法倍率：%s · 移速：%s" % [
		_fmt_wc3_bb(unit, &"attack_range", &"f1"),
		_fmt_wc3_bb(unit, &"cast_range_bonus", &"f1"),
		_fmt_wc3_bb(unit, &"cast_range_scale", &"pct0"),
		_fmt_wc3_bb(unit, &"move_speed", &"f1"),
	])
	stat_lines.append("目标数：%s · 溅射：%sm · 穿透：%s" % [
		_fmt_wc3_bb(unit, &"attack_num", &"int"),
		_fmt_wc3_bb(unit, &"splash_radius", &"f1"),
		_fmt_wc3_bb(unit, &"pierce_count", &"int"),
	])
	stat_lines.append("伤害倍率：%s · 命中率：%s · 冷却倍率：%s" % [
		_fmt_wc3_bb(unit, &"damage_dealt_mult", &"pct0"),
		_fmt_wc3_bb(unit, &"hit_chance", &"pct1"),
		_fmt_wc3_bb(unit, &"cooldown_scale", &"pct0"),
	])
	stat_lines.append("物理暴击：%s (%s) · 法术暴击：%s (%s)" % [
		_fmt_wc3_bb(unit, &"crit_chance", &"pct1"),
		_fmt_wc3_bb(unit, &"crit_multiplier", &"mult2"),
		_fmt_wc3_bb(unit, &"spell_crit_chance", &"pct1"),
		_fmt_wc3_bb(unit, &"spell_crit_multiplier", &"mult2"),
	])
	stat_lines.append("护甲穿透：%s · 法术穿透：%s" % [
		_fmt_wc3_bb(unit, &"armor_pen", &"pct0"),
		_fmt_wc3_bb(unit, &"magic_pen", &"pct0"),
	])
	stat_lines.append("首领增伤：%s · 破壳倍率：%s" % [
		_fmt_wc3_bb(unit, &"boss_dmg", &"pct0"),
		_fmt_wc3_bb(unit, &"shell_damage_mult", &"pct0"),
	])
	stat_lines.append("弹跳：%s次 · 距离：%sm · 衰减：%.0f%%" % [
		_fmt_wc3_bb(unit, &"bounce_times", &"int"),
		_fmt_wc3_bb(unit, &"bounce_distance", &"f1"),
		float(unit.bounce_decay_factor) * 100.0,
	])
	var total_gr := float(rt.call(&"get_total_growth_rate")) if rt != null and rt.has_method(&"get_total_growth_rate") else float(unit.unit_growth_factor)
	stat_lines.append("转向：%.1f · 成长总率：%s · 经验倍率：%s" % [
		float(unit.turn_speed),
		("%.2f/级" % total_gr) if is_levelable else "无",
		_fmt_wc3_bb(unit, &"exp_gain_mult", &"pct0"),
	])

	stat_lines.append("[color=#93C5FD]【防御与回复】[/color]")
	stat_lines.append("护甲：%s · 魔抗：%s · 承伤倍率：%s" % [
		_fmt_wc3_bb(unit, &"armor_amount", &"f1"),
		_fmt_wc3_bb(unit, &"magic_resistance", &"pct1"),
		_fmt_wc3_bb(unit, &"damage_taken_mult", &"pct0"),
	])
	stat_lines.append("闪避率：%s · 分层防御：%s" % [
		_fmt_wc3_bb(unit, &"evasion_chance", &"pct1"),
		"是" if unit.use_layered_defense else "否",
	])
	stat_lines.append("生命回复：%s/s · 比例回血：%s/s · 法力回复：%s/s" % [
		_fmt_wc3_bb(unit, &"health_recove_rate_factor", &"f1"),
		_fmt_wc3_bb(unit, &"health_regen_pct", &"pct1"),
		_fmt_wc3_bb(unit, &"mana_recove_rate_factor", &"f1"),
	])

	stat_lines.append("[color=#FCA5A5]【抗性与承伤限制】[/color]")
	stat_lines.append("抗暴击率：%s · 抗暴伤：%s" % [
		_fmt_wc3_bb(unit, &"crit_chance_resist", &"pct0"),
		_fmt_wc3_bb(unit, &"crit_damage_reduction", &"pct0"),
	])
	stat_lines.append("抗比例伤：%s · 单次承伤上限：%s" % [
		_fmt_wc3_bb(unit, &"percent_hp_damage_resist", &"pct0"),
		_fmt_wc3_bb(unit, &"max_hit_hp_ratio", &"pct0"),
	])

	var hc_res := 0.0
	var sl_res := 0.0
	var pd_res := 0.0
	var pop_weight := 0
	var tree_dmg := 0
	var affixes: Array = []
	var enemy_tags: Array = []
	if is_enemy:
		var er := unit.clazz as EnemyResource
		var tier := 2 if er.is_boss else int(er.population_weight >= 2)
		var defaults := [0.10, 0.25, 0.45]
		hc_res = clampf(er.hard_control_resist, 0.0, 0.95) if er.hard_control_resist >= 0.0 else float(defaults[tier])
		sl_res = clampf(er.slow_resist, 0.0, 0.95) if er.slow_resist >= 0.0 else float(defaults[tier])
		pd_res = clampf(er.periodic_debuff_resist, 0.0, 0.95) if er.periodic_debuff_resist >= 0.0 else float(defaults[tier])
		pop_weight = er.population_weight
		tree_dmg = er.tree_damage
		affixes = er.affixes
		enemy_tags = er.tags

	stat_lines.append("[color=#FDBA74]【控制抗性与战场属性】[/color]")
	stat_lines.append("硬控抗性：%.0f%% · 减速抗性：%.0f%% · 持续减益抗性：%.0f%%" % [
		hc_res * 100.0, sl_res * 100.0, pd_res * 100.0
	])
	stat_lines.append("人口占位：%d · 基地伤害：%d · 击杀奖励：金%d / 木%d / 分%d" % [
		pop_weight, tree_dmg,
		maxi(0, int(unit.money_reward)),
		maxi(0, int(unit.wood_reward)),
		maxi(0, int(unit.score_reward)),
	])
	stat_lines.append("词缀：%s" % _join_string_names(affixes))
	stat_lines.append("单位标签：%s" % _join_string_names(enemy_tags))
	stat_lines.append("羁绊标签：%s" % _join_string_names(unit.synergy_tags))
	stat_lines.append("免疫标签：%s" % _join_string_names(unit.immune_tags))

	all_stats.text = "\n".join(stat_lines)
	all_stats.visible = true


var _detail_timer: Timer
func _refresh_visible_details() -> void:
	if not visible:
		return
	if not is_instance_valid(cur_slot) or not is_instance_valid(cur_slot.reference):
		hide()
		return
	refresh_slot_indicator_info(cur_slot)


func _sync_detail_timer() -> void:
	if visible:
		_detail_timer.start()
	else:
		_detail_timer.stop()
