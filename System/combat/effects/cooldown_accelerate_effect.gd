class_name CooldownAccelerateEffect
extends EffectDefinition

@export var reduce_seconds: float = 0.8
@export var reduce_ratio: float = 0.0
@export var affect_nearby_allies_radius: float = 0.0


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _CooldownAccelerateRuntime.new(self)


class _CooldownAccelerateRuntime extends EffectRuntime:
	var _def: CooldownAccelerateEffect

	func _init(p_def: CooldownAccelerateEffect) -> void:
		_def = p_def

	func _accelerate_unit(u: Object) -> void:
		if not is_instance_valid(u) or not (u.get(&"skill_map") is Dictionary):
			return
		var sm: Dictionary = u.get(&"skill_map")
		for sk in sm.values():
			if not is_instance_valid(sk):
				continue
			var timer: Variant = sk.get(&"cool_down_timer")
			if is_instance_valid(timer) and timer is Timer and not (timer as Timer).is_stopped():
				var t := timer as Timer
				var cut := _def.reduce_seconds + t.time_left * clampf(_def.reduce_ratio, 0.0, 1.0)
				var next_left := maxf(0.01, t.time_left - cut)
				t.start(next_left)

	func start(ctx: ExecutionContext) -> void:
		var source := ctx.get_source()
		if not is_instance_valid(source):
			return
		var seen: Dictionary = {}
		seen[source.get_instance_id()] = true
		_accelerate_unit(source)
		if _def.affect_nearby_allies_radius <= 0.0 or not (source is Node3D):
			return
		var origin := (source as Node3D).global_position
		var r_sq := _def.affect_nearby_allies_radius * _def.affect_nearby_allies_radius
		var src_group: Variant = source.get(&"player_group")
		var candidates: Array = []
		var loop := Engine.get_main_loop()
		if loop is SceneTree:
			var tree := loop as SceneTree
			for grp in ["selectable_units", "turret"]:
				for n in tree.get_nodes_in_group(grp):
					candidates.append(n)
			var sos := tree.root.get_node_or_null(^"SOS")
			if is_instance_valid(sos) and sos.get(&"main") != null:
				var lc: Variant = sos.get(&"main").get(&"level_controller")
				var lvl: Variant = lc.get(&"_cur_scene") if is_instance_valid(lc) else null
				var tm: Variant = lvl.get(&"turret_manager") if is_instance_valid(lvl) else null
				if is_instance_valid(tm) and tm is Node:
					for ch in (tm as Node).get_children():
						candidates.append(ch)
		var p_node := (source as Node).get_parent()
		if is_instance_valid(p_node):
			for ch in p_node.get_children():
				candidates.append(ch)
		for u in candidates:
			if not is_instance_valid(u) or not (u is BaseUnit) or not (u is Node3D):
				continue
			var uid: int = (u as Object).get_instance_id()
			if seen.has(uid):
				continue
			if not (u as BaseUnit).is_alive() or u.get(&"player_group") != src_group:
				continue
			var p := (u as Node3D).global_position
			var dx := p.x - origin.x
			var dz := p.z - origin.z
			if dx * dx + dz * dz <= r_sq:
				seen[uid] = true
				_accelerate_unit(u)
