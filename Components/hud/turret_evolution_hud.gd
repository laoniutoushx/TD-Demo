extends Control

const TowerEvolutionServiceScript = preload("res://System/combat/tower_evolution_service.gd")
const RoguelikeForgeOverlayScript = preload("res://Components/hud/roguelike_forge_overlay.gd")
const HudPanelStyleScript = preload("res://Components/hud/hud_panel_style.gd")

var forge_overlay: Control = null
var _challenge_button: Button
var evolution_panel: PanelContainer = null
var evolution_bar: HBoxContainer = null
var info_label: Label = null
var material_picker: PanelContainer = null

var _level_ref: WeakRef = null
var _selected_turret: Turret = null
var _picker_list: ItemList = null
var _picker_recipe: OptionButton = null
var _picker_hint: Label = null
var _picker_ok_btn: Button = null
var _picker_mode: StringName = &""
var _picker_candidates: Array[Turret] = []


func setup(level_node: Node, layer: CanvasLayer) -> void:
	_level_ref = weakref(level_node)
	if not is_instance_valid(layer):
		return
	forge_overlay = RoguelikeForgeOverlayScript.new()
	layer.add_child(forge_overlay)

	var forge_btn := Button.new()
	forge_btn.name = "ForgeToggleButton"
	forge_btn.theme = HudPanelStyleScript.make_compact_theme(15)
	forge_btn.text = "神匠仓库塔"
	forge_btn.add_theme_font_size_override("font_size", 15)
	forge_btn.custom_minimum_size = Vector2(180.0, 36.0)
	forge_btn.add_to_group("blocks_world_input")
	layer.add_child(forge_btn)
	forge_btn.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	forge_btn.offset_left = -204.0
	forge_btn.offset_right = -24.0
	forge_btn.offset_top = 104.0
	forge_btn.offset_bottom = 140.0
	forge_btn.pressed.connect(func() -> void:
		if is_instance_valid(forge_overlay):
			forge_overlay.toggle_forge()
	)

	if SOS.main.level_controller.campaign_active:
		_setup_challenge_menu(level_node, layer, forge_btn)

	evolution_panel = PanelContainer.new()
	evolution_panel.name = "TurretEvolutionPanel"
	evolution_panel.theme = HudPanelStyleScript.make_compact_theme(14)
	evolution_panel.visible = false
	evolution_panel.add_to_group("blocks_world_input")
	layer.add_child(evolution_panel)
	evolution_panel.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	evolution_panel.offset_left = 180.0
	evolution_panel.offset_right = -180.0
	evolution_panel.offset_top = -304.0
	evolution_panel.offset_bottom = -228.0

	var ev_margin := MarginContainer.new()
	ev_margin.add_theme_constant_override("margin_left", 10)
	ev_margin.add_theme_constant_override("margin_right", 10)
	ev_margin.add_theme_constant_override("margin_top", 4)
	ev_margin.add_theme_constant_override("margin_bottom", 4)
	evolution_panel.add_child(ev_margin)

	var ev_vbox := VBoxContainer.new()
	ev_vbox.add_theme_constant_override("separation", 2)
	ev_margin.add_child(ev_vbox)

	info_label = Label.new()
	info_label.name = "TurretInfoLabel"
	info_label.visible = false
	info_label.custom_minimum_size = Vector2(540.0, 26.0)
	info_label.add_theme_font_size_override("font_size", 11)
	info_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	info_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	ev_vbox.add_child(info_label)

	evolution_bar = HBoxContainer.new()
	evolution_bar.name = "TurretEvolutionBar"
	evolution_bar.visible = false
	evolution_bar.alignment = BoxContainer.ALIGNMENT_CENTER
	evolution_bar.add_theme_constant_override("separation", 6)
	evolution_bar.add_to_group("blocks_world_input")
	ev_vbox.add_child(evolution_bar)

	for pair in [
		["升星", Callable(self, &"trigger_star_up")],
		["转职", Callable(self, &"trigger_branch")],
		["切换形态", Callable(self, &"trigger_switch_form")],
		["吞噬", Callable(self, &"trigger_devour")],
		["合体", Callable(self, &"trigger_fuse")],
		["出售", Callable(self, &"trigger_sell")],
	]:
		var btn := Button.new()
		btn.text = pair[0]
		btn.add_theme_font_size_override("font_size", 13)
		btn.add_to_group("blocks_world_input")
		btn.pressed.connect(pair[1])
		evolution_bar.add_child(btn)

	if not SignalBus.player_selected_units.is_connected(_on_units_selected):
		SignalBus.player_selected_units.connect(_on_units_selected)
		SignalBus.player_selection_invalidated.connect(_on_units_selected)
	if not SignalBus.unit_item_added.is_connected(_on_turret_items_or_slots_changed):
		SignalBus.unit_item_added.connect(_on_turret_items_or_slots_changed)
	if not SignalBus.unit_item_removed.is_connected(_on_turret_items_or_slots_changed):
		SignalBus.unit_item_removed.connect(_on_turret_items_or_slots_changed)
	if not SignalBus.unit_item_slots_changed.is_connected(_on_turret_slots_changed):
		SignalBus.unit_item_slots_changed.connect(_on_turret_slots_changed)


