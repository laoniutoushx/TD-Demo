class_name ItemTransferController
extends Node

const ItemFormatterScript = preload("res://System/item_system/item_description_formatter.gd")
const TreasureChestScene = preload("res://System/item_system/resources/treasure_chest.tscn")

var _level_ref: WeakRef = null
var _modal_layer_ref: WeakRef = null
var _active := false
var _source_kind: StringName = &""
var _source_backpack_idx: int = -1
var _source_unit_ref: WeakRef = null
var _source_item_ref: WeakRef = null
var _item_res: ItemResource = null
var _preview_chest: Node3D = null
var _hint_label: Label = null


func setup(level_node: Node, modal_layer: CanvasLayer) -> void:
	_level_ref = weakref(level_node)
	_modal_layer_ref = weakref(modal_layer)
	if is_instance_valid(modal_layer) and not is_instance_valid(_hint_label):
		_hint_label = Label.new()
		_hint_label.name = "ItemTransferHintLabel"
		_hint_label.visible = false
		_hint_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		_hint_label.add_theme_font_size_override("font_size", 13)
		_hint_label.add_theme_color_override("font_color", Color(1.0, 0.92, 0.55, 1.0))
		_hint_label.add_theme_color_override("font_outline_color", Color.BLACK)
		_hint_label.add_theme_constant_override("outline_size", 3)
		var bg := StyleBoxFlat.new()
		bg.bg_color = Color(0.08, 0.09, 0.12, 0.85)
		bg.set_corner_radius_all(4)
		bg.content_margin_left = 8
		bg.content_margin_right = 8
		bg.content_margin_top = 4
		bg.content_margin_bottom = 4
		_hint_label.add_theme_stylebox_override("normal", bg)
		modal_layer.add_child(_hint_label)


func _exit_tree() -> void:
	_cleanup_preview()
	if is_instance_valid(_hint_label):
		_hint_label.queue_free()
		_hint_label = null


func is_transferring() -> bool:
	return _active


func begin_transfer_from_backpack(idx: int) -> bool:
	if not is_instance_valid(SystemUtil.item_system):
		return false
	if idx < 0 or idx >= SystemUtil.item_system.backpack_items.size():
		return false
	var res: ItemResource = SystemUtil.item_system.backpack_items[idx] as ItemResource
	if res == null:
		return false
	cancel_transfer()
	_active = true
	_source_kind = &"backpack"
	_source_backpack_idx = idx
	_item_res = res
	_enter_transfer_visuals()
	return true


func begin_transfer_from_unit(unit: BaseUnit, item: Item) -> bool:
	if not is_instance_valid(unit) or not is_instance_valid(item):
		return false
	var res: ItemResource = item.item_res
	if res == null:
		return false
	cancel_transfer()
	_active = true
	_source_kind = &"unit"
	_source_unit_ref = weakref(unit)
	_source_item_ref = weakref(item)
	_item_res = res
	_enter_transfer_visuals()
	return true


func _enter_transfer_visuals() -> void:
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
		SOS.main.player_controller.player_status = PlayerController.PLAYER_STATUS.DROPING_ITEM
	var lvl := _level_ref.get_ref() as Node if _level_ref != null else null
	if is_instance_valid(lvl) and lvl.get(&"forge_overlay") != null and lvl.forge_overlay.visible:
		lvl.forge_overlay.close_forge()
	_cleanup_preview()
	if TreasureChestScene != null and is_instance_valid(lvl):
		_preview_chest = TreasureChestScene.instantiate() as Node3D
		if is_instance_valid(_preview_chest):
			if _preview_chest.is_in_group("selectable_units"):
				_preview_chest.remove_from_group("selectable_units")
			if _preview_chest.is_in_group("treasure_chests"):
				_preview_chest.remove_from_group("treasure_chests")
			lvl.add_child(_preview_chest)
			_preview_chest.scale = Vector3.ONE * 0.85
	if is_instance_valid(_hint_label) and _item_res != null:
		var short_n: String = ItemFormatterScript.get_short_name(_item_res, 6)
		_hint_label.text = "搬运中: [%s] | 左键塔=装备 左键仓库=存回 左键地面=丢弃 | 右键/ESC=取消" % short_n
		_hint_label.visible = true
		var vp := get_viewport()
		if vp != null:
			_hint_label.position = vp.get_mouse_position() + Vector2(16.0, 18.0)


