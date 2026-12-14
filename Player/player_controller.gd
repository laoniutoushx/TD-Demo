class_name PlayerController extends Node3D
const BattleInput = preload("res://Scripts/utils/BattleInput.gd")
const RTSPicker = preload("res://Scripts/utils/RTSPicker.gd")
signal hovered_target_changed(target: Node)

var _current_hovered_target: Node = null:
	set(value):
		if _current_hovered_target == value:
			return
		if is_instance_valid(_current_hovered_target):
			var callback := _hover_proxy_exiting.bind(_current_hovered_target.get_instance_id())
			if _current_hovered_target.tree_exiting.is_connected(callback):
				_current_hovered_target.tree_exiting.disconnect(callback)
		_current_hovered_target = value
		if is_instance_valid(value) and is_instance_valid(value.get_parent()) and value.get_parent().is_in_group(RTSPicker.ProxyPool.GROUP):
			value.tree_exiting.connect(_hover_proxy_exiting.bind(value.get_instance_id()))
		_sync_proxy_focus()
		hovered_target_changed.emit(_current_hovered_target)

@onready var item_hud: PackedScene = load("res://Components/item_indicator/item_hud.tscn")
@onready var selection_box: SelectionBox = %SelectionBox
@onready var skill_scope_indicator: Node3D = %SkillScopeIndicator

func show_skill_scope(radius: float, caster: BaseUnit = null, max_distance: float = 0.0) -> void:
	if is_instance_valid(skill_scope_indicator):
		skill_scope_indicator.show_scope(radius, caster, max_distance)

func hide_skill_scope() -> void:
	if is_instance_valid(skill_scope_indicator):
		skill_scope_indicator.hide_scope()


# 玩家幸运值（随机因子）
@export var lucky_factor: float = 0.0



@export var wood: int = 0
func set_wood(s: Object, value: int) -> void:	# from _on_unit_logic_death
	if wood < value:
			total_wood += value - wood	# 统计总收入
	wood = value
	SignalBus.wood_changed.emit(s, wood)
	# print("wood changed %s" % [wood])


@export var money: int = 0
func set_money(s: Object, value: int) -> void:	# from _on_unit_logic_death
	if money < value:
		total_money += value - money	# 统计总收入

	money = value
	SignalBus.money_changed.emit(s, money)
	# print("money changed %s" % [money])



# Player Status
var death_unit_num = 0	# 玩家击杀单位数
var player_score = 0	# 玩家积分数
var total_wood = 0	# 玩家采集木材数
var total_money = 0	# 玩家采集金钱数

# ===================================

var client_id: String = OS.get_unique_id()
var player_idx: int
var player_group_idx: int 

# 玩家天赋信息
var player_talent_map: Dictionary = {}


var outline_material: ShaderMaterial
var _outline_materials: Dictionary = {}

func get_outline_material_for_target(target: Variant) -> ShaderMaterial:
	var category := "neutral"
	if target is TreasureChest:
		category = "chest"
	elif target is Node and (target as Node).is_in_group("warehouse_towers"):
		category = "chest"
	elif target is BaseUnit:
		if (target as BaseUnit).player_group == player_group_idx:
			category = "ally"
		else:
			category = "enemy"
			
	if _outline_materials.has(category) and _outline_materials[category] != null:
		return _outline_materials[category]
		
	var shader = load("res://Asserts/shared/shader/3d/outline/outline.gdshader")
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.render_priority = 0
	
	match category:
		"ally":
			mat.set_shader_parameter("outline_color", Color(0.25, 0.95, 0.45, 1.0))
			mat.set_shader_parameter("outline_thickness", 0.030)
			mat.set_shader_parameter("pulse_speed", 2.5)
			mat.set_shader_parameter("pulse_intensity", 0.12)
			mat.set_shader_parameter("enable_pulse", true)
			mat.set_shader_parameter("distance_adaptive", true)
		"enemy":
			mat.set_shader_parameter("outline_color", Color(1.0, 0.25, 0.25, 1.0))
			mat.set_shader_parameter("outline_thickness", 0.035)
			mat.set_shader_parameter("pulse_speed", 3.5)
			mat.set_shader_parameter("pulse_intensity", 0.18)
			mat.set_shader_parameter("enable_pulse", true)
			mat.set_shader_parameter("distance_adaptive", true)
		"chest":
			mat.set_shader_parameter("outline_color", Color(1.0, 0.82, 0.15, 1.0))
			mat.set_shader_parameter("outline_thickness", 0.032)
			mat.set_shader_parameter("pulse_speed", 2.0)
			mat.set_shader_parameter("pulse_intensity", 0.15)
			mat.set_shader_parameter("enable_pulse", true)
			mat.set_shader_parameter("distance_adaptive", true)
		_:
			mat.set_shader_parameter("outline_color", Color(0.35, 0.85, 1.0, 1.0))
			mat.set_shader_parameter("outline_thickness", 0.030)
			mat.set_shader_parameter("pulse_speed", 2.5)
			mat.set_shader_parameter("pulse_intensity", 0.12)
			mat.set_shader_parameter("enable_pulse", true)
			mat.set_shader_parameter("distance_adaptive", true)
			
	_outline_materials[category] = mat
	return mat


