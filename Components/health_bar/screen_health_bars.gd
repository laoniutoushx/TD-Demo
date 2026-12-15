extends Control

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")
## Screen-space batched Version A Unit Overhead HUD.
## Declarative & event-driven: unit vitals, level, selection, and hover flow through
## reactive signals into per-unit UnitHudState models rather than per-frame polling.

# 友方双槽布局（100x24 逻辑像素，4x 源图 = 400x96；HP=7.0 / MP=3.5 严格 2:1）
const TEX_FRIENDLY_BASE: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_base.png")
const TEX_FRIENDLY_OVERLAY: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_overlay.png")
const TEX_FRIENDLY_HP: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_hp_fill.png")
const TEX_FRIENDLY_TRAIL: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_trail_fill.png")
const TEX_FRIENDLY_MP: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_mp_fill.png")

# 敌方单血条布局（96x20 逻辑像素，4x 源图 = 384x80；仅保留 HP，内部常显数值）
const TEX_ENEMY_BASE: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_enemy_base.png")
const TEX_ENEMY_OVERLAY: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_enemy_overlay.png")
const TEX_ENEMY_HP: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_enemy_hp_fill.png")
const TEX_ENEMY_TRAIL: Texture2D = preload("res://UI/theme/textures/unit_hud/unit_hud_enemy_trail_fill.png")

const TEX_SCALE := 4.0

const F_LOGICAL_SIZE := Vector2(100.0, 24.0)
const F_BAR_X0 := 96.0 / TEX_SCALE
const F_BAR_W := 286.0 / TEX_SCALE
const F_BAR_TEX_W := 286.0
const F_HP_Y0 := 24.0 / TEX_SCALE
const F_HP_H := 28.0 / TEX_SCALE
const F_HP_TEX_H := 28.0
const F_MP_Y0 := 58.0 / TEX_SCALE
const F_MP_H := 14.0 / TEX_SCALE
const F_MP_TEX_H := 14.0
const F_TILE_CENTER := Vector2(55.0 / TEX_SCALE, 49.0 / TEX_SCALE)

const E_LOGICAL_SIZE := Vector2(96.0, 20.0)
const E_BAR_X0 := 82.0 / TEX_SCALE
const E_BAR_W := 284.0 / TEX_SCALE
const E_BAR_TEX_W := 284.0
const E_HP_Y0 := 25.0 / TEX_SCALE
const E_HP_H := 32.0 / TEX_SCALE
const E_HP_TEX_H := 32.0
const E_TILE_CENTER := Vector2(47.0 / TEX_SCALE, 40.0 / TEX_SCALE)

const HudDigitAtlas = preload("res://Components/health_bar/hud_digit_atlas.gd")
var _font: Font = preload("res://UI/theme/fonts/display.tres")
var _atlas: ImageTexture
var _atlas_scale := -1.0
var _atlas_generation := 0
var states: Dictionary = {}
var _active_ids: Dictionary = {}
var _visible_ids: Dictionary = {}
var _sparse_updates := CombatRuntime.has(&"sparse-hud")
var _dirty_ids: Dictionary = {}
var _coalesce_hud := "--legacy-unit-hud" not in OS.get_cmdline_user_args()
## Backward-compatible alias for tests inspecting registered unit IDs.
var units: Dictionary:
	get:
		return states
var selected_ids: Dictionary = {}
var _hovered_id: int = -1
var _ally_group: int = 0
var _bound_pc: PlayerController = null
var _compact_enemy_numbers: bool = false
var _native_hud := CombatRuntime.has(&"native-hud")
var _hud_geometry: RefCounted
var _world: RefCounted
var _world_hovered := 0
var _world_selected := PackedInt64Array()
var _world_anchors := PackedFloat32Array()
var _world_delta := 0.0
var _world_visible := 0
var _digit_offsets: Dictionary = {}
var _friendly_ids: Array = []
var _enemy_draws: Array[UnitHudState] = []
var _friendly_draws: Array[Dictionary] = []
var _cap_lines: Array[Dictionary] = []


