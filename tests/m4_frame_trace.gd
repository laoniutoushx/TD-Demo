extends RefCounted

## Fixed-size flight recorder. Never write to disk or sort during the run.
## Keep the entire measured window. A wrap is a failed capture, not a pass.
const COLUMNS := ["frame", "tick", "interval_us", "steps", "live", "queue",
	"cpu_ms", "gpu_ms", "draws", "nodes", "objects", "video_bytes",
	"simulation_us", "targeting_us", "cast_us", "expiry_us", "callbacks_us", "damage_us", "periodic_us",
	"skills_us", "buffs_us", "rules_us", "level_us", "turret_us", "projectiles_us",
	"spawn_us", "instantiate_us", "properties_us", "ready_us", "death_us",
	"register_us", "hud_us", "crowd_us", "vfx_us", "vat_us", "hud_draw_us", "area_overlap_us",
	"area_enter_us", "area_leave_us", "area_dispose_us", "attribute_us", "projectile_resolution_us",
	"hits", "area_queries", "area_candidates", "expirations", "reinforcements", "kills",
	"scene_draws", "shadow_draws", "canvas_draws", "scene_primitives", "shadow_primitives"]
const SEGMENTS := ["enemy_simulation", "tower_targeting", "fullscreen_cast",
	"buff_expiry", "physics_callbacks", "damage_resolution", "buff_periodic",
	"skills", "buffs", "rules", "level_physics_total", "turret_physics_total", "projectile_advance",
	"spawn_total", "spawn_instantiate", "spawn_properties", "spawn_ready", "enemy_logical_death",
	"spawn_register", "healthbars", "crowd_director", "vfx", "crowd_vat", "hud_draw", "area_overlap_reconcile",
	"area_enter", "area_leave", "area_dispose", "attribute_total", "projectile_resolution"]
const WORK := ["damaging_hits", "skill_area_queries", "skill_area_candidates", "buff_expirations", "reinforcements", "kills"]
# Separate physics-step records exclude rendering and frame-only callbacks.
# The captured segments overlap. No wall-frame quantiles are derived from them.
var _step_rows := PackedFloat64Array()
var _step_count := 0
var _step_previous := PackedInt64Array()
var _step_columns := ["tick", "live"] + COLUMNS.slice(12, 12 + SEGMENTS.size() + WORK.size())
var _previous := PackedInt64Array()
var _rows := PackedFloat64Array()
var _pending := PackedInt64Array()
var _capacity: int
var _count := 0
var _viewport: RID
var _time: int
var _tick: int


func _init(viewport: RID, capacity := 262144) -> void:
	_viewport = viewport
	_capacity = capacity
	_rows.resize(capacity * COLUMNS.size())
	_pending.resize(SEGMENTS.size())
	_previous.resize(WORK.size())
	if "--m4-tick-trace" in OS.get_cmdline_user_args():
		_step_rows.resize(65536 * _step_columns.size())
		_step_previous.resize(WORK.size())


func begin(now: int, tick: int) -> void:
	_time = now
	_tick = tick
	_count = 0
	_pending.fill(0)
	_previous.fill(0)


func record_step(tick: int, live: int, segments: Dictionary, work: Dictionary, admitted: int, killed: int) -> void:
	var offset := _step_count * _step_columns.size()
	_step_count += 1
	if offset >= _step_rows.size():
		return
	_step_rows[offset] = tick
	_step_rows[offset + 1] = live
	for i in SEGMENTS.size():
		_step_rows[offset + 2 + i] = int(segments.get(SEGMENTS[i], 0))
	for i in WORK.size():
		var total: int = work.get(WORK[i], 0)
		if WORK[i] == "reinforcements":
			total = admitted
		elif WORK[i] == "kills":
			total = killed
		_step_rows[offset + 2 + SEGMENTS.size() + i] = total - _step_previous[i]
		_step_previous[i] = total


func save_steps(path: String) -> Error:
	if _step_count <= 0 or _step_count * _step_columns.size() > _step_rows.size():
		return ERR_OUT_OF_MEMORY
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_line(JSON.stringify({"columns": _step_columns, "ticks": _step_count}))
	_step_rows.resize(_step_count * _step_columns.size())
	file.store_buffer(_step_rows.to_byte_array())
	file.flush()
	return file.get_error()


func physics(segments: Dictionary) -> void:
	for i in SEGMENTS.size():
		_pending[i] += int(segments.get(SEGMENTS[i], 0))


func frame(now: int, tick: int, live: int, queue: int, work: Dictionary = {}) -> void:
	var offset := (_count % _capacity) * COLUMNS.size()
	_rows[offset] = Engine.get_process_frames()
	_rows[offset + 1] = tick
	_rows[offset + 2] = now - _time
	_rows[offset + 3] = tick - _tick
	_rows[offset + 4] = live
	_rows[offset + 5] = queue
	_rows[offset + 6] = RenderingServer.viewport_get_measured_render_time_cpu(_viewport)
	_rows[offset + 7] = RenderingServer.viewport_get_measured_render_time_gpu(_viewport)
	_rows[offset + 8] = Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)
	_rows[offset + 9] = Performance.get_monitor(Performance.OBJECT_NODE_COUNT)
	_rows[offset + 10] = Performance.get_monitor(Performance.OBJECT_COUNT)
	_rows[offset + 11] = Performance.get_monitor(Performance.RENDER_VIDEO_MEM_USED)
	for i in SEGMENTS.size():
		_rows[offset + 12 + i] = _pending[i]
	_pending.fill(0)
	for i in WORK.size():
		var total: int = work.get(WORK[i], 0)
		_rows[offset + 12 + SEGMENTS.size() + i] = total - _previous[i]
		_previous[i] = total
	var passes := offset + 12 + SEGMENTS.size() + WORK.size()
	_rows[passes] = RenderingServer.viewport_get_render_info(_viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
	_rows[passes + 1] = RenderingServer.viewport_get_render_info(_viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
	_rows[passes + 2] = RenderingServer.viewport_get_render_info(_viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_CANVAS, RenderingServer.VIEWPORT_RENDER_INFO_DRAW_CALLS_IN_FRAME)
	_rows[passes + 3] = RenderingServer.viewport_get_render_info(_viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_VISIBLE, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)
	_rows[passes + 4] = RenderingServer.viewport_get_render_info(_viewport, RenderingServer.VIEWPORT_RENDER_INFO_TYPE_SHADOW, RenderingServer.VIEWPORT_RENDER_INFO_PRIMITIVES_IN_FRAME)
	_count += 1
	_time = now
	_tick = tick


func save(path: String) -> Error:
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return FileAccess.get_open_error()
	file.store_line(JSON.stringify({"columns": COLUMNS, "frames": _count, "capacity": _capacity}))
	_rows.resize(mini(_count, _capacity) * COLUMNS.size())
	file.store_buffer(_rows.to_byte_array())
	file.flush()
	return file.get_error()
