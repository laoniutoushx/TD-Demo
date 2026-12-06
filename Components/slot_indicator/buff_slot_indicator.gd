class_name BuffSlotIndicator extends BaseSlotIndicator


const ATTR_NAMES := {
	&"move_speed": "移速",
	&"attack_value": "攻击力",
	&"attack_rate": "攻速",
	&"attack_speed": "攻击间隔",
	&"attack_range": "射程",
	&"cast_range_bonus": "施法范围",
	&"cast_range_scale": "施法范围倍率",
	&"max_health": "最大生命",
	&"max_mana": "最大法力",
	&"damage_dealt_mult": "伤害倍率",
	&"damage_taken_mult": "承伤倍率",
	&"shell_damage_mult": "破壳倍率",
	&"crit_chance": "物理暴击率",
	&"crit_multiplier": "物理暴击伤害",
	&"spell_crit_chance": "法术暴击率",
	&"spell_crit_multiplier": "法术暴击伤害",
	&"hit_chance": "命中率",
	&"evasion_chance": "闪避率",
	&"splash_radius": "溅射范围",
	&"attack_num": "攻击目标数",
	&"pierce_count": "穿透次数",
	&"bounce_times": "弹跳次数",
	&"bounce_distance": "弹跳距离",
	&"cooldown_scale": "冷却倍率",
	&"boss_dmg": "首领增伤",
	&"armor_pen": "护甲穿透",
	&"armor_amount": "护甲",
	&"magic_resistance": "魔法抗性",
	&"magic_pen": "法术穿透",
	&"crit_chance_resist": "抗暴击率",
	&"crit_damage_reduction": "抗暴击伤害",
	&"percent_hp_damage_resist": "抗百分比伤害",
	&"max_hit_hp_ratio": "单次承伤上限",
	&"health_recove_rate_factor": "生命回复",
	&"health_regen_pct": "百分比回血",
	&"mana_recove_rate_factor": "法力回复",
	&"strength": "力量",
	&"agility": "敏捷",
	&"spirit": "灵性",
	&"constitution": "根骨",
	&"element_power": "五行增幅",
	&"exp_gain_mult": "经验获取倍率",
}

const PERCENT_ATTRS := {
	&"crit_chance": true,
	&"spell_crit_chance": true,
	&"hit_chance": true,
	&"evasion_chance": true,
	&"magic_resistance": true,
	&"armor_pen": true,
	&"magic_pen": true,
	&"boss_dmg": true,
	&"damage_dealt_mult": true,
	&"damage_taken_mult": true,
	&"shell_damage_mult": true,
	&"cooldown_scale": true,
	&"crit_chance_resist": true,
	&"crit_damage_reduction": true,
	&"percent_hp_damage_resist": true,
	&"max_hit_hp_ratio": true,
	&"health_regen_pct": true,
	&"attack_rate": true,
	&"element_power": true,
	&"exp_gain_mult": true,
	&"cast_range_scale": true,
}

const CONTROL_NAMES := {
	&"CanMove": "禁止移动",
	&"CanAttack": "禁止攻击",
	&"CanCast": "沉默（禁止施法）",
	&"CanTakeDamage": "无敌（免疫伤害）",
	&"CanTakePhysicalDamage": "物理免疫",
	&"CanTakeMagicDamage": "魔法免疫",
	&"CanBeTargeted": "不可选中",
	&"CanBeTargetedByMagic": "免疫法术指向",
}

const TAG_NAMES := {
	&"buff": "增益",
	&"debuff": "减益",
	&"curse": "诅咒",
	&"aura": "光环",
	&"stun": "眩晕",
	&"slow": "减速",
	&"burn": "灼烧",
	&"poison": "中毒",
	&"control": "控制",
	&"shield": "护盾",
	&"bleed": "流血",
}

const STACKING_NAMES := {
	CombatTypes.StackingPolicy.REFRESH: "刷新时间",
	CombatTypes.StackingPolicy.LONGEST_REMAINING: "保留最长",
	CombatTypes.StackingPolicy.STACK: "层数叠加",
	CombatTypes.StackingPolicy.STRONGEST_MAGNITUDE: "取最强效果",
	CombatTypes.StackingPolicy.INDEPENDENT: "独立叠加",
}

const LEGACY_TYPE_NAMES := ["增益", "减益", "伤害", "治疗", "限制", "状态"]


@onready var title: Label = %Title
@onready var meta: Label = %Meta
@onready var duration: Label = %Duration
@onready var desc: RichTextLabel = %Desc

var _detail_timer: Timer


func _ready() -> void:
	super._ready()
	_detail_timer = Timer.new()
	_detail_timer.wait_time = 0.15
	add_child(_detail_timer)
	_detail_timer.timeout.connect(_refresh_visible_details)
	visibility_changed.connect(_sync_detail_timer)


