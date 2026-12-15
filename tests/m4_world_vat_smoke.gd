extends SceneTree

const TOTAL := 1025
const FACADE_CASES := 7

class Controller extends Node:
	signal hovered_target_changed(target: Node)


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var director = load("res://System/unit_system/crowd_visual_director.gd").new()
	root.add_child(director)
	var controller := Controller.new()
	root.add_child(controller)
	var batch = load("res://System/unit_system/crowd_vat.gd").new()
	director.add_child(batch)
	var definition = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	if not batch.prepare_model(definition, controller, TOTAL):
		push_error("Current startup profile could not prepare the VAT bank")
		director.free()
		controller.free()
		quit(1)
		return
	director._batches[definition.model_path] = batch
	var ok := _check(director, batch, definition)
	if ok:
		# Each real deployment owns one world and matching VAT/shadow bank.
		director.free()
		director = load("res://System/unit_system/crowd_visual_director.gd").new()
		root.add_child(director)
		batch = load("res://System/unit_system/crowd_vat.gd").new()
		director.add_child(batch)
		ok = batch.prepare_model(definition, controller, FACADE_CASES)
		if ok:
			director._batches[definition.model_path] = batch
			ok = await _check_retirement(director, batch, definition)
	else:
		push_error("VAT bank snapshot mismatch")
	director.free()
	if ok:
		ok = _check_minion_models(controller)
	controller.free()
	if ok:
		print("M4_WORLD_VAT_OK handles=", TOTAL)
	else:
		push_error("World VAT contract failed")
	quit(0 if ok else 1)


func _check_minion_models(controller: Controller) -> bool:
	var factory = load("res://System/combat/campaign_20wave_factory.gd")
	for campaign in [&"stage_01_campaign_20", &"stage_02_embers_20"]:
		var manager = load("res://Waves/WaveManager.gd").new()
		manager.wave_resources = factory.build_20_wave_campaign(null, null, campaign)
		manager.prepare_minion_templates()
		var director = load("res://System/unit_system/crowd_visual_director.gd").new()
		root.add_child(director)
		director.prepare_campaign(manager.wave_resources, controller, 8, manager.minion_templates)
		var ready: bool = not manager._split_templates.is_empty() and not manager._summon_templates.is_empty()
		for model in manager.minion_templates:
			if not director.can_render_handle(model):
				push_error("Missing child VAT model: %s / %s / %s" % [campaign, model.clz_name, model.model_path.resource_path])
				ready = false
		director.free()
		manager.free()
		if not ready:
			return false
	print("M4_MINION_MODELS_OK")
	return true


