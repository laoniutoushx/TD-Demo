class_name DamageCtx extends RefCounted


enum DamageType {
    NORMAL,  # 普通伤害
    CRITICAL,  # 暴击伤害
    HEAL,  # 治疗效果
    MISS,  # 闪避
    BUFF,  # 增益效果
    DEBUFF,  # 减益效果
    SPELL_CRITICAL  # 法术暴击伤害
}

enum DamageCategory {
    AUTO = 0,     # 默认兼容：UNIT -> PHYSICAL，SKILL -> MAGICAL
    PHYSICAL = 1, # 物理伤害：受护甲/护甲穿透与物理暴击影响
    MAGICAL = 2,  # 魔法伤害：受通用法抗/法术穿透与法术暴击影响
    PURE = 3      # 纯粹伤害：无视护甲与法抗
}

# 伤害来源类型
enum DamageSourceType {
    UNIT,   # 单位
    SKILL,   # 技能
    TALENT   # 天赋
}

var shell_multiplier: float = 1.0
var damage_dealt_mult: float = 1.0
var damage: float = 0.0
var damage_type: DamageType = DamageType.NORMAL
var damage_source_type: DamageSourceType = DamageSourceType.UNIT
var damage_category: DamageCategory = DamageCategory.AUTO
var attack_element_type: int = 0
var armor_min_damage_ratio: float = 0.0
var _source_ref: WeakRef
var source: BaseUnit:
    get:
        return _source_ref.get_ref() as BaseUnit if _source_ref != null else null
    set(value):
        _source_ref = value._cached_combat_reference() if is_instance_valid(value) else null
var _target_ref: WeakRef
var target: BaseUnit:
    get:
        return _target_ref.get_ref() as BaseUnit if _target_ref != null else null
    set(value):
        _target_ref = value._cached_combat_reference() if is_instance_valid(value) else null
var source_stats: Dictionary = {}
var credit_ref: WeakRef
var fired_by_illusion := false

var attack_uid := ""
var attack_round := 0
var proc_depth := 0
var parent_event_id := 0
var hit_role: StringName = &"primary"
var can_crit: bool = false
var can_spell_crit: bool = true
var is_spell_crit: bool = false
var can_miss: bool = false
var is_secondary: bool = false
var from_ult: bool = false
var ignore_defense: bool = false
var is_hitch_echo: bool = false
var pierces_magic_immune: bool = false
var immune_reason: StringName = &""
var attack_orb: Resource = null
var skill: Variant = null


func resolve_damage_category() -> DamageCategory:
    if damage_category != DamageCategory.AUTO:
        return damage_category
    if ignore_defense:
        return DamageCategory.PURE
    return DamageCategory.MAGICAL if damage_source_type == DamageSourceType.SKILL else DamageCategory.PHYSICAL


func bypasses_defense() -> bool:
    return ignore_defense or resolve_damage_category() == DamageCategory.PURE

func _init(_source: BaseUnit, _target: BaseUnit, _damage: float, _damage_type: DamageType = DamageCtx.DamageType.NORMAL, _damage_source: DamageSourceType = DamageSourceType.UNIT) -> void:
    self.source = _source
    self.target = _target
    self.damage = _damage
    self.damage_type = _damage_type
    self.damage_source_type = _damage_source
