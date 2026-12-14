class_name Turret extends BaseUnit

# @export var projectile: PackedScene
# @onready var barrel: MeshInstance3D = $TurretBase/TurretTop/Visor/Barrel
@export var turret_top: Node3D
@export var fire_poses: Array[Marker3D]
@export var fire_poses_spec: Array[Marker3D]	# fire_poses_spec 用于指定特定的 fire_pos
@export var hud: HUD




const TowerEvolutionServiceScript = preload("res://System/combat/tower_evolution_service.gd")

var enemies: Dictionary = {}
var _aim_ref: WeakRef
var current_enemy:
	set(value):
		current_enemy = value
		_aim_ref = preload("res://System/combat/unit_reference.gd").retain(value) \
			if is_instance_valid(value) and value.has_meta(&"_world_proxy") else null
var fire_poses_map: Dictionary = {}
var current_fire_pos_key: String = "甲"	# 当前使用的 fire_pos 的 fire_group 键

# aiming
var acquire_slerp_progress:float = 0

# state   idle（呆滞状态）
enum TurretState {
	BUILDING, IDLE, AIMMING, ATTACK, ATTACK_INTERVAL, AIMMING_WAITING, FREEZEING
}
var pre_state: TurretState
var current_state: TurretState
var ap: AnimationPlayer
var _freeze_anim_handle: Dictionary = {}
var _attack_cooldown: float = 0.0
var _uses_spatial_targets := false
var _dead_candidate_ids: Array[int] = []
var _spatial_target_scratch: Array = []
static var _native_first := CombatRuntime.has(&"native-first")
var _sim_tick: int = 0
var _sim_order: int = 0


func _bind_scene_contracts() -> void:
	# 绑定发射点：保留显式火点顺序与分组；仅在未配置列表时按树顺序自动发现
	fire_poses_map.clear()
	_contract_binding_errors.clear()
	if fire_poses.is_empty():
		for child in find_children("*", "Marker3D", true, false):
			if child is FirePosCmp:
				fire_poses.append(child as Marker3D)
	for i in fire_poses.size():
		var fire_pos: Marker3D = fire_poses[i]
		if not is_instance_valid(fire_pos):
			_contract_binding_errors.append("fire_poses[%d] is null or freed" % i)
			continue
		if fire_pos.fire_group not in fire_poses_map:
			fire_poses_map[fire_pos.fire_group] = []
		fire_poses_map[fire_pos.fire_group].append(fire_pos)
	CommonUtil.debug_log(["fire_poses_map:"])
	CommonUtil.debug_log([fire_poses_map])

	# HUD 初始化（缺失时由 UnitContractValidator 在激活前拒绝）
	if is_instance_valid(hud):
		hud.init_hud_bar(self)
	_resolve_turret_top()


func _resolve_turret_top() -> Node3D:
	if is_instance_valid(turret_top):
		return turret_top
	for candidate_name in ["TurretTop", "Pivot", "Root Scene"]:
		var named := get_node_or_null(candidate_name)
		if named is Node3D:
			turret_top = named as Node3D
			return turret_top
	const UTILITY_NODE_NAMES := ["Hud", "FadedCircle3D", "RangeIndicator", "FoundationBase", "LevelComp", "DebugDraw", "HealthAnchor"]
	for child in get_children():
		if not (child is Node3D):
			continue
		if child is HUD or child is FirePosCmp or child is Marker3D or child is Area3D or child is CollisionShape3D:
			continue
		if String(child.name) in UTILITY_NODE_NAMES:
			continue
		var child_node := child as Node3D
		if child_node is VisualInstance3D or not child_node.find_children("*", "VisualInstance3D", true, false).is_empty():
			turret_top = child_node
			return turret_top
	var fallback_node: Variant = self
	turret_top = fallback_node as Node3D
	return turret_top


