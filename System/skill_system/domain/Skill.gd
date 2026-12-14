class_name Skill extends Node3D
const BattleInput = preload("res://Scripts/utils/BattleInput.gd")
const RTSPicker = preload("res://Scripts/utils/RTSPicker.gd")

# Reference
var skill_meta_res: SkillMetaResource
var unit: BaseUnit
var target: BaseUnit
var slot: BaseSlot


# Signal
signal skill_released(skill_context: SkillContext)      # initialize_skills 时注册
signal skill_cool_down(skill_context: SkillContext)
signal skill_disabled(skill_context: SkillContext, disabled: bool)      # action bar add_elements slot 时监听 skill_disabled 事件
signal skill_level_up(skill: Skill, level: int)
signal skill_cast_end(skill_context: SkillContext)	# 技能施法结束事件（技能施法结束后，可能会触发 buff 施法结束事件）


# meta info 
@export_group("Skill Meta Steup")
var id: StringName
var code: String
@export var sort: int

@export var title: String = "Unnamed Skill"
@export var desc: String
@export var icon_path: String
@export var level: int
@export var max_level: int
@export var level_limit: int	# 技能生效等级限制
@export var next_level_limit: int	# 下一级技能生效等级限制

# 初始化释放
@export var init_release: bool
# 自动施法
@export var auto_release: bool = false :
    set(value):
        if auto_release == value:
            return
        auto_release = value
        if is_inside_tree() and is_instance_valid(skill_context) and is_instance_valid(unit) and unit.is_combat_active():
            SignalBus.skill_auto_release.emit(value, skill_context)

# 冷却时间
@export var cooldown: float = 1.0
# 魔法消耗
@export var mana_cost: float = -1
# 技能伤害范围
@export var damage_range: float = 5.0
# 技能匹配目标对象范围（目标搜索范围，例如 light_chain 下一个目标匹配范围）
@export var match_range: float = 30.0
# 技能范围
@export var range: float = 5.0
# 释放距离
@export var release_distance: float = 10.0


func get_effective_release_distance() -> float:
    if release_distance <= 0.0:
        return release_distance
    if is_instance_valid(unit) and unit.has_method(&"get_effective_cast_range"):
        return unit.get_effective_cast_range(release_distance)
    return release_distance
# 技能点数（使用次数）
@export var stock: int  = -1
# 技能伤害值
@export var value: float = 0.0
@export_enum("INHERIT", "METAL", "WOOD", "WATER", "FIRE", "EARTH", "DIVINE") var attack_element_type: int = 0
# 技能伤害值（动态扩展）
@export var value_ext: Dictionary = {
	
}

# 技能运行距离（方向性技能）
@export var run_distance: float = 10.0
# 技能轮次（技能施法次数，触发多少次）
@export var epoch: int = 1



# 技能内部控制变量
@export_group("Skill Inner Steup") 
# 初始对象数量（skill 内部单位初始数量）
@export var init_num: int = 1
# 施法持续时间
@export var cast_duration: float = -1
# 间隔时间
@export var internal_time: float = -1
# 施法前摇
@export var start_time: float = 0.1
# 施法后摇
@export var end_time: float = 0.1
# 技能轮次
@export var wave: int = 1
# 技能投射速度 米/秒
@export var projection_speed: float = 1
# 触发几率（概率控制器）
@export var probability: float


# 技能禁用检查（魔法、健康值、金钱、木材）
@export_flags("MANA", "HEALTH", "MONEY", "WOOD") var disable_check: int = 0

# consume 消耗
# level up 
# release skill


@export_flags("TARGETED", "SELF_CAST", "NO_TARGET", "DIRECTION", "CIRCLE_RANGE", "PASSIVE") var release_type: int = 1
@export_flags("FLOOR", "UNIT", "NO_TARGET", "SELF", "FRIEND", "ENEMY") var target_type: int = 1	# 0: 地面, 1: 目标, 2: 无目标
@export_flags("DAMAGE","HEAL","BUILDING","BUFF","DEBUFF") var effect_type: int = 1	# 0: 伤害, 1: 治愈, 2: 建筑，3：buff，4：debuff


