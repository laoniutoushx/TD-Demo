class_name PlayerBuildOverviewHud
extends Control

const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")
const ContentRegistryScript = preload("res://System/combat/content_registry.gd")
const ItemFormatterScript = preload("res://System/item_system/item_description_formatter.gd")

const PANEL_SIZE := Vector2(580.0, 420.0)
const PANTHEON_NAMES := {
	&"flame": "火部·祝融",
	&"thunder": "金部·雷震子",
	&"wood": "木部·句芒",
	&"frost": "水部·共工",
	&"earth": "土部·后土",
	&"fate": "财部·赵公明",
	&"fire": "火部·祝融",
	&"water": "水部·共工",
	&"wealth": "土部·后土",
	&"gonggong_resonance": "水部·共工共鸣",
	&"houtu_resonance": "土部·后土共鸣",
	&"leizhenzi_resonance": "雷部·雷震子共鸣",
	&"zhaogongming_resonance": "财部·赵公明共鸣",
	&"zhurong_resonance": "火部·祝融共鸣",
}
const SCOPE_NAMES := {
	0: "授予建筑",
	1: "单位改造",
	2: "限定塔型",
	3: "神系共鸣",
	4: "全局法则",
	5: "指挥神技",
	6: "装备赐福",
}
const GLOBAL_STAT_NAMES := {
	&"bounce_damage_retention": "雷链弹跳保留率",
	&"armor_min_damage_ratio": "最低伤害保底比例",
	&"drop_rate_mult": "装备掉率加成",
	&"kill_count_mult": "击杀里程碑加速",
	&"wave_bonus_gold": "波末额外羽灵",
	&"wave_reward_base": "波次基础奖励",
	&"sell_refund_ratio": "出售返还比例",
	&"salvage_dust_mult": "分解粉尘加成",
	&"salvage_dust_bonus": "分解粉尘加成",
	&"origination_dual_curse_mult": "源初双咒共振增伤",
	&"population_grace_delta": "人口宽限修正",
	&"slow_armor_erode": "弱水侵蚀削甲",
	&"crisis_slow_boost": "危机减速延控",
	&"jam_resist_pct": "抗干扰缩减",
	&"enemy_shell_suppress_pct": "护壳压制",
	&"merge_great_bonus": "三合一跳阶率",
	&"burn_blocks_regen": "灼烧禁疗",
}

var toggle_button: Button = null
var panel: PanelContainer = null
var _rich_text: RichTextLabel = null
var _level_ref: WeakRef = null
var _draft_ref: WeakRef = null


func setup(level_node: Node, modal_layer: CanvasLayer) -> void:
	_level_ref = weakref(level_node)
	if not is_instance_valid(modal_layer):
		return

	toggle_button = Button.new()
	toggle_button.name = "PlayerBuildToggleButton"
	toggle_button.theme = HudPanelStyleScript.make_compact_theme(15)
	toggle_button.text = "祝福与天赋 (0)"
	toggle_button.add_theme_font_size_override("font_size", 15)
	toggle_button.custom_minimum_size = Vector2(180.0, 34.0)
	toggle_button.add_to_group("blocks_world_input")
	modal_layer.add_child(toggle_button)
	toggle_button.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	toggle_button.offset_left = -204.0
	toggle_button.offset_right = -24.0
	toggle_button.offset_top = 192.0
	toggle_button.offset_bottom = 226.0
	toggle_button.pressed.connect(toggle_overview)

	panel = PanelContainer.new()
	panel.name = "PlayerBuildOverviewPanel"
	panel.theme = HudPanelStyleScript.make_compact_theme(14)
	panel.visible = false
	panel.custom_minimum_size = PANEL_SIZE
	panel.size = PANEL_SIZE
	panel.clip_contents = true
	panel.add_to_group("blocks_world_input")
	modal_layer.add_child(panel)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 14)
	margin.add_theme_constant_override("margin_right", 14)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	panel.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 8)
	margin.add_child(vbox)

	var header := HBoxContainer.new()
	vbox.add_child(header)
	var title_lbl := Label.new()
	title_lbl.text = "神明祝福 · 天赋 · 共鸣总览"
	title_lbl.add_theme_font_size_override("font_size", 17)
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(title_lbl)

	var close_btn := Button.new()
	close_btn.name = "CloseBuildOverviewButton"
	close_btn.text = "关闭"
	close_btn.add_theme_font_size_override("font_size", 14)
	close_btn.pressed.connect(close_overview)
	header.add_child(close_btn)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	vbox.add_child(scroll)

	_rich_text = RichTextLabel.new()
	_rich_text.name = "OverviewRichText"
	_rich_text.bbcode_enabled = true
	_rich_text.fit_content = true
	_rich_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rich_text.add_theme_font_size_override("normal_font_size", 13)
	_rich_text.add_theme_font_size_override("bold_font_size", 13)
	scroll.add_child(_rich_text)

	var bctx: Variant = level_node.get(&"combat_context") if is_instance_valid(level_node) else null
	if bctx != null and bctx.get(&"draft") != null:
		_draft_ref = weakref(bctx.draft)
		if bctx.draft.has_signal(&"card_applied") and not bctx.draft.card_applied.is_connected(_on_card_applied):
			bctx.draft.card_applied.connect(_on_card_applied)

	_center_panel()
	refresh()