# Player corsor 
var cursor_default = load("res://Asserts/Images/indicator/cursor_point.png")
var cursor_target = load("res://Asserts/Images/indicator/target_select.png")
var cursor_building = load("res://Asserts/Images/indicator/cursor_building.png")

# Skill Indicator Grid Map Material
var skill_indicator_grid_map_material: ShaderMaterial = load("res://Test/glow shader test 2/glow 3d - chocked.tres")


# player status（unique status）互斥状态，全局唯一
enum PLAYER_STATUS {
	DEFAULT,
	CHOOSING_TARGETED_UNIT,
	CHOOSING_BUILDING_AREA,
	DROPING_ITEM,
	CHOOSING_TALENT
}

var player_status = PLAYER_STATUS.DEFAULT:
	set(value):
		if player_status == value: return
		player_status = value
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.cursor_policy): SOS.main.cursor_policy.sync_mode()
		if value != PLAYER_STATUS.DEFAULT and is_instance_valid(selection_box):
			selection_box.cancel_selection("player_mode_changed")




# 当前鼠标位置所在单位
var cur_unit_map: Dictionary = {}
var _selection_ids: Dictionary = {}
var _selection_refresh_pending := false


func _sync_proxy_focus() -> void:
	if not is_inside_tree() or not get_tree().has_group(RTSPicker.ProxyPool.GROUP):
		return
	for pool in get_tree().get_nodes_in_group(RTSPicker.ProxyPool.GROUP):
		if pool.get_viewport() == get_viewport():
			pool.set_focus(_current_hovered_target, _selection_ids)


func _hover_proxy_exiting(id: int) -> void:
	# A selected unit may already have been removed by the preceding listener.
	if not is_instance_valid(_current_hovered_target) or _current_hovered_target.get_instance_id() != id:
		return
	cur_unit_map.erase(id)
	_last_hover_mouse_pos = Vector2.INF
	_current_hovered_target = null


static func is_live_selection_unit(unit: Variant) -> bool:
	return is_instance_valid(unit) and unit is BaseUnit and unit.is_inside_tree() and not unit.is_queued_for_deletion() and unit.is_alive()


func _live_selection() -> Dictionary:
	var result := {}
	for id in _selection_ids:
		var unit := instance_from_id(id)
		if is_live_selection_unit(unit):
			result[id] = unit
	return result


func _disconnect_selected_unit(id: int) -> void:
	var unit := instance_from_id(id) as BaseUnit
	if not is_instance_valid(unit):
		return
	var exiting := _forget_selected_unit.bind(id)
	if unit.tree_exiting.is_connected(exiting):
		unit.tree_exiting.disconnect(exiting)
	if unit.logical_death.is_connected(_on_selected_unit_death):
		unit.logical_death.disconnect(_on_selected_unit_death)
	unit.hide_selected_circle()


func _on_selected_unit_death(unit: BaseUnit) -> void:
	_forget_selected_unit(unit.get_instance_id())


func _forget_selected_unit(id: int) -> void:
	if not _selection_ids.erase(id):
		return
	_disconnect_selected_unit(id)
	if is_instance_valid(_current_hovered_target) and _current_hovered_target.get_instance_id() == id:
		CommonUtil.remove_outline_from_unit(_current_hovered_target)
		_current_hovered_target = null
		cur_unit_map.erase(id)
		_last_hover_mouse_pos = Vector2.INF
	else:
		_sync_proxy_focus()
	if not _selection_refresh_pending:
		_selection_refresh_pending = true
		_publish_selection_invalidation.call_deferred()