class UnitHudState:
	# Scratch geometry belongs to this HUD state and is refreshed on draw.
	var origin: Vector2
	var hud_size: Vector2
	var hud_scale: float
	var tint: Color
	var bar_x: float
	var hp_y: float
	var bar_w: float
	var hp_h: float
	# Low four bits are visible, friendly, focused and priority. The
	# remaining bits store the numeric badge for native projection.
	var draw_flags := 0
	var id: int = 0
	var unit_ref: WeakRef = null
	var legacy_nodes: Array = []

	# Event-driven source state
	var level: int = 1
	var health: float = 0.0
	var max_health: float = 1.0
	var mana: float = 0.0
	var max_mana: float = 0.0
	var player_group: int = 0
	var alive: bool = true
	var in_tree: bool = true
	var is_selected: bool = false
	var is_hovered: bool = false
	var has_taken_damage: bool = false
	var is_priority_enemy: bool = false

	# Declaratively derived presentation state
	var is_friendly: bool = true
	var has_mp_bar: bool = true
	var hp_ratio: float = 1.0
	var mp_ratio: float = 0.0
	var trail_ratio: float = 1.0
	var mp_smooth: float = 0.0
	var visible_in_hud: bool = true
	var show_numbers: bool = false
	var level_text: String = "1"
	var hp_text: String = "0 / 0":
		get:
			var hp_int := roundi(health)
			var max_hp_int := roundi(max_health)
			if hp_int != _last_hp_int or max_hp_int != _last_max_hp_int:
				_last_hp_int = hp_int
				_last_max_hp_int = max_hp_int
				hp_text = "%d / %d" % [hp_int, max_hp_int]
			return hp_text
	var mp_text: String = "0 / 0":
		get:
			var mp_int := roundi(mana)
			var max_mp_int := roundi(max_mana)
			if mp_int != _last_mp_int or max_mp_int != _last_max_mp_int:
				_last_mp_int = mp_int
				_last_max_mp_int = max_mp_int
				mp_text = "%d / %d" % [mp_int, max_mp_int]
			return mp_text
	var _last_level: int = -999999
	var _last_hp_int: int = -999999
	var _last_max_hp_int: int = -999999
	var _last_mp_int: int = -999999
	var _last_max_mp_int: int = -999999

	func sync_snapshot(unit: BaseUnit) -> void:
		level = unit.get_unit_level()
		health = unit.health
		max_health = unit.max_health
		mana = unit.mana
		max_mana = unit.max_mana
		player_group = unit.player_group
		alive = unit.is_alive()
		in_tree = unit.is_inside_tree()
		var er := unit.clazz as EnemyResource
		is_priority_enemy = er != null and (er.is_boss or er.population_weight >= 2)

	func reconcile(ally_group: int, selected_count: int) -> void:
		is_friendly = (player_group == ally_group)
		has_mp_bar = is_friendly or max_mana > 0.0
		hp_ratio = clampf(health / maxf(max_health, 0.001), 0.0, 1.0)
		mp_ratio = clampf(mana / maxf(max_mana, 0.001), 0.0, 1.0) if (has_mp_bar and max_mana > 0.0) else 0.0
		var is_damaged := has_taken_damage or health < (max_health - 0.05) or (max_mana > 0.0 and mana < (max_mana - 0.05))
		visible_in_hud = alive and in_tree and (is_friendly or is_damaged or is_selected or is_hovered)
		# 友方悬停或单选时显数；敌方显示 HUD 时即同时显示内部数值
		show_numbers = (not is_friendly) or is_hovered or (is_selected and selected_count <= 1)
		draw_flags = int(visible_in_hud) | (int(is_friendly) << 1) | (int(is_selected or is_hovered) << 2) | (int(is_priority_enemy) << 3)
		draw_flags |= level << 4
		if level != _last_level:
			_last_level = level
			level_text = str(level)



func _prepare_geometry() -> void:
	if (_native_hud or _world != null) and _hud_geometry == null and ClassDB.class_exists(&"TDHudGeometry"):
		_hud_geometry = ClassDB.instantiate(&"TDHudGeometry")
		_font_changed()


func _font_changed() -> void:
	_digit_offsets.clear()
	_atlas_scale = -1.0
	if _hud_geometry != null:
		_hud_geometry.reset_font()
		_prepare_digits()