func _aim_turret_top_toward(target: Node3D, slerp_weight: float, snap: bool) -> void:
	var top: Node3D = _resolve_turret_top()
	if not is_instance_valid(top) or not top.is_inside_tree() or not is_instance_valid(target) or not target.is_inside_tree():
		return
	var look_target: Vector3 = target.get_world_position() if (target as Variant) is BaseUnit else target.global_position
	look_target.y = top.global_position.y
	var offset := look_target - top.global_position
	if offset.length_squared() <= 0.000001:
		return
	if snap:
		top.look_at(look_target)
		return
	var target_basis: Basis = Basis.looking_at(offset.normalized())
	var current_scale := top.global_basis.get_scale()
	var current_rot := Basis(top.global_basis.orthonormalized().get_rotation_quaternion())
	top.global_basis = current_rot.slerp(target_basis, clampf(slerp_weight, 0.0, 1.0)).scaled(current_scale)


# Called when the node enters the scene tree for the first time.
func _ready() -> void:
	if CombatRuntime.has(&"indexed-loot"):
		add_to_group(&"drop_blocking_turrets")
	super._ready()
	set_process(false)
	_sim_order = int(get_meta(&"_sim_order", 0))
	var definition := clazz as TurretResource
	var scope := CommonUtil.get_first_node_by_node_name(self, "AttackingScope") as Area3D
	_uses_spatial_targets = definition != null and definition.targeting_mode != TurretResource.TargetingMode.LEGACY
	if is_instance_valid(scope):
		scope.monitoring = false
		scope.monitorable = false
		for ch in scope.get_children():
			if ch is CollisionShape3D:
				(ch as CollisionShape3D).disabled = true
	var attacked_scope := get_node_or_null("AttackedScope") as Area3D
	if attacked_scope == null:
		attacked_scope = CommonUtil.get_first_node_by_node_name(self, "AttackedScope") as Area3D
	if is_instance_valid(attacked_scope):
		attacked_scope.monitoring = false
		attacked_scope.monitorable = false
		for ch in attacked_scope.get_children():
			if ch is CollisionShape3D:
				(ch as CollisionShape3D).disabled = true

	# 塔防单位状态设置
	current_state = TurretState.BUILDING

	# animation play
	ap = _ap

	CommonUtil.debug_log(["动画列表:"])
	var animations = ap.get_animation_list() if is_instance_valid(ap) else PackedStringArray()
	for anim_name in animations:
		CommonUtil.debug_log(["  - ", anim_name])

	call_deferred("_register_screen_hud")
	get_animation_controller().set_locomotion_intent(0.0, 0.0, false, true)
	if not logical_death.is_connected(_on_self_logical_death):
		logical_death.connect(_on_self_logical_death, CONNECT_ONE_SHOT)


func _on_self_logical_death(_unit: BaseUnit) -> void:
	_clear_enemy_cache()
	_release_magic_form_leases()


func _exit_tree() -> void:
	_clear_enemy_cache()
	_release_magic_form_leases()
	super._exit_tree()


func _release_magic_form_leases() -> void:
	if _magic_form_leases.is_empty():
		return
	var attr_svc: AttributeService = SystemUtil.buff_system.attribute_service if is_instance_valid(SystemUtil.buff_system) else null
	if attr_svc != null:
		for l in _magic_form_leases:
			if l != null and l.is_valid():
				attr_svc.release(l)
	_magic_form_leases.clear()


func request_star_up() -> bool:
	var attr_svc: AttributeService = SystemUtil.buff_system.attribute_service if is_instance_valid(SystemUtil.buff_system) else null
	var pc: Variant = SOS.main.player_controller if is_instance_valid(SOS.main) else null
	return TowerEvolutionServiceScript.request_evolve_star(self, pc, attr_svc)


func request_branch_element(new_attack_element: int) -> bool:
	return TowerEvolutionServiceScript.branch_attack_element(self, new_attack_element)


func request_devour(fodder: BaseUnit) -> bool:
	var attr_svc: AttributeService = SystemUtil.buff_system.attribute_service if is_instance_valid(SystemUtil.buff_system) else null
	return TowerEvolutionServiceScript.devour_support_tower(self, fodder, attr_svc)


func request_fuse(partner: BaseUnit, recipe_id: StringName) -> bool:
	var attr_svc: AttributeService = SystemUtil.buff_system.attribute_service if is_instance_valid(SystemUtil.buff_system) else null
	var pc: Variant = SOS.main.player_controller if is_instance_valid(SOS.main) else null
	return TowerEvolutionServiceScript.request_fuse_recipe(self, partner, recipe_id, attr_svc, true, null, pc)


