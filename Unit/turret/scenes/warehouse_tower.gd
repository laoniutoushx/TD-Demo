class_name WarehouseTower
extends Node3D

const RECOVERY_COSTS := [120, 180, 240]
const RECOVERY_RANGES := [18.0, 36.0, -1.0]
var recovery_level := 0
var _scan_timer := 0.0
var _pending: Dictionary = {}
var _range_marker: MeshInstance3D
var _stock_label: Label3D
var _last_stock := -1
var _outline_meshes: Array[MeshInstance3D] = []


func _ready() -> void:
	add_to_group("selectable_units")
	add_to_group("warehouse_towers")
	_build_visual_model()


func _build_visual_model() -> void:
	if not _outline_meshes.is_empty():
		return

	var base_mat := StandardMaterial3D.new()
	base_mat.albedo_color = Color(0.28, 0.30, 0.34, 1.0)
	base_mat.roughness = 0.75

	var wood_mat := StandardMaterial3D.new()
	wood_mat.albedo_color = Color(0.55, 0.33, 0.16, 1.0)
	wood_mat.roughness = 0.65

	var gold_mat := StandardMaterial3D.new()
	gold_mat.albedo_color = Color(0.92, 0.72, 0.22, 1.0)
	gold_mat.metallic = 0.75
	gold_mat.roughness = 0.3

	var glow_mat := StandardMaterial3D.new()
	glow_mat.albedo_color = Color(1.0, 0.85, 0.35, 1.0)
	glow_mat.emission_enabled = true
	glow_mat.emission = Color(1.0, 0.75, 0.2, 1.0)
	glow_mat.emission_energy_multiplier = 1.8

	# 1. Stone pedestal
	var base_mesh := BoxMesh.new()
	base_mesh.size = Vector3(2.4, 0.45, 2.4)
	var base_inst := MeshInstance3D.new()
	base_inst.mesh = base_mesh
	base_inst.material_override = base_mat
	base_inst.position = Vector3(0.0, 0.225, 0.0)
	add_child(base_inst)
	_outline_meshes.append(base_inst)

	# 2. Vault body
	var body_mesh := BoxMesh.new()
	body_mesh.size = Vector3(1.8, 1.6, 1.8)
	var body_inst := MeshInstance3D.new()
	body_inst.mesh = body_mesh
	body_inst.material_override = wood_mat
	body_inst.position = Vector3(0.0, 1.25, 0.0)
	add_child(body_inst)
	_outline_meshes.append(body_inst)

	# 3. Golden pagoda roof
	var roof_mesh := CylinderMesh.new()
	roof_mesh.top_radius = 0.25
	roof_mesh.bottom_radius = 1.65
	roof_mesh.height = 0.9
	roof_mesh.radial_segments = 4
	var roof_inst := MeshInstance3D.new()
	roof_inst.mesh = roof_mesh
	roof_inst.material_override = gold_mat
	roof_inst.position = Vector3(0.0, 2.48, 0.0)
	roof_inst.rotation_degrees.y = 45.0
	add_child(roof_inst)
	_outline_meshes.append(roof_inst)

	# 4. Glowing lantern orb
	var orb_mesh := SphereMesh.new()
	orb_mesh.radius = 0.28
	orb_mesh.height = 0.56
	var orb_inst := MeshInstance3D.new()
	orb_inst.mesh = orb_mesh
	orb_inst.material_override = glow_mat
	orb_inst.position = Vector3(0.0, 3.12, 0.0)
	add_child(orb_inst)

	# 5. Floating 3D label
	var lbl := Label3D.new()
	lbl.text = "神匠仓库塔"
	lbl.font_size = 44
	lbl.pixel_size = 0.012
	lbl.modulate = Color(1.0, 0.90, 0.55, 1.0)
	lbl.outline_modulate = Color(0.05, 0.05, 0.08, 1.0)
	lbl.outline_size = 8
	lbl.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	lbl.position = Vector3(0.0, 3.85, 0.0)
	add_child(lbl)
	_stock_label = lbl.duplicate() as Label3D
	_stock_label.position.y -= 0.36
	_stock_label.font_size = 32
	add_child(_stock_label)
	_process(0.0)


func _physics_process(delta: float) -> void:
	if recovery_level > 0:
		_scan_timer += delta
		if _scan_timer >= 0.10:
			var interval := _scan_timer
			_scan_timer = 0.0
			_scan_loot(interval)


