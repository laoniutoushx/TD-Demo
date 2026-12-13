extends Node3D
const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")

signal hit(target)

var source
var target
var speed := 1.0
var max_lifetime := 15.0
var _elapsed := 0.0
var _visual: Node3D
var _session_id := 0
var _managed_ticket := 0
var _flying := false

static var _free_pool: Array = []
const MAX_POOL_SIZE := 48


static func clear_pool() -> void:
	for p in _free_pool:
		if is_instance_valid(p) and not (p as Node).is_queued_for_deletion():
			(p as Node).queue_free()
	_free_pool.clear()


static func acquire_or_new() -> Node3D:
	var script_res: Script = load("res://System/skill_system/domain/SkillProjectile.gd")
	while not _free_pool.is_empty():
		var cand: Variant = _free_pool.pop_back()
		if is_instance_valid(cand) and cand is Node3D and not (cand as Node3D).is_queued_for_deletion():
			return cand as Node3D
	return script_res.new() as Node3D


func _release_to_pool() -> void:
	if not _flying:
		return
	_flying = false
	_unregister_managed_step()
	_cleanup_visual()
	for conn in hit.get_connections():
		hit.disconnect(conn["callable"])
	source = null
	target = null
	_elapsed = 0.0
	set_physics_process(false)
	visible = false
	if get_parent() != null:
		get_parent().remove_child(self)
	if _free_pool.size() < MAX_POOL_SIZE:
		_free_pool.append(self)
	else:
		queue_free()


func configure(origin, destination, visual: Node3D, velocity: float) -> void:
	_unregister_managed_step()
	source = origin
	target = destination
	speed = velocity
	_visual = visual
	_elapsed = 0.0
	visible = true
	_flying = true
	_session_id = SOS.main.level_controller.session_id if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) else 0
	if is_instance_valid(visual):
		add_child(visual)
	if is_instance_valid(source):
		global_position = source.global_position + Vector3.UP * source._height * 0.5
	if is_instance_valid(SystemUtil.barrage_system):
		_managed_ticket = SystemUtil.barrage_system.register_skill_projectile(self)
	set_physics_process(_managed_ticket == 0)


func _session_valid() -> bool:
	return is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) \
		and SOS.main.level_controller.battle_active \
		and SOS.main.level_controller.session_id == _session_id


func _cleanup_visual() -> void:
	if is_instance_valid(_visual):
		if is_instance_valid(SystemUtil.vfx_system) and _visual.has_meta(&"vfx_key"):
			SystemUtil.vfx_system.recycle_vfx(_visual)
		else:
			_visual.queue_free()
		_visual = null


func _physics_process(delta: float) -> void:
	var started := Pressure.begin()
	step_flight(delta)
	Pressure.end("skill_projectile_advance", started)


func _exit_tree() -> void:
	_unregister_managed_step()


func _unregister_managed_step() -> void:
	if _managed_ticket != 0 and is_instance_valid(SystemUtil.barrage_system):
		SystemUtil.barrage_system.unregister_skill_projectile(self, _managed_ticket)
	_managed_ticket = 0


func cancel_flight() -> void:
	_release_to_pool()


func step_flight(delta: float) -> void:
	if not _flying:
		return
	Pressure.count("skill_projectile_steps")
	_elapsed += delta
	if not _session_valid() or not is_instance_valid(source) or not is_instance_valid(target) or not target.is_alive() or speed <= 0.0 or _elapsed >= max_lifetime:
		_release_to_pool()
		return
	var destination = (target.get_world_position() if target is BaseUnit else target.global_position) + Vector3.UP * target._height * 0.5
	var distance = global_position.distance_to(destination)
	if distance <= maxf(1.0, speed * delta):
		hit.emit(target)
		_release_to_pool()
		return
	global_position = global_position.move_toward(destination, speed * delta)
	if not global_position.is_equal_approx(destination):
		look_at(destination, Vector3.UP)
	if is_instance_valid(_visual):
		_visual.rotate_object_local(Vector3.FORWARD, 8.0 * delta)