func _check_retirement(director, batch, definition) -> bool:
	director.set_process(false)
	batch.set_process(false)
	var context = load("res://System/combat/battle_context.gd").new(812, 97)
	var world = ClassDB.instantiate(&"TDCombatWorld")
	context.world = world
	var catalog = load("res://System/combat/combat_spec_registry.gd").new()
	context.combat_specs = catalog
	context.set_buff_service(load("res://System/combat/buff_service.gd").new())
	if not catalog.compile_resources([definition]) or not world.start_session(context.session_id, 12):
		return false
	if not world.register_specs(catalog.SCHEMA, catalog.enemy_rows, catalog.buff_rows, catalog.modifier_rows):
		return false
	if not world.set_path(PackedVector3Array([Vector3.ZERO, Vector3.RIGHT * 80]),
			PackedVector3Array([Vector3.BACK, Vector3.BACK]), PackedFloat32Array([0, 80])):
		return false
	var driver = load("res://System/unit_system/enemy_simulation_manager.gd").new()
	driver.name = "EnemySimulationManager"
	driver.battle = context
	director.add_child(driver)
	var pool = load("res://System/unit_system/combat_proxy_pool.gd").attach_level(director, context)
	if pool == null:
		return false
	var h: PackedInt64Array = world.spawn_batch(PackedInt32Array([1, 1, 1, 1, 1, 1, 1]), 1,
		PackedFloat64Array([1, 2, 3, 4, 5, 6, 7]), PackedFloat64Array([0, 0, 0, 0, 0, 0, 0]))
	if h.size() != FACADE_CASES:
		return false
	var damage = load("res://System/damage_system/damage_ctx.gd")
	var ids := PackedInt64Array()
	for i in h.size():
		if not director.register_handle(world, h[i], definition) or not driver.register_handle(h[i], str(i)):
			push_error("VAT facade registration failed " + str(i))
			return false
		var facade: Variant = pool.acquire(h[i], &"legacy" if i == 4 else pool.PICK)
		facade._cached_combat_reference()
		if i in [2, 5, 6]:
			facade._last_fatal_damage_ctx = damage.new(null, facade, 250.0)
		ids.append(facade.get_instance_id())
	# The first target has no durable reader. Others cover a scheduled chain,
	# a legacy event payload, an external one-shot observer and an explicit lease.
	var sync_token: WeakRef = load("res://System/combat/unit_reference.gd").retain(pool.existing_proxy(h[0]))
	var token: WeakRef = load("res://System/combat/unit_reference.gd").retain(pool.existing_proxy(h[1]))
	var payload = load("res://System/combat/combat_event_payload.gd").new()
	payload.target = pool.existing_proxy(h[2])
	# 5 owns only its own blood-decal context. 6 shares its fatal context
	# with a reader but has precisely the same number of cached WeakRefs.
	var external_hit = pool.existing_proxy(h[6])._last_fatal_damage_ctx
	var snapshots := []
	pool.existing_proxy(h[3]).logical_death.connect(func(unit): snapshots.append(weakref(unit)), CONNECT_ONE_SHOT)
	for handle in h:
		var view: Variant = pool.existing_proxy(handle)
		if not world.mark_exit(handle) or not director.retire_handle(handle, true, view):
			push_error("VAT physical retirement failed " + str(handle))
			return false
		if pool.terminal_proxy(handle) != view:
			return false
		view.close_life(&"killed")
		driver.unregister_handle(handle)
		view.logical_death.emit(view)
		pool.retire(handle)
		if view.is_queued_for_deletion():
			return false
		world.retire(handle)
	if sync_token.get_ref() == null:
		return false
	sync_token = null
	batch._update_instances(.01)
	await process_frame
	await process_frame
	var metrics: Dictionary = pool.metrics()
	if (is_instance_id_valid(ids[0]) or is_instance_id_valid(ids[5])
			or metrics.released_vat != 2 or metrics.weak_vat != 2
			or metrics.vat_observers.get("combat_reference") != 1 or metrics.vat_observers.get("scope/legacy") != 1
			or metrics.pending.vat != 5 or batch._death_visual.multimesh.visible_instance_count != FACADE_CASES):
		push_error("VAT facade counts " + str(metrics))
		return false
	# Grow through a released facade without losing a retained identity or
	# copying a freed Object into the replacement typed actor array.
	var next: PackedInt64Array = world.spawn_batch(PackedInt32Array([1]), 1,
		PackedFloat64Array([9]), PackedFloat64Array([0]))
	if not director.register_handle(world, next[0], definition) or not world.mark_exit(next[0]):
		return false
	if not director.retire_handle(next[0]) or not world.retire(next[0]):
		return false
	batch._update_instances(.01)
	if batch._death_visual.multimesh.visible_instance_count != FACADE_CASES + 1:
		return false
	# Longer than the old erroneous 0.25 second timer but before clip end.
	await create_timer(0.33, true, true).timeout
	if (token.get_ref() == null or payload.target == null or snapshots[0].get_ref() == null or not is_instance_id_valid(ids[4])
			or external_hit.target == null or external_hit.target.get_instance_id() != ids[6]):
		push_error("Observed proxy released before VAT clip end")
		return false
	batch._update_instances(batch._death_length)
	if pool.metrics().pending.grace != 5 or external_hit.target == null or batch._death_visual.multimesh.visible_instance_count != 0:
		return false
	await create_timer(0.30, true, true).timeout
	await process_frame
	world.end_session()
	if (pool.get_child_count() != 0 or token.get_ref() != null or payload.target != null
			or snapshots[0].get_ref() != null or external_hit.target != null):
		return false
	print("M4_VAT_PROXY_RETIRE_OK")
	return true