func refresh_slot_indicator_info(_slot: BaseSlot) -> void:
	if not is_instance_valid(_slot):
		hide()
		return

	if not _slot.buff_snapshot.is_empty():
		_populate_from_snapshot(_slot)
	elif is_instance_valid(_slot.reference) and _slot.reference is Buff:
		_populate_from_legacy_buff(_slot.reference as Buff)


func _format_modifier(mod: AttributeModifierDef, stacks: int, show_per_stack: bool) -> String:
	var attr_label := str(ATTR_NAMES.get(mod.attribute, String(mod.attribute)))
	var val_str := ""
	match mod.op:
		CombatTypes.ModOp.FLAT_ADD:
			var sign_s := "+" if mod.value >= 0.0 else ""
			if PERCENT_ATTRS.has(mod.attribute):
				val_str = "%s%.1f%%" % [sign_s, mod.value * 100.0]
			elif is_equal_approx(mod.value, roundf(mod.value)):
				val_str = "%s%.0f" % [sign_s, mod.value]
			else:
				val_str = "%s%.2f" % [sign_s, mod.value]
		CombatTypes.ModOp.PERCENT_ADD:
			var sign_s := "+" if mod.value >= 0.0 else ""
			val_str = "%s%.1f%%" % [sign_s, mod.value * 100.0]
		CombatTypes.ModOp.MULTIPLY:
			var pct_delta := (mod.value - 1.0) * 100.0
			var pct_sign := "+" if pct_delta >= 0.0 else ""
			val_str = "×%.2f (%s%.0f%%)" % [mod.value, pct_sign, pct_delta]
	var base_tag := " [白字]" if mod.affects_base else " [绿字]"
	var suffix := " (每层，当前 ×%d)" % stacks if show_per_stack and stacks > 1 else ""
	return "%s %s%s%s" % [attr_label, val_str, base_tag, suffix]


func _populate_from_snapshot(_slot: BaseSlot) -> void:
	var snap: Dictionary = _slot.buff_snapshot
	if _slot.buff_target != null:
		var target: Object = _slot.buff_target.get_ref()
		if is_instance_valid(target) and is_instance_valid(SystemUtil.buff_system) and SystemUtil.buff_system.buff_service != null:
			var gkey: StringName = snap.get("group_key", &"")
			var live := SystemUtil.buff_system.buff_service.get_group_snapshot(target, gkey)
			if live.is_empty():
				hide()
				return
			snap = live
			_slot.buff_snapshot = live

	var def: BuffDefinition = snap.get("definition") as BuffDefinition
	var title_str := str(snap.get("title", "")).strip_edges()
	if title_str.is_empty():
		title_str = String(snap.get("buff_id", &"状态"))
	title.text = title_str
	title.visible = true

	var stacks := int(snap.get("stacks", 1))
	var meta_parts := PackedStringArray()
	if def != null and def.stacking == CombatTypes.StackingPolicy.STACK and def.max_stacks > 1:
		meta_parts.append("x%d/%d" % [stacks, def.max_stacks])
	elif stacks > 1:
		meta_parts.append("x%d" % stacks)
	var tags: Variant = snap.get("tags", [])
	if tags is Array:
		for t in tags:
			var t_sn := StringName(str(t))
			meta_parts.append(str(TAG_NAMES.get(t_sn, String(t_sn))))
	meta.text = " · ".join(meta_parts)
	meta.visible = not meta_parts.is_empty()

	var is_timed := bool(snap.get("is_timed", false))
	var dur := float(snap.get("duration", 0.0))
	if is_timed and dur > 0.0:
		var rem := maxf(0.0, float(snap.get("remaining", _slot._buff_remaining)))
		duration.text = "剩余：%.1fs / %.1fs" % [rem, dur]
	elif def != null and def.lifetime_mode == CombatTypes.LifetimeMode.WHILE_SOURCE_PRESENT:
		duration.text = "持续：常驻（来源存在期间）"
	else:
		duration.text = "持续：常驻"
	duration.visible = true

	var lines: Array[String] = []
	var desc_str := str(snap.get("desc", "")).strip_edges()
	if not desc_str.is_empty():
		lines.append(desc_str)

	if def != null:
		var per_stack := def.stacking == CombatTypes.StackingPolicy.STACK or def.stacking == CombatTypes.StackingPolicy.INDEPENDENT
		if not def.modifiers.is_empty():
			var mod_strs := PackedStringArray()
			for m in def.modifiers:
				if m != null:
					mod_strs.append(_format_modifier(m, stacks, per_stack))
			if not mod_strs.is_empty():
				lines.append("[color=#93C5FD]属性效果：[/color]%s" % "，".join(mod_strs))

		if not def.controls.is_empty():
			var ctrl_strs := PackedStringArray()
			for cap in def.controls:
				ctrl_strs.append(str(CONTROL_NAMES.get(cap, String(cap))))
			lines.append("[color=#FCA5A5]控制/状态：[/color]%s" % "、".join(ctrl_strs))

		if def.period > 0.0 and not def.periodic_effects.is_empty():
			var periodic_parts := PackedStringArray(["每 %.1fs 触发一次 (效果 ×%d)" % [def.period, def.periodic_effects.size()]])
			for eff in def.periodic_effects:
				if eff == null:
					continue
				var flat_b: Variant = eff.get(&"flat_bonus")
				var dmg_m: Variant = eff.get(&"damage_multiplier")
				if (flat_b != null and float(flat_b) > 0.0) or (dmg_m != null and float(dmg_m) > 0.0):
					var d_bits := PackedStringArray()
					if dmg_m != null and float(dmg_m) > 0.0:
						d_bits.append("%.0f%%攻击" % (float(dmg_m) * 100.0))
					if flat_b != null and float(flat_b) > 0.0:
						d_bits.append("+%.0f固定" % float(flat_b))
					periodic_parts.append("每次伤害 %s" % " ".join(d_bits))
			lines.append("[color=#FDBA74]周期效果：[/color]%s" % " · ".join(periodic_parts))

		if def.mana_shield_absorb_ratio > 0.0:
			lines.append("[color=#93C5FD]魔法护盾：[/color]吸收 %.0f%% 伤害（每 %.1f 法力抵挡 %.1f 伤害）" % [
				def.mana_shield_absorb_ratio * 100.0,
				maxf(0.001, def.mana_shield_mana_cost),
				maxf(0.0, def.mana_shield_damage_blocked),
			])

		if def.hitch_share_ratio > 0.0:
			lines.append("[color=#C4B5FD]伤害分摊：[/color]传递 %.0f%% 伤害" % (def.hitch_share_ratio * 100.0))

		if def.damage_threshold_to_detonate > 0.0 and not def.detonate_effects.is_empty():
			lines.append("[color=#FCA5A5]蓄伤引爆：[/color]累计承受 %.0f 伤害后引爆" % def.damage_threshold_to_detonate)

		var stacking_str := str(STACKING_NAMES.get(def.stacking, "默认"))
		lines.append("[color=#9CA3AF]叠加规则：%s[/color]" % stacking_str)

	if lines.is_empty():
		lines.append("[color=#9CA3AF]状态ID：%s[/color]" % String(snap.get("buff_id", &"")))

	desc.text = "\n".join(lines)
	desc.visible = true


