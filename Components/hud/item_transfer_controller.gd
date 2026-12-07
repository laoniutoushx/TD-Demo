class_name ItemTransferController
extends Node

const ItemFormatterScript = preload("res://System/item_system/item_description_formatter.gd")
const Marker = preload("res://Components/hud/world_target_marker.gd")
const BattleInput = preload("res://Scripts/utils/BattleInput.gd")
var _carry_icon: TextureRect
var _target_ring: MeshInstance3D
var _backpack_snapshot: Array = []

var _level_ref: WeakRef = null
var _modal_layer_ref: WeakRef = null
var _active := false
var _source_kind: StringName = &""
var _source_backpack_idx: int = -1
var _source_unit_ref: WeakRef = null
var _source_item_ref: WeakRef = null
var _item_res: ItemResource = null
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
	if not BattleInput.ui().acquire(self, &"transfer", cancel_transfer): return false
	_active = true
	_source_kind = &"backpack"
	_source_backpack_idx = idx
	_backpack_snapshot = SystemUtil.item_system.backpack_items.duplicate()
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
	if not BattleInput.ui().acquire(self, &"transfer", cancel_transfer): return false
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
		lvl.forge_overlay.visible = false
	_cleanup_preview()
	var layer := _modal_layer_ref.get_ref() as CanvasLayer
	if is_instance_valid(layer):
		_carry_icon = _make_item_icon()
		layer.add_child(_carry_icon)
	if is_instance_valid(lvl):
		_target_ring = Marker.new()
		lvl.add_child(_target_ring)
		_target_ring.hide()
	if is_instance_valid(_hint_label) and _item_res != null:
		var short_n: String = ItemFormatterScript.get_short_name(_item_res, 6)
		_hint_label.text = "搬运中: [%s] | 左键塔=装备 左键仓库=存回 左键地面=丢弃 | 右键/ESC=取消" % short_n
		_hint_label.visible = true
		var vp := get_viewport()
		if vp != null:
			_hint_label.position = vp.get_mouse_position() + Vector2(16.0, 18.0)


func _process(_delta: float) -> void:
	if not _active or BattleInput.ui() == null or not BattleInput.ui().owns(self, &"transfer"):
		return
	var vp := get_viewport()
	if vp == null:
		return
	var mouse_pos := vp.get_mouse_position()
	if is_instance_valid(_hint_label):
		_hint_label.position = mouse_pos + Vector2(16.0, 18.0)
	if is_instance_valid(_carry_icon):
		_carry_icon.position = mouse_pos + Vector2(12, -42)
	var hit := _pointed_unit(mouse_pos)
	if is_instance_valid(_target_ring):
		_target_ring.visible = hit != null
		if hit != null:
			var valid := _is_valid_equip_target(hit)
			_target_ring.global_position = hit.global_position + Vector3.UP * 0.17
			_target_ring.call(&"style", Color("#74ffd8") if valid else Color("#ff8b80"), 1.42)
			_hint_label.text = "左键装备 · %s" % hit.title if valid else _equip_failure(hit)
	if hit == null and is_instance_valid(_hint_label):
		_hint_label.text = "%s · 左键交付 / 存回 / 丢弃 · 右键或 ESC 取消" % _item_res.title


func _pointed_unit(point: Vector2) -> Turret:
	var vp := get_viewport()
	var camera := vp.get_camera_3d()
	if camera != null and BattleInput.pointer_available(vp, point, self):
		for hit in RTSPicker.pick_all_units(camera, point):
			if hit is Turret:
				return hit
			if hit.is_in_group("warehouse_towers"):
				break
	return null


func _make_item_icon() -> TextureRect:
	var icon := TextureRect.new()
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	icon.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	icon.size = Vector2(36, 36)
	var path := _item_res.icon_path
	if path.begins_with("res://") and ResourceLoader.exists(path):
		icon.texture = load(path) as Texture2D
	if icon.texture == null:
		icon.texture = ActionBar.icon_res_container.get(path.get_file().get_basename()) as Texture2D
	if icon.texture == null:
		icon.texture = preload("res://icon.svg")
	var glow := StyleBoxFlat.new()
	glow.bg_color = Color(0.08, 0.10, 0.16, 0.92)
	glow.border_color = Color(ItemFormatterScript.get_rarity_color(_item_res.rarity_tier))
	glow.set_border_width_all(2)
	glow.set_corner_radius_all(7)
	glow.shadow_color = glow.border_color * Color(1, 1, 1, 0.6)
	glow.shadow_size = 7
	var backdrop := Panel.new()
	backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	backdrop.add_theme_stylebox_override("panel", glow)
	icon.add_child(backdrop)
	backdrop.show_behind_parent = true
	backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	return icon