func _publish_selection_invalidation() -> void:
	if not _selection_refresh_pending:
		return
	_selection_refresh_pending = false
	if is_queued_for_deletion() or not is_instance_valid(SOS.main) or SOS.main.player_controller != self:
		return
	if SOS.main.level_controller.battle_active:
		SignalBus.player_selection_invalidated.emit(_live_selection())


func _exit_tree() -> void:
	for id in _selection_ids:
		_disconnect_selected_unit(id)
	_selection_ids.clear()
	_current_hovered_target = null
	_sync_proxy_focus()
	_selection_refresh_pending = false


# 玩家鼠标移动范围限制
var limit_center: Vector3
var limit_radius: float
var is_limit_move: bool = false


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	# 开启输入监听（确保原生 InputEventMouseMotion 零延迟触发 Hover）
	set_process_unhandled_input(true)

	# 加载 图标 资源
	CommonUtil.load_resources_to_container_from_directory("res://Asserts/Images/icon/")
	CommonUtil.load_resources_to_container_from_directory("res://Asserts/shared/shader/3d/blood/")	# 血迹贴图

	# Signal 监听
	#SignalBus.ray_picker_regist.emit(click_to_select)
	SignalBus.unit_logic_death.connect(_on_unit_logic_death)
	player_idx = get_player_idx()
	player_group_idx = get_player_group_idx()
	
	outline_material = preload("res://Asserts/shared/shader/3d/outline/outline_mat.tres")

	# 设置鼠标光标
	Input.set_custom_mouse_cursor(cursor_default)

	# player 初始化 money、wood 值
	set_money(self, 20)
	set_wood(self, 0)


# 添加玩家天赋
func add_talent(talent_code: String) -> void:
	# 添加玩家天赋
	if !player_talent_map.has(talent_code):
		var talent: Talent = SystemUtil.talent_system.initialize_talent(talent_code)

		# 如果天赋脚本实例化成功
		if talent:
			self.add_child(talent)

		if talent:
			player_talent_map[talent_code] = talent
			CommonUtil.debug_log(["add player talent %s" % talent_code])
		else:
			printerr("ERROR: player talent %s not found" % talent_code)
	else:
		printerr("ERROR: player talent %s already exists" % talent_code)



# 获取玩家索引信息
func get_player_idx():
	return 0

func get_player_group_idx():
	return 0


# 限制玩家鼠标移动范围
func limit_move(center: Vector3, radius: float):
	limit_center = center
	limit_radius = radius    # ? 为什么要 3 倍
	is_limit_move = true


func not_limit_move():
	is_limit_move = false    



# mouse coursor 切换
func switch_cursor(cousor: Constants.CURSOR_STATUS) -> void:
	if cousor == Constants.CURSOR_STATUS.DEFAULT:
		Input.set_custom_mouse_cursor(cursor_default, Input.CURSOR_ARROW, Vector2(0, 0))
	elif cousor == Constants.CURSOR_STATUS.TARGETED:
		Input.set_custom_mouse_cursor(cursor_target, Input.CURSOR_ARROW, Vector2(16, 16))
	elif cousor == Constants.CURSOR_STATUS.HAND:
		# 完全清除自定义光标
		# Input.set_custom_mouse_cursor(null)
		Input.set_custom_mouse_cursor(cursor_building, Input.CURSOR_ARROW, Vector2(16, 16))