func _prepare_digits() -> void:
	if _hud_geometry == null or not is_inside_tree():
		return
	var sample := HudDigitAtlas.sample_factor(get_viewport(), _font)
	if sample == _atlas_scale:
		return
	_atlas_scale = sample
	_atlas_generation += 1
	_atlas = null
	if _hud_geometry.has_method(&"install_atlas") and DisplayServer.get_name() != "headless":
		_bake_digits.call_deferred(_atlas_generation)


func _bake_digits(generation: int) -> void:
	if generation != _atlas_generation or not is_inside_tree() or _hud_geometry == null:
		return
	# A font/scale change while baking must not overwrite the current
	# geometry or pair new glyph coordinates with an old texture.
	var baked := await HudDigitAtlas.bake(self, _font, _atlas_scale)
	if generation == _atlas_generation and is_inside_tree() and _hud_geometry != null and not baked.is_empty():
		_atlas = HudDigitAtlas.install(_hud_geometry, baked[0], baked[1], baked[2], baked[3])
		queue_redraw()


func set_world_focus(hovered_handle: int, selected_handles: PackedInt64Array) -> void:
	_world_hovered = hovered_handle
	_world_selected = selected_handles
	queue_redraw()


func set_world_anchors(spec_heights: PackedFloat32Array) -> void:
	# Indexed by the compiled enemy spec ID minus one.
	_world_anchors = spec_heights
	queue_redraw()


func set_world_level(handle: int, value: int) -> bool:
	if _hud_geometry == null or not _hud_geometry.set_world_level(_world, handle, value):
		return false
	queue_redraw()
	return true


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	var scene := get_parent().get_parent()
	if scene is Level and scene.combat_context != null:
		_world = scene.combat_context.world
	_font.changed.connect(_font_changed)
	get_viewport().size_changed.connect(_prepare_digits)
	_prepare_geometry()
	set_anchors_preset(Control.PRESET_FULL_RECT)
	add_to_group("screen_health_bars")

	SignalBus.player_selected_units.connect(_on_selection)
	SignalBus.player_selection_invalidated.connect(_on_selection.bind(Vector3.ZERO, PlayerController.PLAYER_STATUS.DEFAULT))
	SignalBus.unit_level_up.connect(_on_signalbus_unit_level_up)
	SignalBus.unit_take_damage.connect(_on_unit_take_damage)
	SignalBus.damage_batch.connect(_on_damage_batch)
	get_tree().node_added.connect(_on_tree_node_added)
	call_deferred("_initialize_bindings")


func _initialize_bindings() -> void:
	if not is_inside_tree():
		return
	_bind_player_controller()
	for node in get_tree().get_nodes_in_group("selectable_units"):
		if node is BaseUnit:
			register_unit(node)


func _bind_player_controller() -> void:
	if not is_instance_valid(SOS.main) or not is_instance_valid(SOS.main.player_controller):
		return
	var pc := SOS.main.player_controller
	_ally_group = pc.player_group_idx
	if _bound_pc == pc:
		return
	_bound_pc = pc
	if not pc.hovered_target_changed.is_connected(_on_hovered_target_changed):
		pc.hovered_target_changed.connect(_on_hovered_target_changed)
	_on_hovered_target_changed(pc._current_hovered_target)


func _on_tree_node_added(node: Node) -> void:
	if node is BaseUnit:
		register_unit(node)


func register_unit(unit: BaseUnit) -> void:
	if not is_instance_valid(unit) or unit.has_meta(&"_world_proxy") or (_coalesce_hud and not unit.is_alive()):
		return
	_bind_player_controller()
	var id := unit.get_instance_id()
	if states.has(id):
		var existing: UnitHudState = states[id]
		existing.sync_snapshot(unit)
		_reconcile_state(existing, selected_ids.size())
		queue_redraw()
		return

	var state := UnitHudState.new()
	state.id = id
	state.unit_ref = weakref(unit)
	state.legacy_nodes = _collect_and_hide_legacy_bars(unit)
	state.is_selected = selected_ids.has(id) or (PlayerController.PlayerSelect != null and PlayerController.PlayerSelect.contains_unit(unit))
	state.is_hovered = (id == _hovered_id)
	state.sync_snapshot(unit)
	_reconcile_state(state, selected_ids.size())
	state.trail_ratio = state.hp_ratio
	state.mp_smooth = state.mp_ratio
	states[id] = state

	_connect_unit_events(unit, id)
	queue_redraw()


