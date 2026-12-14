class_name BuffSystem extends Node3D

# 每次添加 buff 时，记录 buff 的实例 id 的添加数量，用于计数
# 每次删除 buff 或 buff 消失时，检查 buff 的实例 id 的添加数量
# 先检查数量，在执行实际 buff 实例的添加或移除操作，同时满足 buff 排斥条件和 buff 叠加限制，以及 buff 的持续时间（记录 buff 叠加层数）



# 一个 buff 被添加到某个 实例的次数
# key: buff_code&instance_id -> count(*)
var __buff_inst_counter: Dictionary = {}

var attribute_service: AttributeService = AttributeService.new()
var control_service: ControlService = ControlService.new()
var buff_service: BuffService = BuffService.new(attribute_service, control_service)
var _presentation_port: PresentationPort = PresentationPort.new()
var _service_cue_handles: Dictionary = {}


func _physics_process(delta: float) -> void:
	if is_instance_valid(SOS.main) and SOS.main.level_controller.level_map.get("level1") is Level:
		return
	buff_service.advance(delta)


func _ready() -> void:
	SystemUtil.buff_system = self
	# This system presents one cue set per effective buff group.
	buff_service.presents_lease_cues = false
	# 在系统启动时，初始化所有 item template resource，将起保存在 container 当中
	CommonUtil.load_resources_to_container_from_directory("res://System/buff_system/resources/", BuffManager.container())
	if not buff_service.buff_applied.is_connected(_on_service_buff_applied):
		buff_service.buff_applied.connect(_on_service_buff_applied)
	if not buff_service.buff_updated.is_connected(_on_service_buff_updated):
		buff_service.buff_updated.connect(_on_service_buff_updated)
	if not buff_service.buff_removed.is_connected(_on_service_buff_removed):
		buff_service.buff_removed.connect(_on_service_buff_removed)


func _exit_tree() -> void:
	_stop_all_service_cues()


func _cue_key(target: Object, group_key: StringName) -> String:
	return "%d:%s" % [target.get_instance_id(), String(group_key)]


func _on_service_buff_applied(target: Object, buff_id: StringName, group_key: StringName) -> void:
	if is_instance_valid(SOS.main):
		var level := SOS.main.level_controller._cur_scene as Level
		if is_instance_valid(level) and level.combat_context != null and level.combat_context.prepare_rule_only_event(&"on_status_applied", null, target):
			var definition := buff_service.get_group_display_definition(target, group_key)
			var tags: Array = definition.tags.duplicate() if definition != null else []
			level.combat_context.emit_combat_event(&"on_status_applied", CombatEventPayload.create(&"on_status_applied", "", null, target, 0, {"buff_id": buff_id, "tags": tags}))
	_sync_service_cue(target, group_key, false)


func _on_service_buff_updated(target: Object, _buff_id: StringName, group_key: StringName) -> void:
	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
	var started := Pressure.expiry_begin()
	_sync_service_cue(target, group_key, true)
	Pressure.expiry_end(&"buff_updated_cue_listener", started)


func _sync_service_cue(target: Object, group_key: StringName, allow_replace: bool) -> void:
	if not is_instance_valid(target) or not is_inside_tree():
		return
	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
	var lookup_started := Pressure.expiry_begin()
	var def := buff_service.get_group_display_definition(target, group_key)
	Pressure.expiry_end(&"buff_cue_definition_lookup", lookup_started)
	if def == null or (def.cues.is_empty() and _service_cue_handles.is_empty()):
		return
	var key := _cue_key(target, group_key)
	if _service_cue_handles.has(key):
		if not allow_replace:
			return
		var current_rec: Dictionary = _service_cue_handles[key]
		if current_rec.get("buff_id", &"") == def.buff_id:
			return
		for old_h in current_rec.get("handles", []):
			_stop_buff_cue(old_h, &"buff_replaced")
		_service_cue_handles.erase(key)
	if def.cues.is_empty():
		return
	var creation_started := Pressure.expiry_begin()
	var ctx := ExecutionContext.create_for_cast(0, 0, target, target)
	var handles: Array = []
	for cue_res in def.cues:
		if cue_res is PresentationDefinition:
			var h := _presentation_port.emit(cue_res as PresentationDefinition, ctx)
			if not h.is_empty():
				handles.append(h)
	if not handles.is_empty():
		_service_cue_handles[key] = {"buff_id": def.buff_id, "handles": handles}
	Pressure.expiry_end(&"buff_cue_creation", creation_started)


func _on_service_buff_removed(target: Object, _buff_id: StringName, group_key: StringName) -> void:
	if target == null or _service_cue_handles.is_empty():
		return
	var key := _cue_key(target, group_key)
	if not _service_cue_handles.has(key):
		return
	var rec: Dictionary = _service_cue_handles[key]
	for h in rec.get("handles", []):
		_stop_buff_cue(h, &"buff_removed")
	_service_cue_handles.erase(key)


func _stop_buff_cue(handle: Dictionary, reason: StringName) -> void:
	const Pressure = preload("res://System/combat/combat_pressure_metrics.gd")
	var started := Pressure.expiry_begin()
	_presentation_port.stop(handle, reason)
	Pressure.expiry_end(&"cue_cleanup", started)


func _stop_all_service_cues() -> void:
	for rec in _service_cue_handles.values():
		for h in rec.get("handles", []):
			_presentation_port.stop(h, &"session_reset")
	_service_cue_handles.clear()





## 创建 buff
func create_buff_by_code(code: String) -> Object:
	var item_res = BuffManager.got(code)
	if item_res == null:
		return null
	var item = BuffManager.put(item_res.id, item_res.instance())
	return item