# 建筑变量
@export_group("Skill Build Steup")
# 建筑升级时间
@export var building_level_up_time: float = -1
# 建筑木材消耗
@export var wood_cost: float = -1
# 建筑金钱消耗
@export var money_cost: float = -1


# 其他配置
@export_group("Skill Other Steup")




@export_group("Skill Buff")
# Buff（实例化后的buff列表）
var buff_map: Dictionary = {}


# Timer
var cool_down_timer: Timer:
    get:
        # Passive skills and unused actors need no physics timer. Keep the
        # same Timer API for HUD bindings, charge restoration and awaiters.
        if cool_down_timer == null and is_inside_tree():
            cool_down_timer = Timer.new()
            cool_down_timer.process_callback = Timer.TIMER_PROCESS_PHYSICS
            cool_down_timer.one_shot = true
            cool_down_timer.wait_time = maxf(cooldown, 0.001)
            add_child(cool_down_timer)
            if charge_capacity > 0:
                cool_down_timer.timeout.connect(restore_charge)
        return cool_down_timer
var charges_remaining := 0
var charge_capacity := 0
signal charges_changed

# 禁用 skill
var _is_disabled = false
var _mana_disabled = false
var _health_disabled = false
var _money_disabled = false
var _wood_disabled = false
var _level_disabled = false


# FSM

# which state the skill at
enum SKILL_STATE {
	Idle,
	Targeted_Indicate,
    Building_Indicate,
    Direction_Indicate,
    Circle_Range_Indicate,
	Release,
	Casting,
    Cool_Down,
    Disabled
}

var _is_casting = false
var current_state: SKILL_STATE
var mouse_click_check = false
var _cooldown_token: int = 0

var skill_context: SkillContext

# AI 相关（技能范围判断 AREA)


## 独立概率器是否初始化
var _prob_controller: ProbabilityController = null





#################### Ready ###########################
func _ready() -> void:
    # 技能上下文构建
    # SkillContext 上下文，保存 skill: Skill, target: BaseUnit, source: BaseUnit, position: Vector3 等信息
    skill_context = SkillContext.new(self, null, unit, Vector3.ZERO)
    current_state = SKILL_STATE.Idle
    set_process_unhandled_input(false)

    charge_capacity = skill_meta_res.max_charges if skill_meta_res != null else 0
    charges_remaining = charge_capacity

    # player 监听技能释放
    skill_released.connect(SOS.main.player_controller._on_skill_released)

    # 如果技能设置为初始化时自动施法，则在此手动激活
    if init_release:
        change_state(SKILL_STATE.Release)

    # 监听单位等级提升事件
    unit.level_up.connect(_on_unit_level_up)


# 监听单位升级事件
func _on_unit_level_up(unit: BaseUnit, unit_level: int) -> void:
    # 如果单位升级了，那么 =》 
    if unit_level >= level_limit:
        CommonUtil.debug_log(["skill [%s] is idle, because unit [%s] level [%s] >= limit [%s]" % [code, unit.name, level, level_limit]])
        if current_state == SKILL_STATE.Disabled:
            change_state(SKILL_STATE.Idle)


        # 处理技能升级逻辑
        if skill_meta_res.skill_level_config and skill_meta_res.skill_level_config.size() + 1 > level:

            var next_level_skill_res: SkillMetaResource = skill_meta_res.skill_level_config[level - 1]
            if next_level_skill_res and level < max_level and unit_level >= next_level_skill_res.level_limit:
                # 刷新技能属性数据与当前等级资源引用到对应技能等级
                CommonUtil.bean_properties_copy(next_level_skill_res, self)
                skill_meta_res = next_level_skill_res

                # 刷新技能槽图标展示等级
                if slot and is_instance_valid(slot):
                    slot.reset_level(level)
                
                # 技能升级事件
                skill_level_up.emit(self, level)



# 监听所属单位攻击事件
func _on_unit_attack(source: BaseUnit, target: BaseUnit) -> void:
    if not is_instance_valid(source) or not is_instance_valid(unit) or not is_instance_valid(target) or not target.is_alive() or _prob_controller == null:
        return
    # 被动技能注册（攻击、受击触发）
    if source.get_instance_id() == unit.get_instance_id() and _prob_controller.next():
        skill_context.source = source
        skill_context.target = target
        skill_context.target_position = BaseUnit.world_position_of(target)

        # 触发技能释放
        change_state(SKILL_STATE.Release)
        # SystemUtil.skill_system.skill_release_right_now(skill_context)