func _connect_unit_events(unit: BaseUnit, id: int) -> void:
	var on_hud_changed := _on_unit_hud_state_changed.bind(id)
	if not unit.hud_state_changed.is_connected(on_hud_changed) and not unit._system_vitals_changed.is_connected(on_hud_changed):
		unit.watch_vitals(unit.system_vitals_signal(), on_hud_changed)

	var on_lvl_changed := _on_unit_level_changed.bind(id)
	if not unit.level_changed.is_connected(on_lvl_changed):
		unit.level_changed.connect(on_lvl_changed)

	var on_removed := _on_unit_removed.bind(id)
	if not unit.logical_death.is_connected(on_removed):
		unit.logical_death.connect(on_removed)
	var on_exiting := _on_unit_tree_exiting.bind(id)
	if not unit.tree_exiting.is_connected(on_exiting):
		unit.tree_exiting.connect(on_exiting)


func _collect_and_hide_legacy_bars(unit: BaseUnit) -> Array:
	var refs: Array = []
	for legacy_name in ["Hud", "HealthBar3D", "HealthManaBar3D", "LevelBar3D"]:
		var legacy := unit.find_child(legacy_name, true, false)
		if legacy is CanvasItem or legacy is Node3D:
			legacy.hide()
			refs.append(weakref(legacy))
			if legacy_name == "Hud" or legacy is Sprite3D:
				for vp in legacy.find_children("*", "SubViewport", true, false):
					if vp is SubViewport:
						vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	return refs


func _reconcile_state(state: UnitHudState, selection_count: int) -> void:
	state.reconcile(_ally_group, selection_count)
	if not _coalesce_hud:
		return
	if _sparse_updates:
		if state.visible_in_hud:
			_visible_ids[state.id] = true
		else:
			_visible_ids.erase(state.id)
	if (not _sparse_updates and state.visible_in_hud) or state.trail_ratio != state.hp_ratio or state.mp_smooth != state.mp_ratio:
		_active_ids[state.id] = true
	else:
		_active_ids.erase(state.id)


func _on_unit_hud_state_changed(unit: BaseUnit, id: int) -> void:
	if not states.has(id) or not is_instance_valid(unit):
		return
	if _coalesce_hud:
		_dirty_ids[id] = true
		return
	var state: UnitHudState = states[id]
	state.sync_snapshot(unit)
	_reconcile_state(state, selected_ids.size())
	if state.visible_in_hud:
		queue_redraw()


func _on_unit_level_changed(_unit: BaseUnit, new_level: int, id: int) -> void:
	if not states.has(id):
		return
	var state: UnitHudState = states[id]
	state.level = new_level
	_reconcile_state(state, selected_ids.size())
	queue_redraw()


func _on_signalbus_unit_level_up(id: int, _unit: BaseUnit, new_level: int) -> void:
	if not states.has(id):
		return
	var state: UnitHudState = states[id]
	state.level = new_level
	_reconcile_state(state, selected_ids.size())
	queue_redraw()


func _on_unit_tree_exiting(id: int) -> void:
	_on_unit_removed(null, id)


func _on_unit_removed(_arg = null, _arg2 = null, id: int = -1) -> void:
	var resolved_id: int = id if id >= 0 else (_arg2 if _arg2 is int else -1)
	if resolved_id >= 0 and states.has(resolved_id):
		states.erase(resolved_id)
		_active_ids.erase(resolved_id)
		_visible_ids.erase(resolved_id)
		_dirty_ids.erase(resolved_id)
		queue_redraw()


func _on_damage_batch(targets: Array[BaseUnit], amounts: PackedFloat64Array) -> void:
	for i in targets.size():
		var unit := targets[i]
		if is_instance_valid(unit):
			_on_unit_take_damage(unit.get_instance_id(), unit, amounts[i])


func _on_unit_take_damage(target_id: int, target: BaseUnit, damage: float) -> void:
	if damage <= 0.0 or not is_instance_valid(target):
		return
	if not states.has(target_id):
		register_unit(target)
	if not states.has(target_id):
		return
	var state: UnitHudState = states[target_id]
	state.has_taken_damage = true
	if _coalesce_hud:
		_dirty_ids[target_id] = true
		return
	state.sync_snapshot(target)
	_reconcile_state(state, selected_ids.size())
	queue_redraw()