func _exit_tree() -> void:
	var draft: Variant = _draft_ref.get_ref() if _draft_ref != null else null
	if draft != null and draft.has_signal(&"card_applied") and draft.card_applied.is_connected(_on_card_applied):
		draft.card_applied.disconnect(_on_card_applied)


func _on_card_applied(_card: Variant, _target: Variant) -> void:
	refresh()


func _center_panel() -> void:
	if not is_instance_valid(panel):
		return
	panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	var vp := panel.get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		vp = Vector2(1080.0, 768.0)
	var sz := Vector2(minf(PANEL_SIZE.x, vp.x - 32.0), minf(PANEL_SIZE.y, vp.y - 32.0))
	panel.size = sz
	panel.position = Vector2(
		clampf((vp.x - sz.x) * 0.5, 16.0, maxf(16.0, vp.x - sz.x - 16.0)),
		clampf((vp.y - sz.y) * 0.5, 16.0, maxf(16.0, vp.y - sz.y - 16.0))
	)


func open_overview() -> void:
	if not is_instance_valid(panel) or not preload("res://Scripts/utils/BattleInput.gd").ui().acquire(panel, &"panel", close_overview): return
	refresh()
	if is_instance_valid(panel):
		panel.visible = true
		_center_panel()


func close_overview() -> void:
	if preload("res://Scripts/utils/BattleInput.gd").ui() != null: preload("res://Scripts/utils/BattleInput.gd").ui().release(panel)
	if is_instance_valid(panel):
		panel.visible = false


func toggle_overview() -> void:
	if is_instance_valid(panel) and panel.visible:
		close_overview()
	else:
		open_overview()


