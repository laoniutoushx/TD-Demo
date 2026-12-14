class_name SkyLightningStrikeEffect
extends EffectDefinition

const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

const WorldPose = preload("res://System/unit_system/world_pose.gd")

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
const BatchHits = preload("res://System/combat/combat_batch_kernel.gd")
const PreparedHits = preload("res://System/combat/prepared_skill_hits.gd")

enum StrikeMode {
	SINGLE_TARGET,
	ALL_ENEMIES,
}

@export var strike_mode: StrikeMode = StrikeMode.SINGLE_TARGET
@export var damage_amount: float = 280.0
@export var sky_height: float = 30.0
@export var bolt_width: float = 0.52
@export var bolt_jitter: float = 0.42
@export var bolt_vfx_name: String = "sky_lightning"
@export var ground_vfx_name: String = "thunderclap"
@export var impact_buff: BuffDefinition = null
@export var trauma: float = 0.28
@export var audio_impact: String = "鐖嗙偢鐢电被鍑讳腑锛峬cx20070509_鐖辩粰缃慱aigei_com"
@export var audio_vol: float = 0.8
var batch_override: Variant = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _SkyLightningStrikeRuntime.new(self)


class _SkyLightningStrikeRuntime extends EffectRuntime:
	var _def: SkyLightningStrikeEffect

	func _init(p_def: SkyLightningStrikeEffect) -> void:
		_def = p_def

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source() as BaseUnit
		if not is_instance_valid(source):
			return
		var targets: Array[BaseUnit] = []
		if _def.strike_mode == StrikeMode.SINGLE_TARGET:
			var t := ctx.get_target() as BaseUnit
			if is_instance_valid(t) and t.is_alive():
				targets.append(t)
		else:
			for node in SkillSystem.query_enemies_or_all(source.global_position, INF, true):
				if is_instance_valid(node) and node is BaseUnit:
					var enemy := node as BaseUnit
					if enemy.is_alive() and enemy.player_group != source.player_group:
						targets.append(enemy)

		if targets.is_empty():
			return

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: VFXSystem = sys_util.get(&"vfx_system") as VFXSystem if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
		var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
		var dmg_val: float = float(ctx.source_snapshot.get("skill_value", _def.damage_amount))
		if dmg_val <= 0.0:
			dmg_val = _def.damage_amount

		var played_audio := false
		var runtime := self
		var args := OS.get_cmdline_user_args()
		var use_batch := bool(_def.batch_override) if _def.batch_override != null else (
			CombatRuntime.has(&"batch-sky-lightning") and "--legacy-sky-lightning" not in args)
		var play_queued_strike: Callable
		if use_batch and _def.strike_mode == StrikeMode.ALL_ENEMIES:
			play_queued_strike = func(target_id: int, ground: Vector3, sky: Vector3, impact: Vector3) -> void:
				runtime._play_strike_cue(vfx_sys, instance_from_id(target_id) as Node3D, ground, sky, true, impact)
		var hits: PreparedHits
		var prepared_source: BuffService.PreparedSource
		if _def.strike_mode == StrikeMode.ALL_ENEMIES and (_def.batch_override == true or CombatRuntime.has(&"prepare-strike-hits") and _def.batch_override == null):
			if use_batch and CombatRuntime.has(&"combat-batch"):
				hits = BatchHits.new(ctx, source, dmg_val, buff_svc)
			else:
				hits = PreparedHits.new(ctx, source, dmg_val, buff_svc)
		elif buff_svc != null and _def.impact_buff != null and _def.strike_mode == StrikeMode.ALL_ENEMIES and "--prepare-aoe-buff-source" in args:
			prepared_source = buff_svc.prepare_source(source)
		var enqueue := func(target: BaseUnit) -> void:
			var ground_pos: Vector3 = target.get_world_position()
			var sky_pos: Vector3 = ground_pos + Vector3(randf_range(-0.4, 0.4), _def.sky_height, randf_range(-0.4, 0.4))

			if is_instance_valid(vfx_sys):
				if _def.strike_mode == StrikeMode.ALL_ENEMIES:
					var cue_started := Pressure.begin() if Pressure.profile_scale_work else -1
					var impact_pos := ground_pos + Vector3.UP * target._height * 0.5
					if use_batch:
						vfx_sys.enqueue_staggered_strike(play_queued_strike, target.get_instance_id(), ground_pos, sky_pos, impact_pos)
					else:
						var target_ref: WeakRef = weakref(target)
						vfx_sys.enqueue_staggered_cue(func() -> void:
							runtime._play_strike_cue(vfx_sys, target_ref.get_ref() as Node3D, ground_pos, sky_pos, true, impact_pos)
						)
					Pressure.end("fullscreen_cue_enqueue", cue_started)
				elif vfx_sys.admit_repeated_cue(&"sky_lightning", 12):
					_play_strike_cue(vfx_sys, (target as Variant) as Node3D, ground_pos, sky_pos, false)

		if hits is BatchHits:
			var kernel := hits as BatchHits
			if CombatRuntime.has(&"packed-strike-cues") and play_queued_strike.is_valid():
				kernel.strike_system = vfx_sys
				kernel.strike_play = play_queued_strike
				kernel.strike_definition = _def
			kernel.submit(targets, _def.impact_buff, enqueue, func(target: BaseUnit) -> void:
				if not _def.audio_impact.is_empty():
					CommonUtil.play_audio(target, _def.audio_impact, _def.audio_vol)
			, use_batch and _def.strike_mode == StrikeMode.ALL_ENEMIES)
			RTS_CTRL.add_trauma(_def.trauma, targets[0].get_world_position())
			return
		for target in targets:
			if not is_instance_valid(target) or not target.is_alive():
				continue
			enqueue.call(target)
			var hit_ok: bool
			if hits != null:
				hit_ok = hits.hit(target)
			else:
				var dctx: Variant = dmg_ctx_cls.new(source, target, dmg_val, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
				ctx.apply_lineage_to_damage(dctx)
				hit_ok = target.take_skill_damage(dctx)
			if hit_ok and _def.impact_buff != null and buff_svc != null and is_instance_valid(target) and target.is_alive():
				var buff_started := Pressure.begin() if Pressure.profile_scale_work else -1
				if hits != null:
					hits.apply_impact(target, _def.impact_buff)
				else:
					buff_svc.acquire(_def.impact_buff, source, target, {}, prepared_source)
				Pressure.end("fullscreen_buff_acquire", buff_started)

			if not played_audio and not _def.audio_impact.is_empty():
				CommonUtil.play_audio(target, _def.audio_impact, _def.audio_vol)
				played_audio = true

		RTS_CTRL.add_trauma(_def.trauma, targets[0].get_world_position())


	func _play_strike_cue(vfx_sys: VFXSystem, target: Node3D, ground_pos: Vector3, sky_pos: Vector3, full_screen: bool, impact_pos := Vector3.ZERO) -> void:
		var bolt := vfx_sys.create_vfx(_def.bolt_vfx_name, VFXSystem.VFX_TYPE.RUNNING, true, not full_screen)
		if is_instance_valid(bolt):
			bolt.global_position = ground_pos
			if bolt.has_method(&"configure"):
				bolt.call(&"configure", _def.sky_height, _def.bolt_width, _def.bolt_jitter, full_screen)
			else:
				if "arc_lift" in bolt:
					bolt.set(&"arc_lift", 0.0)
				if "bolt_width" in bolt:
					bolt.set(&"bolt_width", _def.bolt_width)
				if "jitter_amplitude" in bolt:
					bolt.set(&"jitter_amplitude", _def.bolt_jitter)
				if bolt.has_method(&"set_line"):
					bolt.call(&"set_line", sky_pos, ground_pos)
			if bolt.has_method(&"play"):
				bolt.call(&"play")
			var duration := float(bolt.call(&"get_total_duration")) if bolt.has_method(&"get_total_duration") else 1.25
			vfx_sys.schedule_recycle(bolt, duration)

		if full_screen:
			var impact := vfx_sys.create_vfx("hit_sparks", null, true, false)
			if is_instance_valid(impact):
				impact.global_position = impact_pos
				if vfx_sys.stream_contacts and impact is VFXInstance:
					impact.play_strike(vfx_sys)
				elif impact.has_method(&"play"):
					impact.call(&"play")
		if not is_instance_valid(target) or target.is_queued_for_deletion() or not target.is_inside_tree():
			return
		vfx_sys.play_electro_shock(target, 0.4, not full_screen)
		if full_screen:
			return
		var sparks := vfx_sys.create_vfx("hit_sparks", null)
		if is_instance_valid(sparks):
			WorldPose.attach_visual(target, sparks)
			sparks.position.y = float(target.get(&"_height")) * 0.5
			if sparks.has_method(&"play"):
				sparks.call(&"play")