func _exit_tree() -> void:
	if SignalBus.player_selected_units.is_connected(_on_units_selected):
		SignalBus.player_selected_units.disconnect(_on_units_selected)
		SignalBus.player_selection_invalidated.disconnect(_on_units_selected)
	if SignalBus.unit_item_added.is_connected(_on_turret_items_or_slots_changed):
		SignalBus.unit_item_added.disconnect(_on_turret_items_or_slots_changed)
	if SignalBus.unit_item_removed.is_connected(_on_turret_items_or_slots_changed):
		SignalBus.unit_item_removed.disconnect(_on_turret_items_or_slots_changed)
	if SignalBus.unit_item_slots_changed.is_connected(_on_turret_slots_changed):
		SignalBus.unit_item_slots_changed.disconnect(_on_turret_slots_changed)


func _on_turret_items_or_slots_changed(unit: BaseUnit, _item: Variant = null) -> void:
	if is_instance_valid(_selected_turret) and unit == _selected_turret:
		refresh_info_label()


func _on_turret_slots_changed(unit: BaseUnit) -> void:
	if is_instance_valid(_selected_turret) and unit == _selected_turret:
		refresh_info_label()


func _get_level() -> Node:
	return _level_ref.get_ref() as Node if _level_ref != null else null


func _is_evolvable_turret(u: Variant) -> bool:
	if not (u is Turret) or not is_instance_valid(u):
		return false
	var t := u as Turret
	if not t.is_alive() or t.player_group != 0 or t.is_illusion:
		return false
	if t.clazz == null:
		return false
	var cid := str(t.clazz.get(&"clz_name"))
	if cid == "jingwei_builder" or cid == "builder" or cid.is_empty():
		return false
	var lvl := _get_level()
	if is_instance_valid(lvl):
		if t == lvl.get(&"builder"):
			return false
		var extras: Variant = lvl.get(&"_extra_builders")
		if extras is Array and t in extras:
			return false
	return true


func _set_evolution_visible(show_bar: bool) -> void:
	if is_instance_valid(evolution_panel):
		evolution_panel.visible = show_bar
	if is_instance_valid(evolution_bar):
		evolution_bar.visible = show_bar
	if is_instance_valid(info_label):
		info_label.visible = show_bar


func _on_units_selected(unit_map: Dictionary, _mouse_pos: Vector3 = Vector3.ZERO, _status: int = 0) -> void:
	var prev_selected := _selected_turret
	_selected_turret = null
	if unit_map.size() == 1:
		var u: Variant = unit_map.values()[0]
		if _is_evolvable_turret(u):
			_selected_turret = u as Turret
	if is_instance_valid(material_picker) and material_picker.visible and _selected_turret != prev_selected:
		_close_material_picker()
	if is_instance_valid(forge_overlay):
		forge_overlay.set_selected_unit(_selected_turret)
	_set_evolution_visible(_selected_turret != null)
	refresh_info_label()