func _check(director, batch, definition) -> bool:
	if not director.can_render_handle(definition):
		return false
	var world = ClassDB.instantiate(&"TDCombatWorld")
	var spec := PackedFloat64Array([100, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 1, 9])
	var buffs := PackedFloat64Array([1, 0, 1, 0, 4, 1, 32, 0, 0, 0])
	if not world.start_session(1, TOTAL) or not world.register_specs(1, spec, buffs, PackedFloat64Array()):
		return false
	if not world.set_path(PackedVector3Array([Vector3.ZERO, Vector3.RIGHT * 80]),
			PackedVector3Array([Vector3.BACK, Vector3.BACK]), PackedFloat32Array([0, 80])):
		return false
	var ids := PackedInt32Array()
	var progress := PackedFloat64Array()
	var lanes := PackedFloat64Array()
	ids.resize(TOTAL)
	ids.fill(1)
	for i in TOTAL:
		progress.append(float(i % 64))
		lanes.append(float(i / 64))
	var handles: PackedInt64Array = world.spawn_batch(ids, 1, progress, lanes)
	if handles.size() != TOTAL:
		return false
	for h in handles:
		if not director.register_handle(world, h, definition, 1.12):
			return false
	if director.register_handle(world, handles[0], definition) or director.live_count != 0 or director.can_render_handle(definition):
		return false
	batch._update_instances(.01)
	director._process_profiled(.01)
	if batch.multimesh.visible_instance_count != TOTAL or director._multimesh.visible_instance_count != TOTAL:
		return false
	var before: PackedFloat32Array = batch.native_rows.pack(batch._clock)
	if not is_equal_approx(before[2], 1.12) or not is_equal_approx(before[8], -1.12):
		return false
	var single := handles.slice(0, 1)
	var hit: RefCounted = ClassDB.instantiate(&"TDDamageCommand")
	hit.category = 1
	hit.base = 1
	if world.submit_damage_batch(single, hit, null, Callable()) != 1:
		return false
	world.submit_buff_batch(single, 0, 1, .05)
	world.advance_motion(.01)
	var controlled: PackedFloat32Array = batch.native_rows.pack(.02)
	if controlled[14] != 1 or controlled[15] != 1 or controlled[3] != 0 or controlled[19] <= before[19]:
		return false
	world.advance_status(.2)
	world.advance_motion(.2)
	var walking: PackedFloat32Array = batch.native_rows.pack(.22)
	if walking[14] != 0 or walking[15] != 0 or walking[3] <= 0:
		return false
	# Kill and retire an entire bank. A replacement reuses a simulation
	# slot immediately, while every recorded death stays at its own pose.
	hit.base = 1000.0
	if world.submit_damage_batch(handles, hit, null, Callable()) != TOTAL:
		return false
	var facade := Node3D.new()
	facade.set_script(load("res://tests/m4_proxy_unit.gd"))
	director.add_child(facade)
	for h in handles:
		if not director.retire_handle(h, true, facade if h == handles[0] else null):
			return false
	if world.retire_batch(handles) != TOTAL or batch.handle_count != 0:
		return false
	var fresh: PackedInt64Array = world.spawn_batch(PackedInt32Array([1]), 1, PackedFloat64Array([70]), PackedFloat64Array([0]))
	if fresh.size() != 1 or director.retire_handle(handles[-1]) or not director.register_handle(world, fresh[0], definition):
		return false
	if world.submit_damage_batch(fresh, hit, null, Callable()) != 1 or not director.retire_handle(fresh[0]):
		return false
	world.end_session()
	batch._update_instances(.01)
	var dead: PackedFloat32Array = batch._death_rows.pack(batch._clock)
	var count: int = batch._death_visual.multimesh.visible_instance_count
	if not facade.has_meta(&"_world_vat_retire") or batch._death_actors[0] != facade:
		return false
	if count != TOTAL + 1 or dead[14] != 2 or dead[3] != walking[3] or dead[TOTAL * 16 + 3] != 70:
		return false
	batch._update_instances(batch._death_length)
	if facade.has_meta(&"_world_vat_retire") or facade.is_queued_for_deletion():
		return false
	return batch._death_count == 0 and batch.multimesh.visible_instance_count == 0 \
		and batch._death_visual.multimesh.visible_instance_count == 0 and not director._mm_inst.visible
