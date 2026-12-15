# BaseUnit.gd
class_name BaseUnit extends Node

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const BloodDecalSystem = preload("res://Scripts/manager/BloodDecalSystem.gd")
const UnitAnimationControllerScript = preload("res://System/animation/unit_animation_controller.gd")
const UuidUtil = preload("res://Scripts/utils/uuid.gd")
const CombatRng = preload("res://System/combat/combat_rng.gd")
static var _uid_rng := RandomNumberGenerator.new()

const CTRL_NO_DAMAGE := 1
const CTRL_NO_PHYS_DAMAGE := 2
const CTRL_NO_MAGIC_DAMAGE := 4
const CTRL_NO_TARGET := 8
const CTRL_NO_MAGIC_TARGET := 16
const CTRL_NO_MOVE := 32
const CTRL_NO_CAST := 64
const CTRL_NO_ATTACK := 128

var _control_block_mask: int = 0
var _head_anchor_offset_y: float = 1.5
var _cached_health_anchor: Node3D = null
var _hit_flash_active: bool = false
var _hit_flash_prev_overlays: Array[Material] = []


@export_group("Unit Steup")
# ref resource
var clazz: BaseUnitResource
var _combat_weak: WeakRef


func _cached_combat_reference() -> WeakRef:
	if not _pool_death:
		return weakref(self)
	if _combat_weak == null or _combat_weak.get_ref() != self:
		_combat_weak = weakref(self)
	return _combat_weak


# signal
signal logical_death(unit: BaseUnit)
signal health_changed(unit: BaseUnit, left_health: float)	# 生命值变化单位，剩余生命值
signal mana_changed(unit: BaseUnit, left_mana: float)	# 魔法变化单位，剩余魔法值
signal attack_unit(unit: BaseUnit, target: BaseUnit)	# 攻击单位，目标单位
signal level_up(unit: BaseUnit, unit_level: int)	# 单位升级
signal level_changed(unit: BaseUnit, new_level: int)
signal hud_state_changed(unit: BaseUnit)
signal _system_vitals_changed(unit: BaseUnit)
static var _split_vitals := CombatRuntime.has(&"split-vitals")


# A built-in observer can move to the private signal only when it would
# precede every public observer. Late registrations keep the original order.
func system_vitals_signal() -> Signal:
	if _split_vitals and not hud_state_changed.has_connections():
		return _system_vitals_changed
	return hud_state_changed


func watch_vitals(event: Signal, listener: Callable, enabled := true, flags := 0) -> void:
	if enabled:
		event.connect(listener, flags)
	elif event.is_connected(listener):
		event.disconnect(listener)
	runtime.publish_observer(&"OBS_SIGNAL", health_changed.has_connections() or hud_state_changed.has_connections())


func set_status_meta(flag: StringName, value: Variant) -> void:
	set_meta(flag, value)
	if flag in [&"magic_immune", &"physical_immune", &"invulnerable"]:
		runtime.publish_observer(&"OBS_META_IMMUNE", has_meta(&"magic_immune") or has_meta(&"physical_immune") or has_meta(&"invulnerable"))


func track_damage_owner(active: bool) -> void:
	runtime.publish_observer(&"OBS_RULE_OWNER", active)


func notify_hud_state_changed() -> void:
	if _split_vitals:
		_system_vitals_changed.emit(self)
	hud_state_changed.emit(self)


# signal physic_death(unit: BaseUnit)


# meta config
@export var clz_code: String
@export var clz_name: String
@export var model_path: PackedScene	# model like glb, gltf...

@export var title: String
@export var desc: String

@export var icon_path: String
@export_range(0.0, 100.0, 0.01) var aabb_scale: float	# 通过参数修正 代码获取 aabb 尺寸偏差的问题 ？？ 
@export_range(0.0, 100.0, 0.01) var aabb_height_scale: float	# 通过参数修正 代码获取 aabb 尺寸偏差的问题 ？？ 

# define unit element phase
@export_flags("WOOD", "FIRE", "EARCH", "METAL", "WATER") var element_phase: int = 0
var attack_element_type: int = 0
# Mirrors CombatTable's attribute IDs plus its non-attribute actor fields.
enum DefenseField { ELEMENT = -3, LAYERED = -2, MANA = -1, TAKEN = 8, RESIST = 25,
	CRIT_RESIST = 27, CRIT_REDUCTION = 28, PERCENT_RESIST = 29, HIT_CAP = 30 }
var defense_element_type: int = 0:
	set(value):
		defense_element_type = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.ELEMENT, value)
		_magic_dirty = true
# define how unit move on mesh ground
@export_flags("WALK", "FLYING", "SWIM") var unit_move_type: int = 0
# define unit category
@export_flags("HUMAN", "BUILDING", "DECORATE_DESTORIED", "DECORATE_FOREVER") var unit_cate = 0
# armor
@export var armor_amount: float:
	get:
		if runtime != null and runtime.vitals != null:
			return runtime.vitals.armor_at(runtime.vitals_handle)
		return armor_amount
	set(value):
		armor_amount = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_armor(runtime.vitals_handle, value)
		_magic_dirty = true
enum ARMOR_TYPE_ENUM  {
	INVINCIBLE,
	NORMAL,
	HERO,
	ENEMY,
	FRIEND
}
@export_flags("INVINCIBLE", "NORMAL", "HERO", "ENEMY", "FRIEND") var armor_type = 0
# 魔法抗性
const RESISTANCE := 1
const HIT_CAP := 2
var damage_condition_mask := 0
var _magic_store: Object
var _magic_handle := 0
var _magic_dirty := true


func _sync_magic_row() -> bool:
	var resistance := magic_resistance if use_layered_defense or not is_zero_approx(magic_resistance) else 0.0
	var limit := max_hit_hp_ratio * max_health if max_hit_hp_ratio > 0.0 and max_health > 0.0 else -1.0
	_magic_dirty = not _magic_store.set_magic(_magic_handle, damage_taken_mult, resistance, limit)
	return not _magic_dirty



@export var magic_resistance: float:
	set(value):
		magic_resistance = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.RESIST, value)
		_magic_dirty = true
		damage_condition_mask = damage_condition_mask | RESISTANCE if value != 0.0 else damage_condition_mask & ~RESISTANCE


# unit status
var runtime := preload("res://System/combat/unit_runtime.gd").new()
var health : float :
	get:
		return runtime.health
	set(value):
		var prev := health
		var clamped := clampf(value, 0.0, max_health)
		if prev != value:
			health_changed.emit(self, prev - value)
		runtime.health = clamped
		if not is_equal_approx(prev, health):
			notify_hud_state_changed()
		elif prev != health and effects_changed.is_valid():
			effects_changed.call(self)

var max_health : float :
	set(value):
		var prev := max_health
		max_health = maxf(0.0, value)
		sync_recovery_row()
		_magic_dirty = true
		var prev_hp := health
		if health > max_health:
			health = max_health
		if not is_equal_approx(prev, max_health) or not is_equal_approx(prev_hp, health):
			notify_hud_state_changed()
		elif prev != max_health and effects_changed.is_valid():
			effects_changed.call(self)
		
var mana : float :
	set(value):
		var prev := mana
		var clamped := clampf(value, 0.0, max_mana)
		mana = clamped
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.MANA, clamped)
		mana_changed.emit(self, mana)
		if not is_equal_approx(prev, mana):
			notify_hud_state_changed()
		elif prev != mana and effects_changed.is_valid():
			effects_changed.call(self)

