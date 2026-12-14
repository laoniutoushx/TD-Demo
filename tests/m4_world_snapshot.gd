extends RefCounted

## Collect at sample boundaries, never while measuring individual frames.
## The manager, adapter and native table are independent witnesses.
static func capture(level: Level, reset_peaks := false) -> Dictionary:
	if not is_instance_valid(level) or level.combat_context == null:
		return {}
	var world: Variant = level.combat_context.world
	if not is_instance_valid(world) or not world.is_class("TDCombatWorld"):
		return {}
	var snapshot: Dictionary = world.metrics().duplicate()
	var driver := level.get_node_or_null("EnemySimulationManager") as EnemySimulationManager
	if driver != null:
		snapshot["roster"] = driver.roster_metrics()
	if is_instance_valid(level.proxy_pool):
		snapshot["proxies"] = level.proxy_pool.metrics(reset_peaks)
	if level.native_enemies != null:
		snapshot["fallback_counts"] = level.native_enemies.fallback_counts.duplicate()
	return snapshot