var _magic_form_leases: Array = []

func _find_magic_form_definition(form_id: StringName) -> Resource:
	if clazz == null:
		return null
	var forms: Variant = clazz.get(&"magic_forms")
	if not (forms is Array):
		return null
	for entry in forms:
		if entry is Resource and StringName(str(entry.get(&"form_id"))) == form_id:
			return entry as Resource
	return null


func switch_magic_form(form_id: StringName) -> bool:
	if not is_alive() or clazz == null or runtime == null:
		return false
	var form_def: Resource = _find_magic_form_definition(form_id)
	if form_def == null:
		return false
	var min_star: int = int(form_def.get(&"min_star_level")) if form_def.get(&"min_star_level") != null else 2
	if runtime.star_level < min_star:
		return false
	var attr_svc: AttributeService = SystemUtil.buff_system.attribute_service if is_instance_valid(SystemUtil.buff_system) else null
	if attr_svc == null:
		return false
	_release_magic_form_leases()
	set_meta(&"magic_form_id", form_id)
	attack_element_type = int(form_def.get(&"attack_element_type"))
	var mods: Variant = form_def.get(&"stat_modifiers")
	if mods is Array:
		for mod in mods:
			if mod is AttributeModifierDef:
				var lease := attr_svc.acquire_modifier(self, mod.attribute, mod.op, mod.value, &"magic_form")
				if lease.is_valid():
					_magic_form_leases.append(lease)
	return true
	



# Called every frame. 'delta' is the elapsed time since the previous frame.
func _physics_process(delta: float) -> void:
	var pressure := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := pressure.begin()
	_sim_tick += 1
	if is_alive():
		_tick_regen(delta)
	if not is_instance_valid(current_enemy) or not can_fire_at(current_enemy):
		current_enemy = null
	if not enemies.is_empty() and _sim_tick % 12 == _sim_order % 12:
		_dead_candidate_ids.clear()
		for id in enemies:
			var candidate = enemies[id]
			if not is_instance_valid(candidate) or not candidate.is_alive() or candidate.is_queued_for_deletion():
				_dead_candidate_ids.append(id)
		for dead_id in _dead_candidate_ids:
			enemies.erase(dead_id)
	match current_state:
		TurretState.BUILDING:
			pass


		TurretState.IDLE:
			if _should_search_for_target():
				if current_enemy == null:
					current_enemy = _first_target()
				if current_enemy != null:
					pre_state = current_state
					current_state = TurretState.AIMMING
			#print("idle")

		
		TurretState.AIMMING:
			# 从攻击状态跳转回瞄准状态，等待攻击间隔完毕
			if current_enemy == null:
				pre_state = current_state
				current_state = TurretState.IDLE
			else:
				_aim_turret_top_toward(current_enemy, acquire_slerp_progress, false)
				acquire_slerp_progress += delta * turn_speed
				if acquire_slerp_progress >= 0.97:
					pre_state = current_state
					current_state = TurretState.ATTACK
					acquire_slerp_progress = 0
					_aim_turret_top_toward(current_enemy, 1.0, true)
				
		# 需要一个执行动画回复点的状态或方法，等待执行完成后，执行 attack
		# 等待动画回复点
		# await CommonUtil.await_timer(anim_ack_point)
			 
		TurretState.ATTACK:
			if current_enemy != null:
				_aim_turret_top_toward(current_enemy, 1.0, true)
				# 在转换为 attack 状态后立即发起攻击，之后等待攻击间隔冷却后切换状态（Timer.timeout）
				attack(_resolve_turret_top())
				pre_state = current_state
				current_state = TurretState.ATTACK_INTERVAL
			else:
				pre_state = current_state
				current_state = TurretState.IDLE
			
			
		TurretState.ATTACK_INTERVAL:
			# 立即转入寻敌等待状态，由物理时钟统一驱动冷却（零 Timer 分配）
			_attack_cooldown = attack_speed
			pre_state = current_state
			current_state = TurretState.AIMMING_WAITING


		TurretState.AIMMING_WAITING:
			_attack_cooldown -= delta
			if _attack_cooldown <= 0.0:
				pre_state = TurretState.AIMMING_WAITING
				if current_enemy == null:
					current_state = TurretState.IDLE	
				else:
					current_state = TurretState.AIMMING
			else:
				if current_enemy != null:
					_aim_turret_top_toward(current_enemy, acquire_slerp_progress, false)
					acquire_slerp_progress += delta * turn_speed
					if acquire_slerp_progress >= 0.97:
						acquire_slerp_progress = 0
				else:
					if _should_search_for_target():
						current_enemy = _first_target()

		TurretState.FREEZEING:	# 冻结
			set_physics_process(false)
	pressure.end("turret_physics_total", started)
				