@export var max_mana : float :
	set(value):
		var prev := max_mana
		max_mana = maxf(0.0, value)
		var prev_mp := mana
		if mana > max_mana:
			mana = max_mana
		if not is_equal_approx(prev, max_mana) or not is_equal_approx(prev_mp, mana):
			notify_hud_state_changed()
		elif prev != max_mana and effects_changed.is_valid():
			effects_changed.call(self)


var _is_logic_alive := true
var exit_reason := "killed"
var unit_uid := ""
var wave_index := -1
var _anim_controller: UnitAnimationControllerScript = UnitAnimationControllerScript.new()

func get_animation_controller() -> UnitAnimationControllerScript:
	if _anim_controller == null:
		_anim_controller = UnitAnimationControllerScript.new()
	if _anim_controller._ap != _ap or _anim_controller._at != _at:
		_anim_controller.bind_unit(self, _ap, _at)
	return _anim_controller

func anim_event(marker_name: StringName) -> void:
	get_animation_controller().emit_marker(marker_name)

func play_action_animation(animation: StringName, speed_scale: float = 1.0) -> Dictionary:
	var ctrl := get_animation_controller()
	var params: Dictionary = {
		"auto_release_on_finish": true,
		"speed_scale": speed_scale,
	}
	if animation != &"":
		params["anim_name"] = animation
	return ctrl.acquire_action(&"cast", params)

func play_attack_animation(animation: StringName, attack_interval: float, max_speed_scale: float = -1.0) -> float:
	var ctrl := get_animation_controller()
	var cap := max_speed_scale if max_speed_scale >= 0.0 else max_attack_anim_speed_scale
	var params: Dictionary = {
		"attack_interval": attack_interval,
		"max_speed_scale": cap,
		"auto_release_on_finish": true,
	}
	if animation != &"":
		params["anim_name"] = animation
	var handle := ctrl.acquire_action(&"attack", params)
	return float(handle.get("speed_scale", 1.0))


enum LifecyclePhase { CONSTRUCTED, ACTIVE, DYING, DISPOSED }

var lifecycle_phase: LifecyclePhase = LifecyclePhase.CONSTRUCTED
var defer_combat_activation: bool = false
var lifecycle_scope: CombatTypes.LeaseScope = CombatTypes.LeaseScope.new()
var _contract_binding_errors: Array[String] = []


func is_combat_active() -> bool:
	return lifecycle_phase == LifecyclePhase.ACTIVE


func _bind_scene_contracts() -> void:
	pass


var base_move_speed : float = 0.0:
	set(value):
		base_move_speed = value
		if effects_changed.is_valid():
			effects_changed.call(self)
var base_attack_value : float = 0.0
var base_attack_value_min : float = 0.0
var base_attack_value_max : float = 0.0
var base_attack_rate : float = 1.0
var base_attack_speed : float :
	get:
		return 1.0 / maxf(base_attack_rate, 0.001)
	set(value):
		if value > 0.0:
			base_attack_rate = 1.0 / value
var base_attack_range : float = 0.0
var base_max_health : float = 0.0
var base_max_mana : float = 0.0
var base_damage_dealt_mult : float = 1.0
var base_damage_taken_mult : float = 1.0
var base_shell_damage_mult : float = 1.0
var base_crit_chance : float = 0.0
var base_crit_multiplier : float = 1.5
var base_spell_crit_chance : float = 0.0
var base_spell_crit_multiplier : float = 1.5
var base_hit_chance : float = 1.0
var base_evasion_chance : float = 0.0
var base_splash_radius : float = 0.0
var base_attack_num : float = 1.0
var base_pierce_count : float = 0.0
var base_bounce_times : float = 0.0
var base_bounce_distance: float = 20.0
var base_cooldown_scale : float = 1.0
var base_strength : float = 0.0
var base_agility : float = 0.0
var base_spirit : float = 0.0
var base_constitution : float = 0.0
var base_element_power : float = 0.0
var base_exp_gain_mult : float = 1.0
var base_cast_range_bonus : float = 0.0
var base_cast_range_scale : float = 1.0
@export var immune_tags : Array[StringName] = []
@export var synergy_tags : Array[StringName] = []

var move_speed : float :
	set(value):
		move_speed = value
		if effects_changed.is_valid():
			effects_changed.call(self)
		if _anim_controller != null:
			_anim_controller.refresh_locomotion()


var turn_speed : float
var attack_rate : float = 1.0
## Compatibility view: attack interval in seconds (1.0 / attack_rate).
var attack_speed : float :
	get:
		return 1.0 / maxf(attack_rate, 0.001)
	set(value):
		if value > 0.0:
			var rate := 1.0 / value
			base_attack_rate = rate
			attack_rate = rate
var _attack_scope_shape: CylinderShape3D
var attack_range: float:
	set(value):
		attack_range = value
		if _attack_scope_shape != null:
			_attack_scope_shape.radius = maxf(0.0, value)
var attack_num : int = 1
var attack_value: float	# 
var attack_value_min: float = 0.0
var attack_value_max: float = 0.0
var attack_spread_ratio: float = 0.15
var _synced_attack_value: float = -1.0
var damage_dealt_mult : float = 1.0
var damage_taken_mult : float = 1.0:
	set(value):
		damage_taken_mult = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.TAKEN, value)
		_magic_dirty = true
var shell_damage_mult : float = 1.0
var crit_chance : float = 0.0
var crit_multiplier : float = 1.5
var spell_crit_chance : float = 0.0
var spell_crit_multiplier : float = 1.5
var hit_chance : float = 1.0
var evasion_chance : float = 0.0
var splash_radius : float = 0.0
var pierce_count : int = 0
var cooldown_scale : float = 1.0
# @export var critical_hit_factor: float = 1.0	# 致命一击
@export var bounce_times: int = 0	# 弹射次数
@export var bounce_distance: float = 20.0	# 弹射距离
@export var bounce_decay_factor: float = 0.3	# 衰减因子
@export var unit_growth_factor: float = 0.0     # 单位成长率
@export var can_level_up: bool = true
@export var max_unit_level: int = 25
var strength: float = 0.0
var agility: float = 0.0
var spirit: float = 0.0
var constitution: float = 0.0
var element_power: float = 0.0
var exp_gain_mult: float = 1.0
var cast_range_bonus: float = 0.0
var cast_range_scale: float = 1.0
@export_range(0.0, 20.0, 0.1) var projectile_arc: float = 4.0
@export var projectile_speed: float:	# 弹道速率
	set (value):
		projectile_speed = value / 10	# 取值缩小 100 倍


func sync_defense_row() -> void:
	if runtime.vitals != null:
		runtime.vitals.sync_defense(runtime.vitals_handle, use_layered_defense, defense_element_type,
			damage_taken_mult, magic_resistance, crit_chance_resist, crit_damage_reduction,
			percent_hp_damage_resist, max_hit_hp_ratio, mana)


func sync_recovery_row() -> void:
	if runtime != null and runtime.vitals != null:
		runtime.vitals.sync_recovery(runtime.vitals_handle, get_instance_id(), max_health,
			health_recove_rate_factor, health_regen_pct, mana_recove_rate_factor)


var effects_changed: Callable
@export var health_recove_rate_factor: float = 0.0:
	set(value):
		health_recove_rate_factor = value
		sync_recovery_row()
		if effects_changed.is_valid():
			effects_changed.call(self)
@export var health_regen_pct: float = 0.0:
	set(value):
		health_regen_pct = value
		sync_recovery_row()
		if effects_changed.is_valid():
			effects_changed.call(self)