func _play_handoff(target: Turret) -> void:
	var level := _level_ref.get_ref() as Node3D
	var layer := _modal_layer_ref.get_ref() as CanvasLayer
	var camera := get_viewport().get_camera_3d()
	if not is_instance_valid(level) or not is_instance_valid(layer) or camera == null:
		return
	var icon := _make_item_icon()
	layer.add_child(icon)
	var origin := _carry_icon.position if is_instance_valid(_carry_icon) else get_viewport().get_mouse_position()
	var point: Vector3 = target.global_position + Vector3.UP * 1.8
	var target_ref: WeakRef = weakref(target)
	icon.position = origin
	var tween := icon.create_tween()
	tween.tween_method(func(progress: float) -> void:
		if is_instance_valid(camera):
			var moving_target := target_ref.get_ref() as Turret
			var end: Vector3 = moving_target.global_position + Vector3.UP * 1.8 if is_instance_valid(moving_target) else point
			icon.position = origin.lerp(camera.unproject_position(end) - icon.size * 0.5, progress) - Vector2(0, sin(progress * PI) * 55.0)
	, 0.0, 1.0, 0.32).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tween.tween_callback(func() -> void:
		var receiver := target_ref.get_ref() as Turret
		if is_instance_valid(receiver) and receiver.is_inside_tree():
			Marker.announce(level, receiver, "装备已交付", Color("#ffd688"))
		icon.queue_free()
	)


func _project_to_ground(cam: Camera3D, screen_pos: Vector2) -> Vector3:
	var ray_o := cam.project_ray_origin(screen_pos)
	var ray_d := cam.project_ray_normal(screen_pos)
	var plane := Plane(Vector3.UP, 0.165)
	var hit: Variant = plane.intersects_ray(ray_o, ray_d)
	if hit is Vector3:
		return hit as Vector3
	return Vector3.INF


func handle_transfer_input(event: InputEvent) -> bool:
	if not _active or not BattleInput.ui().owns(self):
		return false
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		cancel_transfer()
		get_viewport().set_input_as_handled()
		return true
	if event is InputEventMouseButton and event.pressed:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_RIGHT:
			BattleInput.ui().consume_press(mb)
			cancel_transfer()
			return true
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if not BattleInput.pointer_available(get_viewport(), mb.position, self):
				return false
			var target := _pointed_unit(mb.position)
			if target != null:
				BattleInput.ui().consume_press(mb)
				complete_transfer_to_unit(target)
				return true
			var cam := get_viewport().get_camera_3d()
			if is_instance_valid(cam):
				var hits := RTSPicker.pick_all_units(cam, mb.position)
				for h in hits:
					if is_instance_valid(h) and h.is_in_group("warehouse_towers"):
						BattleInput.ui().consume_press(mb)
						complete_transfer_to_warehouse()
						return true
				var ground_pos := _project_to_ground(cam, mb.position)
				if ground_pos != Vector3.INF:
					BattleInput.ui().consume_press(mb)
					complete_transfer_to_ground(ground_pos)
					return true
	return false


func _is_valid_equip_target(t: Turret) -> bool:
	var lvl := _level_ref.get_ref() as Node if _level_ref != null else null
	var source = _source_unit_ref.get_ref() if _source_unit_ref != null else null
	return is_instance_valid(t) and t.is_inside_tree() and t != source and is_instance_valid(lvl) and t != lvl.get(&"builder") and SystemUtil.item_system.can_grant_item(t, _item_res)


func _equip_failure(target: Turret) -> String:
	if target.player_group != 0 or target.get(&"is_illusion") == true:
		return "该单位无法接收装备"
	var slots := SystemUtil.item_system.get_max_slots_for_unit(target)
	if slots == 0:
		return "装备栏未解锁"
	if target.item_map.has(_item_res.code):
		return "已拥有同类装备"
	if target.item_map.size() >= slots:
		return "装备栏已满"
	return "该单位无法接收此装备"