func refresh_info_label() -> void:
	if not is_instance_valid(info_label):
		return
	if not _is_evolvable_turret(_selected_turret):
		_set_evolution_visible(false)
		return
	_set_evolution_visible(true)
	var rt = _selected_turret.runtime
	var star := int(rt.star_level) if rt != null else 1
	var up_cost: int = TowerEvolutionServiceScript.get_star_up_cost(_selected_turret)
	var t_name := str(_selected_turret.clazz.get(&"title")) if _selected_turret.clazz != null else "防御塔"
	var atk := float(_selected_turret.attack_value)
	var atk_bounds: Vector2 = _selected_turret.get_attack_damage_bounds() if _selected_turret.has_method(&"get_attack_damage_bounds") else Vector2(atk, atk)
	var atk_str := "%.0f-%.0f" % [atk_bounds.x, atk_bounds.y] if (atk_bounds.y - atk_bounds.x) >= 0.5 else "%.0f" % atk
	var aspd := float(_selected_turret.attack_speed)
	var rng := float(_selected_turret.attack_range)
	var crit_c := float(_selected_turret.crit_chance) * 100.0 if _selected_turret.get(&"crit_chance") != null else 0.0
	var crit_m := float(_selected_turret.crit_multiplier) if _selected_turret.get(&"crit_multiplier") != null else 1.5
	var sc_c := float(_selected_turret.spell_crit_chance) * 100.0 if _selected_turret.get(&"spell_crit_chance") != null else 0.0
	var sc_m := float(_selected_turret.spell_crit_multiplier) if _selected_turret.get(&"spell_crit_multiplier") != null else 1.5
	var m_pen := float(_selected_turret.magic_pen) * 100.0 if _selected_turret.get(&"magic_pen") != null else 0.0
	var unlocked: int = int(rt.call(&"get_unlocked_item_slots")) if rt != null and rt.has_method(&"get_unlocked_item_slots") else 3
	var max_slots: int = int(rt.call(&"get_max_item_slots")) if rt != null and rt.has_method(&"get_max_item_slots") else 3
	var spell_part := ""
	if sc_c > 0.0 or m_pen > 0.0:
		spell_part = " 法暴:%.0f%%(×%.1f)" % [sc_c, sc_m]
		if m_pen > 0.0:
			spell_part += " 法穿:%.0f%%" % m_pen
	var is_hero_tower: bool = _selected_turret.get(&"can_level_up") != false and (rt == null or rt.can_level_up) and (_selected_turret.clazz == null or _selected_turret.clazz.get(&"can_level_up") != false)
	var wood_cost: int = TowerEvolutionServiceScript.get_star_up_wood_cost(_selected_turret)
	var cost_txt := "普通塔·不可升级"
	if is_hero_tower:
		if up_cost <= 0:
			cost_txt = "升星:已满星"
		elif wood_cost > 0:
			cost_txt = "升星:%d金+%d木" % [up_cost, wood_cost]
		else:
			cost_txt = "升星:%d金" % up_cost
	if is_instance_valid(evolution_bar) and evolution_bar.get_child_count() > 0:
		var star_btn := evolution_bar.get_child(0) as Button
		if is_instance_valid(star_btn):
			star_btn.disabled = (not is_hero_tower) or up_cost <= 0
	info_label.text = "%s (%d★ Lv.%d) | 攻:%s 速:%.2f/s 射程:%.0f 暴:%.0f%%(×%.1f)%s | 槽位:%d/%d(上限%d)\n力:%.0f 敏:%.0f 灵:%.0f 骨:%.0f | %s" % [
		t_name, star, (int(rt.unit_level) if rt != null else 1), atk_str, aspd, rng, crit_c, crit_m, spell_part, _selected_turret.item_map.size(), unlocked, max_slots,
		rt.strength, rt.agility, rt.spirit, rt.constitution, cost_txt
	]