func refresh() -> void:
	var lvl := _level_ref.get_ref() as Node if _level_ref != null else null
	var bctx: Variant = lvl.get(&"combat_context") if is_instance_valid(lvl) else null
	var lines: Array[String] = []
	var total_blessings := 0
	var talent_count := 0
	var unit_card_lines: Array[String] = []

	# 1. 五神系共鸣进度
	lines.append("[b][color=#FBBF24]一、五神系共鸣进度[/color][/b]")
	if bctx != null and bctx.get(&"synergies") != null:
		var syn = bctx.synergies
		var defs: Dictionary = syn._definitions
		if defs.is_empty():
			lines.append("  暂无共鸣定义")
		else:
			for sid in defs.keys():
				var def = defs[sid]
				var cnt: int = int(syn._external_counts.get(def.required_tag, 0)) + int(syn._count_bonuses.get(sid, 0))
				var req := 3
				if def.tiers is Array and not def.tiers.is_empty():
					req = int(def.tiers[0].get("required_count", 3))
				var active: bool = syn.get_active_tier(sid) >= 0
				var state_str := "[color=#FBBF24][已激活][/color]" if active else "[color=#9CA3AF][未激活][/color]"
				var p_title: String = str(PANTHEON_NAMES.get(sid, str(def.title) if not str(def.title).is_empty() else str(sid)))
				lines.append("  • %s (%d/%d) %s" % [p_title, cnt, req, state_str])
	else:
		lines.append("  暂无共鸣数据")

	# 2. 已持有神明祝福
	lines.append("")
	lines.append("[b][color=#60A5FA]二、已持有神明祝福[/color][/b]")
	if bctx != null and bctx.get(&"draft") != null:
		var stacks: Dictionary = bctx.draft.card_stacks
		if stacks.is_empty():
			lines.append("  [color=#9CA3AF]暂未获得神明祝福[/color]")
		else:
			var card_lookup: Dictionary = {}
			for c in bctx.draft.pool:
				if c != null:
					card_lookup[c.card_id] = c
			for c in ContentRegistryScript.get_blessings():
				if c != null and not card_lookup.has(c.card_id):
					card_lookup[c.card_id] = c
			for cid in stacks.keys():
				var cnt := int(stacks[cid])
				var card: Variant = card_lookup.get(cid)
				if card != null and CardDraftService.OrdinaryCards.is_ordinary(card):
					for unit in bctx.get_active_allies():
						if bctx.has_unit_bundle(unit, "card:%s" % cid):
							unit_card_lines.append("  • %s · %s" % [unit.title, card.title])
					continue
				total_blessings += cnt
				if card != null:
					var rarity_i := clampi(int(card.get(&"rarity")), 0, 5)
					var r_col: String = ItemFormatterScript.get_rarity_color(rarity_i)
					var scope_str: String = str(SCOPE_NAMES.get(int(card.get(&"card_scope")), "祝福"))
					if card.get(&"is_duo_boon") == true:
						scope_str = "双神联动·" + scope_str
					elif card.get(&"is_chaos_boon") == true:
						scope_str = "混沌契约·" + scope_str
					var max_lv: int = bctx.draft.get_card_max_level(card) if bctx.draft.has_method(&"get_card_max_level") else 1
					var lv_str := "Lv.%d/%d" % [cnt, max_lv]
					if max_lv > 1 and cnt >= max_lv:
						lv_str += " [color=#FBBF24][已满级][/color]"
					lines.append("  • [color=%s]%s[/color] %s [%s] — %s" % [
						r_col, str(card.get(&"title")), lv_str, scope_str, str(card.get(&"desc"))
					])
				else:
					lines.append("  • %s Lv.%d" % [String(cid), cnt])
	else:
		lines.append("  [color=#9CA3AF]暂未获得神明祝福[/color]")

	if not unit_card_lines.is_empty():
		lines.append("")
		lines.append("[b][color=#75EBD5]普通卡 · 单塔强化[/color][/b]")
		lines.append_array(unit_card_lines)

	# 3. 玩家天赋
	lines.append("")
	lines.append("[b][color=#4ADE80]三、玩家天赋[/color][/b]")
	var pc: Variant = SOS.main.player_controller if is_instance_valid(SOS.main) else null
	if is_instance_valid(pc) and pc.get(&"player_talent_map") is Dictionary:
		var t_map: Dictionary = pc.player_talent_map
		if t_map.is_empty():
			lines.append("  [color=#9CA3AF]暂未装备玩家天赋[/color]")
		else:
			for tk in t_map.keys():
				var tal: Variant = t_map[tk]
				if is_instance_valid(tal):
					talent_count += 1
					var t_title := str(tal.get(&"title")) if tal.get(&"title") != null and not str(tal.get(&"title")).is_empty() else str(tk)
					var t_desc := str(tal.get(&"desc")) if tal.get(&"desc") != null else ""
					lines.append("  • [color=#86EFAC]%s[/color] — %s" % [t_title, t_desc])
	else:
		lines.append("  [color=#9CA3AF]暂未装备玩家天赋[/color]")

	# 4. 全局战局属性加成
	lines.append("")
	lines.append("[b][color=#C084FC]四、全局战局属性加成[/color][/b]")
	if bctx != null and bctx.get(&"global_stats") is Dictionary and not bctx.global_stats.is_empty():
		var gs_parts: Array[String] = []
		for gk in bctx.global_stats.keys():
			var val := float(bctx.global_stats[gk])
			if is_zero_approx(val):
				continue
			var gname: String = str(GLOBAL_STAT_NAMES.get(StringName(str(gk)), str(gk)))
			if absf(val) <= 2.0 and StringName(str(gk)) != &"wave_bonus_gold":
				gs_parts.append("  • %s: %.1f%%" % [gname, val * 100.0])
			else:
				gs_parts.append("  • %s: %.1f" % [gname, val])
		if gs_parts.is_empty():
			lines.append("  [color=#9CA3AF]暂无全局属性加成[/color]")
		else:
			lines.append_array(gs_parts)
	else:
		lines.append("  [color=#9CA3AF]暂无全局属性加成[/color]")

	if is_instance_valid(_rich_text):
		_rich_text.text = "\n".join(lines)
	if is_instance_valid(toggle_button):
		toggle_button.text = "祝福与天赋 (%d)" % (total_blessings + talent_count)