@export var mana_recove_rate_factor: float = 0.0:
	set(value):
		mana_recove_rate_factor = value
		sync_recovery_row()
		if effects_changed.is_valid():
			effects_changed.call(self)



# material and mesh
var _outline_mesh: MeshInstance3D
var _hit_flash_material = preload("res://Asserts/materials/hit_flash.tres")
var _outline_material = preload("res://Asserts/materials/outline_mat.tres")

# create mesh outline
@export var is_mesh_outline: bool
@export var is_mesh_standing: bool
var _mesh_standing: MeshInstance3D

# unit cost
# 魔法消耗
@export var mana_cost: float = -1
# 木材消耗
@export var wood_cost: float = -1
# 金钱消耗
@export var money_cost: float = -1

# 奖励
@export var money_reward: int = -1
@export var wood_reward: int = -1
@export var score_reward: int = 0







@export_group("Player")
# player meta into
# @export_flags("P0", "P1", "P2", "P3") 
@export var player_owner_idx: int

# player group => 0 & 1
@export var player_group: int:
	set(value):
		if player_group == value:
			return
		player_group = value
		notify_hud_state_changed()




# ANIMATION
@export_group("Animation")
@export var animation_player_path: NodePath
@export var animation_tree_path: NodePath
@export var health_anchor_path: NodePath

var _ap: AnimationPlayer
var _at: AnimationTree

@export var anim_attack = Constants.ANIM_ATTACK
@export var anim_run = Constants.ANIM_RUN
@export var anim_walk = Constants.ANIM_WALK
@export var anim_idle = Constants.ANIM_IDEL
@export var anim_death = Constants.ANIM_DEATH
@export var anim_release = Constants.ANIM_RELEASE


@export var anim_speed_factor: float = 1.0:
	set(value):
		anim_speed_factor = value
		if _anim_controller != null:
			_anim_controller.refresh_locomotion()

@export var walk_ref_speed: float = 0.0
@export var run_ref_speed: float = 0.0
@export var run_switch_speed: float = 0.0
@export var min_loco_speed_scale: float = 0.15
@export var max_loco_speed_scale: float = 0.0
@export var locomotion_blend_time: float = 0.15
@export var locomotion_scale_compensate: bool = true
@export var max_attack_anim_speed_scale: float = 0.0

@export var anim_ack_point = 0.03	# 攻击动画回复点
@export var anim_ack_normalized := -1.0


# Component - 组件系统预定义
@export_group("System Component")
@export_flags("LEVEL", "VFX", "ITEM", "DAMAGABLE", "BARRAGE") var component_systems = 0
@export var level_component: LevelComp:
	set(value):
		if level_component == value:
			return
		if is_instance_valid(level_component) and level_component.level_changed.is_connected(_on_level_component_changed):
			level_component.level_changed.disconnect(_on_level_component_changed)
		level_component = value
		if is_instance_valid(level_component) and not level_component.level_changed.is_connected(_on_level_component_changed):
			level_component.level_changed.connect(_on_level_component_changed)
		_on_level_component_changed(get_unit_level())


func _on_level_component_changed(new_level: int) -> void:
	level_changed.emit(self, new_level)
	notify_hud_state_changed()


func get_unit_level() -> int:
	if runtime != null:
		return maxi(1, int(runtime.unit_level))
	return 1


# AUDIO
@export_group("Audio")
var audio_death: String


# Action Behavior
@export_group("Action")
# selected circle
var is_selected_circle: bool
var _selected_circle_node: Node3D = null
var _base_circle_radius: float = 1.0
var _cached_visual_meshes: Array[MeshInstance3D] = []


@export_group("Item")
@export var pickup_velocity := 1000.0
@export var item_metas: Array[ItemResource] = []	# item meta info
# 掉落装备
@export var drop_item_metas: Dictionary = {}	# drop item meta info

# Item（实例化后的物品列表）
var item_map: Dictionary = {}


@export_group("Skill")
@export var skill_metas: Array[SkillMetaResource] = []	# skill meta info
# Skill（实例化后的技能列表）
var skill_map: Dictionary = {}
# 一个单位，在多个技能中共享的状态（目前为 skill indicator）
var current_global_skill_state: int = 0


@export_group("Buff")
# Buff（实例化后的buff列表）
var buff_map: Dictionary = {}

# 内部变量
var _transformed_aabb: AABB		# 当前对象全局空间 AABB 包围盒
var _height: float				# 当前对象高度
var _selection_local_aabb: AABB = AABB()	# 当前对象本地空间 3D 选框包围盒
var use_layered_defense := false:
	set(value):
		use_layered_defense = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.LAYERED, float(value))
		_magic_dirty = true
var boss_dmg: float = 0.0
var base_boss_dmg: float = 0.0
var armor_pen: float = 0.0
var base_armor_pen: float = 0.0
var magic_pen: float = 0.0
var base_magic_pen: float = 0.0
var base_armor_amount: float = 0.0
var base_magic_resistance: float = 0.0
var crit_chance_resist: float = 0.0:
	set(value):
		crit_chance_resist = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.CRIT_RESIST, value)
		_magic_dirty = true
var base_crit_chance_resist: float = 0.0
var crit_damage_reduction: float = 0.0:
	set(value):
		crit_damage_reduction = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.CRIT_REDUCTION, value)
		_magic_dirty = true
var base_crit_damage_reduction: float = 0.0
var percent_hp_damage_resist: float = 0.0:
	set(value):
		percent_hp_damage_resist = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.PERCENT_RESIST, value)
var base_percent_hp_damage_resist: float = 0.0
var max_hit_hp_ratio: float = 0.0:
	set(value):
		max_hit_hp_ratio = value
		if runtime != null and runtime.vitals != null:
			runtime.vitals.set_defense_stat(runtime.vitals_handle, DefenseField.HIT_CAP, value)
		_magic_dirty = true
		damage_condition_mask = damage_condition_mask | HIT_CAP if value > 0.0 else damage_condition_mask & ~HIT_CAP
var base_max_hit_hp_ratio: float = 0.0
var base_health_recove_rate_factor: float = 0.0
var base_health_regen_pct: float = 0.0
var base_mana_recove_rate_factor: float = 0.0
var _last_immune_text_ms: int = 0
var is_illusion: bool = false
var illusion_owner_id: int = 0
var illusion_owner_ref: WeakRef = null


func resolve_credit_unit() -> BaseUnit:
	if is_illusion and illusion_owner_ref != null:
		var owner_u: Variant = illusion_owner_ref.get_ref()
		if is_instance_valid(owner_u) and owner_u is BaseUnit and (owner_u as BaseUnit).is_alive():
			return owner_u as BaseUnit
	return self
var armor_shell_remaining: float:
	get: return runtime.armor_shell_remaining
	set(value):
		var prev := runtime.armor_shell_remaining
		runtime.armor_shell_remaining = maxf(0.0, value)
		if not is_equal_approx(prev, runtime.armor_shell_remaining):
			notify_hud_state_changed()
var shield_remaining: float:
	get: return runtime.shield_remaining
	set(value):
		var prev := runtime.shield_remaining
		runtime.shield_remaining = maxf(0.0, value)
		if not is_equal_approx(prev, runtime.shield_remaining):
			notify_hud_state_changed()
var _last_fatal_damage_ctx: DamageCtx = null	# 致死伤害上下文 (用于物理血迹定向与动量判定)



##################################################################
#单位受到伤害逻辑
signal unit_take_damage_regist(callable: Callable)
signal unit_take_damage_unregist(callable: Callable)