func has_valid_selection() -> bool:
	if _is_evolvable_turret(_selected_turret):
		return true
	_selected_turret = null
	_set_evolution_visible(false)
	if is_instance_valid(forge_overlay):
		forge_overlay.set_selected_unit(null)
	return false


func trigger_star_up() -> bool:
	if not preload("res://Scripts/utils/BattleInput.gd").world_idle(): return false
	if not has_valid_selection():
		return false
	if not TowerEvolutionServiceScript.can_evolve_star(_selected_turret):
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			SOS.main.message_bar.set_message("普通塔不可升级，或该英雄塔已满星")
		refresh_info_label()
		return false
	var ok := _selected_turret.request_star_up()
	refresh_info_label()
	return ok


func trigger_branch() -> bool:
	if not preload("res://Scripts/utils/BattleInput.gd").world_idle(): return false
	if not has_valid_selection():
		return false
	var next_elem := (_selected_turret.attack_element_type % 6) + 1
	var ok := _selected_turret.request_branch_element(next_elem)
	refresh_info_label()
	return ok


func trigger_switch_form() -> bool:
	if not preload("res://Scripts/utils/BattleInput.gd").world_idle(): return false
	if not has_valid_selection():
		return false
	var form_keys: Array[StringName] = []
	if _selected_turret.clazz != null:
		var forms: Variant = _selected_turret.clazz.get(&"magic_forms")
		if forms is Array:
			for entry in forms:
				if entry is Resource:
					var fid := StringName(str(entry.get(&"form_id")))
					if fid != &"":
						form_keys.append(fid)
	if form_keys.is_empty():
		return false
	var cur: StringName = _selected_turret.get_meta(&"magic_form_id", form_keys[0])
	var next_idx := (form_keys.find(cur) + 1) % form_keys.size()
	var ok := _selected_turret.switch_magic_form(form_keys[next_idx])
	refresh_info_label()
	return ok


func trigger_sell() -> bool:
	if not preload("res://Scripts/utils/BattleInput.gd").world_idle(): return false
	if not has_valid_selection():
		return false
	var lvl := _get_level()
	var tm: Variant = lvl.get(&"turret_manager") if is_instance_valid(lvl) else null
	if is_instance_valid(lvl) and SOS.main.level_controller.prototype_active:
		if not is_instance_valid(tm) or not tm.sell_prototype_tower(_selected_turret):
			return false
	else:
		var ctx = lvl.get(&"combat_context") if is_instance_valid(lvl) else null
		var ratio := clampf(float(ctx.global_stats.get(&"sell_refund_ratio", 0.5)), 0.0, 1.0) if ctx != null else 0.5
		var cost := float(_selected_turret.get_meta(&"paid_feathers", _selected_turret.clazz.money_cost if _selected_turret.clazz != null else 60))
		var refund := roundi(cost * ratio)
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
			SOS.main.player_controller.set_money(self, SOS.main.player_controller.money + refund)
		_selected_turret.do_logical_death(&"sold")
	_selected_turret = null
	_set_evolution_visible(false)
	return true


func trigger_devour() -> bool:
	return _open_material_picker(&"devour")


func trigger_fuse() -> bool:
	return _open_material_picker(&"fuse")


