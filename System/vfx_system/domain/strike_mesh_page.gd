extends MultiMeshInstance3D

# Only stationary world-space ultimate strikes use these pages. Slots are
# compacted on release, so the GPU never draws cooled or recycled instances.
const CAPACITY := 256

class Slot:
	var page: MultiMeshInstance3D
	var index: int
	var pose: Transform3D
	var data: Color
	var until := INF

	func update(value: Color) -> void:
		data = value
		page.multimesh.set_instance_custom_data(index, value)

	func release() -> void:
		if is_instance_valid(page):
			page.remove_slot(index)
			page = null


var slots: Array[Slot] = []
var timed := false
var _next_release := INF
var _clock := 0.0


func advance(clock: float) -> void:
	_clock = clock
	if not timed or slots.is_empty():
		return
	if clock >= _next_release:
		_next_release = INF
		for i in range(slots.size() - 1, -1, -1):
			var item := slots[i]
			if item.until <= clock:
				item.release()
			else:
				_next_release = minf(_next_release, item.until)
	material_override.set_shader_parameter(&"scorch_clock", clock)


func start_scorch(item: Slot, age: float) -> void:
	item.until = _clock + 1.15 - age
	_next_release = minf(_next_release, item.until)
	item.update(Color(_clock - age, 0.0, 0.0))


func configure(source: MeshInstance3D, channel: bool) -> void:
	top_level = true
	layers = source.layers
	cast_shadow = source.cast_shadow
	multimesh = MultiMesh.new()
	multimesh.transform_format = MultiMesh.TRANSFORM_3D
	multimesh.use_custom_data = true
	multimesh.mesh = source.mesh
	multimesh.instance_count = CAPACITY
	multimesh.visible_instance_count = 0
	material_override = source.get_active_material(0).duplicate()
	material_override.set_shader_parameter(&"strike_instances", true)
	if timed:
		material_override.set_shader_parameter(&"timed_scorch", true)
		material_override.set_shader_parameter(&"scorch_clock", _clock)
	if channel:
		for key in [&"core_color", &"glow_color"]:
			set_instance_shader_parameter(key, source.get_instance_shader_parameter(key))


func allocate(pose: Transform3D, data: Color) -> Slot:
	var slot := Slot.new()
	slot.page = self
	slot.index = slots.size()
	slot.pose = pose
	slots.append(slot)
	multimesh.set_instance_transform(slot.index, pose)
	slot.update(data)
	multimesh.visible_instance_count = slots.size()
	return slot


func remove_slot(index: int) -> void:
	var last: Slot = slots.pop_back()
	if index < slots.size():
		last.index = index
		slots[index] = last
		multimesh.set_instance_transform(index, last.pose)
		last.update(last.data)
	multimesh.visible_instance_count = slots.size()