# 监听所属单位魔法值变化( SkillSystem initialize_skills 方法中监听 )
func _on_mana_changed(unit: BaseUnit, left_mana: float):
    if unit.get_instance_id() == self.unit.get_instance_id():
        if mana_cost > -1:
            var next_flag := left_mana < mana_cost
            if next_flag != _mana_disabled:
                _mana_disabled = next_flag
                call_deferred("skill_disabled_check")


# 监听所属玩家木材变化( SkillSystem initialize_skills 方法中监听 )
func _on_wood_changed(source: Object, left_wood: int):
    if CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, self.effect_type):
        if skill_meta_res.building_res.wood_cost > -1:
            var next_flag := left_wood < skill_meta_res.building_res.wood_cost
            if next_flag != _wood_disabled:
                _wood_disabled = next_flag
                call_deferred("skill_disabled_check")


# 监听所属玩家金钱变化( SkillSystem initialize_skills 方法中监听 )
func _on_money_changed(source: Object, left_money: int):
    if CommonUtil.is_flag_set(SkillMetaResource.SKILL_EFFECT_TYPE.BUILDING, self.effect_type):
        if skill_meta_res.building_res.money_cost > -1:
            var next_flag := left_money < skill_meta_res.building_res.money_cost
            if next_flag != _money_disabled:
                _money_disabled = next_flag
                call_deferred("skill_disabled_check")


func skill_disabled_check() -> void:
    var next_disabled := _mana_disabled || _health_disabled || _money_disabled || _wood_disabled
    if next_disabled == _is_disabled:
        return
    _is_disabled = next_disabled
    skill_disabled.emit(skill_context, _is_disabled)
    if auto_release and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
        SystemUtil.skill_system.notify_auto_skill_state(self)




func _unhandled_input(event: InputEvent) -> void:
    if current_state == SKILL_STATE.Building_Indicate and BattleInput.ui() != null and BattleInput.ui().owns(self, &"build"):
        if (event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE) or \
           (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT):
            change_state(SKILL_STATE.Idle)
            if event is InputEventMouseButton:
                BattleInput.ui().consume_press(event)
            else:
                get_viewport().set_input_as_handled()
        return
    if not mouse_click_check or BattleInput.ui() == null or not BattleInput.ui().owns(self): return
    if current_state not in [SKILL_STATE.Targeted_Indicate, SKILL_STATE.Circle_Range_Indicate, SKILL_STATE.Direction_Indicate]:
        return
        
    # ESC 或 鼠标右键 取消施法
    if (event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE) or \
       (event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT):
        change_state(SKILL_STATE.Idle)
        if event is InputEventMouseButton:
            BattleInput.ui().consume_press(event)
        else:
            get_viewport().set_input_as_handled()
        return

    # 鼠标左键点击确认释放
    if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
        if not BattleInput.pointer_available(get_viewport(), event.position, self): return
        _handle_skill_click_cast(event.position)
        BattleInput.ui().consume_press(event)

