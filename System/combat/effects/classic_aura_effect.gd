class_name ClassicAuraEffect
extends EffectDefinition

const WorldPose = preload("res://System/unit_system/world_pose.gd")

enum AuraKind {
	ENDURANCE,
	UNHOLY,
	DEVOTION,
}

@export var aura_kind: AuraKind = AuraKind.ENDURANCE
@export var duration: float = 15.0
@export var radius: float = 12.0
@export var visual_ring_radius: float = 3.8
@export var heal_per_sec: float = 45.0
@export var ally_buff: BuffDefinition = null


func create_runtime(_ctx: ExecutionContext) -> EffectRuntime:
	return _ClassicAuraRuntime.new(self)


class _ClassicAuraRuntime extends EffectRuntime:
	var _def: ClassicAuraEffect
	var _source: BaseUnit
	var _elapsed: float = 0.0
	var _sync_accum: float = 0.0
	var _caster_vfx: Node3D = null
	var _ally_entries: Dictionary = {} # uid -> {unit: WeakRef, lease: CombatTypes.Lease, vfx: Node3D}

	func _init(p_def: ClassicAuraEffect) -> void:
		_def = p_def

	func is_sustained() -> bool:
		return true

	func _get_autoload(node_name: NodePath) -> Object:
		var loop := Engine.get_main_loop()
		return (loop as SceneTree).root.get_node_or_null(node_name) if loop is SceneTree else null

	func start(ctx: ExecutionContext) -> void:
		_source = ctx.get_source() as BaseUnit
		if not is_instance_valid(_source) or not _source.is_alive():
			return
		_elapsed = 0.0
		_sync_accum = 0.0

		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		if is_instance_valid(vfx_sys):
			_caster_vfx = vfx_sys.call(&"create_vfx", "classic_aura", VFXSystem.VFX_TYPE.RUNNING) as Node3D
			if is_instance_valid(_caster_vfx):
				_source.add_child(_caster_vfx)
				if _caster_vfx.has_method(&"configure"):
					_caster_vfx.call(&"configure", int(_def.aura_kind), _def.visual_ring_radius, false)
		_sync_allies(0.0)

	func advance(delta: float) -> void:
		if disposed or not is_instance_valid(_source) or not _source.is_alive():
			_cleanup_all()
			dispose()
			return
		_elapsed += delta
		_sync_accum += delta
		if _sync_accum >= 0.25:
			var dt := _sync_accum
			_sync_accum = 0.0
			_sync_allies(dt)
		if _elapsed >= _def.duration:
			_cleanup_all()
			dispose()

	func _sync_allies(heal_dt: float) -> void:
		var loop := Engine.get_main_loop()
		if not (loop is SceneTree) or not is_instance_valid(_source):
			return
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null

		var center: Vector3 = _source.global_position
		var r_sq := _def.radius * _def.radius
		var current_ids: Dictionary = {}

		# Collect all friendly units via BattleContext.get_active_allies() (or spatial/group fallback)
		var friendly_nodes: Array[Node] = []
		var seen_nodes: Dictionary = {}
		var add_candidate := func(n: Variant) -> void:
			if is_instance_valid(n) and n is BaseUnit:
				var nid := (n as Node).get_instance_id()
				if not seen_nodes.has(nid):
					seen_nodes[nid] = true
					friendly_nodes.append(n as Node)
		add_candidate.call(_source)
		var sos := _get_autoload(^"SOS")
		var bctx: Object = null
		if is_instance_valid(sos):
			var main_node: Object = sos.get(&"main") as Object
			if is_instance_valid(main_node):
				var lc: Object = main_node.get(&"level_controller") as Object
				var cur_lvl: Object = (lc.get(&"_cur_scene") if lc.get(&"_cur_scene") != null else lc.get(&"cur_level")) as Object if is_instance_valid(lc) else null
				bctx = cur_lvl.get(&"combat_context") as Object if is_instance_valid(cur_lvl) else null
		if is_instance_valid(bctx) and bctx.has_method(&"get_active_allies"):
			for ally in bctx.call(&"get_active_allies"):
				add_candidate.call(ally)
		else:
			var tree := loop as SceneTree
			for n in tree.get_nodes_in_group(&"turret"):
				add_candidate.call(n)

		for node in friendly_nodes:
			if not is_instance_valid(node) or not (node is BaseUnit):
				continue
			var u := node as BaseUnit
			if not u.is_alive() or u.player_group != _source.player_group:
				continue
			var pos: Vector3 = u.get_world_position()
			if Vector2(pos.x - center.x, pos.z - center.z).length_squared() > r_sq:
				continue
			var uid := u.get_instance_id()
			current_ids[uid] = true

			# Unholy Aura periodic HP regeneration
			if _def.aura_kind == AuraKind.UNHOLY and heal_dt > 0.0 and _def.heal_per_sec > 0.0:
				u.health = minf(u.max_health, u.health + _def.heal_per_sec * heal_dt)

			if not _ally_entries.has(uid):
				var lease: CombatTypes.Lease = null
				if _def.ally_buff != null and buff_svc != null:
					lease = buff_svc.acquire(_def.ally_buff, _source, u)
				var ally_vfx: Node3D = null
				var kind_key: int = int(_def.aura_kind)
				var active_kinds: Dictionary = u.get_meta(&"_aura_vfx_kinds") if u.has_meta(&"_aura_vfx_kinds") else {}
				if u != _source and is_instance_valid(vfx_sys) and not active_kinds.has(kind_key):
					ally_vfx = vfx_sys.call(&"create_vfx", "classic_aura", VFXSystem.VFX_TYPE.RUNNING) as Node3D
					if is_instance_valid(ally_vfx):
						WorldPose.attach_visual(u, ally_vfx)
						if ally_vfx.has_method(&"configure"):
							ally_vfx.call(&"configure", kind_key, 1.75, true)
						active_kinds[kind_key] = ally_vfx
						u.set_meta(&"_aura_vfx_kinds", active_kinds)
				_ally_entries[uid] = {"unit": weakref(u), "lease": lease, "vfx": ally_vfx, "kind": kind_key}

		# Release buffs & markers for allies who left range or died
		for uid in _ally_entries.keys():
			if not current_ids.has(uid):
				_release_ally_entry(uid, buff_svc, vfx_sys)

	func _release_ally_entry(uid: int, buff_svc: BuffService, vfx_sys: Object) -> void:
		if not _ally_entries.has(uid):
			return
		var entry: Dictionary = _ally_entries[uid]
		var lease: CombatTypes.Lease = entry.get("lease")
		if lease != null and buff_svc != null:
			buff_svc.release(lease)
		var raw_vfx: Variant = entry.get("vfx")
		if is_instance_valid(raw_vfx):
			var unit_ref: Variant = entry.get("unit")
			var u_obj: Variant = (unit_ref as WeakRef).get_ref() if unit_ref is WeakRef else null
			if is_instance_valid(u_obj) and u_obj is Node and (u_obj as Node).has_meta(&"_aura_vfx_kinds"):
				var kinds: Dictionary = (u_obj as Node).get_meta(&"_aura_vfx_kinds")
				var k: int = int(entry.get("kind", -1))
				if kinds.get(k) == raw_vfx:
					kinds.erase(k)
			var avfx: Node3D = raw_vfx as Node3D
			if avfx.has_method(&"stop_and_fade"):
				avfx.call(&"stop_and_fade")
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"recycle_vfx"):
				vfx_sys.call(&"recycle_vfx", avfx)
			else:
				avfx.queue_free()
		_ally_entries.erase(uid)

	func _cleanup_all() -> void:
		var sys_util := _get_autoload(^"SystemUtil")
		var vfx_sys: Object = sys_util.get(&"vfx_system") if is_instance_valid(sys_util) else null
		var buff_sys: Object = sys_util.get(&"buff_system") if is_instance_valid(sys_util) else null
		var buff_svc: BuffService = buff_sys.get(&"buff_service") as BuffService if is_instance_valid(buff_sys) else null
		for uid in _ally_entries.keys():
			_release_ally_entry(uid, buff_svc, vfx_sys)
		if is_instance_valid(_caster_vfx):
			if _caster_vfx.has_method(&"stop_and_fade"):
				_caster_vfx.call(&"stop_and_fade")
			if is_instance_valid(vfx_sys) and vfx_sys.has_method(&"recycle_vfx"):
				vfx_sys.call(&"recycle_vfx", _caster_vfx)
			else:
				_caster_vfx.queue_free()
			_caster_vfx = null

	func dispose() -> void:
		if disposed:
			return
		super.dispose()
		_cleanup_all()
