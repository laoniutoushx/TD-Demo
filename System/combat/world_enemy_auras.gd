extends Node3D
## Ordinary passive emitters follow their generational handle. The ticker
## still controls first scan, reverse iteration and synchronous disposal.
const CombatRuntime = preload("res://System/combat/combat_runtime.gd")

class Zone:
	var zone_key := ""
	var owner: int
	var spec: int
	var world: Variant
	var ctx: ExecutionContext
	var runtime: EffectRuntime

	func is_finished() -> bool:
		return runtime == null or runtime.disposed

	func advance(delta: float) -> void:
		if not is_finished() and world.alive(owner):
			if not CombatRuntime.cpu_closure:
				ctx.params[&"position"] = world.position_at(owner)
			runtime.advance(delta)

	func cancel(_reason := &"cancelled") -> void:
		if runtime != null:
			var current := runtime
			runtime = null
			current.dispose()
			world.remove_aura(owner, spec)


class Rings:
	var mesh: MultiMesh
	var offset: Transform3D
	var spin: float
	var pulse: float
	var amplitude: float
	var births: Dictionary[int, float] = {}

	func setup(parent: Node3D, scene: PackedScene) -> void:
		var root: Variant = scene.instantiate()
		var shape: MeshInstance3D = root.get_node("Mesh")
		offset = shape.transform
		spin = root.spin_speed
		pulse = root.pulse_speed
		amplitude = root.pulse_amp
		mesh = MultiMesh.new()
		mesh.transform_format = MultiMesh.TRANSFORM_3D
		mesh.mesh = shape.mesh
		var batch := MultiMeshInstance3D.new()
		batch.multimesh = mesh
		batch.material_override = shape.material_override
		batch.cast_shadow = shape.cast_shadow
		parent.add_child(batch)
		root.free()

	func draw(world: Variant, scales: PackedVector3Array, now: float) -> void:
		if mesh.instance_count < births.size():
			mesh.instance_count = maxi(births.size(), maxi(32, mesh.instance_count * 2))
		var i := 0
		for h in births:
			if not world.alive(h):
				continue
			var age := now - births[h]
			var size := 1.0 + sin(age * pulse) * amplitude
			var basis := Basis(Vector3.UP, world.route_yaw(h)).scaled(scales[world.spec_id(h) - 1])
			basis *= Basis(Vector3.UP, spin * age).scaled(Vector3.ONE * size)
			mesh.set_instance_transform(i, Transform3D(basis, world.position_at(h)) * offset)
			i += 1
		mesh.visible_instance_count = i


var _battle: Variant
var _pool: Variant
var _legacy: Variant
var _zones: Dictionary[int, Zone] = {}
var _banks: Dictionary[int, Rings] = {}
var _time := 0.0
var _render := false


func configure(battle: Variant, pool: Node) -> void:
	_battle = battle
	_pool = pool
	_legacy = load("res://System/combat/native_aura_bridge.gd").new(battle, pool)
	top_level = true
	global_transform = Transform3D.IDENTITY
	_render = DisplayServer.get_name() != "headless"
	set_process(_render)


static func supports_ring(bundle: ModifierBundle) -> bool:
	var key := String(bundle.bundle_id)
	if (key not in ["enemy_aura_health", "enemy_aura_speed", "enemy_aura_regen",
				"enemy_aura_armor", "enemy_aura_resist"]
			or bundle.resource_path != "res://Content/buffs/enemy_auras/" + key + "_bundle.tres"
			or bundle.cues.size() != 1 or not bundle.cues[0] is PresentationDefinition
			or bundle.cues[0].audio != null or bundle.cues[0].anim_semantic != &""
			or bundle.cues[0].attach_point != &"origin" or not bundle.cues[0].bindings.is_empty()
			or bundle.cues[0].end_mode != CombatTypes.CueEndMode.ON_STOP
			or bundle.cues[0].vfx == null
			or bundle.cues[0].vfx.resource_path != "res://Content/vfx/" + key + ".tscn"):
		return false
	var scene: PackedScene = bundle.cues[0].vfx
	var state := scene.get_state()
	return state.get_node_count() == 2 and state.get_node_type(0) == &"Node3D" and (
		state.get_node_name(1) == &"Mesh" and state.get_node_type(1) == &"MeshInstance3D")


func attach(h: int, bundle: ModifierBundle) -> bool:
	var spec: int = _battle.combat_specs.buff_id(bundle.aura_buff)
	if spec == 0 or not _battle.world.supports_buff(spec) or not supports_ring(bundle):
		return _legacy.attach(h, bundle)
	_battle._get_presentation_port().allocate_cue_id()
	var zone := Zone.new()
	zone.owner = h
	zone.spec = spec
	zone.world = _battle.world
	var origin: Vector3 = zone.world.position_at(h)
	zone.ctx = ExecutionContext.create_for_cast(_battle.session_id, 0, null, null, origin)
	zone.ctx.origin_pos = origin
	if CombatRuntime.cpu_closure:
		zone.ctx.params[&"aura_world"] = zone.world
	zone.ctx.params[&"aura_owner"] = h
	zone.ctx.params[&"aura_spec"] = spec
	zone.ctx.source_snapshot = {"team": 1, "source_id": -h}
	var emitter := AreaEffectEmitter.new()
	emitter.radius = bundle.aura_radius if bundle.aura_radius > 0.0 else 4.0
	emitter.reconcile_interval = 0.25
	emitter.unordered_overlap_query = true
	emitter.on_enter_damage_once = false
	emitter.on_enter_buff = bundle.aura_buff
	emitter.targets = bundle.aura_selector
	zone.runtime = emitter.create_runtime(zone.ctx)
	_zones[h] = zone
	if _render:
		if not _banks.has(spec):
			_banks[spec] = Rings.new()
			_banks[spec].setup(self, bundle.cues[0].vfx)
		_banks[spec].births[h] = _time
	zone.runtime.start(zone.ctx)
	if not _zones.has(h):
		return false
	_battle._get_ticker().register_zone(zone, 0)
	return true


func detach(h: int) -> bool:
	var zone: Zone = _zones.get(h)
	if zone == null:
		return _legacy.detach(h)
	_zones.erase(h)
	if _render:
		_banks[zone.spec].births.erase(h)
	zone.cancel()
	return true


func _process(delta: float) -> void:
	_time += delta
	for bank in _banks.values():
		bank.draw(_battle.world, _pool._scales, _time)


func clear() -> void:
	set_process(false)
	for h in _zones.keys():
		detach(h)
	_legacy.clear()
	_banks.clear()
	_pool = null
	_battle = null
	queue_free()