func _handle_skill_click_cast(screen_pos: Vector2) -> void:
    var camera = get_viewport().get_camera_3d()
    if camera == null: return
    
    # 1. 目标单位检查（如果技能支持指向单位）
    if CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.UNIT, target_type):
        var picked_unit = RTSPicker.pick_unit(camera, screen_pos, _skill_target_unit_cond_matched)
        if picked_unit != null:
            if picked_unit is BaseUnit and (picked_unit as BaseUnit).player_group != SOS.main.player_controller.player_group_idx:
                if not (picked_unit as BaseUnit).is_targetable():
                    SOS.main.message_bar.set_message("目标处于无敌状态，无法选中")
                    return
                if not (picked_unit as BaseUnit).is_targetable_by_skill(self):
                    SOS.main.message_bar.set_message("目标处于魔法免疫状态，无法选中")
                    return
            # 严格施法距离校验（超出距离拒绝施法并提示）
            var eff_release_dist := get_effective_release_distance()
            if eff_release_dist > 0.0 and is_instance_valid(unit):
                var dist: float = unit.global_position.distance_to(BaseUnit.world_position_of(picked_unit))
                if dist > eff_release_dist:
                    SOS.main.message_bar.set_message("目标超出施法距离")
                    return
            _confirm_aim(picked_unit, BaseUnit.world_position_of(picked_unit))
            return

    # 2. 地面 / 范围释放检查（包括石头台阶等复杂地貌）
    var is_floor_or_range := (
        current_state == SKILL_STATE.Circle_Range_Indicate or
        current_state == SKILL_STATE.Direction_Indicate or
        CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.FLOOR, target_type)
    )
    
    if is_floor_or_range:
        var ground_pos = RTSPicker.pick_ground(camera, screen_pos)
        if ground_pos != null:
            var target_pos: Vector3 = ground_pos
            # 施法距离收敛截断（防止超出技能射程，高程以截断处地表为准）
            var eff_release_dist := get_effective_release_distance()
            if eff_release_dist > 0.0 and is_instance_valid(unit):
                var caster_pos: Vector3 = unit.global_position
                var offset := target_pos - caster_pos
                offset.y = 0.0
                if offset.length() > eff_release_dist:
                    offset = offset.normalized() * eff_release_dist
                    var clamped_x = caster_pos.x + offset.x
                    var clamped_z = caster_pos.z + offset.z
                    var clamped_y = caster_pos.y
                    var world_3d = camera.get_world_3d()
                    if world_3d != null and world_3d.direct_space_state != null:
                        var ray_query = PhysicsRayQueryParameters3D.create(
                            Vector3(clamped_x, caster_pos.y + 6.0, clamped_z),
                            Vector3(clamped_x, caster_pos.y - 12.0, clamped_z),
                            524288 | 1 | 2
                        )
                        var hit = world_3d.direct_space_state.intersect_ray(ray_query)
                        if not hit.is_empty():
                            clamped_y = hit.position.y
                    target_pos = Vector3(clamped_x, clamped_y, clamped_z)
            
            _confirm_aim(null, target_pos)
            return

    # 3. 若仅限目标单位但未点中任何有效单位
    if CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.UNIT, target_type):
        SOS.main.message_bar.set_message("没有选中任何有效单位")




func _confirm_aim(target: BaseUnit, position: Vector3) -> void:
    var prior_release := skill_context.release_id
    var prior_target := skill_context.target
    var prior_position := skill_context.target_position
    skill_context.target = target
    skill_context.target_position = position
    change_state(SKILL_STATE.Release)
    if prior_release == skill_context.release_id:
        skill_context.target = prior_target
        skill_context.target_position = prior_position


# 废弃 Decrease Decription 这个方法暂时标记为不使用
func _on_player_selected_units(unit_map: Dictionary, mouse_pos: Vector3, on_selected_player_status: PlayerController.PLAYER_STATUS) -> void:
    if current_state == SKILL_STATE.Targeted_Indicate:
        if not unit_map.is_empty():
            var min_unit = null
            var min_distance = INF  # 使用 INF 作为初始最小距离
            
            # 遍历所有单位
            for u_key in unit_map.keys():
                var unit = unit_map.get(u_key)

                # 根据 skill target type 动态判断是否满足条件
                if not _skill_target_unit_cond_matched(unit):
                    continue

                # 计算单位到原点的距离
                var distance = Vector2(unit.global_position.x, unit.global_position.z).length()
                
                # 如果找到更近的单位，更新最小距离和对应的单位
                if distance < min_distance:
                    min_distance = distance
                    min_unit = unit
            
            # 此时 min_unit 就是距离原点最近的单位
            if min_unit:
                # 在这里处理最近的单位，比如选中它
                CommonUtil.debug_log(["最近的单位距离: ", min_distance])
                CommonUtil.debug_log(["最近的单位: ", min_unit])


                skill_context.target_position = mouse_pos
                skill_context.target = min_unit

                change_state(SKILL_STATE.Release)
                SignalBus.player_selected_units.disconnect(_on_player_selected_units)
                SOS.main.player_controller.switch_cursor(Constants.CURSOR_STATUS.DEFAULT)
            else:
                CommonUtil.debug_log(["没有找到最近的单位"])
                SOS.main.message_bar.set_message("没有选中任何单位")

        else:
            CommonUtil.debug_log(["没有选中任何单位"])
            SOS.main.message_bar.set_message("没有选中任何单位")


