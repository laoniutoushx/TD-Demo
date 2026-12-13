extends MeshInstance3D

var material := StandardMaterial3D.new()

func _init() -> void:
	var ring := TorusMesh.new()
	ring.inner_radius = 0.67
	ring.outer_radius = 0.75
	ring.rings = 24
	ring.ring_segments = 8
	mesh = ring
	cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	material_override = material


func style(color: Color, size_factor: float) -> void:
	material.albedo_color = color
	scale = Vector3(size_factor, 1.0, size_factor)


static func announce(level: Node3D, target: Variant, caption: String, color: Color) -> void:
	var position: Vector3 = BaseUnit.world_position_of(target)
	var ring := new()
	level.add_child(ring)
	ring.global_position = position + Vector3.UP * 0.2
	ring.style(color, 0.8)
	var banner := Label3D.new()
	banner.text = caption
	banner.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	banner.font_size = 42
	banner.pixel_size = 0.009
	banner.no_depth_test = true
	banner.modulate = color
	level.add_child(banner)
	banner.global_position = position + Vector3.UP * 2.4
	var beam := MeshInstance3D.new()
	var column := CylinderMesh.new()
	column.top_radius = 0.09
	column.bottom_radius = 0.26
	column.height = 3.0
	beam.mesh = column
	beam.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	beam.material_override = ring.material
	ring.add_child(beam)
	beam.position.y = 1.5
	var tween := ring.create_tween().set_parallel()
	tween.tween_property(ring, "scale", Vector3(2.1, 1.0, 2.1), 0.7)
	tween.tween_property(ring.material, "albedo_color:a", 0.0, 0.7)
	tween.tween_property(banner, "position:y", banner.position.y + 0.55, 1.1)
	tween.tween_property(banner, "modulate:a", 0.0, 0.35).set_delay(0.85)
	tween.chain().tween_callback(banner.queue_free)
	tween.chain().tween_callback(ring.queue_free)