func _center_material_picker() -> void:
	if not is_instance_valid(material_picker):
		return
	material_picker.set_anchors_preset(Control.PRESET_TOP_LEFT)
	var target_sz := Vector2(440.0, 300.0)
	var vp := get_viewport_rect().size
	if vp.x <= 0.0 or vp.y <= 0.0:
		vp = Vector2(1080.0, 768.0)
	material_picker.size = Vector2(minf(target_sz.x, vp.x - 32.0), minf(target_sz.y, vp.y - 32.0))
	var y_min := 128.0
	var y_max := maxf(y_min, vp.y - material_picker.size.y - 16.0)
	if is_instance_valid(evolution_panel) and evolution_panel.visible:
		var ev_top := evolution_panel.get_global_rect().position.y
		if ev_top > y_min + 60.0:
			y_max = maxf(y_min, minf(y_max, ev_top - material_picker.size.y - 12.0))
	material_picker.position = Vector2(
		clampf((vp.x - material_picker.size.x) * 0.5, 16.0, maxf(16.0, vp.x - material_picker.size.x - 16.0)),
		clampf((vp.y - material_picker.size.y) * 0.5, y_min, y_max)
	)


func _ensure_material_picker() -> void:
	if is_instance_valid(material_picker):
		return
	material_picker = PanelContainer.new()
	material_picker.name = "TurretMaterialPicker"
	material_picker.theme = HudPanelStyleScript.make_compact_theme(14)
	material_picker.visible = false
	material_picker.custom_minimum_size = Vector2(420.0, 290.0)
	material_picker.add_to_group("blocks_world_input")
	if is_instance_valid(evolution_panel) and is_instance_valid(evolution_panel.get_parent()):
		evolution_panel.get_parent().add_child(material_picker)
	else:
		add_child(material_picker)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 10)
	margin.add_theme_constant_override("margin_bottom", 10)
	material_picker.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	margin.add_child(vbox)
	var lbl := Label.new()
	lbl.text = "选择材料塔与融合配方"
	lbl.add_theme_font_size_override("font_size", 16)
	vbox.add_child(lbl)

	_picker_recipe = OptionButton.new()
	_picker_recipe.add_theme_font_size_override("font_size", 14)
	var recipes: Dictionary = TowerEvolutionServiceScript.get_fusion_recipes()
	var r_idx := 0
	for rid in recipes.keys():
		var spec: Variant = recipes[rid]
		var rec_title := str(spec.get(&"title")) if spec is Resource else str((spec as Dictionary).get("title", rid))
		_picker_recipe.add_item("%s (%s)" % [rec_title, String(rid)], r_idx)
		_picker_recipe.set_item_metadata(r_idx, StringName(str(rid)))
		r_idx += 1
	_picker_recipe.item_selected.connect(func(_i: int) -> void: _refresh_picker_candidates())
	vbox.add_child(_picker_recipe)

	_picker_hint = Label.new()
	_picker_hint.custom_minimum_size = Vector2(390.0, 24.0)
	_picker_hint.add_theme_font_size_override("font_size", 13)
	_picker_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vbox.add_child(_picker_hint)

	_picker_list = ItemList.new()
	_picker_list.custom_minimum_size = Vector2(390.0, 120.0)
	_picker_list.add_theme_font_size_override("font_size", 14)
	vbox.add_child(_picker_list)

	var btns := HBoxContainer.new()
	btns.add_theme_constant_override("separation", 8)
	vbox.add_child(btns)
	_picker_ok_btn = Button.new()
	_picker_ok_btn.text = "确认"
	_picker_ok_btn.add_theme_font_size_override("font_size", 14)
	_picker_ok_btn.pressed.connect(func() -> void: confirm_material_picker())
	btns.add_child(_picker_ok_btn)
	var cancel_btn := Button.new()
	cancel_btn.text = "取消"
	cancel_btn.add_theme_font_size_override("font_size", 14)
	cancel_btn.pressed.connect(_close_material_picker)
	btns.add_child(cancel_btn)