# skill target selected unit filter
func _skill_target_unit_cond_matched(target_node: Variant) -> bool:
    if not (target_node is BaseUnit):
        return false
    var _u: BaseUnit = target_node
    var conditions = [
        # friend unit
        CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.FRIEND, target_type) and _u.player_group == SOS.main.player_controller.player_group_idx,
        # enemy unit
        CommonUtil.is_flag_set(SkillMetaResource.SKILL_TARGET_TYPE.ENEMY, target_type) and _u.player_group != SOS.main.player_controller.player_group_idx
    ]

    return conditions.any(func(x): return x)





func _can_release_by_control() -> bool:
    var caster = skill_context.source if skill_context != null and is_instance_valid(skill_context.source) else unit
    if not is_instance_valid(caster):
        return false
    if caster.get(&"is_illusion") == true and not CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, release_type):
        return false
    if caster.has_method(&"is_alive") and not caster.is_alive():
        return false
    var ctrl_svc: ControlService = SystemUtil.buff_system.control_service if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.buff_system) else null
    if ctrl_svc == null:
        return true
    if skill_meta_res != null and skill_meta_res.ability_definition != null:
        for cap in skill_meta_res.ability_definition.interrupt_controls:
            if not ctrl_svc.is_allowed(caster, cap):
                return false
        return true
    return ctrl_svc.is_allowed(caster, &"CanCast")


# Handles everything related to changing states
# You could also move each state's setup into a separate function if you had a lot to do.
var manual_user_trigger: bool = false
var _hid_action_bar_for_indicate: bool = false

func _set_action_bar_aiming_hidden(hide_bar: bool) -> void:
    var bar = BaseSlot.action_bar if is_instance_valid(BaseSlot.action_bar) else (SOS.main.get(&"action_bar") if is_instance_valid(SOS.main) else null)
    if hide_bar:
        if bar != null and bar.has_method(&"temp_hide_for_aiming"):
            bar.temp_hide_for_aiming()
            _hid_action_bar_for_indicate = true
    else:
        if _hid_action_bar_for_indicate:
            _hid_action_bar_for_indicate = false
            if bar != null and bar.has_method(&"restore_from_aiming"):
                bar.restore_from_aiming()

func refund_charge() -> void:
    if charges_remaining >= charge_capacity:
        return
    charges_remaining += 1
    if charges_remaining == charge_capacity:
        cool_down_timer.stop()
    charges_changed.emit()
    if auto_release and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
        SystemUtil.skill_system.notify_auto_skill_state(self)


func restore_charge() -> void:
    if charge_capacity <= 0 or charges_remaining >= charge_capacity:
        return
    charges_remaining += 1
    if charges_remaining < charge_capacity:
        _start_charge_timer()
    else:
        cool_down_timer.stop()
    charges_changed.emit()
    if auto_release and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
        SystemUtil.skill_system.notify_auto_skill_state(self)


func _start_charge_timer() -> void:
    var scale := unit.cooldown_scale if is_instance_valid(unit) else 1.0
    cool_down_timer.start(maxf(cooldown * scale, 0.001))


func _release_skill_context() -> void:
    var released_context := skill_context.snapshot()
    skill_released.emit(released_context)
    SystemUtil.skill_system.release(released_context)

func ui_operation_valid() -> bool:
    return PlayerController.is_live_selection_unit(unit)


func set_ui_suspended(suspended: bool) -> void:
    _update_range_indicator(not suspended and current_state != SKILL_STATE.Building_Indicate)
    if current_state in [SKILL_STATE.Circle_Range_Indicate, SKILL_STATE.Direction_Indicate]:
        var player = SOS.main.player_controller
        if suspended:
            player.hide_skill_scope()
        else:
            player.show_skill_scope(damage_range if damage_range > 0.0 else range, unit, get_effective_release_distance())
    elif current_state == SKILL_STATE.Building_Indicate:
        SOS.main.building_key_indicator.set_active(not suspended)
        var manager = SOS.main.turret_manager
        if is_instance_valid(manager):
            manager.set_preview_suspended(suspended)