## 初始化 buff（通过 skill or item）
## ref skill or item resource
## buff apply 
# apply 一般 apply buff from one to unit，故 这里 _reference 一般为 Skill 或 Item（通过 skill 或 item 赋予 buff 效果）
# target 一般为 单位（被授予 buff 效果的目标 target）
func apply(_buff: Buff, _reference: Variant = null, target: Variant = null) -> void:	
	assert(_reference != null, "_reference must not be null")
	assert(target != null, "target must not be null")
	if not is_instance_valid(target) or not target.is_alive():
		return

	var _id = str(_buff.code) + "&" + str(target.get_instance_id())
	var code = _buff.code

	# 1. 检查目标身上是否已存在同 code 的 Buff（叠加与刷新）
	var existing_buff: Buff = null
	if target.buff_map.has(code):
		existing_buff = target.buff_map[code]
	elif target.buff_map.has(_id):
		existing_buff = target.buff_map[_id]

	if is_instance_valid(existing_buff):
		# 计数更新
		if __buff_inst_counter.has(_id):
			__buff_inst_counter[_id] += 1
		else:
			__buff_inst_counter[_id] = 1

		# 叠加层数检查
		var can_stack = (existing_buff.max_overlay_num > 1 or existing_buff.max_overlay_num == -1) and (existing_buff.max_overlay_num == -1 or existing_buff.__buff_stack_num < existing_buff.max_overlay_num)
		if can_stack:
			existing_buff.apply_additional_stack()

		# 刷新持续时间
		existing_buff.refresh_duration()
		SignalBus.buff_cooldown_extend.emit(existing_buff, target)
		return

	# 2. 排除级别检查
	if not _buff.is_fit_exclude_level(_buff, target):
		return

	# buff 计数初始化
	if __buff_inst_counter.has(_id):
		__buff_inst_counter[_id] += 1
	else:
		__buff_inst_counter[_id] = 1

	# buff 添加
	var buff: Buff = _buff.duplicate()
	buff = CommonUtil.bean_properties_copy(_buff, buff)
	buff.prob_callback = _buff.prob_callback
	buff.vfx = _buff.vfx
	buff.__buff_stack_num = 1

	target.buff_map[code] = buff
	_sync_proxy_burn(target)

	buff.reference_instance = _reference
	buff.unit = target

	# buff apply
	if buff.apply(buff.reference_instance, buff.unit):
		# buff exit tree 绑定
		buff.tree_exiting.connect(_on_buff_exiting_tree.bind(buff, buff.unit), CONNECT_ONE_SHOT)

		# 开启计时器
		if buff.cooldown > 0:
			buff.cool_down_timer.timeout.connect(remove.bind(buff, buff.unit))
			buff.change_state(Buff.BUFF_STATE.Cool_Down)

		# 添加到 buff action_bar ui 界面
		SignalBus.buff_enter.emit(buff, buff.unit)
	else:
		target.buff_map.erase(code)
		target.buff_map.erase(_id)
		_sync_proxy_burn(target)
		buff.free()
		return

	if is_instance_valid(buff) and buff.vfx:
		for bv in buff.vfx.values():
			if bv and bv is VFX and bv.scene:
				var vfx_instance = bv.scene.instantiate()
				buff.add_child(vfx_instance)
				vfx_instance.position.y = buff.unit._height / 2

# buff remove
func remove(_buff: Buff, target: Variant):
	if not is_instance_valid(_buff) or not is_instance_valid(target) or _buff.is_queued_for_deletion(): return
	var _id = str(_buff.code) + "&" + str(target.get_instance_id())
	var code = _buff.code

	# 当 buff 为永久 buff（cooldown == -1）且有多层叠加时，递减 1 层而不是彻底删除
	if _buff.cooldown == -1 and _buff.__buff_stack_num > 1:
		_buff.remove_single_stack(target)
		if __buff_inst_counter.has(_id) and __buff_inst_counter[_id] > 1:
			__buff_inst_counter[_id] -= 1
		return

	# 删除 reference 实体上关联的 buff 信息
	target.buff_map.erase(code)
	target.buff_map.erase(_id)
	_sync_proxy_burn(target)

	# 移出 buff action_bar ui 界面
	SignalBus.buff_exit.emit(_buff, target)

	# 删除 buff
	if _buff.tree_exiting.is_connected(_on_buff_exiting_tree):
		_buff.tree_exiting.disconnect(_on_buff_exiting_tree)
	_buff.remove(target)
	if _buff.get_parent(): _buff.get_parent().remove_child(_buff)
	_buff.queue_free()
	__buff_inst_counter.erase(_id)

# buff 退出节点树
func _on_buff_exiting_tree(_buff: Buff, target: Variant):
	if not is_instance_valid(target):
		return
	var _id = str(_buff.code) + "&" + str(target.get_instance_id())
	target.buff_map.erase(_buff.code)
	target.buff_map.erase(_id)
	_sync_proxy_burn(target)
	_buff.remove(target)
	__buff_inst_counter.erase(_id)
	# print("buff exit %s" % __buff_inst_counter)


func _sync_proxy_burn(target: Object) -> void:
	if target.has_meta(&"_world_proxy") and target.has_method(&"sync_burn_state"):
		target.sync_burn_state(buff_service)
	






# Inner Class
# control item data
class BuffManager:

	static var _buff_res_container = {}    # code => ItemResource
	static var _buff_domain_container = {} # id => Item


	static func put(k: String, v: Object) -> Object:
		_buff_domain_container[k] = v
		return v


	static func got(k: String) -> Object:
		return _buff_domain_container[k]


	# 获取容器
	static func container() -> Dictionary:
		return _buff_res_container

func reset_session() -> void:
	_stop_all_service_cues()
	__buff_inst_counter.clear()
	BuffManager._buff_domain_container.clear()
	buff_service.clear_all()