func _on_selection(selected: Dictionary, _point: Vector3, _player: int) -> void:
	selected_ids.clear()
	for id in selected:
		selected_ids[id] = true
	for unit in selected.values():
		if unit is BaseUnit and not states.has(unit.get_instance_id()):
			register_unit(unit)
	var sel_count := selected_ids.size()
	for id in states:
		var state: UnitHudState = states[id]
		state.is_selected = selected_ids.has(id)
		_reconcile_state(state, sel_count)
	queue_redraw()


func _on_hovered_target_changed(target: Node) -> void:
	var next_hovered_id := target.get_instance_id() if (is_instance_valid(target) and target is BaseUnit) else -1
	if _hovered_id == next_hovered_id:
		return
	var prev_id := _hovered_id
	_hovered_id = next_hovered_id
	var sel_count := selected_ids.size()
	if prev_id >= 0 and states.has(prev_id):
		var prev_state: UnitHudState = states[prev_id]
		prev_state.is_hovered = false
		_reconcile_state(prev_state, sel_count)
	if _hovered_id >= 0 and states.has(_hovered_id):
		var next_state: UnitHudState = states[_hovered_id]
		next_state.is_hovered = true
		_reconcile_state(next_state, sel_count)
	queue_redraw()


func _process(delta: float) -> void:
	var metrics := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := metrics.process_begin()
	_process_profiled(delta)
	metrics.process_end("healthbars", started)


func _process_profiled(delta: float) -> void:
	if not is_instance_valid(_bound_pc):
		_bind_player_controller()
	if _coalesce_hud:
		_flush_dirty_hud()
	var has_visible := not _visible_ids.is_empty()
	var ids := _active_ids.keys() if _coalesce_hud else states.keys()
	for id in ids:
		var state: UnitHudState = states[id]
		var unit: BaseUnit = state.unit_ref.get_ref()
		if not is_instance_valid(unit) or not unit.is_alive() or not unit.is_inside_tree():
			_on_unit_removed(null, id)
			continue
		if state.visible_in_hud:
			has_visible = true
		state.trail_ratio = move_toward(state.trail_ratio, state.hp_ratio, delta * 0.7)
		state.mp_smooth = move_toward(state.mp_smooth, state.mp_ratio, delta * 1.4)
		if _coalesce_hud and (_sparse_updates or not state.visible_in_hud) and state.trail_ratio == state.hp_ratio and state.mp_smooth == state.mp_ratio:
			_active_ids.erase(id)
	if _world != null:
		_world_delta += delta
	if has_visible or _world != null:
		queue_redraw()


func _flush_dirty_hud() -> void:
	for id in _dirty_ids:
		var state: UnitHudState = states.get(id)
		if state == null:
			continue
		var unit: BaseUnit = state.unit_ref.get_ref()
		if is_instance_valid(unit):
			state.sync_snapshot(unit)
			_reconcile_state(state, selected_ids.size())
	if not _dirty_ids.is_empty():
		queue_redraw()
	_dirty_ids.clear()


func _draw() -> void:
	const Metrics = preload("res://System/combat/combat_pressure_metrics.gd")
	var started := Metrics.process_begin()
	_draw_bars()
	Metrics.process_end(&"hud_draw", started)


func _submit_geometry(data: Array, texture: RID) -> void:
	if not data.is_empty():
		RenderingServer.canvas_item_add_triangle_array(get_canvas_item(), data[0], data[1],
			data[2], data[3], PackedInt32Array(), PackedFloat32Array(), texture)