# 选中单位		
# TODO click select && frame select (click select trigger when show circle, but unit will move out to candidate， how to stop it）
func refresh_selection_units(unit_map: Dictionary, mouse_pos: Vector3, on_selected_player_status: PLAYER_STATUS) -> void:
	_last_hover_mouse_pos = Vector2.INF
	if unit_map.size() == 1:
		var single: Variant = unit_map.values()[0]
		if is_instance_valid(single) and single is Node and single.is_in_group("challenge_gates"):
			var level := single.get_parent() as Level
			if is_instance_valid(level):
				level.open_challenge_menu()
			return
		if is_instance_valid(single) and single is Node and (single as Node).is_in_group("warehouse_towers"):
			var active_lvl: Node = SOS.main.level_controller._cur_scene if (is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller)) else null
			if not is_instance_valid(active_lvl) or active_lvl.get(&"forge_overlay") == null:
				active_lvl = (single as Node).get_parent()
			if is_instance_valid(active_lvl) and active_lvl.get(&"forge_overlay") != null:
				active_lvl.forge_overlay.open_forge()
			return
	var selection := {}
	for unit in unit_map.values():
		if is_live_selection_unit(unit) and not unit.is_in_group("warehouse_towers") and not unit.is_in_group("challenge_gates"):
			selection[unit.get_instance_id()] = unit

	for id in _selection_ids:
		if not selection.has(id):
			_disconnect_selected_unit(id)
	var next_ids := {}
	for id in selection:
		var unit: BaseUnit = selection[id]
		if not _selection_ids.has(id):
			unit.logical_death.connect(_on_selected_unit_death)
			unit.tree_exiting.connect(_forget_selected_unit.bind(id))
		next_ids[id] = true
		unit.show_selected_circle()
	_selection_ids = next_ids
	_sync_proxy_focus()
	if on_selected_player_status == PLAYER_STATUS.DEFAULT:
		_selection_refresh_pending = false
	SignalBus.player_selected_units.emit(selection, mouse_pos, on_selected_player_status)



# 选中物品	
# TODO click select && frame select (click select trigger when show circle, but unit will move out to candidate， how to stop it）
var _last_selection_items = []
func refresh_selection_items(item_map: Dictionary, mouse_pos: Vector3, on_selected_player_status: PLAYER_STATUS) -> void:
	# emit signal player_selected_units
	# SignalBus.player_selected_items.emit(unit_map, mouse_pos, on_selected_player_status)

	# 清空上次选中的物品
	if _last_selection_items.size() > 0:
		for item_hud in _last_selection_items:
			if is_instance_valid(item_hud):
				item_hud.queue_free()
		_last_selection_items.clear()

	# 在单位所在位置显示 物品提示信息
	for treasure_chest: TreasureChest in item_map.values():
		if is_instance_valid(treasure_chest) and treasure_chest.drop_item:
			var _ih = item_hud.instantiate()
			_last_selection_items.append(_ih)

			treasure_chest.add_child(_ih)
			_ih.steup(treasure_chest)



	pass




# 单位进入时，监听右键事件（攻击）与鼠标移动（Hover 轮廓高亮）
func _unhandled_input(event):
	var active_lvl: Node = SOS.main.level_controller._cur_scene if (is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller)) else null
	var transfer_ctrl: Variant = active_lvl.get(&"item_transfer_controller") if is_instance_valid(active_lvl) else null
	if is_instance_valid(transfer_ctrl) and transfer_ctrl.is_transferring():
		if transfer_ctrl.handle_transfer_input(event):
			return
	if event is InputEventMouseMotion:
		update_hover_state(event.position)
		if is_instance_valid(skill_scope_indicator) and skill_scope_indicator.visible:
			skill_scope_indicator.sync_screen_position(event.position)
		return

	if event is InputEventMouseButton and not BattleInput.pointer_available(get_viewport(), event.position): return
	if player_status != PLAYER_STATUS.DEFAULT: return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		var target_unit = null
		var camera := get_viewport().get_camera_3d()
		if camera != null:
			var context := RTSPicker.pick_action_context(camera, event.position, player_group_idx)
			if context.target_type == RTSPicker.PickResult.TargetType.ENEMY:
				target_unit = context.unit
			elif context.target_type == RTSPicker.PickResult.TargetType.ITEM:
				target_unit = context.item

		if target_unit:
			if target_unit is TreasureChest:
				for turret in PlayerSelect.units():
					if is_instance_valid(turret) and turret is Turret:
						var picked_item = SOS.main.item_system.pick_up(turret, target_unit)
						if picked_item != null:
							break
			else:
				for turret in PlayerSelect.units():
					if is_instance_valid(turret) and turret is Turret:
						if turret.enemies.has(target_unit.get_instance_id()):
							turret.current_enemy = target_unit
						else:
							CommonUtil.debug_log(["敌人 %s 不在防御塔攻击范围内" % target_unit.clz_name])
							SOS.main.message_bar.set_message("敌人不在防御塔攻击范围内")
		else:
			SOS.main.message_bar.set_message("没有可攻击的敌人单位")