func _refresh_picker_candidates() -> void:
	if not has_valid_selection() or not is_instance_valid(_picker_list):
		return
	var lvl := _get_level()
	var bctx: Variant = lvl.get(&"combat_context") if is_instance_valid(lvl) else null
	if bctx == null:
		return
	_picker_candidates.clear()
	_picker_list.clear()

	var self_type := str(_selected_turret.clazz.get(&"clz_name")) if _selected_turret.clazz != null else ""
	var req_types: Array = []
	var min_star := 2
	var recipe_compatible_with_self := true
	if _picker_mode == &"fuse" and is_instance_valid(_picker_recipe) and _picker_recipe.item_count > 0:
		var r_id: StringName = _picker_recipe.get_item_metadata(_picker_recipe.selected)
		var recipes: Dictionary = TowerEvolutionServiceScript.get_fusion_recipes()
		var rec: Variant = recipes.get(r_id)
		if rec != null:
			req_types = rec.get(&"required_tower_types") if rec is Resource else (rec as Dictionary).get("req_types", [])
			if rec is Resource and rec.get(&"min_star_level") != null:
				min_star = int(rec.get(&"min_star_level"))
			recipe_compatible_with_self = (self_type in req_types) and (_selected_turret.runtime != null and _selected_turret.runtime.star_level >= min_star)

	for u in bctx.get_active_allies():
		if not _is_evolvable_turret(u) or u == _selected_turret:
			continue
		var cand := u as Turret
		var c_type := str(cand.clazz.get(&"clz_name"))
		var c_star := int(cand.runtime.star_level) if cand.runtime != null else 1
		if _picker_mode == &"fuse":
			if not recipe_compatible_with_self:
				continue
			var is_normal_fodder: bool = cand.get(&"can_level_up") == false or (cand.runtime != null and not cand.runtime.can_level_up) or (cand.clazz != null and cand.clazz.get(&"can_level_up") == false)
			var req_c_star := 1 if is_normal_fodder else min_star
			if not (c_type in req_types) or c_type == self_type or c_star < req_c_star:
				continue
		elif _picker_mode == &"devour":
			if cand.clazz.get(&"tower_tier") != null and int(cand.clazz.get(&"tower_tier")) != 1:
				continue
		_picker_candidates.append(cand)
		var t_title := str(cand.clazz.get(&"title"))
		_picker_list.add_item("%s (%d★)" % [t_title, c_star])

	if _picker_list.item_count > 0:
		_picker_list.select(0)
		if is_instance_valid(_picker_hint):
			_picker_hint.text = "仅显示符合当前%s条件的材料塔：" % ("配方" if _picker_mode == &"fuse" else "吞噬")
		if is_instance_valid(_picker_ok_btn):
			_picker_ok_btn.disabled = false
	else:
		if is_instance_valid(_picker_hint):
			_picker_hint.text = "当前%s暂无符合条件的材料塔（需满足配方塔型与星级要求）" % ("配方" if _picker_mode == &"fuse" else "吞噬")
		if is_instance_valid(_picker_ok_btn):
			_picker_ok_btn.disabled = true


func _close_material_picker() -> void:
	if is_instance_valid(material_picker):
		material_picker.hide()
		var ui = preload("res://Scripts/utils/BattleInput.gd").ui()
		if ui != null:
			ui.release(material_picker)


func _open_material_picker(mode: StringName) -> bool:
	var lvl := _get_level()
	var bctx: Variant = lvl.get(&"combat_context") if is_instance_valid(lvl) else null
	if not has_valid_selection() or bctx == null:
		return false
	_ensure_material_picker()
	if not preload("res://Scripts/utils/BattleInput.gd").ui().acquire(material_picker, &"panel", _close_material_picker): return false
	_picker_mode = mode
	_picker_recipe.visible = mode == &"fuse"
	if mode == &"fuse" and _selected_turret.clazz != null and _picker_recipe.item_count > 0:
		var self_type := str(_selected_turret.clazz.get(&"clz_name"))
		var recipes: Dictionary = TowerEvolutionServiceScript.get_fusion_recipes()
		for i in _picker_recipe.item_count:
			var rid: StringName = _picker_recipe.get_item_metadata(i)
			var rec: Variant = recipes.get(rid)
			var reqs: Array = rec.get(&"required_tower_types") if rec is Resource else []
			if self_type in reqs:
				_picker_recipe.select(i)
				break
	_refresh_picker_candidates()
	material_picker.visible = true
	_center_material_picker()
	call_deferred(&"_center_material_picker")
	return true