func _draw_bars() -> void:
	_prepare_geometry()
	if _hud_geometry != null:
		_hud_geometry.reset()
	var viewport := get_viewport()
	if viewport == null:
		return
	var camera := viewport.get_camera_3d()
	if camera == null:
		return

	_enemy_draws.clear()
	_world_visible = 0
	_friendly_draws.clear()
	_cap_lines.clear()

	var view_rect := get_viewport_rect().grow(60.0)
	var cam_pos := camera.global_position
	var to_draw: Variant = states
	var snapshot := {}
	if _hud_geometry != null:
		_friendly_ids.clear()
		for id in states:
			var st: UnitHudState = states[id]
			if not (st.draw_flags & 1):
				continue
			if st.draw_flags & 2:
				_friendly_ids.append(id)
				continue
			var actor: BaseUnit = st.unit_ref.get_ref()
			if not is_instance_valid(actor) or not actor.visible or not actor.is_inside_tree():
				continue
			snapshot[id] = {"point": _resolve_anchor_point(actor), "flags": st.draw_flags,
				"hp_ratio": st.hp_ratio, "trail_ratio": st.trail_ratio, "health": st.health,
				"max_health": st.max_health, "level_text": st.level_text, "hp_text": st.hp_text}
		var projected := []
		_hud_geometry.project(camera, view_rect, snapshot, projected)
		for id in projected:
			_enemy_draws.append(states[id])
		if _world != null:
			_world_visible = _hud_geometry.project_world(_world, camera, view_rect, _world_delta,
				_world_hovered, _world_selected, _world_anchors)
			_world_delta = 0.0
		to_draw = _friendly_ids
	for id in to_draw:
		var state: UnitHudState = states[id]
		if not state.visible_in_hud:
			continue
		var unit: BaseUnit = state.unit_ref.get_ref()
		if not is_instance_valid(unit) or not unit.visible:
			continue

		var anchor_point := _resolve_anchor_point(unit)
		if camera.is_position_behind(anchor_point):
			continue
		var screen := camera.unproject_position(anchor_point)
		if not view_rect.has_point(screen):
			continue

		var dist := cam_pos.distance_to(anchor_point)
		var hud_scale := clampf(21.0 / maxf(dist, 1.0), 0.78, 1.02)
		var tint := Color(1.06, 1.04, 0.98, 1.0) if (state.is_selected or state.is_hovered) else Color.WHITE
		if state.is_friendly:
			var hud_size := F_LOGICAL_SIZE * hud_scale
			var origin := (screen - Vector2(hud_size.x * 0.5, hud_size.y)).round()
			_friendly_draws.append({
				"state": state,
				"origin": origin,
				"hud_size": hud_size,
				"hud_scale": hud_scale,
				"tint": tint,
				"bar_x": origin.x + F_BAR_X0 * hud_scale,
				"hp_y": origin.y + F_HP_Y0 * hud_scale,
				"bar_w": F_BAR_W * hud_scale,
				"hp_h": F_HP_H * hud_scale,
				"mp_y": origin.y + F_MP_Y0 * hud_scale,
				"mp_h": F_MP_H * hud_scale,
			})
		else:
			var hud_size := E_LOGICAL_SIZE * hud_scale
			var origin := (screen - Vector2(hud_size.x * 0.5, hud_size.y)).round()
			state.origin = origin
			state.hud_size = hud_size
			state.hud_scale = hud_scale
			state.tint = tint
			state.bar_x = origin.x + E_BAR_X0 * hud_scale
			state.hp_y = origin.y + E_HP_Y0 * hud_scale
			state.bar_w = E_BAR_W * hud_scale
			state.hp_h = E_HP_H * hud_scale
			_enemy_draws.append(state)

	var visible_enemy_count := _enemy_draws.size() + _world_visible
	if not _compact_enemy_numbers and visible_enemy_count > 36:
		_compact_enemy_numbers = true
	elif _compact_enemy_numbers and visible_enemy_count < 30:
		_compact_enemy_numbers = false

	if _hud_geometry != null:
		var base: Array = _hud_geometry.geometry(0)
		_submit_geometry(base, TEX_ENEMY_BASE.get_rid())
		_submit_geometry(_hud_geometry.geometry(1), TEX_ENEMY_TRAIL.get_rid())
		_submit_geometry(_hud_geometry.geometry(2), TEX_ENEMY_HP.get_rid())
		_submit_geometry(base, TEX_ENEMY_OVERLAY.get_rid())
	else:
		# Pass 1: Enemy Base
		for item in _enemy_draws:
			draw_texture_rect(TEX_ENEMY_BASE, Rect2(item.origin, item.hud_size), false, item.tint)

		# Pass 2: Enemy Trail
		for item in _enemy_draws:
			var st := item
			if st.trail_ratio > st.hp_ratio + 0.005:
				_draw_bar_fill_tex_only(TEX_ENEMY_TRAIL, Vector2(item.bar_x, item.hp_y), item.bar_w, item.hp_h, st.trail_ratio, E_BAR_TEX_W, E_HP_TEX_H, false, item.hud_scale)

		# Pass 3: Enemy HP
		for item in _enemy_draws:
			var st := item
			if st.hp_ratio > 0.001:
				_draw_bar_fill_tex_only(TEX_ENEMY_HP, Vector2(item.bar_x, item.hp_y), item.bar_w, item.hp_h, st.hp_ratio, E_BAR_TEX_W, E_HP_TEX_H, true, item.hud_scale)

		# Pass 4: Enemy Overlay
		for item in _enemy_draws:
			draw_texture_rect(TEX_ENEMY_OVERLAY, Rect2(item.origin, item.hud_size), false, item.tint)

	# Pass 5: Friendly Base
	for item in _friendly_draws:
		draw_texture_rect(TEX_FRIENDLY_BASE, Rect2(item["origin"], item["hud_size"]), false, item["tint"])

	# Pass 6: Friendly Trail
	for item in _friendly_draws:
		var st: UnitHudState = item["state"]
		if st.trail_ratio > st.hp_ratio + 0.005:
			_draw_bar_fill_tex_only(TEX_FRIENDLY_TRAIL, Vector2(item["bar_x"], item["hp_y"]), item["bar_w"], item["hp_h"], st.trail_ratio, F_BAR_TEX_W, F_HP_TEX_H, false, item["hud_scale"])

	# Pass 7: Friendly HP
	for item in _friendly_draws:
		var st: UnitHudState = item["state"]
		if st.hp_ratio > 0.001:
			_draw_bar_fill_tex_only(TEX_FRIENDLY_HP, Vector2(item["bar_x"], item["hp_y"]), item["bar_w"], item["hp_h"], st.hp_ratio, F_BAR_TEX_W, F_HP_TEX_H, true, item["hud_scale"])

	# Pass 8: Friendly MP
	for item in _friendly_draws:
		var st: UnitHudState = item["state"]
		if st.max_mana > 0.0 and st.mp_smooth > 0.001:
			_draw_bar_fill_tex_only(TEX_FRIENDLY_MP, Vector2(item["bar_x"], item["mp_y"]), item["bar_w"], item["mp_h"], st.mp_smooth, F_BAR_TEX_W, F_MP_TEX_H, true, item["hud_scale"])

	# Pass 9: Friendly Overlay
	for item in _friendly_draws:
		draw_texture_rect(TEX_FRIENDLY_OVERLAY, Rect2(item["origin"], item["hud_size"]), false, item["tint"])

	# Pass 10: Bevel cap lines (grouped together)
	if _hud_geometry != null:
		_submit_geometry(_hud_geometry.geometry(3), RID())
	for cap in _cap_lines:
		var x: float = cap["x"]
		var y: float = cap["y"]
		var h: float = cap["h"]
		var bw: float = cap["w"]
		draw_line(Vector2(x - bw, y + 0.5), Vector2(x - bw, y + h - 0.5), Color(1.0, 1.0, 1.0, 0.28), bw)
		draw_line(Vector2(x, y + 0.5), Vector2(x, y + h - 0.5), Color(0.02, 0.04, 0.03, 0.72), bw)

	# Pass 11: Text (Level badges & HP/MP numbers)
	if _hud_geometry != null and _atlas != null:
		_submit_geometry(_hud_geometry.label_geometry(snapshot, _compact_enemy_numbers), _atlas.get_rid())
	elif _hud_geometry != null:
		_hud_geometry.draw_labels(get_canvas_item(), _font, snapshot, _compact_enemy_numbers)
	else:
		for item in _enemy_draws:
			var st := item
			var hs: float = item.hud_scale
			_draw_level_badge(item.origin, E_TILE_CENTER * hs, st.level_text, maxi(8, roundi(10.8 * hs)))
			if st.show_numbers and (not _compact_enemy_numbers or st.is_priority_enemy or st.is_hovered or st.is_selected):
				var hp_font := maxi(7, roundi(7.2 * hs))
				_draw_bar_text(st.hp_text, item.bar_x, item.hp_y, item.bar_w, item.hp_h, hp_font)

	for item in _friendly_draws:
		var st: UnitHudState = item["state"]
		var hs: float = item["hud_scale"]
		_draw_level_badge(item["origin"], F_TILE_CENTER * hs, st.level_text, maxi(9, roundi(12.5 * hs)))
		if st.show_numbers:
			var hp_font := maxi(7, roundi(7.0 * hs))
			_draw_bar_text(st.hp_text, item["bar_x"], item["hp_y"], item["bar_w"], item["hp_h"], hp_font)
			if st.max_mana > 0.0:
				var mp_font := maxi(6, roundi(5.8 * hs))
				_draw_bar_text(st.mp_text, item["bar_x"], item["mp_y"], item["bar_w"], item["mp_h"], mp_font)