var _last_hover_mouse_pos: Vector2 = Vector2(-9999.0, -9999.0)

func _resolve_hover_target(camera: Camera3D, screen_pos: Vector2) -> Node:
	for u in PlayerSelect.units():
		if is_instance_valid(u) and u is Turret:
			return RTSPicker.pick_turret_hover(camera, screen_pos, player_group_idx)
	return RTSPicker.pick_unit(camera, screen_pos)

func update_hover_state(screen_pos: Vector2) -> void:
	if PlayerSelect.is_selecting() or not BattleInput.pointer_available(get_viewport(), screen_pos):
		_last_hover_mouse_pos = Vector2.INF
		if is_instance_valid(_current_hovered_target):
			CommonUtil.remove_outline_from_unit(_current_hovered_target)
			_current_hovered_target = null
			cur_unit_map.clear()
		return
		
	# 屏幕像素微防抖：位移小于 2px 时直接短路跳过，降低高频开销
	if screen_pos.distance_squared_to(_last_hover_mouse_pos) < 4.0:
		return
	_last_hover_mouse_pos = screen_pos
		
	var camera := get_viewport().get_camera_3d()
	if camera == null: return
	
	var picked := _resolve_hover_target(camera, screen_pos)
	if picked == _current_hovered_target:
		return
		
	if is_instance_valid(_current_hovered_target):
		CommonUtil.remove_outline_from_unit(_current_hovered_target)
			
	_current_hovered_target = picked
	
	if is_instance_valid(_current_hovered_target):
		cur_unit_map.clear()
		cur_unit_map[_current_hovered_target.get_instance_id()] = _current_hovered_target
		var mat = get_outline_material_for_target(_current_hovered_target)
		CommonUtil.add_outline_to_unit(_current_hovered_target, mat)
		# 注意：此处为 Hover 阶段，绝不触发 show_selected_circle()！
		# 底部色盘仅在真正单选/框选选中时（refresh_selection_units）才按需创建并显示
	else:
		cur_unit_map.clear()


# listening unit death
func award_handle_kill(source: Object, wood_amount: int, money_amount: int, score: int) -> void:
	# No resident or borrowed actor exists. Preserve the public resource
	# notifications and ordering used by _on_unit_logic_death.
	if wood_amount > 0:
		set_wood(source, wood + wood_amount)
	if money_amount > 0:
		set_money(source, money + money_amount)
	player_score += score
	death_unit_num += 1


func _on_unit_logic_death(id: int, unit: BaseUnit):
	if unit.has_method('hide_selected_circle'):
		unit.hide_selected_circle()
	
	# 单位逻辑死亡时，清除单位网格效果（outline）等
	CommonUtil.remove_outline_from_unit(unit)
	if _current_hovered_target == unit:
		_current_hovered_target = null


	# 移出单位到当前选中单位
	cur_unit_map.erase(id)

	# 树木、金钱处理
	if unit.wood_reward > 0 and unit.exit_reason == "killed":
		set_wood(unit, wood + unit.wood_reward)

	if unit.money_reward > 0 and unit.exit_reason == "killed":
		set_money(unit, money + unit.money_reward)

	# 积分累计
	player_score += unit.score_reward
	death_unit_num += 1



# player select box 监听事件
func _on_selection_box_selecting_started() -> void:
	PlayerSelect._selecting = true

# player select box 监听事件
func _on_selection_box_selecting_finished(unit_map: Dictionary, mouse_pos: Vector3, on_selected_player_status: PLAYER_STATUS) -> void:
	PlayerSelect._selecting = false

	var item_map: Dictionary = {}


	for v in unit_map.values():
		if is_instance_valid(v) and v is TreasureChest:
			item_map[v.get_instance_id()] = v
			unit_map.erase(v.get_instance_id())


	refresh_selection_units(unit_map, mouse_pos, on_selected_player_status)
	refresh_selection_items(item_map, mouse_pos, on_selected_player_status)
	
	
