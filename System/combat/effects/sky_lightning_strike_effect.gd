class_name SkyLightningStrikeEffect
extends EffectDefinition

const RTS_CTRL = preload("res://Scripts/controller/RTSController.gd")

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
@export var audio_impact: String = "爆炸电类击中－mcx20070509_爱给网_aigei_com"
@export var audio_vol: float = 0.8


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
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
		var dmg_ctx_cls := load("res://System/damage_system/damage_ctx.gd")
		var dmg_val: float = float(ctx.source_snapshot.get("skill_value", _def.damage_amount))
		if dmg_val <= 0.0:
			dmg_val = _def.damage_amount

		var played_audio := false
		for target in targets:
			if not is_instance_valid(target) or not target.is_alive():
				continue
			var ground_pos: Vector3 = target.global_position
			var sky_pos: Vector3 = ground_pos + Vector3(randf_range(-0.4, 0.4), _def.sky_height, randf_range(-0.4, 0.4))

			if is_instance_valid(vfx_sys) and (not vfx_sys.has_method(&"admit_repeated_cue") or bool(vfx_sys.call(&"admit_repeated_cue", &"sky_lightning", 12))):
				var bolt: Node3D = vfx_sys.call(&"create_vfx", _def.bolt_vfx_name, VFXSystem.VFX_TYPE.RUNNING, true) as Node3D
				if is_instance_valid(bolt):
					bolt.global_position = ground_pos
					if bolt.has_method(&"configure"):
						bolt.call(&"configure", _def.sky_height, _def.bolt_width, _def.bolt_jitter, _def.strike_mode == StrikeMode.ALL_ENEMIES)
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
					var dur := float(bolt.call(&"get_total_duration")) if bolt.has_method(&"get_total_duration") else 1.25
					if vfx_sys.has_method(&"schedule_recycle"):
						vfx_sys.call(&"schedule_recycle", bolt, dur)

				if vfx_sys.has_method(&"play_electro_shock"):
					vfx_sys.call(&"play_electro_shock", target, 0.4)
				var sparks: Node3D = vfx_sys.call(&"create_vfx", "hit_sparks", null) as Node3D
				if is_instance_valid(sparks):
					target.add_child(sparks)
					sparks.position.y = target._height * 0.5
					if sparks.has_method(&"play"):
						sparks.call(&"play")

			var dctx: Variant = dmg_ctx_cls.new(source, target, dmg_val, dmg_ctx_cls.DamageType.NORMAL, dmg_ctx_cls.DamageSourceType.SKILL)
			ctx.apply_lineage_to_damage(dctx)
			var hit_ok: bool = target.take_skill_damage(dctx)
			if hit_ok and _def.impact_buff != null and buff_svc != null and target.is_alive():
				buff_svc.acquire(_def.impact_buff, source, target)

			if not played_audio and not _def.audio_impact.is_empty():
				CommonUtil.play_audio(target, _def.audio_impact, _def.audio_vol)
				played_audio = true

		RTS_CTRL.add_trauma(_def.trauma, targets[0].global_position)
