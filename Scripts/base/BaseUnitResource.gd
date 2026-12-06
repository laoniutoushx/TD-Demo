class_name BaseUnitResource
extends Resource

@export_group("Unit Steup")
# meta config 
@export var clz_name: String
@export var model_path: PackedScene	# model like glb, gltf...

@export var title: String
@export var desc: String

@export var icon_path: String

@export_range(0.0, 100.0, 0.01) var aabb_scale: float = 1	# 通过参数修正 代码获取 aabb 尺寸偏差的问题 ？？ 
@export_range(0.0, 100.0, 0.01) var aabb_height_scale: float = 1	# 通过参数修正 代码获取 aabb 尺寸偏差的问题 ？？ 

enum ELEMENT_PHASE_STR{
	木,
	火,
    土,
	金,
	水
}

# define unit element phase（五行）
@export_flags("WOOD", "FIRE", "EARCH", "METAL", "WATER") var element_phase: int = 0
@export_enum("NORMAL", "METAL", "WOOD", "WATER", "FIRE", "EARTH", "DIVINE") var attack_element_type: int = 0
@export_enum("NORMAL", "METAL", "WOOD", "WATER", "FIRE", "EARTH", "HERO") var defense_element_type: int = 0
# define how unit move on mesh ground（移动方式）
@export_flags("WALK", "FLYING", "SWIM") var unit_move_type: int = 0
# define unit category（单位类型）
@export_flags("HUMAN", "BUILDING", "DECORATE_DESTORIED", "DECORATE_FOREVER") var unit_cate = 0

# armor（护甲）
@export var armor_amount: float = 0
@export_flags("INVINCIBLE", "NORMAL", "HERO", "ENEMY", "FRIEND") var armor_type = 0
# 魔法抗性与法术战斗属性
@export var magic_resistance: float = 0.0
@export var magic_pen: float = 0.0
@export var crit_chance: float = 0.0
@export var crit_multiplier: float = 1.5
@export var spell_crit_chance: float = 0.0
@export var spell_crit_multiplier: float = 1.5
@export_range(0.0, 2.0, 0.01) var hit_chance: float = 1.0
@export_range(0.0, 0.75, 0.01) var crit_chance_resist: float = 0.0
@export_range(0.0, 0.75, 0.01) var crit_damage_reduction: float = 0.0
@export_range(0.0, 0.95, 0.01) var percent_hp_damage_resist: float = 0.0
@export_range(0.0, 1.0, 0.01) var max_hit_hp_ratio: float = 0.0

# create mesh outline
@export var is_mesh_outline: bool = false
@export var is_mesh_standing: bool = false


# unit cost
# 魔法消耗
@export var mana_cost: float = -1
# 木材消耗
@export var wood_cost: float = -1
# 金钱消耗
@export var money_cost: float = -1
## Authored grid footprint. Existing assets retain their original one-cell placement.
@export var building_footprint := Vector2i.ONE
# 金币奖励
@export var money_reward: int = -1
# 木材奖励
@export var wood_reward: int = -1
# 积分奖励
@export var score_reward: int = 0

# unit status

@export var max_health : float
@export var max_mana : float
@export var move_speed : float
@export var turn_speed : float
@export var attack_speed : float
@export var attack_range : float
@export var attack_num : int = 1
@export var bounce_times: int = 0	# 弹射次数
@export var bounce_distance: float = 20.0	# 弹射距离
@export var bounce_decay_factor: float = 0.3	# 衰减因子
@export var splash_radius: float = 0.0