func _process(_delta: float) -> void:
	if not _active:
		return
	var vp := get_viewport()
	if vp == null:
		return
	var mouse_pos := vp.get_mouse_position()
	if is_instance_valid(_hint_label):
		_hint_label.position = mouse_pos + Vector2(16.0, 18.0)
	var cam := vp.get_camera_3d()
	if is_instance_valid(cam) and is_instance_valid(_preview_chest):
		var ground_pos := _project_to_ground(cam, mouse_pos)
		if ground_pos != Vector3.INF:
			_preview_chest.global_position = ground_pos


func _project_to_ground(cam: Camera3D, screen_pos: Vector2) -> Vector3:
	var ray_o := cam.project_ray_origin(screen_pos)
	var ray_d := cam.project_ray_normal(screen_pos)
	var plane := Plane(Vector3.UP, 0.165)
	var hit: Variant = plane.intersects_ray(ray_o, ray_d)
	if hit is Vector3:
		return hit as Vector3
	return Vector3.INF


func handle_transfer_input(event: InputEvent) -> bool:
	if not _active:
		return false
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		cancel_transfer()
		get_viewport().set_input_as_handled()
		return true
	if event is InputEventMouseButton and event.pressed:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			cancel_transfer()
			get_viewport().set_input_as_handled()
			return true
		if mb.button_index == MOUSE_BUTTON_LEFT:
			var bi := get_tree().root.get_node_or_null(^"BattleInput")
			if is_instance_valid(bi) and not bi.call(&"pointer_available", get_viewport(), mb.position):
				return false
			var cam := get_viewport().get_camera_3d()
			if is_instance_valid(cam):
				var hits := RTSPicker.pick_all_units(cam, mb.position)
				for h in hits:
					if is_instance_valid(h) and h.is_in_group("warehouse_towers"):
						complete_transfer_to_warehouse()
						get_viewport().set_input_as_handled()
						return true
					if h is Turret and _is_valid_equip_target(h as Turret):
						complete_transfer_to_unit(h as Turret)
						get_viewport().set_input_as_handled()
						return true
				var ground_pos := _project_to_ground(cam, mb.position)
				if ground_pos != Vector3.INF:
					complete_transfer_to_ground(ground_pos)
					get_viewport().set_input_as_handled()
					return true
	return false


func _is_valid_equip_target(t: Turret) -> bool:
	if not is_instance_valid(t) or not t.is_alive() or t.player_group != 0:
		return false
	var lvl := _level_ref.get_ref() as Node if _level_ref != null else null
	if is_instance_valid(lvl) and t == lvl.get(&"builder"):
		return false
	return true


func complete_transfer_to_unit(target_unit: BaseUnit) -> bool:
	if not _active or _item_res == null or not is_instance_valid(target_unit) or not is_instance_valid(SystemUtil.item_system):
		cancel_transfer()
		return false
	if _source_kind == &"unit":
		var src_unit := _source_unit_ref.get_ref() as BaseUnit if _source_unit_ref != null else null
		var src_item := _source_item_ref.get_ref() as Item if _source_item_ref != null else null
		if src_unit == target_unit:
			cancel_transfer()
			return false
		if not SystemUtil.item_system.can_grant_item(target_unit, _item_res):
			if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
				SOS.main.message_bar.set_message("转移失败：目标塔装备栏已满或未解锁")
			cancel_transfer()
			return false
		if is_instance_valid(src_unit) and is_instance_valid(src_item):
			SystemUtil.item_system.unequip_item_to_backpack(src_item, src_unit)
			var b_idx: int = SystemUtil.item_system.backpack_items.find(_item_res)
			if b_idx >= 0 and SystemUtil.item_system.grant_item(target_unit, _item_res) != null:
				SystemUtil.item_system.backpack_items.remove_at(b_idx)
				_finish_success("装备已转移至 %s" % str(target_unit.title))
				return true
		cancel_transfer()
		return false
	elif _source_kind == &"backpack":
		if SystemUtil.item_system.grant_item(target_unit, _item_res) != null:
			if _source_backpack_idx >= 0 and _source_backpack_idx < SystemUtil.item_system.backpack_items.size():
				SystemUtil.item_system.backpack_items.remove_at(_source_backpack_idx)
			_finish_success("已将装备穿戴至 %s" % str(target_unit.title))
			return true
		if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
			SOS.main.message_bar.set_message("装备失败：目标塔装备栏已满、未解锁或已有同类装备")
		cancel_transfer()
		return false
	cancel_transfer()
	return false


