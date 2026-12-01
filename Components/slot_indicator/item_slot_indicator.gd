class_name ItemSlotIndicator extends BaseSlotIndicator


@onready var title: Label = %Title
@onready var level: Label = %Level

@onready var mana_cost: Label = %ManaCost
@onready var money_cost: Label = %MoneyCost
@onready var wood_cost: Label = %WoodCost

@onready var desc: RichTextLabel = %Desc

@onready var damage: Label = %Damage
@onready var damage_range: Label = %DamageRange
@onready var duration: Label = %Duration
@onready var wave: Label = %Wave
@onready var target_type: Label = %TargetType
@onready var init_num: Label = %InitNum


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	super._ready()	


const ItemFormatterScript = preload("res://System/item_system/item_description_formatter.gd")

func refresh_slot_indicator_info(_slot: BaseSlot) -> void:
	if not _slot.reference:
		return 

	if _slot.reference is Item or _slot.reference is ItemResource:
		_slot_info(_slot)


func show_item_resource(item_res: ItemResource) -> void:
	if item_res == null:
		return
	_populate_item_ui(item_res)


# 依据 base_slot 显示对应提示信息（数据驱动）
func _slot_info(_slot: BaseSlot) -> void:
	_populate_item_ui(_slot.reference)


func _populate_item_ui(item_obj: Variant) -> void:
	if item_obj == null:
		return
	var tier: int = ItemFormatterScript.get_rarity_tier(item_obj)
	var d_name: String = ItemFormatterScript.get_display_name(item_obj)
	var r_short: String = ItemFormatterScript.get_rarity_short(tier)
	var r_color := Color.from_string(ItemFormatterScript.get_rarity_color(tier), Color.WHITE)
	title.text = "[%s] %s" % [r_short, d_name]
	title.modulate = r_color
	title.visible = true

	if item_obj.get(&"is_growth_equip") == true:
		var lv := int(item_obj.get(&"equip_level")) if item_obj.get(&"equip_level") != null else 1
		var max_lv := int(item_obj.get(&"equip_max_level")) if item_obj.get(&"equip_max_level") != null else 10
		level.text = "成长 Lv.%d/%d" % [lv, max_lv]
		level.visible = true
	else:
		level.visible = false

	desc.bbcode_enabled = true
	desc.text = ItemFormatterScript.format_item_bbcode(item_obj)
	desc.visible = true

	mana_cost.visible = false
	money_cost.visible = false
	wood_cost.visible = false
	damage.visible = false
	damage_range.visible = false
	duration.visible = false
	wave.visible = false
	target_type.visible = false
	init_num.visible = false

	# if item.init_num:
	# 	init_num.text = "数量： %s" % str(item.init_num)
	# else:
	# 	init_num.visible = false

	# if item.range:
	# 	damage_range.text = "伤害范围： %s m" % str(item.range)
	# else:
	# 	damage_range.visible = false

	# if item.target_type:
	# 	var target_type_str = CommonUtil.bit_set_to_str(item.target_type, SkillMetaResource.SKILL_TARGET_TYPE_CHN)
	# 	target_type.text = "目标类型： %s" % str(target_type_str)
	# else:
	# 	target_type.visible = false

	# if item.wave:
	# 	wave.text = "轮次： %s" % str(item.wave)
	# else:
	# 	wave.visible = false
	
	# if item.internal_time > -1:
	# 	duration.text = "持续时间： %s s" % str(item.internal_time * item.wave)
	# else:
	# 	duration.visible = false