## Take Damage 回调处理（用于植入其他处理逻辑），先于回调函数执行（收到伤害 - 伤害目标单位，当前单位作为受到伤害单位，执行逻辑）
var take_damage_callback_list: Array = []:
	set(value):
		runtime.invalidate_view_inputs()
		take_damage_callback_list = value

# Register Callable Function to be called when other Component 
func _on_unit_take_damage_regist(callable: Callable) -> void:
	take_damage_callback_list.append(callable)
	runtime.publish_observer(&"OBS_DAMAGE_CB", true)


func _on_unit_take_damage_unregist(callable: Callable) -> void:
	take_damage_callback_list.erase(callable)
	runtime.publish_observer(&"OBS_DAMAGE_CB", not take_damage_callback_list.is_empty())

##################################################################
# 单位触发伤害逻辑
signal unit_action_damage_regist(callable: Callable)
signal unit_action_damage_unregist(callable: Callable)

## Action Damage 回调处理（用于植入其他处理逻辑），先于回调函数执行（触发伤害 - 当前 self 作为伤害来源单位，执行逻辑）
var action_damage_callback_list: Array = []

# Register Callable Function to be called when other Component 
func _on_unit_action_damage_regist(callable: Callable) -> void:
	action_damage_callback_list.append(callable)


func _on_unit_action_damage_unregist(callable: Callable) -> void:
	action_damage_callback_list.erase(callable)
##################################################################





func _ready() -> void:
	set_process(false)
	add_to_group("selectable_units")
	if unit_uid == "": unit_uid = UuidUtil.v4_rng(_uid_rng)
	# 注意 BaseUnit 与 BaseUnitResource 的 cycle reference 
	clazz_init()

	# print("_ready %s, %s, %s, %s" % [self.name, get_instance_id(), clz_code, get_class()])
	
	
	health = max_health
	# 是否创建 mesh_outline
	if is_mesh_outline:
		_create_mesh_outline()
		
	# hide select circle
	var select_circle = _find_unit_node(Constants.FadedCircle3D_CLZ)
	if select_circle:
		select_circle.hide()
	
	# attack area fixed
	var attacking_scope = _find_unit_node("AttackingScope")
	if attacking_scope:
		# print("has attack scop")
		var cylinder_collision: CollisionShape3D = attacking_scope.get_child(0)
		if cylinder_collision and cylinder_collision.shape is CylinderShape3D:
			_attack_scope_shape = cylinder_collision.shape.duplicate() as CylinderShape3D
			_attack_scope_shape.radius = maxf(0.0, attack_range)
			cylinder_collision.shape = _attack_scope_shape
			

	
	# level_up：自动装配场景中预设的 LevelComp 节点（即便未在检查器手动绑定）
	if not is_instance_valid(level_component):
		var resolved_lvl := _find_unit_node("LevelComp") as LevelComp
		if is_instance_valid(resolved_lvl):
			level_component = resolved_lvl

	# signal register
	logical_death.connect(_on_logic_dead, CONNECT_ONE_SHOT)
	# physic_death.connect(_on_physic_dead, CONNECT_ONE_SHOT)


	# AABB
	refresh_selection_bounds()


	# take damage
	unit_take_damage_regist.connect(_on_unit_take_damage_regist)
	unit_take_damage_unregist.connect(_on_unit_take_damage_unregist)
	unit_action_damage_regist.connect(_on_unit_action_damage_regist)
	unit_action_damage_unregist.connect(_on_unit_action_damage_unregist)

	# animation init
	_ap = get_node_or_null(animation_player_path) as AnimationPlayer if not animation_player_path.is_empty() else _find_unit_node(Constants.AnimationPlayer_CLZ, true)
	_at = get_node_or_null(animation_tree_path) as AnimationTree if not animation_tree_path.is_empty() else _find_unit_node(Constants.AnimationTree_CLZ, true)
	get_animation_controller().bind_unit(self, _ap, _at)

	# 魔法值设置
	mana = max_mana

	# 绑定子类场景挂点与 HUD 契约，非延迟单位立即激活战斗
	_bind_scene_contracts()
	if not defer_combat_activation:
		activate_combat(null)


func activate_combat(battle_ctx: Object = null) -> bool:
	if lifecycle_phase == LifecyclePhase.ACTIVE:
		if battle_ctx != null and battle_ctx.has_method(&"register_unit"):
			battle_ctx.call(&"register_unit", self)
		return true
	if lifecycle_phase != LifecyclePhase.CONSTRUCTED:
		return false
	var contract_val := load("res://System/combat/unit_contract_validator.gd")
	var contract_errs: Array[String] = contract_val.validate_bound_unit(self)
	if not contract_errs.is_empty():
		lifecycle_phase = LifecyclePhase.DISPOSED
		return false
	lifecycle_phase = LifecyclePhase.ACTIVE
	if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.item_system):
		item_map = SystemUtil.item_system.initialize_items(self, item_metas)
	if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
		skill_map = SystemUtil.skill_system.initialize_skills(self, skill_metas)
		SystemUtil.skill_system.sync_unit_auto_release(self)
	lifecycle_scope.track_signal(level_up, _on_runtime_level_up_feedback)
	if battle_ctx != null and battle_ctx.has_method(&"register_unit"):
		battle_ctx.call(&"register_unit", self)
	if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
		var s_group := &"enemy" if is_in_group(&"enemy") else (&"ally" if player_group == 0 else &"")
		if s_group != &"":
			SystemUtil.skill_system.spatial_index.register_unit(s_group, self)
	return true


func deactivate_combat() -> void:
	if lifecycle_phase == LifecyclePhase.DISPOSED:
		return
	if lifecycle_phase == LifecyclePhase.ACTIVE:
		lifecycle_phase = LifecyclePhase.DYING
	if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
		if SystemUtil.skill_system.has_method(&"unregister_unit_auto_release"):
			SystemUtil.skill_system.unregister_unit_auto_release(self)
		var s_group := &"enemy" if is_in_group(&"enemy") else (&"ally" if player_group == 0 else &"")
		if s_group != &"":
			SystemUtil.skill_system.spatial_index.unregister_unit(s_group, self)


var _cached_body_meshes: Array[MeshInstance3D] = []
var _body_meshes_cached: bool = false
var _cached_head_anchor_y: float = -1.0


static func _is_body_mesh_candidate(unit: Node, mi: MeshInstance3D) -> bool:
	if not is_instance_valid(mi) or mi.mesh == null:
		return false
	if mi.mesh is QuadMesh or mi.mesh is PlaneMesh:
		return false
	if mi.is_in_group("range_indicator") or mi.is_in_group("vfx"):
		return false
	var cur: Node = mi
	while is_instance_valid(cur) and cur != unit:
		var scr: Variant = cur.get_script()
		if scr is Script:
			var spath: String = (scr as Script).resource_path
			if spath.begins_with("res://VFX/") or spath.begins_with("res://Components/") or spath.begins_with("res://generic-scenes-and-nodes/"):
				return false
		var lower := cur.name.to_lower()
		for bad_kw in [
			"rangeindicator", "projectionvolume", "fadedcircle", "foundationbase",
			"skirtmesh", "debugdraw", "hud", "healthbar", "indicator", "selection",
			"aura", "berserk", "electro", "shock", "stun", "vfx", "firepos",
		]:
			if lower.contains(bad_kw):
				return false
		cur = cur.get_parent()
	var aabb := mi.get_aabb()
	var gs := mi.global_basis.get_scale() if mi.is_inside_tree() else Vector3.ONE
	var sx := absf(aabb.size.x * gs.x)
	var sy := absf(aabb.size.y * gs.y)
	var sz := absf(aabb.size.z * gs.z)
	if maxf(sx, maxf(sy, sz)) > 12.0:
		return false
	if sy < 0.05 and maxf(sx, sz) > 2.0:
		return false
	return true


