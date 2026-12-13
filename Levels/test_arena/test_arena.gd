extends Node3D

const BattleContext = preload("res://System/combat/battle_context.gd")
const BakedPathDataScript = preload("res://System/movement/baked_path_data.gd")

@onready var ui: Node = $UI
@onready var action_bar: ActionBar = $ActionBar
@onready var turret_manager: TurretManager = $TurretManager
@onready var loop_path: Path3D = $Path3D

var item_transfer_controller: Node
var combat_context: BattleContext
var _baked_square_path: BakedPathDataScript = null

var _turret_entries: Array[Dictionary] = [] # [{name, path, res}]
var _enemy_entries: Array[Dictionary] = []  # [{name, path, res}]

var _ally_towers: Array[BaseUnit] = []
var _enemy_towers: Array[BaseUnit] = []
var _loop_enemies: Array[BaseUnit] = []
var _enemies_paused: bool = false

# UI refs
var _ally_opt: OptionButton
var _enemy_tower_opt: OptionButton
var _enemy_unit_opt: OptionButton
var _count_opt: OptionButton
var _hp_opt: OptionButton
var _pause_btn: Button
var _status_label: Label
var _panel_body: VBoxContainer
var _toggle_btn: Button


func _enter_tree() -> void:
	combat_context = BattleContext.new(SOS.main.level_controller.session_id)
	if SOS.main.level_controller._cur_scene == self:
		load("res://System/damage_system/damage_resolver.gd").set_active_battle(combat_context)


func _physics_process(delta: float) -> void:
	if combat_context == null or not SOS.main.level_controller.battle_active:
		return
	combat_context.advance(delta, SystemUtil.skill_system.combat_ticker, SystemUtil.buff_system.buff_service)


func _exit_tree() -> void:
	if combat_context != null:
		combat_context.clear()
		load("res://System/damage_system/damage_resolver.gd").clear_active_battle(combat_context)


func _ready() -> void:
	var modal_layer := CanvasLayer.new()
	modal_layer.layer = 30
	add_child(modal_layer)
	item_transfer_controller = preload("res://Components/hud/item_transfer_controller.gd").new()
	add_child(item_transfer_controller)
	item_transfer_controller.setup(self, modal_layer)
	var health_layer := CanvasLayer.new()
	health_layer.layer = 0
	add_child(health_layer)
	var health_bars := Control.new()
	health_bars.set_script(preload("res://Components/health_bar/screen_health_bars.gd"))
	health_layer.add_child(health_bars)

	SOS.main.apply_graphics(self)
	_baked_square_path = BakedPathDataScript.for_path3d(loop_path)

	_scan_unit_resources("res://Unit/turret/resources", _turret_entries)
	_scan_unit_resources("res://Unit/enemy/resources", _enemy_entries)
	_build_arena_hud()

	# Spawn default thunder_test_tower at center so user can test immediately
	call_deferred("_spawn_default_setup")


func _spawn_default_setup() -> void:
	var default_idx := _find_entry_index(_turret_entries, "thunder_test_tower")
	if default_idx >= 0 and is_instance_valid(_ally_opt):
		_ally_opt.select(default_idx)
		_on_spawn_ally_tower()
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
		SOS.main.message_bar.set_message("战斗测试场已就绪：右侧面板可快速拉取我方塔、敌方塔与方形循环敌军")


func _scan_unit_resources(dir_path: String, out_list: Array[Dictionary]) -> void:
	out_list.clear()
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return
	var files: Array[String] = []
	dir.list_dir_begin()
	var fname := dir.get_next()
	while fname != "":
		if not dir.current_is_dir() and fname.ends_with(".tres"):
			files.append(fname)
		fname = dir.get_next()
	dir.list_dir_end()
	files.sort()

	for f in files:
		var full := "%s/%s" % [dir_path, f]
		var res: Resource = load(full)
		if res == null:
			continue
		var code := f.get_basename()
		var display_title := code
		if "title" in res and str(res.get(&"title")).strip_edges() != "":
			display_title = "%s (%s)" % [str(res.get(&"title")), code]
		out_list.append({
			"code": code,
			"label": display_title,
			"path": full,
			"res": res,
		})


func _find_entry_index(entries: Array[Dictionary], code: String) -> int:
	for i in range(entries.size()):
		if str(entries[i].get("code", "")) == code:
			return i
	return 0 if not entries.is_empty() else -1