func can_fire_at(candidate: Variant, range_grace: float = 0.0) -> bool:
	if not is_instance_valid(candidate) or not candidate is BaseUnit:
		return false
	var target := candidate as BaseUnit
	if not target.is_inside_tree() or target.is_queued_for_deletion() or not target.is_targetable():
		return false
	var resource := clazz as TurretResource
	if resource != null and resource.attack_damage_category == 1 and not target.is_targetable_by_magic(false):
		return false
	var range_limit := attack_range + maxf(0.0, range_grace)
	return target.player_group != player_group and _horizontal_distance_squared(target) <= range_limit * range_limit


func _should_search_for_target() -> bool:
	if _uses_spatial_targets or enemies.is_empty():
		return _sim_tick % 3 == _sim_order % 3
	return true


func _target_candidates() -> Array:
	if _uses_spatial_targets or enemies.is_empty():
		return SystemUtil.skill_system.query_combat_units(&"enemy", self.global_position, maxf(attack_range, 0.1), true)
	return enemies.values()


func _scored_target_candidates(legacy: bool) -> Array:
	if not legacy and (_uses_spatial_targets or enemies.is_empty()):
		return SystemUtil.skill_system.spatial_index.query_radius_unordered(
			&"enemy", self.global_position, maxf(attack_range, 0.1), true, _spatial_target_scratch
		)
	return _target_candidates()


func _first_target() -> BaseUnit:
	var pressure := preload("res://System/combat/combat_pressure_metrics.gd")
	var started: int = pressure.begin()
	pressure.tower_event(self, "searches")
	var resource := clazz as TurretResource
	var legacy := resource == null or resource.targeting_mode == TurretResource.TargetingMode.LEGACY
	var first := not legacy and resource.targeting_mode == TurretResource.TargetingMode.FIRST
	var best: BaseUnit
	var index: SpatialUnitIndex = SystemUtil.skill_system.spatial_index
	if index.has_handles() and get_script() == Turret:
		var ranked := index.turret_targets(self, 0 if legacy else int(resource.targeting_mode),
			resource != null and resource.attack_damage_category == 1, 1, _spatial_target_scratch)
		pressure.end("tower_targeting", started)
		if ranked.is_empty():
			pressure.tower_event(self, "empty_searches")
			return null
		return ranked[0]
	var candidates := _scored_target_candidates(legacy)
	if pressure.profile_scale_work:
		pressure.count_work(&"target_candidates_checked", candidates.size())
	if legacy:
		for candidate in candidates:
			if can_fire_at(candidate):
				pressure.end("tower_targeting", started)
				return candidate
		pressure.end("tower_targeting", started)
		pressure.tower_event(self, "empty_searches")
		return null
	if first and _native_first and candidates.size() >= 16 and get_script() == Turret:
		var query: Variant = SystemUtil.skill_system.spatial_index._native_query
		if query != null and query.has_method(&"first_candidates"):
			var subset: Variant = query.first_candidates(candidates, Enemy)
			if subset != null:
				var winner := _best_candidate(subset[0], true)
				# An unbound actor might beat every bound row. A blocked leader
				# cannot exclude rows behind it unless that winner is at least as far.
				if winner != null and _target_score(winner, true) <= subset[1]:
					if pressure.enabled:
						pressure.peak("native_first_candidates", candidates.size())
					pressure.end("tower_targeting", started)
					return winner
	best = _best_candidate(candidates, first)
	pressure.end("tower_targeting", started)
	if best == null:
		pressure.tower_event(self, "empty_searches")
	return best