static func building_price(skill: Skill) -> Vector2i:
	if skill.skill_meta_res == null or not CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):
		return Vector2i.ZERO
	var resource := skill.skill_meta_res.building_res
	return Vector2i(maxi(0, int(resource.money_cost)), maxi(0, int(resource.wood_cost))) if resource != null else Vector2i.ZERO


func validate_skill_cost(context: SkillContext) -> String:
	var skill: Skill = context.skill
	if not is_instance_valid(context.source) or not context.source.is_alive(): return "施法单位已失效"
	if context.source.mana < maxf(0.0, skill.mana_cost): return "魔法不足"
	if CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):
		var resource: BaseUnitResource = skill.skill_meta_res.building_res
		if resource == null: return "建筑配置缺失"
		if wood < _skill_wood_cost(skill): return "木材不足"
		if money < building_price(skill).x: return "金币不足"
	elif wood < _skill_wood_cost(skill):
		return "木材不足"
	return ""

func _skill_wood_cost(skill: Skill) -> int:
	if CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):
		return building_price(skill).y
	if SOS.main.level_controller.campaign_active and skill.skill_meta_res.max_charges > 0:
		return 2
	return 0

func commit_skill_cost(context: SkillContext) -> bool:
	if context.cost_paid: return true
	var reason := validate_skill_cost(context)
	if reason != "":
		SOS.main.message_bar.set_message(reason)
		return false
	var skill: Skill = context.skill
	var wood_cost := _skill_wood_cost(skill)
	var money_cost := 0
	if CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, skill.effect_type):
		money_cost = building_price(skill).x
	var mana_cost := maxf(0.0, skill.mana_cost)
	context.cost_paid = true
	context.paid_wood = wood_cost
	context.paid_money = money_cost
	context.paid_mana = mana_cost
	wood -= wood_cost
	money -= money_cost
	context.source.mana -= mana_cost
	if wood_cost > 0: SignalBus.wood_changed.emit(skill, wood)
	if money_cost > 0: SignalBus.money_changed.emit(skill, money)
	return true

func refund_skill_cost(context: SkillContext) -> bool:
	if context == null or not context.cost_paid:
		return false
	context.cost_paid = false
	if context.paid_charge and is_instance_valid(context.skill):
		context.paid_charge = false
		context.skill.refund_charge()
	var r_wood := context.paid_wood
	var r_money := context.paid_money
	var r_mana := context.paid_mana
	context.paid_wood = 0
	context.paid_money = 0
	context.paid_mana = 0.0
	if r_wood > 0:
		wood += r_wood
		SignalBus.wood_changed.emit(context.skill, wood)
	if r_money > 0:
		money += r_money
		SignalBus.money_changed.emit(context.skill, money)
	if r_mana > 0.0 and is_instance_valid(context.source):
		context.source.mana = minf(context.source.max_mana, context.source.mana + r_mana)
	return true

func _on_skill_released(_context: SkillContext) -> void:
	# Costs are committed once before Release, never from a notification signal.
	pass


# Player Selected Unit
class PlayerSelect:
	static var _selecting := false
	static var _candidate_selected_unit: Dictionary = {}
	static func is_selecting() -> bool:
		return _selecting


	static func _active_controller() -> PlayerController:
		return SOS.main.player_controller if is_instance_valid(SOS.main) else null


	static func contains_unit(unit: Object) -> bool:
		var controller := _active_controller()
		return is_instance_valid(controller) and PlayerController.is_live_selection_unit(unit) and controller._selection_ids.has(unit.get_instance_id())


	static func units() -> Array:
		return unit_map().values()


	static func unit_map() -> Dictionary:
		var controller := _active_controller()
		return controller._live_selection() if is_instance_valid(controller) else {}

	# Candidate Units
	static func clear_candidate():
		_candidate_selected_unit.clear()
	
	static func contains_candidate(unit) -> bool:
		if unit != null:
			return _candidate_selected_unit.keys().has(unit.get_instance_id())
		return unit != null
		
	static func candidates() -> Array:
		return _candidate_selected_unit.values()
	
	static func add_candidate_unit(unit) -> Object:
		if unit != null:
			_candidate_selected_unit[unit.get_instance_id()] = unit
		return null
	
	static func remove_candidate_unit(unit) -> bool:
		if unit != null:
			return _candidate_selected_unit.erase(unit.get_instance_id())
		return unit == null



# 定义玩家单选单位（SelectArea）