func _build_arena_hud() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 15
	add_child(layer)

	var panel := PanelContainer.new()
	panel.add_to_group("blocks_world_input")
	panel.custom_minimum_size = Vector2(310.0, 0.0)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.06, 0.08, 0.12, 0.90)
	style.border_color = Color(0.28, 0.56, 0.85, 0.75)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(12)
	panel.add_theme_stylebox_override("panel", style)
	layer.add_child(panel)
	panel.set_anchors_and_offsets_preset(Control.PRESET_TOP_RIGHT)
	panel.offset_left = -330.0
	panel.offset_right = -14.0
	panel.offset_top = 14.0

	var root_vb := VBoxContainer.new()
	root_vb.add_theme_constant_override("separation", 8)
	panel.add_child(root_vb)

	# Header bar
	var header := HBoxContainer.new()
	root_vb.add_child(header)
	var title_lbl := Label.new()
	title_lbl.text = "⚡ 战斗测试场"
	title_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_lbl.add_theme_font_size_override("font_size", 17)
	title_lbl.add_theme_color_override("font_color", Color(0.55, 0.88, 1.0))
	header.add_child(title_lbl)

	_toggle_btn = _make_btn("收起", func() -> void:
		_panel_body.visible = not _panel_body.visible
		_toggle_btn.text = "收起" if _panel_body.visible else "展开"
	)
	header.add_child(_toggle_btn)

	_panel_body = VBoxContainer.new()
	_panel_body.add_theme_constant_override("separation", 8)
	root_vb.add_child(_panel_body)

	# --- Section 1: Ally Tower ---
	_add_section_label(_panel_body, "1. 我方塔 (player_group = 0)")
	_ally_opt = _make_option_button(_turret_entries)
	_panel_body.add_child(_ally_opt)
	var ally_row := HBoxContainer.new()
	ally_row.add_theme_constant_override("separation", 6)
	ally_row.add_child(_make_btn("生成我方塔", _on_spawn_ally_tower, true))
	ally_row.add_child(_make_btn("清空我方塔", _on_clear_ally_towers, false))
	_panel_body.add_child(ally_row)

	_panel_body.add_child(HSeparator.new())

	# --- Section 2: Enemy Tower ---
	_add_section_label(_panel_body, "2. 敌方塔 (player_group = 1)")
	_enemy_tower_opt = _make_option_button(_turret_entries)
	var et_default := _find_entry_index(_turret_entries, "turret")
	if et_default >= 0:
		_enemy_tower_opt.select(et_default)
	_panel_body.add_child(_enemy_tower_opt)
	var et_row := HBoxContainer.new()
	et_row.add_theme_constant_override("separation", 6)
	et_row.add_child(_make_btn("生成敌方塔", _on_spawn_enemy_tower, true))
	et_row.add_child(_make_btn("清空敌方塔", _on_clear_enemy_towers, false))
	_panel_body.add_child(et_row)

	_panel_body.add_child(HSeparator.new())

	# --- Section 3: Looping Enemy Units ---
	_add_section_label(_panel_body, "3. 敌方单位 (方形循环路径)")
	_enemy_unit_opt = _make_option_button(_enemy_entries)
	var eu_default := _find_entry_index(_enemy_entries, "01_cow")
	if eu_default >= 0:
		_enemy_unit_opt.select(eu_default)
	_panel_body.add_child(_enemy_unit_opt)

	var cfg_row := HBoxContainer.new()
	cfg_row.add_theme_constant_override("separation", 6)
	_count_opt = OptionButton.new()
	_count_opt.add_to_group("blocks_world_input")
	_count_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_count_opt.add_item("数量: 1", 1)
	_count_opt.add_item("数量: 5", 5)
	_count_opt.add_item("数量: 10", 10)
	_count_opt.select(1) # default 5
	cfg_row.add_child(_count_opt)

	_hp_opt = OptionButton.new()
	_hp_opt.add_to_group("blocks_world_input")
	_hp_opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_hp_opt.add_item("默认血量", 0)
	_hp_opt.add_item("HP: 5,000", 5000)
	_hp_opt.add_item("HP: 50,000 (木桩)", 50000)
	_hp_opt.select(1) # default 5000
	cfg_row.add_child(_hp_opt)
	_panel_body.add_child(cfg_row)

	var eu_row := HBoxContainer.new()
	eu_row.add_theme_constant_override("separation", 6)
	eu_row.add_child(_make_btn("生成循环敌军", _on_spawn_loop_enemies, true))
	_pause_btn = _make_btn("暂停移动", _on_toggle_enemy_pause, false)
	eu_row.add_child(_pause_btn)
	eu_row.add_child(_make_btn("清空", _on_clear_loop_enemies, false))
	_panel_body.add_child(eu_row)

	_panel_body.add_child(HSeparator.new())

	# --- Section 4: Utilities ---
	var util_row := HBoxContainer.new()
	util_row.add_theme_constant_override("separation", 6)
	util_row.add_child(_make_btn("回满血蓝 & 清CD", _on_refill_and_reset_cd, true))
	util_row.add_child(_make_btn("返回主菜单", _on_return_menu, false))
	_panel_body.add_child(util_row)

	_status_label = Label.new()
	_status_label.add_theme_font_size_override("font_size", 12)
	_status_label.add_theme_color_override("font_color", Color(0.72, 0.80, 0.90))
	_panel_body.add_child(_status_label)
	_update_status()