func _best_candidate(candidates: Array, first: bool) -> BaseUnit:
	var best: BaseUnit
	var best_score := INF
	var best_order := 0
	for raw in candidates:
		if not is_instance_valid(raw) or not raw is BaseUnit or not raw.is_inside_tree():
			continue
		var candidate := raw as BaseUnit
		var score := _target_score(candidate, first)
		if best != null and score > best_score:
			continue
		var id := int(candidate.get_meta(&"_sim_order", candidate.get_instance_id()))
		if (best == null or score < best_score or id < best_order) and can_fire_at(candidate):
			best = candidate
			best_score = score
			best_order = id
	return best


func _ranked_targets(limit := 0) -> Array[BaseUnit]:
	var pressure := preload("res://System/combat/combat_pressure_metrics.gd")
	var started: int = pressure.begin()
	var ranked: Array[BaseUnit] = []
	var resource := clazz as TurretResource
	var legacy := resource == null or resource.targeting_mode == TurretResource.TargetingMode.LEGACY
	var index: SpatialUnitIndex = SystemUtil.skill_system.spatial_index
	if index.has_handles() and get_script() == Turret:
		ranked = index.turret_targets(self, 0 if legacy else int(resource.targeting_mode),
			resource != null and resource.attack_damage_category == 1, limit, _spatial_target_scratch)
		pressure.end("tower_targeting", started)
		return ranked
	for candidate in _scored_target_candidates(legacy):
		if can_fire_at(candidate):
			ranked.append(candidate)
	if not legacy:
		var first := resource.targeting_mode == TurretResource.TargetingMode.FIRST
		ranked.sort_custom(func(a: BaseUnit, b: BaseUnit) -> bool:
			var score_a := _target_score(a, first)
			var score_b := _target_score(b, first)
			return int(a.get_meta(&"_sim_order", a.get_instance_id())) < int(b.get_meta(&"_sim_order", b.get_instance_id())) if score_a == score_b else score_a < score_b
		)
	pressure.end("tower_targeting", started)
	return ranked


func _horizontal_distance_squared(target: BaseUnit) -> float:
	var offset: Vector3 = target.get_world_position() - self.global_position
	return Vector2(offset.x, offset.z).length_squared()


func _target_score(target: BaseUnit, first: bool) -> float:
	if first:
		return (target as Enemy).remaining_path_distance() if target is Enemy else INF
	return _horizontal_distance_squared(target)


func attack(turret_top) -> void:

	#var projectile_ins = projectile.instantiate()
	#projectile_ins.target = current_enemy
	#projectile_ins.starting_position = turret_top.global_position
	#add_child(projectile_ins) 

	var resource := clazz as TurretResource
	if resource != null and resource.targeting_mode != TurretResource.TargetingMode.LEGACY:
		if attack_num == 1:
			var target := _first_target()
			if target != null:
				current_enemy = target
				play_attack_animation(anim_attack, attack_speed)
				SystemUtil.damage_system.action(self, target)
				attack_unit.emit(self, target)
			return
		var targets := _ranked_targets(attack_num)
		if targets.is_empty():
			return
		current_enemy = targets[0]
		play_attack_animation(anim_attack, attack_speed)
		(SystemUtil.damage_system as DamageSystem).action(self, current_enemy, targets.slice(1, mini(attack_num, targets.size())))
		attack_unit.emit(self, current_enemy)
		return

	# animation play
	play_attack_animation(anim_attack, attack_speed)

	# 选择 N 个单位攻击
	if attack_num == 1:
		(SystemUtil.damage_system as DamageSystem).action(self, current_enemy)
		attack_unit.emit(self, current_enemy)	# 触发攻击事件

	else:
		var legacy_targets := _ranked_targets(attack_num)
		if not legacy_targets.is_empty():
			var target := legacy_targets[0]
			(SystemUtil.damage_system as DamageSystem).action(self, target, legacy_targets.slice(1, mini(attack_num, legacy_targets.size())))
			attack_unit.emit(self, target)	# 触发攻击事件
	pass