func cancel_ui_aim() -> void:
    if current_state in [SKILL_STATE.Targeted_Indicate, SKILL_STATE.Circle_Range_Indicate, SKILL_STATE.Direction_Indicate, SKILL_STATE.Building_Indicate]:
        change_state(SKILL_STATE.Idle)


func change_state(new_state: SKILL_STATE, keep_building_preview: bool = false) -> void:
    var triggered_by_user := manual_user_trigger
    manual_user_trigger = false
    if is_instance_valid(unit) and unit.get(&"is_illusion") == true and new_state != SKILL_STATE.Idle and not CommonUtil.is_flag_set(SkillMetaResource.SKILL_RELEASE_TYPE.PASSIVE, release_type):
        return

    if charge_capacity > 0 and charges_remaining == 0 and new_state in [
        SKILL_STATE.Targeted_Indicate, SKILL_STATE.Direction_Indicate, SKILL_STATE.Circle_Range_Indicate, SKILL_STATE.Release
    ]:
        return

    var ui = BattleInput.ui()
    var aiming := new_state in [SKILL_STATE.Targeted_Indicate, SKILL_STATE.Circle_Range_Indicate, SKILL_STATE.Direction_Indicate, SKILL_STATE.Building_Indicate]
    if aiming:
        if not ui_operation_valid():
            return
        if new_state == SKILL_STATE.Building_Indicate and (skill_meta_res == null or skill_meta_res.building_res == null):
            if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
                SOS.main.message_bar.set_message("建筑配置缺失")
            return
        if ui == null or not ui.acquire(self, &"build" if new_state == SKILL_STATE.Building_Indicate else &"aim", cancel_ui_aim):
            return
    var aim_revision: int = ui.revision if aiming else -1
    if new_state == SKILL_STATE.Release:
        if current_state in [SKILL_STATE.Release, SKILL_STATE.Cool_Down, SKILL_STATE.Casting]: return
        if not _can_release_by_control():
            if ui != null and ui.owns(self, &"aim"):
                SOS.main.message_bar.set_message("当前无法施法")
            return
        var ab_def: AbilityDefinition = skill_meta_res.ability_definition if skill_meta_res != null else null
        if ab_def != null and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
            if not SystemUtil.skill_system.can_compile_ability(ab_def):
                return
        skill_context.cost_paid = false
        skill_context.paid_charge = false
        skill_context.paid_mana = 0.0
        skill_context.paid_wood = 0
        skill_context.paid_money = 0
        var is_player_caster := not is_instance_valid(unit) or unit.player_group == 0
        var should_charge := is_player_caster and (ab_def == null or ab_def.charge_on_accept)
        if is_player_caster:
            if should_charge:
                if not SOS.main.player_controller.commit_skill_cost(skill_context): return
            else:
                var err_reason: String = SOS.main.player_controller.validate_skill_cost(skill_context)
                if err_reason != "":
                    SOS.main.message_bar.set_message(err_reason)
                    return
        if charge_capacity > 0:
            skill_context.paid_charge = true
            charges_remaining -= 1
            if cool_down_timer.is_stopped():
                _start_charge_timer()
            charges_changed.emit()
        skill_context.release_id += 1
        if skill_context.building_factory.is_valid():
            var built: BaseUnit = skill_context.building_factory.call() as BaseUnit
            skill_context.building_factory = Callable()
            if is_instance_valid(built):
                skill_context.building = built
        if keep_building_preview and current_state == SKILL_STATE.Building_Indicate:
            if cooldown > -1:
                cool_down_timer.start(maxf(cooldown * unit.cooldown_scale, 0.001))
            _release_skill_context()
            return

    # 前置条件检查（魔耗）
    # if _is_disabled:
    #     SOS.main.message_bar.set_message("技能无法施放，魔法不足")
    #     # change_state(SKILL_STATE.Idle)
    #     return


    # 从前一个状态迁移过来时，执行操作
    var was_indicating := current_state in [
        SKILL_STATE.Targeted_Indicate,
        SKILL_STATE.Building_Indicate,
        SKILL_STATE.Circle_Range_Indicate,
        SKILL_STATE.Direction_Indicate,
    ]
    if was_indicating:
        _set_action_bar_aiming_hidden(false)
        if is_instance_valid(unit):
            unit.current_global_skill_state = 0
        if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
            SOS.main.player_controller.player_status = SOS.main.player_controller.PLAYER_STATUS.DEFAULT
            SOS.main.player_controller.switch_cursor(Constants.CURSOR_STATUS.DEFAULT)
            SOS.main.player_controller.not_limit_move()
        mouse_click_check = false

        if slot and is_instance_valid(slot):
            if slot.icon_texture and slot.icon_texture.material:
                slot.icon_texture.material.set_shader_parameter("enable_gradient", false)
            var tween = create_tween()
            tween.tween_property(slot, "scale", Vector2(1.0, 1.0), 0.1)

        _update_range_indicator(false)

        # 隐藏范围技能指示框
        if current_state == SKILL_STATE.Circle_Range_Indicate or current_state == SKILL_STATE.Direction_Indicate:
            if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
                SOS.main.player_controller.hide_skill_scope()

        if current_state == SKILL_STATE.Building_Indicate:
            if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.building_key_indicator):
                if SOS.main.building_key_indicator.has_method(&"set_active"):
                    SOS.main.building_key_indicator.set_active(false)
                else:
                    SOS.main.building_key_indicator.show_toggle()
            SignalBus.building_floor_indicator_hide.emit(skill_context)
            if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.turret_manager) and SOS.main.turret_manager.skill_context == skill_context:
                SOS.main.turret_manager.cancel_preview()

    # 旧状态
    current_state = new_state
    set_process_unhandled_input(aiming)
    if was_indicating and not aiming and ui != null:
        ui.release(self)

    match current_state:
        SKILL_STATE.Circle_Range_Indicate:
            if triggered_by_user:
                _set_action_bar_aiming_hidden(true)
            if slot and is_instance_valid(slot):
                if slot.icon_texture and slot.icon_texture.material:
                    slot.icon_texture.material.set_shader_parameter("enable_gradient", true)
                var tween = create_tween()
                tween.tween_property(slot, "scale", Vector2(1.2, 1.2), 0.1)

            # 单位技能范围指示
            _update_range_indicator(true)

            # 开启范围技能地面指示框（Decal）
            var aoe_radius = damage_range if damage_range > 0.0 else range
            if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
                SOS.main.player_controller.show_skill_scope(aoe_radius, unit, get_effective_release_distance())

            # 单位全局技能状态处理
            unit.current_global_skill_state = 1
            # PlayerStatus 切换
            SOS.main.player_controller.player_status = SOS.main.player_controller.PLAYER_STATUS.CHOOSING_TARGETED_UNIT
            # 切换为十字准星光标，保持原生鼠标流畅显示，绝不隐藏鼠标
            SOS.main.player_controller.switch_cursor(Constants.CURSOR_STATUS.TARGETED)
            mouse_click_check = true

        SKILL_STATE.Targeted_Indicate:
            if triggered_by_user:
                _set_action_bar_aiming_hidden(true)
            if slot and is_instance_valid(slot):
                if slot.icon_texture and slot.icon_texture.material:
                    slot.icon_texture.material.set_shader_parameter("enable_gradient", true)
                var tween = create_tween()
                tween.tween_property(slot, "scale", Vector2(1.2, 1.2), 0.1)

            # 单位技能范围指示
            _update_range_indicator(true)

            # 单位全局技能状态处理
            unit.current_global_skill_state = 1
            # PlayerStatus 切换
            SOS.main.player_controller.player_status = SOS.main.player_controller.PLAYER_STATUS.CHOOSING_TARGETED_UNIT
            # 切换为十字准星光标，保持原生鼠标流畅显示，绝不隐藏鼠标
            SOS.main.player_controller.switch_cursor(Constants.CURSOR_STATUS.TARGETED)
            mouse_click_check = true


        SKILL_STATE.Building_Indicate:
            if triggered_by_user:
                _set_action_bar_aiming_hidden(true)
            if slot and is_instance_valid(slot):
                if slot.icon_texture and slot.icon_texture.material:
                    slot.icon_texture.material.set_shader_parameter("enable_gradient", true)
                var tween = create_tween()
                tween.tween_property(slot, "scale", Vector2(1.2, 1.2), 0.1)

            # 单位技能范围指示
            # var range_comp = CommonUtil.get_component_by_name(unit, "RangeIndicator")
            # if range_comp:
            #     range_comp.set_radius(release_distance)

            # 单位全局技能状态处理
            unit.current_global_skill_state = 1

            # 开启 BuildingKeyIndicator（ 左键单击/ Esc 取消）
            if SOS.main.building_key_indicator.has_method(&"set_active"):
                SOS.main.building_key_indicator.set_active(true)
            else:
                SOS.main.building_key_indicator.show_toggle()

            # TODO 可以在此处注册 键盘 Esc 事件，取消 indicator


            # PlayerStatus 切换
            SOS.main.player_controller.player_status = SOS.main.player_controller.PLAYER_STATUS.CHOOSING_BUILDING_AREA
            # 切换鼠标光标
            SOS.main.player_controller.switch_cursor(Constants.CURSOR_STATUS.HAND)

            # 同步发射建筑预览信号，避免 0.1s 异步空窗导致无法取消或状态撕裂
            SignalBus.building_floor_indicator_show.emit(skill_context)
            if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.turret_manager) and not is_instance_valid(SOS.main.turret_manager.turret):
                change_state(SKILL_STATE.Idle)
                return


            
        SKILL_STATE.Release:

            # # 前置条件检查（魔耗）
            # if _is_disabled:
            #     SOS.main.message_bar.set_message("技能无法施放，魔法不足")
            #     change_state(SKILL_STATE.Idle)
            #     return            

            # 技能释放魔法消耗
            _release_skill_context()

            # 技能为持续释放（记录持续释放状态）
            if cast_duration > -1:
                _is_casting = true
                CommonUtil.delay_execution(cast_duration, self, func():
                    _is_casting = false
                    skill_cast_end.emit(skill_context)
                )

            
            if cooldown > -1 and charge_capacity == 0:
                change_state(SKILL_STATE.Cool_Down)
            else:
                change_state(SKILL_STATE.Idle)





        SKILL_STATE.Cool_Down:
            if auto_release and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
                SystemUtil.skill_system.notify_auto_skill_state(self)
            _cooldown_token += 1
            var token := _cooldown_token

            # 开始倒计时
            var cd_scale := unit.cooldown_scale if is_instance_valid(unit) else 1.0
            cool_down_timer.wait_time = maxf(cooldown * cd_scale, 0.001)
            cool_down_timer.start()

            # 槽
            if slot and is_instance_valid(slot) and is_instance_valid(slot.progress_bar):
                    slot.progress_bar.visible = true    
                    slot.set_process(true)

            await cool_down_timer.timeout
            if not is_inside_tree() or token != _cooldown_token or current_state != SKILL_STATE.Cool_Down:
                return
            
            if slot and is_instance_valid(slot) and is_instance_valid(slot.progress_bar):
                    slot.progress_bar.visible = false             
                    slot.set_process(false)

            change_state(SKILL_STATE.Idle)

            # 技能冷却完毕信号
            skill_cool_down.emit(skill_context)
            


        SKILL_STATE.Idle:
            CommonUtil.debug_log(["skill [%s] is idle" % code])
            if auto_release and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
                SystemUtil.skill_system.notify_auto_skill_state(self)

        SKILL_STATE.Disabled:
            CommonUtil.debug_log(["skill [%s] is Disabled" % code])
            if auto_release and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
                SystemUtil.skill_system.notify_auto_skill_state(self)

func _update_range_indicator(active: bool) -> void:
    if not is_instance_valid(unit):
        return
    var range_comp = CommonUtil.get_component_by_name(unit, "RangeIndicator")
    if not range_comp:
        return
    if active:
        range_comp.set_skill_range(get_effective_release_distance())
    else:
        range_comp.clear_skill_range()


func _exit_tree() -> void:
    var ui = BattleInput.ui()
    if current_state in [SKILL_STATE.Targeted_Indicate, SKILL_STATE.Circle_Range_Indicate, SKILL_STATE.Direction_Indicate, SKILL_STATE.Building_Indicate]:
        cancel_ui_aim()
    if ui != null and ui.active_owner == self:
        ui.release(self)
    CommonUtil.release_detached_nodes(buff_map)