func _add_section_label(parent: Control, text: String) -> void:
	var lbl := Label.new()
	lbl.text = text
	lbl.add_theme_font_size_override("font_size", 13)
	lbl.add_theme_color_override("font_color", Color(0.85, 0.90, 0.98))
	parent.add_child(lbl)


func _make_option_button(entries: Array[Dictionary]) -> OptionButton:
	var opt := OptionButton.new()
	opt.add_to_group("blocks_world_input")
	opt.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	opt.clip_text = true
	for i in range(entries.size()):
		opt.add_item(str(entries[i]["label"]), i)
	return opt


func _make_btn(text: String, cb: Callable, expand: bool = false) -> Button:
	var b := Button.new()
	b.text = text
	b.add_to_group("blocks_world_input")
	if expand:
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	b.pressed.connect(cb)
	return b


func _prune_dead(list: Array[BaseUnit]) -> void:
	for i in range(list.size() - 1, -1, -1):
		if not is_instance_valid(list[i]):
			list.remove_at(i)


func _update_status() -> void:
	if not is_instance_valid(_status_label):
		return
	_prune_dead(_ally_towers)
	_prune_dead(_enemy_towers)
	_prune_dead(_loop_enemies)
	_status_label.text = "我方塔: %d | 敌方塔: %d | 循环敌军: %d" % [
		_ally_towers.size(), _enemy_towers.size(), _loop_enemies.size()
	]


func _next_ally_slot_pos() -> Vector3:
	_prune_dead(_ally_towers)
	var idx := _ally_towers.size()
	# Neat 3x3 grid inside the inner square (-5..5)
	var offsets := [
		Vector3(0, 0, 0),
		Vector3(-4.5, 0, 0),
		Vector3(4.5, 0, 0),
		Vector3(0, 0, -4.5),
		Vector3(0, 0, 4.5),
		Vector3(-4.5, 0, -4.5),
		Vector3(4.5, 0, -4.5),
		Vector3(-4.5, 0, 4.5),
		Vector3(4.5, 0, 4.5),
	]
	if idx < offsets.size():
		return offsets[idx]
	var ang := float(idx) * 0.85
	return Vector3(cos(ang) * 7.5, 0.0, sin(ang) * 7.5)


func _next_enemy_tower_slot_pos() -> Vector3:
	_prune_dead(_enemy_towers)
	var idx := _enemy_towers.size()
	# Place enemy towers cleanly outside the square track on the right/top/left/bottom
	var ring_radius := 18.5
	var ang := float(idx) * 0.55
	return Vector3(cos(ang) * ring_radius, 0.0, sin(ang) * ring_radius)


func _on_spawn_ally_tower() -> void:
	if not SOS.main.level_controller.game_ui.available(): return
	if _turret_entries.is_empty():
		return
	var idx := _ally_opt.get_selected_id()
	if idx < 0 or idx >= _turret_entries.size():
		return
	var res: Variant = _turret_entries[idx]["res"]
	var tower: BaseUnit = SOS.main.unit_system.create_unit(res, 0)
	if not is_instance_valid(tower):
		return
	turret_manager.add_child(tower)
	tower.global_position = _next_ally_slot_pos()
	if "max_mana" in tower:
		tower.max_mana = maxf(float(tower.max_mana), 3000.0)
		tower.mana = tower.max_mana
	combat_context.register_unit(tower)
	_ally_towers.append(tower)
	# Auto-select newly spawned ally tower so its skills show immediately
	SignalBus.player_selected_units.emit({tower.get_instance_id(): tower}, tower.global_position, SOS.main.player_controller.PLAYER_STATUS.DEFAULT)
	_update_status()