func get_body_meshes() -> Array[MeshInstance3D]:
	if not _body_meshes_cached:
		_body_meshes_cached = true
		_cached_body_meshes.clear()
		for node in find_children("*", "MeshInstance3D", true, false):
			if node is MeshInstance3D and _is_body_mesh_candidate(self, node as MeshInstance3D):
				_cached_body_meshes.append(node as MeshInstance3D)
	return _cached_body_meshes


func get_head_anchor_offset_y() -> float:
	if _cached_head_anchor_y >= 0.0:
		return _cached_head_anchor_y
	var best_y: float = maxf(1.75, float(_height))
	var base_pos_v: Variant = get(&"global_position")
	var base_y: float = (base_pos_v as Vector3).y if (is_inside_tree() and base_pos_v is Vector3) else 0.0
	for mi in get_body_meshes():
		if not is_instance_valid(mi):
			continue
		var aabb := mi.get_aabb()
		var top_local := aabb.position.y + aabb.size.y
		if mi.is_inside_tree():
			best_y = maxf(best_y, (mi.global_transform * Vector3(0.0, top_local, 0.0)).y - base_y)
		else:
			best_y = maxf(best_y, top_local)
	_cached_head_anchor_y = clampf(best_y, 1.5, 4.4)
	return _cached_head_anchor_y


func _exit_tree() -> void:
	deactivate_combat()
	lifecycle_phase = LifecyclePhase.DISPOSED
	lifecycle_scope.release_all()





# clz 初始化
func clazz_init():
	var current_scene_name: String = self.scene_file_path.get_file().get_basename()

	# load clz resource
	if clazz == null: clazz = SOS.main.resource_manager.find_resource_by_name(current_scene_name)
	
	# bean property copy（工厂创建的单位已完成单次拷贝，此处不重复覆写）
	if clazz != null:
		if not has_meta(&"_factory_initialized"):
			CommonUtil.bean_properties_copy(clazz, self)
		health = max_health
		mana = max_mana
		base_move_speed = move_speed
		base_attack_value = attack_value
		base_attack_rate = attack_rate
		base_attack_range = attack_range
		base_max_health = max_health
		base_max_mana = max_mana
		base_damage_dealt_mult = damage_dealt_mult
		base_damage_taken_mult = damage_taken_mult
		base_shell_damage_mult = shell_damage_mult
		base_crit_chance = crit_chance
		base_crit_multiplier = crit_multiplier
		base_spell_crit_chance = spell_crit_chance
		base_spell_crit_multiplier = spell_crit_multiplier
		base_hit_chance = hit_chance
		base_evasion_chance = evasion_chance
		base_splash_radius = splash_radius
		base_attack_num = float(attack_num)
		base_pierce_count = float(pierce_count)
		base_bounce_times = float(bounce_times)
		base_bounce_distance = bounce_distance
		base_cooldown_scale = cooldown_scale
		base_armor_amount = armor_amount
		base_magic_resistance = magic_resistance
		base_magic_pen = magic_pen
		base_crit_chance_resist = crit_chance_resist
		base_crit_damage_reduction = crit_damage_reduction
		base_percent_hp_damage_resist = percent_hp_damage_resist
		base_max_hit_hp_ratio = max_hit_hp_ratio
		base_health_recove_rate_factor = health_recove_rate_factor
		base_health_regen_pct = health_regen_pct
		base_mana_recove_rate_factor = mana_recove_rate_factor
		base_element_power = element_power
		base_exp_gain_mult = exp_gain_mult
		base_cast_range_bonus = cast_range_bonus
		base_cast_range_scale = cast_range_scale
		if self is Enemy:
			can_level_up = false
		_seed_attack_bounds_from_current()
		runtime.roll_initial_attributes(clazz, CombatRng.current)
		if self is Enemy:
			runtime.can_level_up = false
			runtime.growth_rates = {"str": 0.0, "agi": 0.0, "spi": 0.0, "con": 0.0}
		runtime.sync_base_four_stats_to_unit(self)


func get_effective_cast_range(base_distance: float) -> float:
	if base_distance <= 0.0:
		return base_distance
	return maxf(0.5, (base_distance + cast_range_bonus) * cast_range_scale)


func _seed_attack_bounds_from_current() -> void:
	if attack_value_min > 0.0 or attack_value_max > 0.0:
		var lo := minf(attack_value_min, attack_value_max) if (attack_value_min > 0.0 and attack_value_max > 0.0) else maxf(attack_value_min, attack_value_max)
		var hi := maxf(attack_value_min, attack_value_max)
		base_attack_value_min = lo
		base_attack_value_max = hi
		attack_value_min = lo
		attack_value_max = hi
		if attack_value <= 0.0:
			attack_value = (lo + hi) * 0.5
		base_attack_value = attack_value
	elif attack_value > 0.0:
		var spread := clampf(attack_spread_ratio, 0.0, 0.5)
		base_attack_value_min = attack_value * (1.0 - spread)
		base_attack_value_max = attack_value * (1.0 + spread)
		attack_value_min = base_attack_value_min
		attack_value_max = base_attack_value_max
	else:
		base_attack_value_min = 0.0
		base_attack_value_max = 0.0
		attack_value_min = 0.0
		attack_value_max = 0.0
	_synced_attack_value = attack_value


func get_attack_damage_bounds() -> Vector2:
	if attack_value <= 0.0:
		return Vector2.ZERO
	if attack_value_max > 0.0 and attack_value_max >= attack_value_min and (_synced_attack_value < 0.0 or is_equal_approx(attack_value, _synced_attack_value)):
		return Vector2(attack_value_min, attack_value_max)
	if base_attack_value > 0.0 and base_attack_value_max > 0.0 and base_attack_value_max >= base_attack_value_min:
		var ratio := attack_value / base_attack_value
		return Vector2(base_attack_value_min * ratio, base_attack_value_max * ratio)
	var spread := clampf(attack_spread_ratio, 0.0, 0.5)
	return Vector2(attack_value * (1.0 - spread), attack_value * (1.0 + spread))


func roll_attack_damage(rng: RandomNumberGenerator = null) -> float:
	var bounds := get_attack_damage_bounds()
	if bounds.y <= bounds.x + 0.0001:
		return maxf(0.0, bounds.x)
	var effective_rng := rng if rng != null else CombatRng.current
	if effective_rng != null:
		return effective_rng.randf_range(bounds.x, bounds.y)
	return randf_range(bounds.x, bounds.y)

	
func update_control_block_mask(capability: StringName, allowed: bool) -> void:
	var bit := 0
	match capability:
		&"CanTakeDamage":
			bit = CTRL_NO_DAMAGE
		&"CanTakePhysicalDamage":
			bit = CTRL_NO_PHYS_DAMAGE
		&"CanTakeMagicDamage":
			bit = CTRL_NO_MAGIC_DAMAGE
		&"CanBeTargeted":
			bit = CTRL_NO_TARGET
		&"CanBeTargetedByMagic":
			bit = CTRL_NO_MAGIC_TARGET
		&"CanMove":
			bit = CTRL_NO_MOVE
		&"CanCast":
			bit = CTRL_NO_CAST
		&"CanAttack":
			bit = CTRL_NO_ATTACK
	if bit != 0:
		if allowed:
			_control_block_mask &= ~bit
		else:
			_control_block_mask |= bit


func _on_control_state_changed(_capability: StringName, _allowed: bool) -> void:
	pass