# func _on_area_3d_area_entered(area: Area3D) -> void:
# 	# TODO 获取当前节点实例化场景的顶级节点
# 	var enemy = area.owner
# 	if enemy != null && enemy is BaseUnit && enemy.player_owner_idx != self.player_owner_idx && !enemy.is_logic_dead():
# 		enemies[enemy.get_instance_id()] = enemy
# 		(enemy as BaseUnit).logical_death.connect(_on_enemy_logic_death, CONNECT_ONE_SHOT)

				


# func _on_area_3d_area_exited(area: Area3D) -> void:
# 	var enemy = area.owner
# 	if enemy != null:
# 		enemies.erase(enemy.get_instance_id())
# 		if enemy == current_enemy:
# 			current_enemy = null




func _on_attacking_scope_area_entered(area: Area3D) -> void:
	if _uses_spatial_targets or not is_alive():
		return
	var enemy := area.owner as BaseUnit
	if not is_instance_valid(enemy) or enemy.player_owner_idx == player_owner_idx or not enemy.is_alive() or enemy.is_queued_for_deletion():
		return
	var id := enemy.get_instance_id()
	if enemies.has(id):
		return
	enemies[id] = enemy
	enemy.logical_death.connect(_on_enemy_logic_death)
	enemy.tree_exiting.connect(_forget_enemy.bind(id))


func _on_attacking_scope_area_exited(area: Area3D) -> void:
	if not _uses_spatial_targets and is_instance_valid(area.owner):
		_forget_enemy(area.owner.get_instance_id())


func _on_enemy_logic_death(enemy: BaseUnit) -> void:
	_forget_enemy(enemy.get_instance_id())


func _forget_enemy(id: int) -> void:
	var enemy: Variant = enemies.get(id)
	if not enemies.erase(id):
		return
	if not is_instance_valid(current_enemy) or current_enemy == enemy:
		current_enemy = null
	if not is_instance_valid(enemy):
		return
	if enemy.logical_death.is_connected(_on_enemy_logic_death):
		enemy.logical_death.disconnect(_on_enemy_logic_death)
	var exiting := _forget_enemy.bind(id)
	if enemy.tree_exiting.is_connected(exiting):
		enemy.tree_exiting.disconnect(exiting)


func _clear_enemy_cache() -> void:
	for id in enemies.keys():
		_forget_enemy(id)
	current_enemy = null


func change_state(new_state: TurretState) -> void:
	pre_state = current_state
	current_state = new_state
	if new_state != TurretState.FREEZEING and is_alive():
		set_physics_process(true)

	var ctrl := get_animation_controller()
	if new_state != TurretState.FREEZEING and not _freeze_anim_handle.is_empty():
		ctrl.release_action(_freeze_anim_handle, &"unfrozen")
		_freeze_anim_handle = {}

	if new_state == TurretState.FREEZEING:
		if _freeze_anim_handle.is_empty():
			_freeze_anim_handle = ctrl.acquire_action(&"stunned", {"auto_release_on_finish": false})
		ctrl.set_locomotion_intent(0.0, 0.0, false, false)
	elif new_state == TurretState.IDLE:
		ctrl.set_locomotion_intent(0.0, 0.0, false, true)



var is_upgrading: bool = false


func _on_control_state_changed(capability: StringName, allowed: bool) -> void:
	super._on_control_state_changed(capability, allowed)
	if not is_alive():
		return
	if current_state == TurretState.BUILDING or is_upgrading:
		return
	var ctrl_svc: ControlService = SystemUtil.buff_system.control_service if SystemUtil.buff_system != null else null
	if ctrl_svc == null:
		return
	var can_act: bool = ctrl_svc.is_allowed(self, &"CanAttack") and ctrl_svc.is_allowed(self, &"CanCast")
	if not can_act:
		change_state(TurretState.FREEZEING)
	elif current_state == TurretState.FREEZEING:
		set_physics_process(true)
		change_state(TurretState.IDLE)


func _register_screen_hud() -> void:
	if not is_inside_tree():
		return
	var screen_hud := get_tree().get_first_node_in_group("screen_health_bars")
	if is_instance_valid(screen_hud) and screen_hud.has_method("register_unit"):
		screen_hud.register_unit(self)
