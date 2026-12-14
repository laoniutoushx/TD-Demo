extends RefCounted

## Rasterize the selected display font only at warmup, on font changes and
## when the viewport's oversampling level changes. Use the real TextServer
## draw path so non-integral viewport scales get their own hinted glyphs.
const SYMBOLS := "0123456789/ -"
const PHASES := 4
const COLS := 32
const ROWS := 16


static func sample_factor(viewport: Viewport, font: Font) -> float:
	var rids := font.get_rids()
	var scale := TextServerManager.get_primary_interface().font_get_oversampling(rids[0]) if not rids.is_empty() else 0.0
	if scale <= 0.0:
		scale = viewport.get_oversampling()
	# Match TextServer's 1/64 increments before deciding whether to rebuild.
	return floorf(scale * 64.0) / 64.0 if scale > 0.0 else 1.0


static func _phases(ts: TextServer, rid: RID, size: float) -> int:
	match ts.font_get_subpixel_positioning(rid):
		TextServer.SUBPIXEL_POSITIONING_ONE_QUARTER:
			return 4
		TextServer.SUBPIXEL_POSITIONING_ONE_HALF:
			return 2
		TextServer.SUBPIXEL_POSITIONING_AUTO:
			if size <= TextServer.SUBPIXEL_POSITIONING_ONE_QUARTER_MAX_SIZE:
				return 4
			if size <= TextServer.SUBPIXEL_POSITIONING_ONE_HALF_MAX_SIZE:
				return 2
	return 1


static func _paint(item: RID, font: Font, sample: float, cell: int) -> PackedFloat32Array:
	var ts := TextServerManager.get_primary_interface()
	var rids := font.get_rids()
	var metrics := PackedFloat32Array()
	for fs in range(7, 12):
		var line := ts.create_shaped_text()
		ts.shaped_text_add_string(line, SYMBOLS, rids, fs)
		var glyphs := ts.shaped_text_get_glyphs(line)
		ts.free_rid(line)
		if glyphs.size() != SYMBOLS.length():
			return PackedFloat32Array()
		var face: RID = glyphs[0].font_rid
		if not face.is_valid() or ts.font_is_multichannel_signed_distance_field(face) or ts.font_get_fixed_size(face) != 0:
			return PackedFloat32Array()
		var phases := _phases(ts, face, fs * sample)
		# FreeType rounds the oversampled font to whole pixels per em.
		# Undo TextServer's correction so a baked texel is a glyph texel.
		var raster_scale := roundf(fs * sample) / fs
		metrics.append(font.get_ascent(fs))
		metrics.append(float(phases))
		for i in glyphs.size():
			var g: Dictionary = glyphs[i]
			if g.start != i or g.font_rid != face or g.offset != Vector2.ZERO or g.repeat != 1 or g.index == 0:
				return PackedFloat32Array()
			metrics.append(g.advance)
			if SYMBOLS[i] == " ":
				continue
			for phase in phases:
				var slot := ((fs - 7) * SYMBOLS.length() + i) * PHASES + phase
				var position := Vector2(float(phase) / phases, 0.0)
				var origin := Vector2((slot % COLS) * cell + (cell >> 2), (slot / COLS) * cell + 3 * (cell >> 2))
				# Each phase is rasterized on whole atlas texels. The fractional
				# position selects a hinted variant. Undo its displacement here.
				if sample != 1.0 and phases > 1:
					origin.x -= (position.x + 0.5 / phases) * raster_scale
				var transform := Transform2D(Vector2(raster_scale, 0.0), Vector2(0.0, raster_scale), origin)
				RenderingServer.canvas_item_add_set_transform(item, transform)
				ts.font_draw_glyph(face, item, fs, position, g.index, Color.WHITE, sample)
	return metrics


static func bake(host: Control, font: Font, sample: float) -> Array:
	if sample < 1.0 or sample > 4.0 or DisplayServer.get_name() == "headless":
		return []
	var cell := nearest_po2(ceili(16.0 * sample) + 4)
	var viewport := SubViewport.new()
	viewport.size = Vector2i(COLS * cell, ROWS * cell)
	viewport.world_2d = World2D.new()
	viewport.disable_3d = true
	viewport.msaa_2d = Viewport.MSAA_DISABLED
	viewport.canvas_item_default_texture_filter = Viewport.DEFAULT_CANVAS_ITEM_TEXTURE_FILTER_NEAREST
	viewport.transparent_bg = true
	viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	host.add_child(viewport)
	var item := RenderingServer.canvas_item_create()
	RenderingServer.canvas_item_set_parent(item, viewport.world_2d.canvas)
	# Copy the raster texels once, without a second filtering pass.
	RenderingServer.canvas_item_set_default_texture_filter(item, RenderingServer.CANVAS_ITEM_TEXTURE_FILTER_NEAREST)
	var metrics := _paint(item, font, sample, cell)
	await RenderingServer.frame_post_draw
	RenderingServer.free_rid(item)
	if not is_instance_valid(viewport):
		return []
	viewport.queue_free()
	if metrics.is_empty():
		return []
	var image := viewport.get_texture().get_image()
	if image == null or image.is_empty():
		return []
	if image.get_format() != Image.FORMAT_RGBA8:
		image.convert(Image.FORMAT_RGBA8)
	return [metrics, cell, sample, image]


static func install(geometry: RefCounted, metrics: PackedFloat32Array, cell: int, sample: float, image: Image) -> ImageTexture:
	var packed: Array = geometry.install_atlas(metrics, cell, sample, image.get_data())
	if packed.is_empty():
		return null
	return ImageTexture.create_from_image(Image.create_from_data(packed[0], packed[1], false, Image.FORMAT_LA8, packed[2]))