func is_alive() -> bool:
	return _is_logic_alive


func is_invulnerable() -> bool:
	if (_control_block_mask & CTRL_NO_DAMAGE) != 0:
		return true
	return has_meta(&"invulnerable") and bool(get_meta(&"invulnerable"))


func is_physical_immune() -> bool:
	if is_invulnerable() or (_control_block_mask & CTRL_NO_PHYS_DAMAGE) != 0:
		return true
	return has_meta(&"physical_immune") and bool(get_meta(&"physical_immune"))


func is_magic_immune() -> bool:
	if is_invulnerable() or (_control_block_mask & CTRL_NO_MAGIC_DAMAGE) != 0:
		return true
	return has_meta(&"magic_immune") and bool(get_meta(&"magic_immune"))


func is_targetable() -> bool:
	if not is_alive() or is_invulnerable():
		return false
	return (_control_block_mask & CTRL_NO_TARGET) == 0


func is_targetable_by_magic(pierces_magic_immune: bool = false) -> bool:
	if not is_targetable():
		return false
	if pierces_magic_immune:
		return true
	if is_magic_immune():
		return false
	return (_control_block_mask & CTRL_NO_MAGIC_TARGET) == 0


func is_targetable_by_skill(skill: Variant = null) -> bool:
	if not is_targetable():
		return false
	if skill == null:
		return true
	var pierces := bool(skill.get(&"pierces_magic_immune")) if skill.get(&"pierces_magic_immune") != null else false
	if not pierces and skill.get(&"skill_meta_res") != null:
		var smr: Variant = skill.get(&"skill_meta_res")
		if smr != null and smr.get(&"pierces_magic_immune") != null:
			pierces = bool(smr.get(&"pierces_magic_immune"))
	if pierces:
		return true
	var cat := int(skill.get(&"damage_category")) if skill.get(&"damage_category") != null else 0
	if cat == 0 and skill.get(&"skill_meta_res") != null:
		var smr2: Variant = skill.get(&"skill_meta_res")
		if smr2 != null and smr2.get(&"damage_category") != null:
			cat = int(smr2.get(&"damage_category"))
	# Category 1=PHYSICAL, 3=PURE can target magic-immune enemies; 0=AUTO (default skill=MAGICAL) and 2=MAGICAL cannot.
	if cat == 1 or cat == 3:
		return true
	return is_targetable_by_magic(false)

# enemy 死亡触发事件， turret 监听该 enemy 死亡事件，删除对应敌人集合
# Breadth-first node lookup without allocating a children array per node.
# No callbacks during traversal. Drop every reference before returning.
static var _unit_search: Array[Node] = []


func _find_unit_node(key: StringName, by_type := false) -> Variant:
	if not _pool_death:
		if by_type:
			return CommonUtil.get_first_node_by_node_type(self, key)
		return CommonUtil.get_first_node_by_node_name(self, key)
	if _unit_search.is_empty():
		_unit_search.resize(64)
	_unit_search[0] = self
	var head := 0
	var tail := 1
	while head < tail:
		var current := _unit_search[head]
		_unit_search[head] = null
		head += 1
		if (current.is_class(key) if by_type else current.name == key):
			for i in range(head, tail):
				_unit_search[i] = null
			return current
		var children := current.get_child_count()
		if tail + children > _unit_search.size():
			_unit_search.resize(maxi(tail + children, _unit_search.size() * 2))
		for i in children:
			_unit_search[tail] = current.get_child(i)
			tail += 1
	return null


func do_after_logic_dead() -> void:

	# stop moving
	set_process(false)
	set_physics_process(false)
	if is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.skill_system):
		var s_group := &"enemy" if is_in_group(&"enemy") else (&"ally" if player_group == 0 else &"")
		if s_group != &"":
			SystemUtil.skill_system.spatial_index.unregister_unit(s_group, self)
	if _hit_flash_active:
		set_hit_flash(false, null)

	var attacked_scope := get_node_or_null("AttackedScope") as Area3D
	if attacked_scope == null:
		attacked_scope = _find_unit_node("AttackedScope") as Area3D
	if attacked_scope != null:
		attacked_scope.monitoring = false
		attacked_scope.monitorable = false
		for index in attacked_scope.get_child_count():
			var child := attacked_scope.get_child(index)
			if child is CollisionShape3D:
				(child as CollisionShape3D).disabled = true
	
	# 移出 health bar
	var health_bar = _find_unit_node(&"HealthBar3D")
	if health_bar != null:
		health_bar.hide()
		# health_bar.queue_free()
	
	# player death animation
	death_effect()

	# 播放死亡音效
	CommonUtil.play_audio(self, audio_death)

	# 在单位位置创建物理契合的多样性血迹贴图
	BloodDecalSystem.spawn_death_blood(self, _last_fatal_damage_ctx)



# unit death effect
var crowd_death_finish: Callable
var _crowd_retire_timer: SceneTreeTimer
static var _pool_death := CombatRuntime.has(&"unit-pool")
const PHYSICAL_DEATH_ARGUMENTS := [{"name": "unit", "type": TYPE_OBJECT}]


func death_effect():
	# physic signal
	var signal_name = Constants.PHYSIC_DEAD + str(get_instance_id())
	add_user_signal(signal_name, PHYSICAL_DEATH_ARGUMENTS)
	var signal_physic_dead = Signal(self, signal_name)
	signal_physic_dead.connect(_on_physic_dead, CONNECT_ONE_SHOT)

	var ctrl := get_animation_controller()
	var ap: AnimationPlayer = _ap
	var death_clip: StringName = StringName(anim_death) if anim_death != null else &""
	if _pool_death and crowd_death_finish.is_valid() and ctrl.lock_vat_death(death_clip, signal_physic_dead):
		return
	if crowd_death_finish.is_valid() or (ap != null and death_clip != &"" and ap.has_animation(death_clip)):
		ctrl.acquire_action(&"death", {
			"anim_name": death_clip,
			"auto_release_on_finish": false,
			"on_finished": func(_h: Dictionary) -> void:
				signal_physic_dead.emit(self),
		})
	else:
		ctrl.acquire_action(&"death", {"auto_release_on_finish": false})
		signal_physic_dead.emit(self)


# 物理死亡
func _on_physic_dead(unit: BaseUnit) -> void:
	if is_instance_valid(unit._ap):
		unit._ap.stop()
	unit.hide()
	if unit._crowd_retire_timer != null:
		unit._crowd_retire_timer.timeout.connect(unit.queue_free, CONNECT_ONE_SHOT)
		unit._crowd_retire_timer = null
		return
	await CommonUtil.await_timer(0.25)
	if is_instance_valid(unit):
		unit.queue_free()


# 逻辑死亡
func _on_logic_dead(unit: BaseUnit) -> void:
	if unit:
		if exit_reason != "killed":
			set_process(false)
			set_physics_process(false)
			set("visible", false)
			queue_free()
			return
		
		# 逻辑死亡
		const DeathMetrics = preload("res://System/combat/combat_pressure_metrics.gd")
		var timing := DeathMetrics.sample_damage_sources and DeathMetrics.death_depth > 0
		var started := DeathMetrics.death_clock() if timing else -1
		unit.do_after_logic_dead()
		if timing:
			started = DeathMetrics.death_mark(&"presentation", started)

		# 爆装备
		SystemUtil.item_system.drop_item(unit)
		if unit.drop_item_metas.is_empty() and is_instance_valid(SystemUtil.item_system) and SystemUtil.item_system.has_method(&"roll_roguelike_drop"):
			var bctx_ref: Variant = null
			if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller):
				var lvl := SOS.main.level_controller._cur_scene as Level
				if is_instance_valid(lvl):
					bctx_ref = lvl.combat_context
			SystemUtil.item_system.call(&"roll_roguelike_drop", unit, bctx_ref)
		if timing:
			DeathMetrics.death_mark(&"loot", started)
		


