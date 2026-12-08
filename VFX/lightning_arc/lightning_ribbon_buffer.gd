extends RefCounted

const FORMAT := Mesh.ARRAY_FLAG_USE_DYNAMIC_UPDATE | (Mesh.ARRAY_CUSTOM_RGBA_FLOAT << Mesh.ARRAY_FORMAT_CUSTOM0_SHIFT)

var _vertex_capacity := 0
var _index_capacity := 0
var _last_index_count := 0
var _vertex_data := PackedByteArray()
var _attribute_data := PackedByteArray()
var _index_data := PackedByteArray()
var _stride := 0
var _color_offset := 0
var _uv_offset := 0
var _uv2_offset := 0
var _tangent_offset := 0
var _index_stride := 0


func update(mesh: ArrayMesh, vertices: PackedVector3Array, tangents: PackedVector3Array,
		uvs: PackedVector2Array, widths: PackedVector2Array, colors: PackedColorArray,
		indices: PackedInt32Array) -> void:
	if vertices.size() > _vertex_capacity or indices.size() > _index_capacity:
		_allocate(mesh, vertices.size(), indices.size())
	var vertex_count := vertices.size()
	var index_count := indices.size()
	var bounds := AABB(vertices[0], Vector3.ZERO)
	for index in vertex_count:
		var point := vertices[index]
		var position_at := index * 12
		_vertex_data.encode_float(position_at, point.x)
		_vertex_data.encode_float(position_at + 4, point.y)
		_vertex_data.encode_float(position_at + 8, point.z)
		bounds = bounds.expand(point)
		var at := index * _stride
		var color := colors[index].to_rgba32()
		for channel in 4:
			_attribute_data.encode_u8(at + _color_offset + channel, (color >> (24 - 8 * channel)) & 255)
		_attribute_data.encode_float(at + _uv_offset, uvs[index].x)
		_attribute_data.encode_float(at + _uv_offset + 4, uvs[index].y)
		_attribute_data.encode_float(at + _uv2_offset, widths[index].x)
		_attribute_data.encode_float(at + _uv2_offset + 4, widths[index].y)
		var tangent := tangents[index]
		_attribute_data.encode_float(at + _tangent_offset, tangent.x)
		_attribute_data.encode_float(at + _tangent_offset + 4, tangent.y)
		_attribute_data.encode_float(at + _tangent_offset + 8, tangent.z)
	for index in maxi(index_count, _last_index_count):
		var value := indices[index] if index < index_count else 0
		if _index_stride == 2:
			_index_data.encode_u16(index * 2, value)
		else:
			_index_data.encode_u32(index * 4, value)
	_last_index_count = index_count
	mesh.surface_update_vertex_region(0, 0, _vertex_data)
	mesh.surface_update_attribute_region(0, 0, _attribute_data)
	RenderingServer.mesh_surface_update_index_region(mesh.get_rid(), 0, 0, _index_data)
	mesh.custom_aabb = bounds.grow(1.0)


func _allocate(mesh: ArrayMesh, vertices: int, indices: int) -> void:
	_vertex_capacity = maxi(ceili(vertices / 32.0) * 32, _vertex_capacity)
	_index_capacity = maxi(ceili(indices / 96.0) * 96, _index_capacity)
	var base_arrays: Array = []
	base_arrays.resize(Mesh.ARRAY_MAX)
	var positions := PackedVector3Array()
	var uv := PackedVector2Array()
	var colors := PackedColorArray()
	var tangents := PackedFloat32Array()
	var empty_indices := PackedInt32Array()
	positions.resize(_vertex_capacity)
	uv.resize(_vertex_capacity)
	colors.resize(_vertex_capacity)
	tangents.resize(_vertex_capacity * 4)
	empty_indices.resize(_index_capacity)
	base_arrays[Mesh.ARRAY_VERTEX] = positions
	base_arrays[Mesh.ARRAY_COLOR] = colors
	base_arrays[Mesh.ARRAY_TEX_UV] = uv
	base_arrays[Mesh.ARRAY_TEX_UV2] = uv
	base_arrays[Mesh.ARRAY_CUSTOM0] = tangents
	base_arrays[Mesh.ARRAY_INDEX] = empty_indices
	mesh.clear_surfaces()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, base_arrays, [], {}, FORMAT)
	var format := mesh.surface_get_format(0)
	_stride = RenderingServer.mesh_surface_get_format_attribute_stride(format, _vertex_capacity)
	_color_offset = RenderingServer.mesh_surface_get_format_offset(format, _vertex_capacity, Mesh.ARRAY_COLOR)
	_uv_offset = RenderingServer.mesh_surface_get_format_offset(format, _vertex_capacity, Mesh.ARRAY_TEX_UV)
	_uv2_offset = RenderingServer.mesh_surface_get_format_offset(format, _vertex_capacity, Mesh.ARRAY_TEX_UV2)
	_tangent_offset = RenderingServer.mesh_surface_get_format_offset(format, _vertex_capacity, Mesh.ARRAY_CUSTOM0)
	_index_stride = RenderingServer.mesh_surface_get_format_index_stride(format, _vertex_capacity)
	_vertex_data.resize(_vertex_capacity * 12)
	_attribute_data.resize(_vertex_capacity * _stride)
	_index_data.resize(_index_capacity * _index_stride)
	_index_data.fill(0)
	_last_index_count = 0