func _process(_delta: float) -> void:
	var count := SystemUtil.item_system.backpack_items.size() if is_instance_valid(SystemUtil.item_system) else 0
	if count != _last_stock:
		_last_stock = count
		_stock_label.text = "装备 ×%d" % count


func get_selection_aabb() -> AABB:
	return AABB(global_position + Vector3(-1.4, 0.0, -1.4), Vector3(2.8, 4.2, 2.8))


func get_outline_meshes() -> Array[MeshInstance3D]:
	return _outline_meshes


func upgrade_recovery() -> bool:
	if recovery_level >= RECOVERY_COSTS.size() or not SOS.main.level_controller.battle_active:
		return false
	var player = SOS.main.player_controller
	var cost := recovery_cost()
	if player.money < cost:
		return false
	player.set_money(self, player.money - cost)
	recovery_level += 1
	return true


func recovery_cost() -> int:
	return int(ItemSystem.Balance.section("recovery").get("costs", RECOVERY_COSTS)[recovery_level])


func _scan_loot(delta: float) -> void:
	var radius := recovery_range(recovery_level)
	for chest in get_tree().get_nodes_in_group("treasure_chests"):
		if not chest.has_meta(&"monster_loot") or chest.has_meta(&"warehouse_reserved") or chest.is_queued_for_deletion():
			continue
		var age := float(chest.get_meta(&"warehouse_age", 0.0)) + delta
		chest.set_meta(&"warehouse_age", age)
		if age < float(ItemSystem.Balance.section("recovery").get("grace", 0.45)) or (radius >= 0.0 and global_position.distance_to(chest.global_position) > radius):
			continue
		var resource := chest.get(&"item_resource") as ItemResource
		if resource == null and chest.drop_item != null:
			resource = CommonUtil.get_resource(chest.drop_item.item_name, ItemSystem.ItemManager.container()) as ItemResource
		if resource != null:
			_recover(chest, resource)


func _recover(chest: Node3D, resource: ItemResource) -> void:
	var id := chest.get_instance_id()
	chest.set_meta(&"warehouse_reserved", true)
	_pending[id] = resource
	var origin := chest.global_position
	chest.queue_free()
	var light := MeshInstance3D.new()
	var mesh := SphereMesh.new()
	mesh.radius = 0.12
	mesh.height = 0.24
	light.mesh = mesh
	var material := StandardMaterial3D.new()
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.albedo_color = Color(ItemDescriptionFormatter.get_rarity_color(resource.rarity_tier))
	material.albedo_color *= Color(1.8, 1.8, 1.8)
	light.material_override = material
	add_child(light)
	light.global_position = origin + Vector3.UP * 0.4
	light.scale = Vector3(1.0, 1.0, 5.0)
	var destination := global_position + Vector3.UP * 3.0
	var tween := light.create_tween()
	tween.tween_method(func(t: float):
		light.global_position = (origin + Vector3.UP * 0.4).lerp(destination, t) + Vector3.UP * sin(t * PI) * 2.0
		var trail_axis := destination - origin + Vector3.UP * (cos(t * PI) * PI * 2.0 - 0.4)
		if trail_axis.length_squared() > 0.01:
			light.look_at(light.global_position + trail_axis, Vector3.UP if absf(trail_axis.normalized().y) < 0.98 else Vector3.FORWARD)
	, 0.0, 1.0, maxf(0.01, float(ItemSystem.Balance.section("recovery").get("flight_seconds", 0.65))))
	tween.tween_callback(_arrive.bind(id))
	tween.tween_callback(light.queue_free)


func _arrive(id: int) -> void:
	var item: ItemResource = _pending.get(id)
	if item != null and _pending.erase(id):
		SystemUtil.item_system.backpack_items.append(item)
		SystemUtil.item_system.loot_recorded.emit(&"auto_pickup", item)


func flush_recovery() -> void:
	for id in _pending.keys():
		_arrive(id)


func recovery_range(rank: int) -> float:
	return float(ItemSystem.Balance.section("recovery").get("ranges", RECOVERY_RANGES)[clampi(rank - 1, 0, 2)])


func preview_recovery_range(enabled: bool) -> void:
	if not enabled or recovery_level >= 3 or recovery_range(recovery_level + 1) < 0.0:
		if is_instance_valid(_range_marker):
			_range_marker.hide()
		return
	if not is_instance_valid(_range_marker):
		_range_marker = preload("res://Components/hud/world_target_marker.gd").new()
		add_child(_range_marker)
		_range_marker.position.y = 0.08
	_range_marker.call(&"style", Color("#ffdc6455"), recovery_range(recovery_level + 1) / 0.75)
	_range_marker.show()