# is dead
func is_logic_dead() -> bool:
	return !is_alive()



# 单位升级纯表现反馈（数值成长统一由 UnitRuntime + AttributeService 驱动）
func _on_runtime_level_up_feedback(_unit: BaseUnit, _new_level: int) -> void:
	if self is Turret and is_inside_tree() and is_instance_valid(SystemUtil) and is_instance_valid(SystemUtil.vfx_system):
		var vfx_instance = SystemUtil.vfx_system.create_vfx("level_up_tower", VFXSystem.VFX_TYPE.BURNING)
		if vfx_instance:
			call_deferred("add_child", vfx_instance)
			CommonUtil.play_audio(self, "VIP升级_爱给网_aigei_com", true)



# 源伤害逻辑处理
func action_damage(damage_ctx: DamageCtx) -> DamageCtx:

	# TODO 伤害前置处理（暴击、闪避等），附加到某一次攻击当中
	if not action_damage_callback_list.is_empty():
		for callback in action_damage_callback_list.duplicate():
			if not callback.is_valid(): continue
			damage_ctx = callback.call(damage_ctx)

	return damage_ctx



# 技能伤害
func take_skill_damage(damage_ctx: DamageCtx) -> bool:
	# Skill damage passes through the damage modifier pipeline (defense absorption, etc.)
	return receive_damage(damage_ctx, true, true)


# damage unit
func take_damage(damage_ctx: DamageCtx) -> bool:
	return receive_damage(damage_ctx, true, true)

func receive_damage(damage_ctx: DamageCtx, source_modifiers := true, target_modifiers := true) -> bool:
	return _resolve_damage(damage_ctx, source_modifiers, target_modifiers)


# Compatibility entry point for callers that already applied modifiers.
func _damage(damage_ctx: DamageCtx) -> bool:
	return _resolve_damage(damage_ctx, false, false)


func _resolve_damage(damage_ctx: DamageCtx, source_modifiers: bool, target_modifiers: bool) -> bool:
	if damage_ctx == null:
		return false
	damage_ctx.target = self
	var result := preload("res://System/damage_system/damage_resolver.gd").resolve(damage_ctx, source_modifiers, target_modifiers)
	return result.target_alive and not result.missed and not result.immune


const DAMAGE_CONTACT_AUDIO := "击中 拳头 打击 重击 01_爱给网_aigei_com"


func damage_contact_silent() -> bool:
	return not is_instance_valid(SOS.main) or SOS.main.config.sound_volume <= 0.0 or CommonUtil.audio_throttled(DAMAGE_CONTACT_AUDIO, Time.get_ticks_msec())


func play_damage_contact_audio() -> void:
	if is_inside_tree() and is_instance_valid(SOS.main):
		CommonUtil.play_audio(self, DAMAGE_CONTACT_AUDIO, -5)


func notify_damage_resolved(damage_ctx: DamageCtx, value: float, batched := false, impact := Vector3.INF) -> void:
	var floating_text := SystemUtil.floating_text_system
	var position := impact if batched and impact.is_finite() else get_world_position()
	if damage_ctx.immune_reason != &"":
		if floating_text:
			var now_ms := Time.get_ticks_msec()
			if now_ms - _last_immune_text_ms >= 450:
				_last_immune_text_ms = now_ms
				var label := "无敌"
				var col := Color(1.0, 0.88, 0.35, 1.0)
				if damage_ctx.immune_reason == &"physical_immune":
					label = "物免"
					col = Color(0.45, 0.85, 1.0, 1.0)
				elif damage_ctx.immune_reason == &"magic_immune":
					label = "魔免"
					col = Color(0.95, 0.65, 0.25, 1.0)
				floating_text.spawn(Vector3(position.x, _height, position.z), label, col, damage_ctx.damage_type)
		return
	if damage_ctx.damage_type == DamageCtx.DamageType.MISS:
		if floating_text:
			floating_text.spawn(Vector3(position.x, _height, position.z), "闪避", Color(0.75, 0.82, 0.9, 1.0), damage_ctx.damage_type)
		return
	if value <= 0.0:
		return
	if not batched:
		SignalBus.unit_take_damage.emit(get_instance_id(), self, value)
	if damage_ctx.damage_type == DamageCtx.DamageType.CRITICAL or damage_ctx.damage_type == DamageCtx.DamageType.SPELL_CRITICAL:
		play_critical_trauma(position)
	if floating_text:
		if floating_text.has_method(&"spawn_damage"):
			floating_text.spawn_damage(self, Vector3(position.x, _height, position.z), value, damage_ctx.damage_type, damage_ctx.resolve_damage_category())
		else:
			var color := Color.WHITE if damage_ctx.damage_source_type == DamageCtx.DamageSourceType.UNIT else Color.DEEP_PINK
			floating_text.spawn(Vector3(position.x, _height, position.z), str(int(value)), color, damage_ctx.damage_type)


static func play_critical_trauma(position: Vector3) -> void:
	var now_ms := Time.get_ticks_msec()
	if now_ms - _last_crit_trauma_ms >= 150:
		_last_crit_trauma_ms = now_ms
		var rts_ctrl := load("res://Scripts/controller/RTSController.gd")
		if rts_ctrl != null:
			rts_ctrl.add_trauma(0.05, position)


static var _last_crit_trauma_ms: int = 0


# 立即逻辑死亡
func do_logical_death(reason := "killed") -> void:
	if not _is_logic_alive: return
	exit_reason = reason
	_is_logic_alive = false
	const DeathMetrics = preload("res://System/combat/combat_pressure_metrics.gd")
	var timing := DeathMetrics.sample_damage_sources and DeathMetrics.death_depth > 0
	var started := DeathMetrics.death_clock() if timing else -1
	deactivate_combat()
	if timing:
		started = DeathMetrics.death_mark(&"deactivate", started)
	logical_death.emit(self)
	if timing:
		started = DeathMetrics.death_mark(&"local", started)
	if reason == "killed": SignalBus.unit_logic_death.emit(get_instance_id(), self)
	if timing:
		DeathMetrics.death_mark(&"global", started)




# heal unit health
func heal(amount: int):
	health = minf(health + amount * wood_support_multiplier(), max_health)


func elemental_area_multiplier() -> float:
	if player_group != 0 or attack_element_type != 4 or not is_instance_valid(SOS.main):
		return 1.0
	var level = SOS.main.level_controller._cur_scene
	var context = level.get(&"combat_context") if is_instance_valid(level) else null
	return 1.0 + float(context.draft.ranked_value(&"huo_shi", [0.03, 0.05, 0.07])) if context != null else 1.0


func wood_support_multiplier() -> float:
	if player_group != 0 or attack_element_type != 2 or not is_instance_valid(SOS.main):
		return 1.0
	var level = SOS.main.level_controller._cur_scene
	var context = level.get(&"combat_context") if is_instance_valid(level) else null
	return 1.0 + float(context.draft.ranked_value(&"gen_mai", [0.08, 0.12, 0.16])) if context != null else 1.0


	