func complete_transfer_to_warehouse() -> bool:
	if not _active or _item_res == null or not is_instance_valid(SystemUtil.item_system):
		cancel_transfer()
		return false
	if _source_kind == &"backpack":
		_finish_success("装备保留在神匠仓库塔")
		return true
	elif _source_kind == &"unit":
		var src_unit := _source_unit_ref.get_ref() as BaseUnit if _source_unit_ref != null else null
		var src_item := _source_item_ref.get_ref() as Item if _source_item_ref != null else null
		if is_instance_valid(src_unit) and is_instance_valid(src_item) and SystemUtil.item_system.unequip_item_to_backpack(src_item, src_unit):
			_finish_success("装备已存回神匠仓库塔")
			return true
	cancel_transfer()
	return false


func complete_transfer_to_ground(world_pos: Vector3) -> bool:
	if not _active or _item_res == null or not is_instance_valid(SystemUtil.item_system):
		cancel_transfer()
		return false
	if _source_kind == &"backpack":
		if _source_backpack_idx < 0 or _source_backpack_idx >= SystemUtil.item_system.backpack_items.size():
			cancel_transfer()
			return false
		var chest: TreasureChest = SystemUtil.item_system.spawn_ground_chest_for_resource(_item_res, world_pos)
		if is_instance_valid(chest):
			SystemUtil.item_system.backpack_items.remove_at(_source_backpack_idx)
			_finish_success("装备已放置到地面")
			return true
	elif _source_kind == &"unit":
		var src_unit := _source_unit_ref.get_ref() as BaseUnit if _source_unit_ref != null else null
		var src_item := _source_item_ref.get_ref() as Item if _source_item_ref != null else null
		if is_instance_valid(src_unit) and is_instance_valid(src_item):
			if SystemUtil.item_system.unequip_item_to_backpack(src_item, src_unit):
				var b_idx: int = SystemUtil.item_system.backpack_items.find(_item_res)
				var chest: TreasureChest = SystemUtil.item_system.spawn_ground_chest_for_resource(_item_res, world_pos)
				if is_instance_valid(chest) and b_idx >= 0:
					SystemUtil.item_system.backpack_items.remove_at(b_idx)
					_finish_success("装备已放置到地面")
					return true
	cancel_transfer()
	return false


func cancel_transfer() -> void:
	if not _active and not is_instance_valid(_preview_chest):
		return
	_reset_state()


func _finish_success(msg: String) -> void:
	_reset_state()
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
		SOS.main.message_bar.set_message(msg)
	var lvl := _level_ref.get_ref() as Node if _level_ref != null else null
	if is_instance_valid(lvl) and lvl.get(&"forge_overlay") != null:
		lvl.forge_overlay.refresh()


func _reset_state() -> void:
	_active = false
	_source_kind = &""
	_source_backpack_idx = -1
	_source_unit_ref = null
	_source_item_ref = null
	_item_res = null
	_cleanup_preview()
	if is_instance_valid(_hint_label):
		_hint_label.visible = false
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
		if SOS.main.player_controller.player_status == PlayerController.PLAYER_STATUS.DROPING_ITEM:
			SOS.main.player_controller.player_status = PlayerController.PLAYER_STATUS.DEFAULT


func _cleanup_preview() -> void:
	if is_instance_valid(_preview_chest):
		_preview_chest.queue_free()
		_preview_chest = null
