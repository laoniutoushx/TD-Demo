extends RefCounted
## Session-local adapter for authored enemy auras while script BuffService
## owns the affected targets. Join neither the actor roster nor a second
## spatial index. The same proxy serves visual cues, rules and the emitter.
const OWNER := &"_enemy_aura_source"

class Mount:
	var source: BaseUnit
	var id: int
	var scope: CombatTypes.LeaseScope
	var exiting: Callable
	var cancelled := false

var _battle: Object
var _pool: Node
var _mounts: Dictionary[int, Mount] = {}
var _closing := false


func _init(battle: Object, proxy_pool: Node) -> void:
	_battle = battle
	_pool = proxy_pool


func active_count() -> int:
	return _mounts.size()


## Call after registration in the simulation roster and spatial index and
## after copying spawn stats to the pool. Source metadata is already set.
func attach(handle: int, bundle: ModifierBundle) -> bool:
	if (_closing or _mounts.has(handle) or bundle == null or bundle.aura_buff == null
			or not is_instance_valid(_battle) or not _battle.accepting_events
			or not is_instance_valid(_pool) or not _pool.is_inside_tree()
			or not is_instance_valid(_battle.world) or not _battle.world.is_node_free(handle)):
		return false
	# AreaEffectEmitter resolves both services through SystemUtil. Refuse to
	# bind another session's services or create a permanently inert zone.
	if (not is_instance_valid(SystemUtil.skill_system) or not is_instance_valid(SystemUtil.buff_system)
			or _battle.resolve_buff_service() != SystemUtil.buff_system.buff_service
			or not SystemUtil.skill_system.spatial_index.has_handles()):
		return false
	var source: BaseUnit = _pool.acquire(handle, OWNER)
	if not is_instance_valid(source):
		return false
	if source.runtime.session_id != _battle.session_id or _pool.handle_of(source) != handle:
		_pool.release(handle, OWNER)
		return false
	var mount := Mount.new()
	mount.source = source
	mount.id = source.get_instance_id()
	mount.exiting = _on_tree_exiting.bind(handle)
	_mounts[handle] = mount
	source.tree_exiting.connect(mount.exiting, CONNECT_ONE_SHOT)
	# apply_unit_bundle installs a trigger scope, cues and the normal
	# CombatTicker adapter. Its first spatial scan is synchronous.
	mount.scope = _battle.apply_unit_bundle(bundle, source, "enemy_aura")
	if (mount.cancelled or _closing or not is_instance_valid(source)
			or not is_instance_valid(_battle.world) or not _battle.world.is_node_free(handle)):
		detach(handle)
		return false
	return true


func _on_tree_exiting(handle: int) -> void:
	_detach(handle, true)


## After mark_exit / lethal damage, before WaveManager.finish_handle.
## Do not erase unrelated target buffs. The production logical_death signal
## still owns their death effects and the final target-side cleanup.
func detach(handle: int) -> bool:
	return _detach(handle, false)


func _detach(handle: int, exiting: bool) -> bool:
	var mount: Mount = _mounts.get(handle)
	if mount == null:
		return false
	if mount.scope == null:
		# A synchronous on-enter observer may kill the emitter before
		# apply_unit_bundle finishes registering the returned scope.
		mount.cancelled = true
		return true
	_mounts.erase(handle)
	if not exiting and is_instance_valid(mount.source):
		if mount.source.tree_exiting.is_connected(mount.exiting):
			mount.source.tree_exiting.disconnect(mount.exiting)
		# The terminal owner preserves this exact object and its remaining
		# death hooks until WaveManager completes synchronous notification.
		if (not _closing and is_instance_valid(_pool) and is_instance_valid(_battle)
				and is_instance_valid(_battle.world) and _battle.world.valid(handle)
				and not _battle.world.is_node_free(handle)):
			_pool.terminal_proxy(handle)
	if is_instance_valid(_battle):
		_battle.release_unit_bundle(mount.id, mount.scope)
	else:
		mount.scope.release_all()
	if is_instance_valid(_pool):
		_pool.release(handle, OWNER)
	return true


func clear() -> void:
	_closing = true
	for handle in _mounts.keys():
		detach(handle)
