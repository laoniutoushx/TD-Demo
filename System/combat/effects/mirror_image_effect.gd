class_name MirrorImageEffect
extends EffectDefinition

const PHANTOM_MAT_PATH := "res://Asserts/shared/shader/3d/illusion_phantom_mat.tres"

@export var illusion_count: int = 2
@export var duration: float = 12.0
@export var damage_ratio: float = 0.45
@export var spawn_radius: float = 2.6


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _MirrorImageRuntime.new(self)


class _MirrorImageRuntime extends EffectRuntime:
	var _def: MirrorImageEffect

	func _init(p_def: MirrorImageEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		if not is_instance_valid(source) or not (source is Node3D) or not (source as Node3D).is_inside_tree():
			return
		var zone := _MirrorImageZone.new(_def, source, ctx.session_id)
		var ticker := _resolve_ticker()
		if ticker != null:
			ticker.register_zone(zone, 1)
			zone.spawn_all()
		else:
			zone.spawn_all()

	func _resolve_ticker() -> CombatTicker:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"skill_system") != null:
				return su.get(&"skill_system").get(&"combat_ticker") as CombatTicker
		return null


class _MirrorImageZone extends RefCounted:
	var zone_key: String = ""
	var _def: MirrorImageEffect
	var _owner_ref: WeakRef
	var _session_id: int = 0
	var _remaining: float = 0.0
	var _clones: Array[Node] = []
	var _finished: bool = false
	var _cleaned_up: bool = false

	func _init(p_def: MirrorImageEffect, owner: Object, session_id: int) -> void:
		_def = p_def
		_owner_ref = weakref(owner)
		_session_id = session_id
		_remaining = p_def.duration
		zone_key = "mirror_image:%d" % owner.get_instance_id()

	func spawn_all() -> void:
		var owner := _get_owner()
		if not is_instance_valid(owner) or not (owner is Node3D) or not (owner as Node3D).is_inside_tree():
			_cleanup()
			return
		if owner.has_signal(&"logical_death") and not owner.logical_death.is_connected(_on_owner_gone):
			owner.logical_death.connect(_on_owner_gone, CONNECT_ONE_SHOT)
		if owner.has_signal(&"tree_exiting") and not owner.tree_exiting.is_connected(_on_owner_gone):
			owner.tree_exiting.connect(_on_owner_gone, CONNECT_ONE_SHOT)

		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			_cleanup()
			return
		var root := (loop as SceneTree).root
		var su := root.get_node_or_null(^"SystemUtil")
		var sos := root.get_node_or_null(^"SOS")
		if not is_instance_valid(su) or su.get(&"unit_system") == null:
			_cleanup()
			return
		var unit_sys: Object = su.get(&"unit_system")
		var vfx_sys: Object = su.get(&"vfx_system")
		var lvl: Object = null
		if is_instance_valid(sos) and sos.get(&"main") != null and sos.get(&"main").get(&"level_controller") != null:
			lvl = sos.get(&"main").get(&"level_controller").get(&"_cur_scene")
		var bctx: Object = lvl.get(&"combat_context") if is_instance_valid(lvl) else null
		var parent_node: Node = (owner as Node).get_parent()
		if not is_instance_valid(parent_node):
			_cleanup()
			return

		var owner_clz: Resource = owner.get(&"clazz") as Resource
		if owner_clz == null:
			_cleanup()
			return
		var illu_res: Resource = owner_clz.duplicate()
		illu_res.set(&"title", "%s·幻象" % str(owner.get(&"title")))
		illu_res.set(&"max_mana", 0.0)
		illu_res.set(&"mana_recove_rate_factor", 0.0)
		illu_res.set(&"can_level_up", false)
		if illu_res.get(&"item_metas") is Array:
			illu_res.set(&"item_metas", [])
		var passive_skills: Array[SkillMetaResource] = []
		var raw_skills: Variant = owner.get(&"skill_metas")
		if raw_skills is Array:
			for sk in raw_skills:
				if sk is SkillMetaResource and (int(sk.release_type) & 32) != 0:
					passive_skills.append(sk)
		illu_res.set(&"skill_metas", passive_skills)

		var mat := ResourceLoader.load(PHANTOM_MAT_PATH) as Material
		var owner_pos: Vector3 = (owner as Node3D).global_position
		var count := maxi(1, _def.illusion_count)
		var owner_group: int = int(owner.get(&"player_group")) if owner.get(&"player_group") != null else 0

		# Snapshot owner's final effective stats once so blessings/items are NOT double-counted
		var snap_atk := float(owner.get(&"attack_value")) * _def.damage_ratio
		var owner_bounds: Vector2 = owner.call(&"get_attack_damage_bounds") if owner.has_method(&"get_attack_damage_bounds") else Vector2(float(owner.get(&"attack_value")), float(owner.get(&"attack_value")))
		var snap_rate := float(owner.get(&"attack_rate")) if owner.get(&"attack_rate") != null else 1.0
		var snap_range := float(owner.get(&"attack_range")) if owner.get(&"attack_range") != null else 18.0
		var snap_crit_c := float(owner.get(&"crit_chance")) if owner.get(&"crit_chance") != null else 0.0
		var snap_crit_m := float(owner.get(&"crit_multiplier")) if owner.get(&"crit_multiplier") != null else 1.5
		var snap_sc_c := float(owner.get(&"spell_crit_chance")) if owner.get(&"spell_crit_chance") != null else 0.0
		var snap_sc_m := float(owner.get(&"spell_crit_multiplier")) if owner.get(&"spell_crit_multiplier") != null else 1.5
		var snap_hit := float(owner.get(&"hit_chance")) if owner.get(&"hit_chance") != null else 1.0
		var snap_apen := float(owner.get(&"armor_pen")) if owner.get(&"armor_pen") != null else 0.0
		var snap_mpen := float(owner.get(&"magic_pen")) if owner.get(&"magic_pen") != null else 0.0
		var snap_bounce := int(owner.get(&"bounce_times")) if owner.get(&"bounce_times") != null else 0
		var snap_bdist := float(owner.get(&"bounce_distance")) if owner.get(&"bounce_distance") != null else 20.0
		var snap_splash := float(owner.get(&"splash_radius")) if owner.get(&"splash_radius") != null else 0.0
		var snap_shell := float(owner.get(&"shell_damage_mult")) if owner.get(&"shell_damage_mult") != null else 1.0
		var snap_dealt := float(owner.get(&"damage_dealt_mult")) if owner.get(&"damage_dealt_mult") != null else 1.0
		var snap_elem := int(owner.get(&"attack_element_type")) if owner.get(&"attack_element_type") != null else 0
		var snap_turn := float(owner.get(&"turn_speed")) if owner.get(&"turn_speed") != null else 10.0

		for i in count:
			var clone: BaseUnit = unit_sys.call(&"create_unit", illu_res, owner_group) as BaseUnit
			if not is_instance_valid(clone):
				continue
			clone.is_illusion = true
			clone.can_level_up = false
			clone.illusion_owner_id = owner.get_instance_id()
			clone.illusion_owner_ref = weakref(owner)
			clone.element_power = float(owner.get(&"element_power")) if owner.get(&"element_power") != null else 0.0
			clone.base_element_power = clone.element_power
			clone.exp_gain_mult = 0.0
			clone.base_exp_gain_mult = 0.0
			clone.cast_range_bonus = float(owner.get(&"cast_range_bonus")) if owner.get(&"cast_range_bonus") != null else 0.0
			clone.base_cast_range_bonus = clone.cast_range_bonus
			clone.cast_range_scale = float(owner.get(&"cast_range_scale")) if owner.get(&"cast_range_scale") != null else 1.0
			clone.base_cast_range_scale = clone.cast_range_scale
			if owner.get(&"projectile_arc") != null:
				clone.projectile_arc = float(owner.get(&"projectile_arc"))
			clone.clazz = illu_res
			parent_node.add_child(clone)

			var angle := (TAU / float(count)) * float(i) + 0.65
			var pos := owner_pos + Vector3(cos(angle) * _def.spawn_radius, 0.0, sin(angle) * _def.spawn_radius)
			var clone_obj: Object = clone
			if clone_obj is Node3D:
				(clone_obj as Node3D).global_position = pos
				(clone_obj as Node3D).scale = Vector3.ONE * 0.94

			# Apply final snapshotted combat stats into both live and base fields
			clone.title = "%s·幻象" % str(owner.get(&"title"))
			clone.max_mana = 0.0
			clone.mana = 0.0
			clone.mana_recove_rate_factor = 0.0
			clone.base_attack_value = snap_atk
			clone.attack_value = snap_atk
			clone.base_attack_value_min = owner_bounds.x * _def.damage_ratio
			clone.base_attack_value_max = owner_bounds.y * _def.damage_ratio
			clone.attack_value_min = clone.base_attack_value_min
			clone.attack_value_max = clone.base_attack_value_max
			clone._synced_attack_value = snap_atk
			clone.base_attack_rate = snap_rate
			clone.attack_rate = snap_rate
			clone.base_attack_range = snap_range
			clone.attack_range = snap_range
			clone.base_crit_chance = snap_crit_c
			clone.crit_chance = snap_crit_c
			clone.base_crit_multiplier = snap_crit_m
			clone.crit_multiplier = snap_crit_m
			clone.base_spell_crit_chance = snap_sc_c
			clone.spell_crit_chance = snap_sc_c
			clone.base_spell_crit_multiplier = snap_sc_m
			clone.spell_crit_multiplier = snap_sc_m
			clone.base_hit_chance = snap_hit
			clone.hit_chance = snap_hit
			clone.base_armor_pen = snap_apen
			clone.armor_pen = snap_apen
			clone.base_magic_pen = snap_mpen
			clone.magic_pen = snap_mpen
			clone.base_bounce_times = float(snap_bounce)
			clone.bounce_times = snap_bounce
			clone.base_bounce_distance = snap_bdist
			clone.bounce_distance = snap_bdist
			clone.base_splash_radius = snap_splash
			clone.splash_radius = snap_splash
			clone.base_shell_damage_mult = snap_shell
			clone.shell_damage_mult = snap_shell
			clone.base_damage_dealt_mult = snap_dealt
			clone.damage_dealt_mult = snap_dealt
			clone.attack_element_type = snap_elem
			clone.turn_speed = snap_turn

			# Visual distinction: cyan translucent hologram shader on all solid meshes
			for node in clone.find_children("*", "MeshInstance3D", true, false):
				var mesh := node as MeshInstance3D
				if mesh == null:
					continue
				if mesh.name == "mesh_standing" or mesh.name == "ProjectionVolume" or mesh.is_in_group("range_indicator") or mesh.is_in_group("no_hologram"):
					continue
				mesh.material_override = mat

			if clone.has_method(&"refresh_selection_bounds"):
				clone.call(&"refresh_selection_bounds")
			if clone.has_method(&"change_state"):
				clone.call(&"change_state", clone.get(&"TurretState").IDLE)
			if is_instance_valid(bctx) and bctx.has_method(&"register_unit"):
				bctx.call(&"register_unit", clone)
			_spawn_teleport_vfx(vfx_sys, pos)
			_clones.append(clone)

	func _on_owner_gone(_u: Variant = null) -> void:
		_cleanup()

	func is_finished() -> bool:
		return _finished

	func advance(delta: float) -> void:
		if _finished:
			return
		var owner := _get_owner()
		if not is_instance_valid(owner) or not (owner is Node3D) or not (owner as Node3D).is_inside_tree():
			_cleanup()
			return
		if owner.has_method(&"is_alive") and not owner.call(&"is_alive"):
			_cleanup()
			return
		_remaining -= delta
		if _remaining <= 0.0:
			_cleanup()

	func cancel(_reason: StringName = &"cancelled") -> void:
		_cleanup()

	func _cleanup() -> void:
		if _cleaned_up:
			return
		_cleaned_up = true
		_finished = true
		var owner := _get_owner()
		if is_instance_valid(owner):
			if owner.has_signal(&"logical_death") and owner.logical_death.is_connected(_on_owner_gone):
				owner.logical_death.disconnect(_on_owner_gone)
			if owner.has_signal(&"tree_exiting") and owner.tree_exiting.is_connected(_on_owner_gone):
				owner.tree_exiting.disconnect(_on_owner_gone)
		var vfx_sys := _resolve_vfx_sys()
		for clone in _clones:
			if is_instance_valid(clone):
				var clone_obj: Object = clone
				if clone_obj is Node3D and (clone_obj as Node3D).is_inside_tree():
					_spawn_teleport_vfx(vfx_sys, (clone_obj as Node3D).global_position)
				clone.remove_from_group("turret")
				clone.remove_from_group("selectable_units")
				if clone.has_method(&"do_logical_death"):
					clone.call(&"do_logical_death", "illusion_expired")
				clone.queue_free()
		_clones.clear()

	func _get_owner() -> Object:
		return _owner_ref.get_ref() if _owner_ref != null else null

	func _resolve_vfx_sys() -> Object:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su):
				return su.get(&"vfx_system")
		return null

	func _spawn_teleport_vfx(vfx_sys: Object, pos: Vector3) -> void:
		if not is_instance_valid(vfx_sys):
			return
		var tp: Node3D = vfx_sys.call(&"create_vfx", "teleport", null)
		if is_instance_valid(tp):
			(vfx_sys as Node).add_child(tp)
			tp.global_position = pos + Vector3.UP * 0.4
			if tp.has_method(&"play"):
				tp.call(&"play")
			if vfx_sys.has_method(&"schedule_recycle"):
				vfx_sys.call(&"schedule_recycle", tp, 0.5)
