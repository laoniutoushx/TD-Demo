class_name PlasmaFieldEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

@export var max_radius: float = 13.0
@export var min_radius: float = 0.6
@export var charge_duration: float = 0.35
@export var expand_duration: float = 0.45
@export var apex_hold_duration: float = 0.20
@export var contract_duration: float = 0.55
@export var ring_thickness: float = 1.6
@export var min_damage: float = 80.0
@export var max_damage: float = 240.0
@export var vfx_name: String = "plasma_field"
@export var audio_cast: String = "闪电链_爱给网_aigei_com"
@export var audio_vol: float = -3.0
@export var impact_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _PlasmaFieldRuntime.new(self)


class _PlasmaFieldRuntime extends EffectRuntime:
	var _def: PlasmaFieldEffect
	var _ctx: ExecutionContext
	var _source: BaseUnit
	var _elapsed: float = 0.0
	var _prev_radius: float = 0.6
	var _expanding_hits: Dictionary = {}
	var _contracting_hits: Dictionary = {}
	var _ring_vfx: Node3D = null

	func _init(p_def: PlasmaFieldEffect) -> void:
		_def = p_def

	func is_sustained() -> bool:
		return true

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_ctx = ctx
		_source = ctx.get_source() as BaseUnit
		if not is_instance_valid(_source) or not _source.is_alive():
			return
		_elapsed = 0.0
		_prev_radius = _def.min_radius
		_expanding_hits.clear()
		_contracting_hits.clear()

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys) and is_instance_valid(_source.get_parent()):
			_ring_vfx = vfx_sys.call(&"create_vfx", _def.vfx_name, VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(_ring_vfx):
				_source.get_parent().add_child(_ring_vfx)
				_ring_vfx.global_position = _source.global_position
				if _ring_vfx.has_method(&"reset_effect"):
					_ring_vfx.call(&"reset_effect")
				if _ring_vfx.has_method(&"set_ring_radius"):
					_ring_vfx.call(&"set_ring_radius", _prev_radius)

		if not _def.audio_cast.is_empty():
			CommonUtil.play_audio(_source, _def.audio_cast, _def.audio_vol)
		RTS_CTRL.add_trauma(0.14, _source.global_position)

	func advance(delta: float) -> void:
		if disposed or not is_instance_valid(_source) or not _source.is_alive():
			_cleanup_vfx()
			return
		var chg_dur := maxf(0.01, _def.charge_duration)
		var exp_dur := maxf(0.05, _def.expand_duration)
		var apex_dur := maxf(0.01, _def.apex_hold_duration)
		var con_dur := maxf(0.05, _def.contract_duration)
		var total_dur := chg_dur + exp_dur + apex_dur + con_dur
		_elapsed += delta

		var center: Vector3 = _source.global_position
		if is_instance_valid(_ring_vfx):
			_ring_vfx.global_position = center

		# Phase 1: Charge (蓄能 - ground rune circle + core gather)
		if _elapsed < chg_dur:
			var ct := clampf(_elapsed / chg_dur, 0.0, 1.0)
			if is_instance_valid(_ring_vfx) and _ring_vfx.has_method(&"set_phase_state"):
				_ring_vfx.call(&"set_phase_state", 0, _def.min_radius, _def.max_radius, ct)
			return

		var t_after_chg := _elapsed - chg_dur
		var phase_mode := 1
		var phase_t := 0.0
		var is_expanding := true
		var cur_radius := _def.min_radius

		if t_after_chg <= exp_dur:
			# Phase 2: Expand (扩散 - thin -> thick ring sweeping outward)
			phase_mode = 1
			phase_t = clampf(t_after_chg / exp_dur, 0.0, 1.0)
			is_expanding = true
			cur_radius = lerpf(_def.min_radius, _def.max_radius, phase_t)
		elif t_after_chg <= exp_dur + apex_dur:
			# Phase 3: Apex Peak (最远边缘峰值)
			phase_mode = 2
			phase_t = clampf((t_after_chg - exp_dur) / apex_dur, 0.0, 1.0)
			is_expanding = true
			cur_radius = _def.max_radius
		else:
			# Phase 4: Contract & Dissolve (回缩与消散)
			phase_mode = 3
			phase_t = clampf((t_after_chg - exp_dur - apex_dur) / con_dur, 0.0, 1.0)
			is_expanding = false
			cur_radius = lerpf(_def.max_radius, _def.min_radius, phase_t)

		if is_instance_valid(_ring_vfx):
			if _ring_vfx.has_method(&"set_phase_state"):
				_ring_vfx.call(&"set_phase_state", phase_mode, cur_radius, _def.max_radius, phase_t)
			elif _ring_vfx.has_method(&"set_ring_radius"):
				_ring_vfx.call(&"set_ring_radius", cur_radius)

		_check_ring_hits(center, _prev_radius, cur_radius, is_expanding)
		_prev_radius = cur_radius

		if _elapsed >= total_dur:
			_cleanup_vfx()
			dispose()

	func _check_ring_hits(center: Vector3, r_prev: float, r_cur: float, is_expanding: bool) -> void:
		var hit_map: Dictionary = _expanding_hits if is_expanding else _contracting_hits
		var lo := minf(r_prev, r_cur) - _def.ring_thickness * 0.5
		var hi := maxf(r_prev, r_cur) + _def.ring_thickness * 0.5

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
		var dmg_ctx_cls := preload("res://System/damage_system/damage_ctx.gd")

		var index := SkillSystem.mixed_enemy_index(hi)
		var batch: Variant
		for member in SkillSystem.sweep_members(index, center, hi):
			if not member is int and (not is_instance_valid(member) or not member is BaseUnit or not member.is_alive()):
				continue
			var uid: int = -member if member is int else preload("res://System/combat/unit_reference.gd").hit_key(member)
			if hit_map.has(uid):
				continue
			var pos: Vector3 = index.handle_position(member) if member is int else WorldPose.position_of(member)
			var dist := Vector2(pos.x - center.x, pos.z - center.z).length()
			if dist >= lo and dist <= hi:
				var dist_ratio := clampf(dist / maxf(1.0, _def.max_radius), 0.0, 1.0)
				var dmg := lerpf(_def.min_damage, _def.max_damage, dist_ratio)
				var dctx: Variant = dmg_ctx_cls.new(_source, null, dmg, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				if _ctx != null:
					_ctx.apply_lineage_to_damage(dctx)
				if member is int and _source.player_group == 0 and not is_instance_valid(vfx_sys):
					if batch == null:
						batch = load("res://System/combat/observed_skill_batch.gd").new()
					hit_map[uid] = true
					if batch.wave_hit(index, member, dctx, buff_svc, _def.impact_buff):
						continue
					hit_map.erase(uid)
				var enemy: BaseUnit = index.resolve_member(member, &"plasma_field") if member is int else member
				if enemy == null or (member is int and not enemy.is_alive()) or enemy.player_group == _source.player_group:
					continue
				hit_map[uid] = true
				dctx.target = enemy
				var hit_ok: bool = enemy.take_skill_damage(dctx)
				if hit_ok and _def.impact_buff != null and buff_svc != null and enemy.is_alive():
					buff_svc.acquire(_def.impact_buff, _source, enemy)
				if is_instance_valid(vfx_sys):
					if vfx_sys.has_method(&"play_electro_shock"):
						vfx_sys.call(&"play_electro_shock", enemy, 0.4)
					var sparks: Node3D = vfx_sys.call(&"create_vfx", "hit_sparks", null) as Node3D
					if is_instance_valid(sparks):
						WorldPose.attach_visual(enemy, sparks)
						sparks.position.y = enemy._height * 0.5
						if sparks.has_method(&"play"):
							sparks.call(&"play")

	func _cleanup_vfx() -> void:
		if is_instance_valid(_ring_vfx):
			var sys_util := _get_autoload(^"SystemUtil")
			var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
			if _ring_vfx.has_method(&"stop_and_fade"):
				_ring_vfx.call(&"stop_and_fade")
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"schedule_recycle"):
				vfx_sys.call(&"schedule_recycle", _ring_vfx, 0.4)
			else:
				_ring_vfx.queue_free()
			_ring_vfx = null

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup_vfx()