func _resolve_anchor_point(unit: BaseUnit) -> Vector3:
	if is_instance_valid(unit._cached_health_anchor) and unit._cached_health_anchor.is_inside_tree():
		if unit is Enemy and unit._mover.pose_authority:
			var actor := (unit as Variant) as Node3D
			return unit.get_world_transform() * actor.to_local(unit._cached_health_anchor.global_position)
		return unit._cached_health_anchor.global_position
	return unit.get_world_position() + Vector3.UP * unit._head_anchor_offset_y


func _draw_bar_fill_tex_only(
	tex: Texture2D,
	pos: Vector2,
	full_w: float,
	h: float,
	ratio: float,
	tex_w: float,
	tex_h: float,
	draw_bevel_cap: bool,
	hud_scale: float
) -> void:
	var r := clampf(ratio, 0.0, 1.0)
	var dst_w := maxf(full_w * r, 1.0)
	var src_w := maxf(tex_w * r, 1.0)
	draw_texture_rect_region(tex, Rect2(pos, Vector2(dst_w, h)), Rect2(0.0, 0.0, src_w, tex_h))
	if draw_bevel_cap and r > 0.02 and r < 0.96:
		_cap_lines.append({
			"x": pos.x + dst_w,
			"y": pos.y,
			"h": h,
			"w": maxf(1.0 * hud_scale, 1.0),
		})


