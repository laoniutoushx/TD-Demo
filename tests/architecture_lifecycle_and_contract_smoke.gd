extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var registry = load("res://System/combat/content_registry.gd")
	var validator = load("res://System/combat/content_validator.gd")
	var contract_val = load("res://System/combat/unit_contract_validator.gd")
	var pres_port_cls = load("res://System/combat/presentation_port.gd")
	var pres_def_cls = load("res://System/combat/presentation_definition.gd")
	var base_unit_cls = load("res://Scripts/base/BaseUnit.gd")
	var turret_res_cls = load("res://Unit/turret/TurretResource.gd")
	var enemy_res_cls = load("res://Unit/enemy/EnemyResource.gd")
	var turret_script = load("res://Unit/turret/scenes/turret.gd")
	var skill_cls = load("res://System/skill_system/domain/Skill.gd")
	var combat_diag_cls = load("res://System/combat/combat_compiler.gd").Diagnostics

	# 1. All formal Content/*.tres must pass SceneState contract gate
	registry.reload()
	var scan_diag = validator.scan_project(["res://Content"])
	assert(scan_diag.is_ok(), "ContentValidator failed: %s" % str(scan_diag.errors))

	# 2. Bad Turret PackedScene (fire_poses=[null], missing fire_projectile & Hud) must fail both static & bound gates
	var bad_root := Node3D.new()
	bad_root.set_script(turret_script)
	bad_root.set(&"fire_poses", [null])
	var bad_packed := PackedScene.new()
	assert(bad_packed.pack(bad_root) == OK)
	bad_root.free()

	var bad_tower_res = turret_res_cls.new()
	bad_tower_res.clz_name = "bad_contract_tower"
	bad_tower_res.title = "坏契约测试塔"
	bad_tower_res.model_path = bad_packed
	var bad_diag = combat_diag_cls.new()
	validator.validate_tower(bad_tower_res, "res://Content/test_bad_tower.tres", bad_diag, {})
	assert(not bad_diag.is_ok(), "Static SceneState gate must reject bad turret scene")

	# 3. PresentationPort handles freed VFX / Audio nodes safely via WeakRef
	var port = pres_port_cls.new()
	var cue = pres_def_cls.new()
	cue.cue_id = &"test_freed_cue"
	var dummy_vfx := Node3D.new()
	var vfx_packed := PackedScene.new()
	vfx_packed.pack(dummy_vfx)
	dummy_vfx.free()
	cue.vfx = vfx_packed
	cue.attach_point = &"world"
	cue.audio = AudioStreamWAV.new()
	var ctx_port = load("res://System/combat/execution_context.gd").new()
	var h: Dictionary = port.emit(cue, ctx_port, null)
	assert(port._handles.size() == 1)
	var vfx_ref: WeakRef = port._handles[h["id"]]["vfx_ref"]
	var audio_ref: WeakRef = port._handles[h["id"]]["audio_ref"]
	if vfx_ref != null and is_instance_valid(vfx_ref.get_ref()):
		(vfx_ref.get_ref() as Node).free()
	if audio_ref != null and is_instance_valid(audio_ref.get_ref()):
		(audio_ref.get_ref() as Node).free()
	port.update(h, {"position": Vector3(1, 0, 1)})
	port.stop(h)
	assert(port._handles.is_empty(), "PresentationPort must clean up handle even when nodes freed early")

	# 4. Full Main + Campaign session checks
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var lc = main.level_controller
	lc.save_service.create_or_reset_slot(2, "生命周期与契约验收")
	var lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(lvl))
	for _i in 6:
		await process_frame

	# Dismiss opening draft
	if is_instance_valid(lvl.draft_overlay) and lvl.draft_overlay.visible:
		lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
		assert(not lvl.combat_context.draft.current_offer.is_empty())
		lvl.draft_overlay._on_pick_card(lvl.combat_context.draft.current_offer[0])
		for _f in 5:
			await process_frame
	assert(not lvl.draft_overlay.visible)

	var bctx = lvl.combat_context
	var tm = lvl.turret_manager
	var skill_sys = main.skill_system
	var unit_sys = main.unit_system

	# Verify bound bad turret is rejected by activate_combat() & register_unit() (even in Release)
	var bad_inst = unit_sys.create_unit(bad_tower_res, 0)
	bad_inst.defer_combat_activation = true
	tm.add_child(bad_inst)
	await process_frame
	assert(not bad_inst.activate_combat(bctx), "Bound gate must reject bad turret activation")
	assert(not bctx._units.has(bad_inst.get_instance_id()), "Rejected bad turret must not enter BattleContext")
	bad_inst.queue_free()
	await process_frame

	# Verify bad enemy animation is rejected by validate_bound_unit
	var base_enemy_res = (registry.get_bosses().values()[0] as Resource).duplicate()
	base_enemy_res.set(&"anim_idle", "non_existent_anim_xyz")
	var bad_enemy = unit_sys.create_unit(base_enemy_res, 1)
	bad_enemy.defer_combat_activation = true
	lvl.add_child(bad_enemy)
	await process_frame
	assert(not bad_enemy.activate_combat(bctx), "Bound gate must reject enemy with missing animation")
	bad_enemy.queue_free()
	await process_frame

	# Verify runtime-bound adapter (jingwei_armed_v004) passes bound contract
	var jw_adapter_res = turret_res_cls.new()
	jw_adapter_res.clz_name = "test_jw_adapter"
	jw_adapter_res.title = "精卫适配器测试"
	jw_adapter_res.model_path = load("res://Unit/turret/scenes/jingwei_armed_v004.tscn")
	var jw_adapter_unit = unit_sys.create_unit(jw_adapter_res, 0)
	tm.add_child(jw_adapter_unit)
	await process_frame
	assert(jw_adapter_unit.is_combat_active(), "Runtime-bound jingwei_adapter must activate cleanly")
	assert(contract_val.validate_bound_unit(jw_adapter_unit).is_empty())
	jw_adapter_unit.queue_free()
	await process_frame

	# 5. Preview -> Cancel must leave ZERO delta on BattleContext, AutoSkills, and _sim_order_seq
	var base_units_cnt: int = bctx._units.size()
	var base_auto_cnt: int = skill_sys.auto_release_skill_command_container.size()
	var base_sim_order: int = unit_sys._sim_order_seq

	var build_skill = lvl.builder.skill_map.get("flame_sovereign")
	assert(build_skill != null)
	build_skill.change_state(skill_cls.SKILL_STATE.Building_Indicate)
	await create_timer(0.15).timeout
	assert(tm.preview_ghost != null and not is_instance_of(tm.turret, base_unit_cls), "Preview must use pure visual TowerPreviewGhost")
	tm.cancel_preview()
	build_skill.cancel_ui_aim()
	await process_frame
	assert(bctx._units.size() == base_units_cnt, "Preview cancel must add 0 BattleContext units")
	assert(skill_sys.auto_release_skill_command_container.size() == base_auto_cnt, "Preview cancel must add 0 auto-skills")
	assert(unit_sys._sim_order_seq == base_sim_order, "Preview cancel must consume 0 _sim_order")

	# 6. Build rejection (insufficient gold): 0 cost, 0 occupied, 0 entity, 0 _sim_order
	var free_cells: Array[Vector3i] = []
	for gc in tm.grid.get_used_cells():
		var sc: Vector3i = tm.world_to_subcell(tm.grid.to_global(tm.grid.map_to_local(gc))) - Vector3i(1, 0, 1)
		if tm.placement_reason(sc, build_skill.skill_meta_res.building_res).is_empty():
			free_cells.append(sc)
			if free_cells.size() >= 4:
				break
	assert(free_cells.size() >= 4)

	main.player_controller.set_money(main, 10)
	var occ_before: int = tm.occupied.size()
	build_skill.change_state(skill_cls.SKILL_STATE.Building_Indicate)
	await create_timer(0.15).timeout
	assert(not tm.confirm_build(free_cells[0], false))
	assert(main.player_controller.money == 10)
	assert(tm.occupied.size() == occ_before)
	assert(unit_sys._sim_order_seq == base_sim_order)
	tm.cancel_preview()
	build_skill.cancel_ui_aim()

	# 7. Normal build: excluded during 1.2s construction, activated on _finish_building()
	main.player_controller.set_money(main, 2000)
	build_skill.change_state(skill_cls.SKILL_STATE.Building_Indicate)
	await create_timer(0.15).timeout
	assert(tm.confirm_build(free_cells[0], false))
	var built_tower = null
	for ch in tm.get_children():
		if is_instance_of(ch, turret_script) and ch.has_meta(&"build_cell") and ch.get_meta(&"build_cell") == free_cells[0]:
			built_tower = ch
			break
	assert(is_instance_valid(built_tower))
	assert(built_tower.lifecycle_phase == base_unit_cls.LifecyclePhase.CONSTRUCTED, "Tower under construction must remain CONSTRUCTED")
	assert(not bctx._units.has(built_tower.get_instance_id()), "Under-construction tower must not be in BattleContext")
	assert(skill_sys.auto_release_skill_command_container.size() == base_auto_cnt, "Under-construction tower must not register auto-skills")

	for _f in 90:
		await physics_frame
	assert(built_tower.lifecycle_phase == base_unit_cls.LifecyclePhase.ACTIVE, "Finished tower must become ACTIVE")
	assert(bctx._units.has(built_tower.get_instance_id()), "Finished tower must register in BattleContext")
	var smr_cls = load("res://System/skill_system/domain/SkillMetaResource.gd")
	for sk in built_tower.skill_map.values():
		if is_instance_valid(sk) and sk.auto_release:
			if sk.skill_meta_res != null and sk.skill_meta_res.attack_orb != null:
				assert(bool(built_tower.runtime._attack_orbs.get("skill:%s" % sk.id, {}).get("enabled", false)), "Finished tower orb auto_release must be enabled")
			elif (int(sk.effect_type) & int(smr_cls.SKILL_EFFECT_TYPE.BUILDING)) == 0:
				assert(skill_sys.auto_release_skill_command_container.has(sk.get_instance_id()), "Finished tower auto_release skill must be registered")

	# 8. Shift continuous build (2nd tower) & Interrupted construction (3rd tower)
	main.player_controller.set_money(main, 10000)
	build_skill.change_state(skill_cls.SKILL_STATE.Building_Indicate)
	await create_timer(0.15).timeout
	var money_pre_shift: int = main.player_controller.money
	assert(tm.confirm_build(free_cells[1], true))
	assert(main.player_controller.money < money_pre_shift)
	assert(tm.preview_ghost != null, "Shift build must keep preview ghost active")
	while not build_skill.cool_down_timer.is_stopped():
		await physics_frame
	var cell_3 := free_cells[2]
	if not tm.placement_reason(cell_3, build_skill.skill_meta_res.building_res).is_empty():
		for gc in tm.grid.get_used_cells():
			var sc: Vector3i = tm.world_to_subcell(tm.grid.to_global(tm.grid.map_to_local(gc))) - Vector3i(1, 0, 1)
			if tm.placement_reason(sc, build_skill.skill_meta_res.building_res).is_empty():
				cell_3 = sc
				break
	assert(tm.confirm_build(cell_3, false))
	var tower_interrupt = null
	for ch in tm.get_children():
		if is_instance_of(ch, turret_script) and ch.has_meta(&"build_cell") and ch.get_meta(&"build_cell") == cell_3:
			tower_interrupt = ch
			break
	assert(is_instance_valid(tower_interrupt))
	var occ_cells_3: Array = tower_interrupt.get_meta("build_cells")
	tower_interrupt.queue_free()
	await process_frame
	await process_frame
	for c3 in occ_cells_3:
		assert(not tm.occupied.has(c3), "Interrupted construction must release occupied cells")
	for _f in 90:
		await physics_frame

	# 9. Dynamic grant_skill & runtime auto_release toggle & orb toggle
	var dyn_meta = load("res://System/skill_system/resources/damage/frost_nova.tres")
	var dyn_sk = skill_sys.grant_skill(built_tower, dyn_meta)
	assert(is_instance_valid(dyn_sk) and dyn_sk.auto_release)
	assert(skill_sys.auto_release_skill_command_container.has(dyn_sk.get_instance_id()))
	dyn_sk.auto_release = false
	assert(not skill_sys.auto_release_skill_command_container.has(dyn_sk.get_instance_id()))
	dyn_sk.auto_release = true
	assert(skill_sys.auto_release_skill_command_container.has(dyn_sk.get_instance_id()))

	# 10. Death clears combat registration, auto-skills, and lifecycle_scope cleanly
	var bid: int = built_tower.get_instance_id()
	var death_sig_seen := [false]
	built_tower.logical_death.connect(func(_u): death_sig_seen[0] = true, CONNECT_ONE_SHOT)
	built_tower.do_logical_death("killed")
	assert(death_sig_seen[0] == true, "logical_death signal order preserved")
	assert(not bctx._units.has(bid), "Dead tower removed from BattleContext")
	assert(not skill_sys.auto_release_skill_command_container.has(dyn_sk.get_instance_id()), "Dead tower auto-skills cleared immediately")
	built_tower.get_parent().remove_child(built_tower)
	assert(built_tower.lifecycle_phase == base_unit_cls.LifecyclePhase.DISPOSED)
	assert(built_tower.lifecycle_scope.size() == 0)
	built_tower.queue_free()
	await process_frame

	# Clean exit
	lc.return_to_menu("index")
	for _f in 6:
		await process_frame
	main.queue_free()
	for _f in 4:
		await process_frame
	registry.clear_cache()

	print("ARCHITECTURE_LIFECYCLE_AND_CONTRACT_OK")
	quit(0)