@export var attack_value: float	# 伤害值
@export var attack_value_min: float = 0.0	# 攻击下限（<=0 时按 attack_value 与波动比自动推导）
@export var attack_value_max: float = 0.0	# 攻击上限（<=0 时按 attack_value 与波动比自动推导）
@export_range(0.0, 0.5, 0.01) var attack_spread_ratio: float = 0.15	# 未显式配置上下限时的默认攻击波动比例
@export var unit_growth_factor: float = 0.0     # 单位成长率
@export var can_level_up: bool = true
@export var max_unit_level: int = 25
@export_range(0.0, 5.0, 0.05) var exp_gain_mult: float = 1.0
@export var element_power: float = 0.0
@export var cast_range_bonus: float = 0.0
@export_range(0.25, 3.0, 0.05) var cast_range_scale: float = 1.0
@export_range(0.0, 20.0, 0.1) var projectile_arc: float = 4.0
@export var strength_range := Vector2(5.0, 9.0)
@export var agility_range := Vector2(5.0, 9.0)
@export var spirit_range := Vector2(5.0, 9.0)
@export var constitution_range := Vector2(5.0, 9.0)
@export var growth_rate_ranges: Dictionary = {
	"str": Vector2(1.0, 1.8),
	"agi": Vector2(1.0, 1.8),
	"spi": Vector2(1.0, 1.8),
	"con": Vector2(1.0, 1.8),
}
@export var projectile_speed: float = 100.0		# 弹道速率

@export var health_recove_rate_factor: float = 0.0		# 生命值恢复速率
@export var health_regen_pct: float = 0.0		# 每秒百分比最大生命回复（例如 0.035 = 3.5%/s）
@export var mana_recove_rate_factor: float = 0.0		# 魔法值恢复速率
@export var synergy_tags: Array[StringName] = []		# 羁绊与分类标签





# ANIMATION
@export_group("Animation")
@export var animation_player_path: NodePath
@export var animation_tree_path: NodePath
@export var health_anchor_path: NodePath
@export var anim_attack = Constants.ANIM_ATTACK
@export var anim_run = Constants.ANIM_RUN
@export var anim_walk = Constants.ANIM_WALK
@export var anim_idle = Constants.ANIM_IDEL
@export var anim_death = Constants.ANIM_DEATH
@export var anim_release = Constants.ANIM_RELEASE

@export var anim_speed_factor: float = 1.0
## Authored world speed (m/s) when anim_walk plays at speed_scale = 1.0. <= 0 falls back to derived speed.
@export var walk_ref_speed: float = 0.0
## Authored world speed (m/s) when anim_run plays at speed_scale = 1.0. <= 0 falls back to base_move_speed / 5.0.
@export var run_ref_speed: float = 0.0
## World speed threshold (m/s) to switch between anim_walk and anim_run. <= 0 derives automatically.
@export var run_switch_speed: float = 0.0
## Minimum locomotion playback speed_scale while moving (below stop threshold switches to idle).
@export var min_loco_speed_scale: float = 0.15
## Maximum locomotion playback speed_scale; <= 0 means uncapped for extreme speed buffs.
@export var max_loco_speed_scale: float = 0.0
## Crossfade duration (seconds) for idle/walk/run transitions on AnimationPlayer.
@export var locomotion_blend_time: float = 0.15
## Compensate stride speed by visual node scale so scaled units do not foot-slide.
@export var locomotion_scale_compensate: bool = true
## Maximum attack animation playback speed_scale; <= 0 means uncapped for ultra-high attack speed.
@export var max_attack_anim_speed_scale: float = 0.0
@export var anim_ack_point = 0.03	# 攻击动画回复点
## -1 preserves legacy seconds; otherwise use a fraction of the attack clip.
@export_range(-1.0, 1.0, 0.01) var anim_ack_normalized := -1.0

# AUDIO
@export_group("Audio")
@export var audio_death: String = "怪物声音大死亡(monster_sound_big_deat_爱给网_aigei_com"


# Action Behavior
@export_group("Action")
@export var is_selected_circle: bool = true

# Component - 组件系统预定义
@export_group("System Component")
@export_flags("LEVEL", "VFX", "ITEM", "DAMAGABLE", "BARRAGE") var component_systems = 0
enum COMPONENT_SYSTEM{
	LEVEL,
	VFX,	
	ITEM,
	DAMAGABLE,
	BARRAGE
}

# Item related
@export_group("Item")
# 拾取速度
@export var pickup_velocity := 1000.0
@export var item_metas: Array[ItemResource] = []	# item meta info
# 掉落装备
@export var drop_item_metas: Dictionary = {}	# drop item meta info


# Skill related
@export_group("Skill")
@export var skill_metas: Array[SkillMetaResource] = []



# Component
@export_group("Component")
@export var level_component: PackedScene