func _on_clear_ally_towers() -> void:
	if not SOS.main.level_controller.game_ui.available(): return
	for t in _ally_towers:
		if is_instance_valid(t):
			t.queue_free()
	_ally_towers.clear()
	_update_status()


func _on_spawn_enemy_tower() -> void:
	if not SOS.main.level_controller.game_ui.available(): return
	if _turret_entries.is_empty():
		return
	var idx := _enemy_tower_opt.get_selected_id()
	if idx < 0 or idx >= _turret_entries.size():
		return
	var res: Variant = _turret_entries[idx]["res"]
	var tower: BaseUnit = SOS.main.unit_system.create_unit(res, 1)
	if not is_instance_valid(tower):
		return
	add_child(tower)
	tower.global_position = _next_enemy_tower_slot_pos()
	if not tower.is_in_group("enemy"):
		tower.add_to_group("enemy")
	var hp_override := _hp_opt.get_selected_id() if is_instance_valid(_hp_opt) else 0
	if hp_override > 0:
		tower.max_health = float(hp_override)
		tower.health = float(hp_override)
	combat_context.register_unit(tower)
	_enemy_towers.append(tower)
	_update_status()


func _on_clear_enemy_towers() -> void:
	if not SOS.main.level_controller.game_ui.available(): return
	for t in _enemy_towers:
		if is_instance_valid(t):
			t.queue_free()
	_enemy_towers.clear()
	_update_status()


func _on_spawn_loop_enemies() -> void:
	if not SOS.main.level_controller.game_ui.available(): return
	if _enemy_entries.is_empty() or _baked_square_path == null:
		return
	var idx := _enemy_unit_opt.get_selected_id()
	if idx < 0 or idx >= _enemy_entries.size():
		return
	var res: Variant = _enemy_entries[idx]["res"]
	var count := maxi(1, _count_opt.get_selected_id())
	var hp_override := _hp_opt.get_selected_id()
	var total_len := _baked_square_path.total_length

	for i in range(count):
		var enemy: BaseUnit = SOS.main.unit_system.create_unit(res, 1)
		if not is_instance_valid(enemy):
			continue
		enemy.set_meta(&"loop_path", true)
		if enemy.has_method(&"set_baked_path"):
			enemy.call(&"set_baked_path", _baked_square_path, randf_range(-0.9, 0.9))
		add_child(enemy)
		if "progress" in enemy and total_len > 1.0:
			enemy.progress = (float(i) / float(count)) * total_len
		if hp_override > 0:
			enemy.max_health = float(hp_override)
			enemy.health = float(hp_override)
		if _enemies_paused:
			enemy.set_physics_process(false)
		combat_context.register_unit(enemy)
		_loop_enemies.append(enemy)
	_update_status()


func _on_toggle_enemy_pause() -> void:
	if not SOS.main.level_controller.game_ui.available(): return
	_enemies_paused = not _enemies_paused
	_prune_dead(_loop_enemies)
	for e in _loop_enemies:
		if is_instance_valid(e):
			e.set_physics_process(not _enemies_paused)
	if is_instance_valid(_pause_btn):
		_pause_btn.text = "恢复移动" if _enemies_paused else "暂停移动"


func _on_clear_loop_enemies() -> void:
	if not SOS.main.level_controller.game_ui.available(): return
	for e in _loop_enemies:
		if is_instance_valid(e):
			e.queue_free()
	_loop_enemies.clear()
	_update_status()


func _on_refill_and_reset_cd() -> void:
	if not SOS.main.level_controller.game_ui.available(): return
	_prune_dead(_ally_towers)
	for t in _ally_towers:
		if not is_instance_valid(t):
			continue
		t.health = t.max_health
		t.mana = t.max_mana
		if "skill_map" in t and t.skill_map is Dictionary:
			for sk in t.skill_map.values():
				if is_instance_valid(sk):
					if is_instance_valid(sk.cool_down_timer):
						sk.cool_down_timer.stop()
					if sk.current_state == sk.SKILL_STATE.Cool_Down:
						sk.change_state(sk.SKILL_STATE.Idle)
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
		SOS.main.message_bar.set_message("已回满全员血蓝并重置所有技能冷却")


func _on_return_menu() -> void:
	SOS.main.level_controller.next_level("index")
