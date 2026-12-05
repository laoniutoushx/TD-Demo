class_name Item extends Node3D

# Reference
var unit: BaseUnit
var target: BaseUnit
var item_res: ItemResource
var slot: BaseSlot
var chest: TreasureChest

## Item 效果（属性提升，buff 叠加，技能释放，状态转变）



# basic properity
@export_group("Item Meta Steup")
@export var id: String
@export var code: String
@export var sort: int

@export var title: String
@export var desc: String
@export var icon_path: String
@export var model: PackedScene


# status
@export_group("Item Inner Steup")
# 冷却时间
@export var cooldown: float = 1.0
# 魔法消耗
@export var mana_cost: float = 10.0
# 木材消耗
@export var wood_cost: float = 10.0
# 金钱消耗
@export var money_cost: float = 10.0
@export var level: int = 1
@export var max_level: int = 3
@export var stock: int = 1
@export var value: float


@export_flags("TARGETED", "SELF_CAST", "NO_TARGET", "DIRECTION", "CIRCLE_RANGE", "PASSIVE") var release_type: int = 32


# 分类
@export_flags("WEAPON", "CLOTHING", "SHOES", "JEWELRY", "OTHER") var category
# 特性
@export_flags("EXPENDABLE", "UNUSED") var nature  
# 起始位置
@export var borning_position: Vector3


# Item Script Template( 用于 动态 处理 Item 逻辑 )
@export var item_script: Script
var item_script_instance: Variant

@export_group("Skill Buff")
# Buff（实例化后的buff列表）
var buff_map: Dictionary = {}
var _bundle_scope: CombatTypes.LeaseScope = null
var _affix_leases: Array[CombatTypes.Lease] = []

var rarity_tier: int = 0
var random_affixes: Dictionary = {}
var is_growth_equip: bool = false
var equip_level: int = 1
var equip_exp: float = 0.0
var equip_kills := 0
var equip_max_level: int = 15
var stat_per_level: Dictionary = {}
var refine_level: int = 0
var guaranteed_crit_interval: int = 0


func grant_equip_exp(amount: float, base_req: float = 80.0, exp_growth: float = 1.22) -> int:
	if not is_growth_equip or amount <= 0.0 or equip_level >= equip_max_level:
		return 0
	equip_exp += amount
	var gained := 0
	var req := base_req * pow(exp_growth, equip_level - 1)
	while equip_exp >= req and equip_level < equip_max_level:
		equip_exp -= req
		equip_level += 1
		gained += 1
		req = base_req * pow(exp_growth, equip_level - 1)
	if item_res != null:
		item_res.equip_level = equip_level
		item_res.equip_exp = equip_exp
	return gained



# Timer
var cool_down_timer: Timer



var _transformed_aabb: AABB
var _height: float = 0.0

func _ready() -> void:
	# 获取 _height

	# AABB
	# var aabb: AABB = CommonUtil.get_scaled_aabb(CommonUtil.get_first_node_by_node_type(self.get_child(0), Constants.MeshInstance3D_CLZ, false))
	# # _transformed_aabb = AABB(aabb.position * aabb_scale, aabb.size * aabb_scale)
	# _transformed_aabb = aabb.grow(1)
	# _height = aabb.size.y * 2
	pass



## Item 逻辑处理
func action(item_context: ItemContext) -> void:
	pass



func _exit_tree() -> void:
	if _bundle_scope != null:
		_bundle_scope.release_all()
		_bundle_scope = null
	if not _affix_leases.is_empty():
		var loop := Engine.get_main_loop()
		var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil") if loop is SceneTree else null
		var bs: Variant = su.get(&"buff_system") if is_instance_valid(su) else null
		var attr_svc: AttributeService = bs.get(&"attribute_service") as AttributeService if is_instance_valid(bs) else null
		if attr_svc != null:
			for l in _affix_leases:
				if l != null and l.is_valid():
					attr_svc.release(l)
		_affix_leases.clear()
	if is_instance_valid(unit) and unit.get(&"runtime") != null:
		unit.runtime.unregister_attack_orb("item:%s" % id)
	CommonUtil.release_detached_nodes(buff_map)
	if is_instance_valid(chest) and not chest.is_inside_tree():
		chest.free()
	chest = null