func _populate_from_legacy_buff(buff: Buff) -> void:
	if not is_instance_valid(buff):
		hide()
		return
	var title_str := str(buff.title).strip_edges()
	if title_str.is_empty():
		title_str = str(buff.code).strip_edges()
	title.text = title_str if not title_str.is_empty() else "状态效果"
	title.visible = true

	var meta_parts := PackedStringArray()
	var stacks := maxi(1, int(buff.__buff_stack_num))
	if buff.max_overlay_num > 1:
		meta_parts.append("x%d/%d" % [stacks, buff.max_overlay_num])
	elif stacks > 1:
		meta_parts.append("x%d" % stacks)
	for i in range(LEGACY_TYPE_NAMES.size()):
		if (buff.type & (1 << i)) != 0:
			meta_parts.append(LEGACY_TYPE_NAMES[i])
	meta.text = " · ".join(meta_parts)
	meta.visible = not meta_parts.is_empty()

	if buff.cooldown > 0.0 and is_instance_valid(buff.cool_down_timer):
		duration.text = "剩余：%.1fs / %.1fs" % [maxf(0.0, buff.cool_down_timer.time_left), buff.cooldown]
	else:
		duration.text = "持续：常驻"
	duration.visible = true

	var lines: Array[String] = []
	var desc_str := str(buff.desc).strip_edges()
	if not desc_str.is_empty():
		lines.append(desc_str)
	if not buff.prop.strip_edges().is_empty():
		var attr_label := str(ATTR_NAMES.get(StringName(buff.prop), buff.prop))
		var sign_s := "+" if buff._value_dir >= 0 else "-"
		var val_s := "%.1f%%" % buff.value if buff.value_unit == BuffResource.VALUE_UNIT.PERCENT else (
			"%.0f" % buff.value if is_equal_approx(buff.value, roundf(buff.value)) else "%.2f" % buff.value
		)
		var stack_note := " (当前 ×%d)" % stacks if stacks > 1 else ""
		lines.append("[color=#93C5FD]属性效果：[/color]%s %s%s%s" % [attr_label, sign_s, val_s, stack_note])
	if lines.is_empty():
		lines.append("[color=#9CA3AF]状态代码：%s[/color]" % str(buff.code))

	desc.text = "\n".join(lines)
	desc.visible = true


func _refresh_visible_details() -> void:
	if not visible:
		return
	if not is_instance_valid(cur_slot) or not cur_slot.is_inside_tree():
		hide()
		return
	refresh_slot_indicator_info(cur_slot)


func _sync_detail_timer() -> void:
	if visible:
		_detail_timer.start()
	else:
		_detail_timer.stop()