func _draw_level_badge(origin: Vector2, center_offset: Vector2, lvl_text: String, font_size: int) -> void:
	if _hud_geometry != null and lvl_text.length() == 1:
		# No shaping or kerning between characters for a one-digit badge.
		var key := font_size * 128 + lvl_text.unicode_at(0)
		if not _digit_offsets.has(key):
			var width := _font.get_string_size(lvl_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
			_digit_offsets[key] = Vector2(width * -0.5, _font.get_ascent(font_size) * 0.36)
		var baseline: Vector2 = origin + center_offset + _digit_offsets[key]
		draw_char(_font, baseline + Vector2(0.8, 1.0), lvl_text, font_size, Color(0.02, 0.02, 0.01, 0.94))
		draw_char(_font, baseline, lvl_text, font_size, Color("f0e5c9"))
		return
	var lvl_size := _font.get_string_size(lvl_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
	var center := origin + center_offset
	var pos := Vector2(center.x - lvl_size.x * 0.5, center.y + _font.get_ascent(font_size) * 0.36)
	draw_string(_font, pos + Vector2(0.8, 1.0), lvl_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(0.02, 0.02, 0.01, 0.94))
	draw_string(_font, pos, lvl_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color("f0e5c9"))


func _draw_bar_text(text: String, bar_x: float, bar_y: float, bar_w: float, bar_h: float, font_size: int) -> void:
	var ascent := _font.get_ascent(font_size)
	var text_w := _font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	var text_x := bar_x + (bar_w - text_w) * 0.5
	var text_y := bar_y + bar_h * 0.5 + ascent * 0.36
	var pos := Vector2(text_x, text_y)
	draw_string(_font, pos + Vector2(-0.6, 0.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(0.0, 0.0, 0.0, 0.85))
	draw_string(_font, pos + Vector2(0.8, 0.8), text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color(0.0, 0.0, 0.0, 0.95))
	draw_string(_font, pos, text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color("f6eed8"))