func _create_mesh_outline():
	CommonUtil.add_outline_to_unit(self.get_child(0), _outline_material)

	# 1. 获取对象 mesh 网格
	# var origin_mesh = CommonUtil.get_first_node_by_node_type(self, Constants.MeshInstance3D_CLZ, false)
	# if origin_mesh != null:
	# 	var om: MeshInstance3D = (origin_mesh as MeshInstance3D)
	# 	om.material_overlay = _outline_material

	
func _create_mesh_standing():
	var origin_mesh: MeshInstance3D = CommonUtil.get_first_node_by_node_type(self, Constants.MeshInstance3D_CLZ, false)
	_mesh_standing = origin_mesh.duplicate()
	_mesh_standing.transform.origin = Vector3(0, 0, 0)
	_mesh_standing.scale = Vector3(1.01, 1.01, 1.01)
	_mesh_standing.material_override = _hit_flash_material
	_mesh_standing.visible = false
	origin_mesh.add_child(_mesh_standing)
	# 如果有骨骼，设置 mesh_standing 骨骼（添加到场景树当中后再获取相对路径）
	var skeleton: Skeleton3D = CommonUtil.get_first_node_by_node_type(self, Constants.Skeleton3D_CLZ)
	if skeleton != null:
		_mesh_standing.skeleton = _mesh_standing.get_path_to(skeleton)


## 规范接口：获取本单位用于显示轮廓的实体 3D 网格（自动剪枝所有辅助、指示器与UI节点）
func get_outline_meshes() -> Array[MeshInstance3D]:
	if _cached_visual_meshes.is_empty() or not is_instance_valid(_cached_visual_meshes[0]):
		_cached_visual_meshes = CommonUtil.collect_solid_meshes(self)
	return _cached_visual_meshes


func invalidate_outline_cache() -> void:
	_cached_visual_meshes.clear()


func get_visual_meshes() -> Array[MeshInstance3D]:
	return get_outline_meshes()


func set_cast_shadows_enabled(enabled: bool) -> void:
	var mode := GeometryInstance3D.SHADOW_CASTING_SETTING_ON if enabled else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	for m in get_outline_meshes():
		if is_instance_valid(m):
			m.cast_shadow = mode


func set_hit_flash(active: bool, flash_mat: Material) -> void:
	var meshes := get_outline_meshes()
	if active:
		if not _hit_flash_active:
			_hit_flash_prev_overlays.clear()
			for m in meshes:
				_hit_flash_prev_overlays.append(m.material_overlay if is_instance_valid(m) else null)
			_hit_flash_active = true
		for m in meshes:
			if is_instance_valid(m):
				m.material_overlay = flash_mat
	else:
		if not _hit_flash_active:
			return
		_hit_flash_active = false
		for i in meshes.size():
			var m := meshes[i]
			if is_instance_valid(m):
				m.material_overlay = _hit_flash_prev_overlays[i] if i < _hit_flash_prev_overlays.size() else null
		_hit_flash_prev_overlays.clear()


func _create_selected_circle() -> Node3D:
	if is_instance_valid(_selected_circle_node):
		return _selected_circle_node
		
	var existing = _find_unit_node(Constants.FadedCircle3D_CLZ)
	if existing != null:
		_selected_circle_node = existing as Node3D
		_base_circle_radius = _selected_circle_node.get("radius") if "radius" in _selected_circle_node else 1.0
		return _selected_circle_node

	var selected_circle_scene: PackedScene = load("res://generic-scenes-and-nodes/3d/FadedCircle3D.tscn")
	var selected_circle: Node3D = selected_circle_scene.instantiate()
	selected_circle.color = Color.WHITE
	
	var r := 1.0
	if _selection_local_aabb.size.length_squared() > 0.01:
		r = maxf(0.6, minf(_selection_local_aabb.size.x, _selection_local_aabb.size.z) * 0.65)
	else:
		var mesh_node = CommonUtil.get_first_node_by_node_type(self, Constants.MeshInstance3D_CLZ)
		var aabb = CommonUtil.get_scaled_aabb(mesh_node)
		r = maxf(0.6, minf(aabb.size.x, aabb.size.z) * 0.6)
		
	_base_circle_radius = r
	if "radius" in selected_circle:
		selected_circle.radius = _base_circle_radius
	_selected_circle_node = selected_circle
	add_child(selected_circle)
	return _selected_circle_node


func get_mesh_standing() -> MeshInstance3D:
	return _mesh_standing	


func show_selected_circle() -> void:
	var circle = _create_selected_circle()
	if is_instance_valid(circle):
		circle.visible = true
		if "radius" in circle:
			circle.radius = _base_circle_radius
			var tween = create_tween()
			tween.tween_property(circle, "radius", _base_circle_radius * 1.25, 0.0)
			tween.tween_property(circle, "radius", _base_circle_radius, 0.12).set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)


func hide_selected_circle() -> void:
	if is_instance_valid(_selected_circle_node):
		_selected_circle_node.visible = false
	else:
		var select_circle = _find_unit_node(Constants.FadedCircle3D_CLZ)
		if select_circle:
			select_circle.visible = false


# 监听技能释放事件（所有扣费已由 PlayerController.commit_skill_cost / AbilityRunner 统一处理，不再从通知信号重复扣蓝）
func _on_skill_released(_skill_context: SkillContext) -> void:
	pass


## 刷新单位本地 3D 选框 AABB
func refresh_selection_bounds() -> void:
	_cached_visual_meshes.clear()
	_selection_local_aabb = CommonUtil.get_node_hierarchy_local_aabb(self)
	var h_scale = aabb_height_scale if aabb_height_scale > 0.0 else 1.0
	_height = _selection_local_aabb.size.y * h_scale
	if _height <= 0.0:
		_height = 2.0
	_transformed_aabb = _selection_local_aabb.grow(aabb_scale)
	_cached_health_anchor = get_node_or_null(health_anchor_path) as Node3D if not health_anchor_path.is_empty() else null
	if _selection_local_aabb.size.length_squared() > 0.001:
		_head_anchor_offset_y = maxf(_height, _selection_local_aabb.end.y) + 0.30
	else:
		_head_anchor_offset_y = _height + 0.30
	if _anim_controller != null:
		_anim_controller.refresh_visual_scale()

func _can_regen_health() -> bool:
	return true


func _tick_regen(delta: float) -> void:
	if not is_alive() or delta <= 0.0:
		return
	if mana_recove_rate_factor > 0.0 and mana < max_mana:
		mana = minf(max_mana, mana + mana_recove_rate_factor * delta)
	if health < max_health:
		var regen_per_sec := health_recove_rate_factor
		if health_regen_pct > 0.0 and max_health > 0.0:
			regen_per_sec += max_health * health_regen_pct
		if regen_per_sec > 0.0 and _can_regen_health():
			health = minf(max_health, health + regen_per_sec * delta)


func _process(delta: float) -> void:
	_tick_regen(delta)


func _physics_process(delta: float) -> void:
	_tick_regen(delta)


## 获取用于精确选框拾取的世界空间 AABB
## Accept both scene nodes and combat targets with a detached presentation.
static func world_position_of(node: Object) -> Vector3:
	if node is BaseUnit:
		return node.get_world_position()
	return (node as Node3D).global_position


func get_world_position() -> Vector3:
	return (self as Variant).global_position if "global_position" in self else Vector3.ZERO


func get_world_transform() -> Transform3D:
	return (self as Variant).global_transform if "global_transform" in self else Transform3D.IDENTITY


func get_selection_aabb() -> AABB:
	if _selection_local_aabb.size.length_squared() < 0.001:
		refresh_selection_bounds()
	var xform := get_world_transform()
	return CommonUtil.transform_aabb(xform, _selection_local_aabb)
