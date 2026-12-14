class_name TimeLockEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const DamageCtxScript = preload("res://System/damage_system/damage_ctx.gd")
const DamageResolverScript = preload("res://System/damage_system/damage_resolver.gd")
const VOID_MAT_PATH := "res://Asserts/shared/shader/3d/illusion_void_mat.tres"

@export var proc_chance: float = 0.24
@export var strike_delay: float = 0.16
@export var phantom_lifetime: float = 0.45
@export var bonus_attack_ratio: float = 1.0
@export var flat_bonus: float = 35.0
@export var stun_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _TimeLockRuntime.new(self)


class _TimeLockRuntime extends EffectRuntime:
	var _def: TimeLockEffect

	func _init(p_def: TimeLockEffect) -> void:
		_def = p_def

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		var target := ctx.get_target()
		if not is_instance_valid(source) or not is_instance_valid(target):
			return
		if target.has_method(&"is_alive") and not target.call(&"is_alive"):
			return
		if not _should_proc(source):
			return

		var zone := _TimeLockPhantomZone.new(_def, ctx, source, target)
		var ticker := _resolve_ticker()
		if ticker != null:
			ticker.register_zone(zone, 0)
			zone.spawn_phantom()
		else:
			zone.spawn_phantom()
			zone.advance(_def.strike_delay)
			zone.cancel(&"no_ticker")

	func _should_proc(source: Object) -> bool:
		if source.has_meta(&"_time_lock_force_proc"):
			return bool(source.get_meta(&"_time_lock_force_proc"))
		var ctrl: Variant = source.get_meta(&"_time_lock_prob_ctrl") if source.has_meta(&"_time_lock_prob_ctrl") else null
		if ctrl == null or not (ctrl is ProbabilityController):
			ctrl = ProbabilityController.new(_def.proc_chance)
			source.set_meta(&"_time_lock_prob_ctrl", ctrl)
		return (ctrl as ProbabilityController).next()

	func _resolve_ticker() -> CombatTicker:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"skill_system") != null:
				return su.get(&"skill_system").get(&"combat_ticker") as CombatTicker
		return null