func confirm_material_picker(candidate_idx: int = -1, recipe_id: StringName = &"") -> bool:
	if not preload("res://Scripts/utils/BattleInput.gd").ui().owns(material_picker, &"panel"):
		return false
	if not has_valid_selection():
		_close_material_picker()
		return false
	var r_id := recipe_id
	if _picker_mode == &"fuse" and r_id != &"" and is_instance_valid(_picker_recipe):
		for i in _picker_recipe.item_count:
			if _picker_recipe.get_item_metadata(i) == r_id:
				if _picker_recipe.selected != i:
					_picker_recipe.select(i)
					_refresh_picker_candidates()
				break
	var idx := candidate_idx
	if idx < 0 and is_instance_valid(_picker_list):
		var sel := _picker_list.get_selected_items()
		if not sel.is_empty():
			idx = int(sel[0])
	if idx < 0 or idx >= _picker_candidates.size():
		return false
	var mat_turret := _picker_candidates[idx]
	if not PlayerController.is_live_selection_unit(mat_turret):
		_refresh_picker_candidates()
		SOS.main.message_bar.set_message("该素材单位已离场，请重新选择")
		return false
	var ok := false
	if _picker_mode == &"devour":
		ok = _selected_turret.request_devour(mat_turret)
	elif _picker_mode == &"fuse":
		if r_id == &"" and is_instance_valid(_picker_recipe):
			r_id = _picker_recipe.get_item_metadata(_picker_recipe.selected)
		ok = _selected_turret.request_fuse(mat_turret, r_id)
	_close_material_picker()
	refresh_info_label()
	return ok

func open_challenge_menu() -> void:
	if is_instance_valid(_challenge_button):
		_challenge_button.pressed.emit()


func _setup_challenge_menu(level: Level, layer: CanvasLayer, forge_button: Button) -> void:
	var entrance := Button.new()
	_challenge_button = entrance
	entrance.text = "副本"
	entrance.theme = forge_button.theme
	entrance.add_to_group("blocks_world_input")
	layer.add_child(entrance)
	entrance.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	entrance.offset_left = -286.0
	entrance.offset_right = -212.0
	entrance.offset_top = forge_button.offset_top
	entrance.offset_bottom = forge_button.offset_bottom
	var menu := PopupMenu.new()
	entrance.add_child(menu)
	menu.id_pressed.connect(func(id: int):
		if id < 2:
			level.wave_manager.start_resource_batch(id == 1)
		else:
			level.wave_manager.start_trial(id == 3)
	)
	menu.popup_hide.connect(func():
		var ui = preload("res://Scripts/utils/BattleInput.gd").ui()
		if ui != null and not ui.suspended:
			ui.release(menu)
	)
	entrance.pressed.connect(func():
		if menu.visible:
			menu.hide()
			return
		var ui = preload("res://Scripts/utils/BattleInput.gd").ui()
		if ui == null or not ui.acquire(menu, &"panel", menu.hide):
			return
		menu.clear()
		for id in 2:
			var is_wood := id == 1
			var status := level.wave_manager.resource_batch_status(is_wood)
			menu.add_item(("%s · %s" % ["刷木（4 只 × 1 木）" if is_wood else "刷钱（8 只 × 6 金）", status]), id)
			menu.set_item_disabled(id, status != "可挑战")
		for id in range(2, 4):
			var is_healing := id == 3
			var status := level.wave_manager.trial_status(is_healing)
			menu.add_item("%s · %s" % ["治疗试炼（120 金 + 药剂）" if is_healing else "破阵试炼（80 金）", status], id)
			menu.set_item_disabled(id, status != "可挑战")
		menu.position = Vector2i(entrance.get_screen_position() + Vector2(0, entrance.size.y))
		menu.popup()
	)