func _backpack_source_valid() -> bool:
	var items: Array = SystemUtil.item_system.backpack_items
	return _source_backpack_idx >= 0 and _source_backpack_idx < items.size() and items.slice(0, _source_backpack_idx + 1) == _backpack_snapshot.slice(0, _source_backpack_idx + 1) and items[_source_backpack_idx] == _item_res


func complete_transfer_to_unit(target_unit: BaseUnit) -> bool:
	var target := target_unit as Turret
	if not _active or _item_res == null or not is_instance_valid(SystemUtil.item_system):
		return false
	if not _is_valid_equip_target(target):
		if is_instance_valid(target):
			SOS.main.message_bar.set_message(_equip_failure(target))
		return false
	var item_system := SystemUtil.item_system
	if _source_kind == &"backpack":
		if not _backpack_source_valid():
			SOS.main.message_bar.set_message("仓库库存已变化，请重新拿起装备")
			cancel_transfer()
			return false
		item_system.backpack_items.remove_at(_source_backpack_idx)
		if item_system.grant_item(target, _item_res) == null:
			item_system.backpack_items.insert(_source_backpack_idx, _item_res)
			return false
	else:
		var source := _source_unit_ref.get_ref() as BaseUnit
		var source_item := _source_item_ref.get_ref() as Item
		if not is_instance_valid(source) or not is_instance_valid(source_item) or source.item_map.get(source_item.code) != source_item:
			cancel_transfer()
			return false
		if item_system.grant_item(target, _item_res) == null:
			return false
		item_system.remove_item_from_inventory(source_item)
	_play_handoff(target)
	_finish_success("装备已交付至 %s" % target.title)
	return true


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
		if is_instance_valid(src_unit) and is_instance_valid(src_item) and src_unit.item_map.get(src_item.code) == src_item and SystemUtil.item_system.unequip_item_to_backpack(src_item, src_unit):
			_finish_success("装备已存回神匠仓库塔")
			return true
	cancel_transfer()
	return false


func complete_transfer_to_ground(world_pos: Vector3) -> bool:
	if not _active or _item_res == null or not is_instance_valid(SystemUtil.item_system):
		cancel_transfer()
		return false
	if _source_kind == &"backpack":
		if not _backpack_source_valid():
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
		if is_instance_valid(src_unit) and is_instance_valid(src_item) and src_unit.item_map.get(src_item.code) == src_item:
			var chest: TreasureChest = SystemUtil.item_system.spawn_ground_chest_for_resource(_item_res, world_pos)
			if is_instance_valid(chest):
				SystemUtil.item_system.remove_item_from_inventory(src_item)
				_finish_success("装备已放置到地面")
				return true
	cancel_transfer()
	return false


func cancel_transfer() -> void:
	if not _active:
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
	_backpack_snapshot.clear()
	_source_unit_ref = null
	_source_item_ref = null
	_item_res = null
	_cleanup_preview()
	if is_instance_valid(_hint_label):
		_hint_label.visible = false
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
		if SOS.main.player_controller.player_status == PlayerController.PLAYER_STATUS.DROPING_ITEM:
			SOS.main.player_controller.player_status = PlayerController.PLAYER_STATUS.DEFAULT
	if BattleInput.ui() != null:
		BattleInput.ui().release(self)


func _cleanup_preview() -> void:
	if is_instance_valid(_carry_icon):
		_carry_icon.queue_free()
		_carry_icon = null
	if is_instance_valid(_target_ring):
		_target_ring.queue_free()
		_target_ring = null


func ui_operation_valid() -> bool:
	if not _active or not is_instance_valid(SystemUtil.item_system):
		return false
	if _source_kind == &"backpack":
		return _backpack_source_valid()
	var source := _source_unit_ref.get_ref() as BaseUnit if _source_unit_ref != null else null
	var item := _source_item_ref.get_ref() as Item if _source_item_ref != null else null
	return PlayerController.is_live_selection_unit(source) and is_instance_valid(item) and source.item_map.get(item.code) == item


func set_ui_suspended(suspended: bool) -> void:
	for visual in [_carry_icon, _hint_label, _target_ring]:
		if is_instance_valid(visual):
			visual.visible = not suspended and visual != _target_ring