class _TimeLockPhantomZone extends RefCounted:
	var zone_key: String = ""
	var _def: TimeLockEffect
	var _ctx: ExecutionContext
	var _source_ref: WeakRef
	var _target_ref: WeakRef
	var _phantom_node: Node3D = null
	var _elapsed: float = 0.0
	var _struck: bool = false
	var _finished: bool = false
	var _cleaned_up: bool = false

	func _init(p_def: TimeLockEffect, p_ctx: ExecutionContext, source: Object, target: Object) -> void:
		_def = p_def
		_ctx = p_ctx
		_source_ref = weakref(source)
		_target_ref = preload("res://System/combat/unit_reference.gd").retain(target)
		zone_key = "time_lock:%d:%d" % [source.get_instance_id(), target.get_instance_id()]

	func spawn_phantom() -> void:
		var source: Object = _source_ref.get_ref() if _source_ref != null else null
		var target: Object = _target_ref.get_ref() if _target_ref != null else null
		if not is_instance_valid(source) or not is_instance_valid(target) or not (target is Node3D) or not (target as Node3D).is_inside_tree():
			_cleanup()
			return
		var parent := (target as Node).get_parent()
		if not is_instance_valid(parent):
			_cleanup()
			return

		var t3d := target as Node3D
		var offset := Vector3(1.4, 0.0, 0.0)
		if source is Node3D and (source as Node3D).is_inside_tree():
			var dir := ((source as Node3D).global_position - WorldPose.position_of(t3d))
			dir.y = 0.0
			if dir.length_squared() > 0.01:
				offset = dir.normalized() * 1.4
		var p_pos := WorldPose.position_of(t3d) + offset

		var mat := ResourceLoader.load(VOID_MAT_PATH) as Material
		_phantom_node = Node3D.new()
		_phantom_node.name = "TimeLockPhantom"
		parent.add_child(_phantom_node)
		_phantom_node.global_position = p_pos
		var look_tgt := Vector3(WorldPose.position_of(t3d).x, p_pos.y, WorldPose.position_of(t3d).z)
		if look_tgt.distance_squared_to(p_pos) > 0.001:
			_phantom_node.look_at(look_tgt, Vector3.UP)

		var added_mesh := false
		for mesh in source.find_children("*", "MeshInstance3D", true, false):
			var src_mesh := mesh as MeshInstance3D
			if src_mesh == null or src_mesh.mesh == null:
				continue
			if src_mesh.name == "mesh_standing" or src_mesh.name == "ProjectionVolume" or src_mesh.is_in_group("range_indicator") or src_mesh.is_in_group("no_hologram"):
				continue
			var dup := MeshInstance3D.new()
			dup.mesh = src_mesh.mesh
			dup.material_override = mat
			_phantom_node.add_child(dup)
			dup.position = (src_mesh.global_position - (source as Node3D).global_position) if source is Node3D else Vector3.ZERO
			dup.scale = src_mesh.scale * 0.95
			added_mesh = true
		if not added_mesh:
			var fallback := MeshInstance3D.new()
			var cap := CapsuleMesh.new()
			cap.radius = 0.35
			cap.height = 1.4
			fallback.mesh = cap
			fallback.material_override = mat
			_phantom_node.add_child(fallback)

		_spawn_vfx("teleport", p_pos + Vector3.UP * 0.4)

	func is_finished() -> bool:
		return _finished

	func advance(delta: float) -> void:
		if _finished:
			return
		_elapsed += delta
		if not _struck and _elapsed >= _def.strike_delay:
			_struck = true
			_execute_strike()
		if _elapsed >= _def.phantom_lifetime:
			_cleanup()

	func cancel(_reason: StringName = &"cancelled") -> void:
		_cleanup()

	func _execute_strike() -> void:
		var source: Object = _source_ref.get_ref() if _source_ref != null else null
		var target: Object = _target_ref.get_ref() if _target_ref != null else null
		if not is_instance_valid(source) or not is_instance_valid(target):
			return
		if target.has_method(&"is_alive") and not target.call(&"is_alive"):
			return

		var atk: float = float(source.get(&"attack_value")) if source.get(&"attack_value") != null else 20.0
		var dmg_val: float = atk * _def.bonus_attack_ratio + _def.flat_bonus
		var dmg_ctx := DamageCtxScript.new(source, target as BaseUnit, dmg_val, DamageCtxScript.DamageType.NORMAL, DamageCtxScript.DamageSourceType.SKILL)
		dmg_ctx.damage_category = DamageCtxScript.DamageCategory.PHYSICAL
		dmg_ctx.can_crit = true
		dmg_ctx.can_spell_crit = false
		dmg_ctx.is_secondary = true
		dmg_ctx.hit_role = &"time_lock_phantom"
		if source.get(&"attack_element_type") != null:
			dmg_ctx.attack_element_type = int(source.get(&"attack_element_type"))
		if source.get(&"shell_damage_mult") != null:
			dmg_ctx.shell_multiplier = float(source.get(&"shell_damage_mult"))
		_ctx.apply_lineage_to_damage(dmg_ctx)
		DamageResolverScript.apply_combat_context_defaults(dmg_ctx, source)
		if target.has_method(&"take_skill_damage"):
			target.call(&"take_skill_damage", dmg_ctx)

		if _def.stun_buff != null and is_instance_valid(target) and (not target.has_method(&"is_alive") or target.call(&"is_alive")):
			var buff_svc := _resolve_buff_service()
			if buff_svc != null:
				buff_svc.acquire(_def.stun_buff, source, target)

		if target is Node3D and (target as Node3D).is_inside_tree():
			var h: float = float(target.get(&"_height")) if target.get(&"_height") != null else 1.2
			_spawn_vfx("stun", WorldPose.position_of(target) + Vector3.UP * (h * 0.8))
			_spawn_vfx("hit_sparks", WorldPose.position_of(target) + Vector3.UP * (h * 0.5))

	func _cleanup() -> void:
		if _cleaned_up:
			return
		_cleaned_up = true
		_finished = true
		if is_instance_valid(_phantom_node):
			_phantom_node.queue_free()
		_phantom_node = null

	func _resolve_buff_service() -> BuffService:
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
			if is_instance_valid(su) and su.get(&"buff_system") != null:
				return su.get(&"buff_system").get(&"buff_service") as BuffService
		return null

	func _spawn_vfx(vfx_key: String, pos: Vector3) -> void:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree):
			return
		var su := (loop as SceneTree).root.get_node_or_null(^"SystemUtil")
		var vfx_sys: Object = su.get(&"vfx_system") if is_instance_valid(su) else null
		if not is_instance_valid(vfx_sys):
			return
		var vfx: Node3D = vfx_sys.call(&"create_vfx", vfx_key, null)
		if is_instance_valid(vfx):
			(vfx_sys as Node).add_child(vfx)
			vfx.global_position = pos
			if vfx.has_method(&"play"):
				vfx.call(&"play")
			if vfx_sys.has_method(&"schedule_recycle"):
				vfx_sys.call(&"schedule_recycle", vfx, 0.5)
