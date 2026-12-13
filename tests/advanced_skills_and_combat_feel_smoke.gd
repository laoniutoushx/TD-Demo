extends SceneTree

var _lvl: Node = null
var _cam: Camera3D = null
var _main_node: Node = null
var _sos: Node = null
var _sys_util: Node = null
var _bctx: Variant = null
var _bs: Variant = null
var _attr_svc: Variant = null
var _item_sys: Variant = null
var _registry: Variant = null
var _merge_svc: Variant = null
var _dmg_ctx_cls: Variant = null
var _dmg_res_cls: Variant = null
var _rts_picker_cls: Variant = null
var _battle_input_cls: Variant = null
var _enemy_res: Resource = null
var _sim_pointer := Vector2(500.0, 320.0)
var _capture_shots := false
var _shot_dir := "C:/Users/SuzumiyaHaruhi/.gemini/antigravity-cli/brain/14117ba9-cbfb-412f-8fbe-bbe965839bfc"


var _item_rng := RandomNumberGenerator.new()


func _init() -> void:
	_capture_shots = "--audit-screenshots" in OS.get_cmdline_user_args()
	call_deferred(&"_run")


func _read_pointer() -> Vector2:
	return _sim_pointer


func _run() -> void:
	root.size = Vector2i(1080, 768)
	var main_scene := load("res://Main.tscn") as PackedScene
	_main_node = main_scene.instantiate()
	root.add_child(_main_node)
	for _i in 4:
		await process_frame

	_sos = root.get_node_or_null(^"SOS")
	_sys_util = root.get_node_or_null(^"SystemUtil")
	_registry = load("res://System/combat/content_registry.gd")
	_merge_svc = load("res://System/item_system/item_merge_service.gd")
	_dmg_ctx_cls = load("res://System/damage_system/damage_ctx.gd")
	_dmg_res_cls = load("res://System/damage_system/damage_resolver.gd")
	_rts_picker_cls = load("res://Scripts/utils/RTSPicker.gd")
	_battle_input_cls = load("res://Scripts/utils/BattleInput.gd")

	var validator = load("res://System/combat/content_validator.gd")
	var diag = validator.scan_project(["res://Content"])
	assert(diag.is_ok(), "ContentValidator Content failed: %s" % str(diag.errors))
	var sdiag = validator.scan_project(["res://System/skill_system/resources"])
	assert(sdiag.is_ok(), "ContentValidator Skills failed: %s" % str(sdiag.errors))

	var lc = _sos.main.level_controller
	# Never reset a player slot for a smoke test.
	lc.save_service = load("res://System/save/save_profile_service.gd").new("res://.godot/advanced-skills-smoke")
	lc.save_service.create_or_reset_slot(3, "技能回归")
	seed(20260401)
	_item_rng.seed = 20260401
	load("res://System/combat/battle_context.gd").next_session_seed = 20260401
	_lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(_lvl))
	for _i in 6:
		await process_frame

	_main_node.cursor_policy.pointer_reader = _read_pointer
	_main_node.cursor_policy.invalidate_pointer_sample()
	root.focus_entered.emit()
	if _main_node.cursor_policy.world_input_blocked():
		var k := InputEventKey.new()
		k.keycode = KEY_F2
		k.pressed = true
		root.push_input(k, true)
		var ku := InputEventKey.new()
		ku.keycode = KEY_F2
		ku.pressed = false
		root.push_input(ku, true)
	await process_frame
	var rts_ctrl := _lvl.get_node_or_null(^"RTSController")
	if rts_ctrl != null:
		rts_ctrl.edge_scroll_enabled = false
	_cam = _lvl.get_node(^"RayPickerCamera") as Camera3D
	_bctx = _lvl.combat_context
	_bs = _bctx.resolve_buff_service()
	_attr_svc = _bctx._get_attribute_service()
	_item_sys = _sys_util.item_system
	_lvl.wave_manager.auto_start_waves = false
	_enemy_res = _lvl.wave_manager.wave_resources[0].enemy_spawner_resource[0].enemy_resource

	# Close opening draft and freeze preplaced units so arena stays clean
	_lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
	if not _bctx.draft.current_offer.is_empty():
		_bctx.draft.apply_card(_bctx.draft.current_offer[0], _bctx, _lvl.builder, _lvl.builder)
	_lvl.draft_overlay.close_draft()
	await process_frame
	if _bctx.blessing_draft_requested.is_connected(_lvl._on_blessing_draft_requested):
		_bctx.blessing_draft_requested.disconnect(_lvl._on_blessing_draft_requested)
	_bctx.draft.offer_queue.clear()
	_bctx.draft.current_offer.clear()
	_lvl.draft_overlay.visible = false
	if is_instance_valid(_lvl.builder):
		_lvl.builder.change_state(_lvl.builder.TurretState.FREEZEING)
	var init_bt := _lvl.get_node_or_null(^"InitialBuilderTower")
	if is_instance_valid(init_bt):
		if init_bt.has_method(&"change_state"):
			init_bt.change_state(init_bt.TurretState.FREEZEING)
		init_bt.global_position = Vector3(-40.0, 0.165, -40.0)

	await _test_damage_category_magic_res_and_spell_crit()
	await _test_mirror_image_and_illusion_isolation()
	await _test_time_lock_passive()
	await _test_multicast_passive_and_edge_cases()
	await _test_omnislash_and_cleanup()
	await _test_floating_text_merging_and_visuals()

	print("ADVANCED_SKILLS_AND_COMBAT_FEEL_OK")
	quit(0)


func _test_damage_category_magic_res_and_spell_crit() -> void:
	var caster := _spawn_tower(&"hun_yuan_magic", Vector3(12.0, 0.165, 2.0))
	caster.change_state(caster.TurretState.FREEZEING)
	caster.crit_chance = 0.0
	caster.spell_crit_chance = 0.0
	caster.magic_pen = 0.0
	var target := _spawn_enemy(Vector3(15.0, 0.165, 2.0), 5000.0)
	target.use_layered_defense = false
	target.magic_resistance = 0.50

	# 1. Universal magic resistance applies even when use_layered_defense == false
	var c_mag = _dmg_ctx_cls.new(caster, target, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
	var r_mag = _dmg_res_cls.resolve(c_mag, true, true)
	assert(is_equal_approx(r_mag.health_damage, 50.0), "Universal MR 50%% failed: %.2f" % r_mag.health_damage)

	# 2. Magic penetration reduces positive MR (eff_mr = 0.5 * (1 - 0.6) = 0.2 -> 80 dmg)
	caster.magic_pen = 0.60
	var c_pen = _dmg_ctx_cls.new(caster, target, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
	var r_pen = _dmg_res_cls.resolve(c_pen, true, true)
	assert(is_equal_approx(r_pen.health_damage, 80.0), "Magic pen 60%% vs 50%% MR failed: %.2f" % r_pen.health_damage)

	# 3. Magic penetration does NOT weaken negative MR amplification (-0.40 -> 140 dmg)
	target.magic_resistance = -0.40
	var c_neg = _dmg_ctx_cls.new(caster, target, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
	var r_neg = _dmg_res_cls.resolve(c_neg, true, true)
	assert(is_equal_approx(r_neg.health_damage, 140.0), "Negative MR amplification weakened: %.2f" % r_neg.health_damage)

	# 4. ignore_defense = true overrides even explicit MAGICAL/PHYSICAL & bypasses defense
	target.magic_resistance = 0.50
	caster.magic_pen = 0.0
	caster.spell_crit_chance = 0.0
	caster.spell_crit_multiplier = 2.0
	var c_ign = _dmg_ctx_cls.new(caster, target, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
	c_ign.damage_category = _dmg_ctx_cls.DamageCategory.MAGICAL
	c_ign.ignore_defense = true
	var r_ign = _dmg_res_cls.resolve(c_ign, true, true)
	assert(c_ign.bypasses_defense() and is_equal_approx(r_ign.health_damage, 100.0) and not r_ign.spell_critical, "ignore_defense priority failed: dmg=%.2f sc=%s" % [r_ign.health_damage, str(r_ign.spell_critical)])

	# 5. PURE category bypasses layered armor & MR
	target.use_layered_defense = true
	target.armor_amount = 40.0
	target.armor_shell_remaining = 0.0
	var c_pure = _dmg_ctx_cls.new(caster, target, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
	c_pure.damage_category = _dmg_ctx_cls.DamageCategory.PURE
	var r_pure = _dmg_res_cls.resolve(c_pure, true, true)
	assert(is_equal_approx(r_pure.health_damage, 100.0) and not r_pure.spell_critical, "PURE damage failed: %.2f" % r_pure.health_damage)

	# 6. PHYSICAL skill uses armor + crit_chance (not spell_crit_chance)
	caster.crit_chance = 0.0
	caster.spell_crit_chance = 1.0
	var c_phys = _dmg_ctx_cls.new(caster, target, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
	c_phys.damage_category = _dmg_ctx_cls.DamageCategory.PHYSICAL
	c_phys.can_crit = true
	var r_phys = _dmg_res_cls.resolve(c_phys, true, true)
	var expected_wc3_40 := 100.0 / (1.0 + 0.06 * 40.0)
	assert(is_equal_approx(r_phys.health_damage, expected_wc3_40) and not r_phys.spell_critical and not r_phys.critical, "PHYSICAL skill armor/crit isolation failed: %.2f" % r_phys.health_damage)

	# 7. Forced crit (DamageType.CRITICAL) & guaranteed crit round preserved on layered defense
	caster.runtime.register_guaranteed_crit_interval("test_gc", 1)
	caster.runtime.record_primary_attack_round("uid_gc")
	assert(caster.runtime.is_guaranteed_crit_round("uid_gc"))
	caster.runtime.unregister_guaranteed_crit_interval("test_gc")
	var c_fc = _dmg_ctx_cls.new(caster, target, 100.0, _dmg_ctx_cls.DamageType.CRITICAL, _dmg_ctx_cls.DamageSourceType.UNIT)
	var r_fc = _dmg_res_cls.resolve(c_fc, true, true)
	assert(r_fc.critical and not r_fc.spell_critical and is_equal_approx(r_fc.health_damage, expected_wc3_40), "Forced crit failed")

	# 8. Spell Crit triggers on MAGICAL skills (including legacy mage skills!) when spell_crit_chance == 1.0
	target.use_layered_defense = false
	target.magic_resistance = 0.0
	caster.spell_crit_chance = 1.0
	caster.spell_crit_multiplier = 2.0
	var c_sc = _dmg_ctx_cls.new(caster, target, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
	var r_sc = _dmg_res_cls.resolve(c_sc, true, true)
	assert(r_sc.spell_critical and r_sc.critical and c_sc.damage_type == _dmg_ctx_cls.DamageType.SPELL_CRITICAL and is_equal_approx(r_sc.health_damage, 200.0), "Spell crit failed: dmg=%.2f type=%d" % [r_sc.health_damage, c_sc.damage_type])

	# 9. Verify all 3 new affixes equip/unequip cleanly
	caster.spell_crit_chance = 0.0; caster.base_spell_crit_chance = 0.0
	_bs.attribute_service.recalculate(caster, &"spell_crit_chance")
	caster.spell_crit_multiplier = 1.5; caster.base_spell_crit_multiplier = 1.5
	caster.magic_pen = 0.0; caster.base_magic_pen = 0.0
	for attr_k in [&"spell_crit_chance", &"spell_crit_multiplier", &"magic_pen"]:
		var ir = _merge_svc.generate_random_item(2, _item_rng, attr_k)
		var delta: float = float(ir.random_affixes[attr_k])
		var before_v: float = float(caster.get(attr_k))
		var inst = _item_sys.grant_item(caster, ir)
		assert(inst != null and is_equal_approx(float(caster.get(attr_k)), before_v + delta), "New affix equip failed: %s" % String(attr_k))
		_item_sys.remove_item_from_inventory(inst)
		assert(is_equal_approx(float(caster.get(attr_k)), before_v), "New affix unequip failed: %s" % String(attr_k))

	_despawn_unit(target)
	_despawn_unit(caster)
	print("  [PASS] Phase1: DamageCategory + Universal MR + MagicPen + SpellCrit + 3 Affixes")


func _test_mirror_image_and_illusion_isolation() -> void:
	var owner := _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	owner.change_state(owner.TurretState.FREEZEING)
	# Give owner BOTH an equipment item AND a blessing buff to verify zero stat double-counting!
	var eq_res = _merge_svc.generate_random_item(2, _item_rng, &"attack_value")
	var eq_inst = _item_sys.grant_item(owner, eq_res)
	var b_card = _registry.get_blessing(&"leizhenzi_arc")
	assert(b_card != null and _bctx.draft.apply_card(b_card, _bctx, null, _lvl.builder, true))
	var expected_clone_atk: float = owner.attack_value * 0.45
	var expected_clone_rng: float = owner.attack_range

	# Cast mirror_image via real Player UI
	await _cast_skill_via_player_ui(owner, "mirror_image", owner, owner.global_position, 0.2, true)
	var clones: Array = []
	for n in get_nodes_in_group("selectable_units"):
		if is_instance_valid(n) and n.get(&"is_illusion") == true and n.get(&"illusion_owner_id") == owner.get_instance_id():
			clones.append(n)
	assert(clones.size() == 2, "Expected 2 mirror clones, got %d" % clones.size())

	var c0: Node = clones[0]
	assert(c0.title.ends_with("·幻象"), "Illusion title missing marker: %s" % c0.title)
	assert(is_equal_approx(c0.max_mana, 0.0) and is_equal_approx(c0.mana, 0.0), "Illusion must have 0 mana")
	for skill in c0.skill_map.values():
		assert((int(skill.release_type) & 32) != 0, "Illusion must have no active skills")
	assert(is_equal_approx(c0.attack_value, expected_clone_atk), "Illusion attack double-counted! got=%.2f exp=%.2f" % [c0.attack_value, expected_clone_atk])
	assert(is_equal_approx(c0.attack_range, expected_clone_rng), "Illusion range mismatch: got=%.2f exp=%.2f" % [c0.attack_range, expected_clone_rng])

	# Visual distinction check: phantom material override on solid mesh
	var has_phantom_mat := false
	for m in c0.find_children("*", "MeshInstance3D", true, false):
		var mi := m as MeshInstance3D
		if mi != null and mi.material_override != null and str(mi.material_override.resource_path).ends_with("illusion_phantom_mat.tres"):
			has_phantom_mat = true
			break
	assert(has_phantom_mat, "Illusion must apply illusion_phantom_mat.tres")

	# Strict isolation checks
	var evo_svc = load("res://System/combat/tower_evolution_service.gd")
	assert(not evo_svc.evolve_star(c0, _attr_svc), "Illusion must not evolve_star")
	assert(not evo_svc.branch_attack_element(c0, 2), "Illusion must not branch element")
	assert(not evo_svc.devour_support_tower(owner, c0, _attr_svc, 0.4, false), "Illusion must not be devoured")
	assert(_item_sys.get_max_slots_for_unit(c0) == 0 and not _item_sys.can_grant_item(c0, eq_res), "Illusion must not equip items")
	var fake_res: Resource = owner.clazz.duplicate() as Resource
	fake_res.max_instance_count = 2
	assert(evo_svc.can_build_tower(fake_res, _bctx.get_active_allies() + [c0]), "Illusion must not count toward max_instance_count")

	# Select illusion via real click -> ActionBar must have 0 active skill slots and no evolution panel
	await _select_unit_via_click(c0)
	for slot in _lvl.action_bar.skill_bar.get_children():
		assert(slot.reference != null and slot.reference in c0.skill_map.values()
			and (int(slot.reference.release_type) & 32) != 0, "Illusion ActionBar exposed an active or unrelated skill")
	assert(not _lvl._evolution_hud.evolution_panel.visible, "Illusion must hide evolution panel")

	if _capture_shots:
		await process_frame
		await _save_screenshot("verify_adv_01_mirror_illusion.png")

	# Verify illusion kill credits owner (EXP + kill rule payload)
	var exp_before: float = owner.runtime.unit_exp
	var credited_src := [null]
	var k_rule := TriggerRuleDefinition.new()
	k_rule.rule_id = &"test_illu_kill_credit"
	k_rule.event_name = &"on_unit_killed"
	k_rule.scope = TriggerRuleDefinition.RuleScope.GLOBAL
	var k_lease: CombatTypes.Lease = _bctx.rules.register_rule(k_rule, owner, "ikc", func(p: CombatEventPayload) -> void:
		if p.meta.get("killed_by_illusion", false):
			credited_src[0] = p.source
	)
	var victim := _spawn_enemy(c0.global_position + Vector3(2.0, 0.0, 0.0), 8.0)
	await _drive_real_turret_attacks(c0, victim, 1)
	_bctx.triggers.advance()
	_bctx.rules.release(k_lease)
	assert(not victim.is_alive() and credited_src[0] == owner and owner.runtime.unit_exp > exp_before, "Illusion kill must credit owner")
	_despawn_unit(victim)

	# Recast replaces previous illusions cleanly
	var sk_mi = owner.skill_map["mirror_image"]
	sk_mi.cool_down_timer.stop(); sk_mi.change_state(sk_mi.SKILL_STATE.Idle)
	owner.mana = owner.max_mana
	await _cast_skill_via_player_ui(owner, "mirror_image", owner, owner.global_position, 0.2, false)
	await process_frame
	var clones_after_recast := 0
	for n in get_nodes_in_group("selectable_units"):
		if is_instance_valid(n) and n.get(&"is_illusion") == true and n.get(&"illusion_owner_id") == owner.get_instance_id() and n.is_alive():
			clones_after_recast += 1
	assert(clones_after_recast == 2, "Recast must replace old clones cleanly, got %d" % clones_after_recast)

	# Expiry / owner cleanup removes all clones
	_bctx.advance(13.0, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	var clones_after_exp := 0
	for n in get_nodes_in_group("selectable_units"):
		if is_instance_valid(n) and n.get(&"is_illusion") == true and n.get(&"illusion_owner_id") == owner.get_instance_id():
			clones_after_exp += 1
	assert(clones_after_exp == 0, "Expired illusions must be cleaned up, left=%d" % clones_after_exp)

	_item_sys.remove_item_from_inventory(eq_inst)
	_despawn_unit(owner)
	print("  [PASS] Phase2-S2: Mirror Image + Snapshot + Kill Credit + Isolation + Cleanup")


func _test_time_lock_passive() -> void:
	var t := _spawn_tower(&"chrono_warden", Vector3(12.0, 0.165, 2.0))
	assert(t.skill_map.has("time_lock"), "chrono_warden missing time_lock")
	var e := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1500.0)

	# Negative check: force proc = false
	t.set_meta(&"_time_lock_force_proc", false)
	await _drive_real_turret_attacks(t, e, 1)
	_bctx.advance(0.25, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(not _bs.has_active_group(e, &"stun"), "time_lock must not stun when not procced")

	# Positive check: force proc = true -> violet phantom spawns, strikes after 0.16s, applies stun, and cleans up
	t.set_meta(&"_time_lock_force_proc", true)
	var hp_pre: float = e.health
	await _drive_real_turret_attacks(t, e, 1)
	var phantom_found := _lvl.find_child("TimeLockPhantom", true, false) != null
	assert(phantom_found, "TimeLockPhantom visual node should spawn on proc")
	_bctx.advance(0.20, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(_bs.has_active_group(e, &"stun") and not _bctx._get_control_service().is_allowed(e, &"CanMove"), "time_lock stun failed")
	assert(e.health < hp_pre - t.attack_value, "time_lock bonus strike missing")
	_bctx.advance(0.35, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(_lvl.find_child("TimeLockPhantom", true, false) == null, "TimeLockPhantom leaked after lifetime")

	_despawn_unit(e)
	_despawn_unit(t)
	print("  [PASS] Phase2-S3: Time Lock Passive + Violet Phantom + Stun + Cleanup")


func _test_multicast_passive_and_edge_cases() -> void:
	# 1. Verify cumulative single-roll probability distribution (4x=15%, 3x=15%, 2x=45%, 1x=25%)
	var mc_script = load("res://System/combat/effects/multicast_effect.gd")
	var mc_eff = mc_script.new()
	var mc_rt = mc_eff.create_runtime(ExecutionContext.create_for_cast(1, 1, null))
	var dummy := Node.new()
	var counts := {1: 0, 2: 0, 3: 0, 4: 0}
	for _i in 600:
		var c: int = mc_rt._roll_total_casts(dummy)
		counts[c] = int(counts[c]) + 1
	dummy.free()
	assert(counts[1] > 90 and counts[2] > 180 and counts[3] > 40 and counts[4] > 40, "Multicast roll distribution skewed: %s" % str(counts))

	# 2. Real UI cast on hun_yuan_magic with forced 3x multicast
	var t := _spawn_tower(&"hun_yuan_magic", Vector3(12.0, 0.165, 2.0))
	t.change_state(t.TurretState.FREEZEING)
	assert(t.skill_map.has("multicast"), "hun_yuan_magic missing multicast")
	t.set_meta(&"_multicast_force_count", 3)

	var e1 := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	var e2 := _spawn_enemy(Vector3(15.5, 0.165, 2.0), 5000.0)
	var sk = t.skill_map["fire_rain"]
	var mana0: float = t.mana
	var cast_count := [0]
	var orig_rel_id: int = sk.skill_context.release_id
	t.spell_crit_chance = 1.0 # Showcase spell crit + multicast merging in screenshots!
	t.spell_crit_multiplier = 2.0
	await _cast_skill_via_player_ui(t, "fire_rain", null, e1.global_position, 0.15, true)
	assert(t.mana <= mana0 - sk.mana_cost + 1.0, "Initial cast must deduct mana once")
	var hp_after_1: float = e1.health

	# Advance through 2 multicast repeats (0.42s * 2) and verify no extra mana deducted & no recursion
	var mana_mid: float = t.mana
	_bctx.advance(0.95, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(t.mana >= mana_mid - 0.01, "Multicast echoes must cost 0 mana")
	assert(e1.health < hp_after_1 - 50.0, "Multicast echoes must deal extra damage")
	assert(sk.skill_context.release_id == orig_rel_id + 1, "Multicast must not increment release_id or reset cooldown")

	if _capture_shots:
		await process_frame
		await _save_screenshot("verify_adv_02_multicast_floating_dmg.png")

	# 3. Dead-target retarget + no-target safe skip
	var sk_tc = t.skill_map["thunder_chain"]
	sk_tc.cool_down_timer.stop(); sk_tc.change_state(sk_tc.SKILL_STATE.Idle)
	t.mana = t.max_mana
	t.set_meta(&"_multicast_force_count", 2)
	var e_fragile := _spawn_enemy(Vector3(14.0, 0.165, 2.0), 5.0)
	await _cast_skill_via_player_ui(t, "thunder_chain", e_fragile, e_fragile.global_position, 0.05, false)
	_despawn_unit(e_fragile)
	_despawn_unit(e1)
	var hp_e2_pre: float = e2.health
	_bctx.advance(0.55, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(e2.health < hp_e2_pre, "Multicast must retarget alive enemy when original dies")

	# No target in range: remove e2 -> repeat skips cleanly without error
	_despawn_unit(e2)
	sk_tc.cool_down_timer.stop(); sk_tc.change_state(sk_tc.SKILL_STATE.Idle)
	t.mana = t.max_mana
	var e_temp := _spawn_enemy(Vector3(14.0, 0.165, 2.0), 5000.0)
	await _cast_skill_via_player_ui(t, "thunder_chain", e_temp, e_temp.global_position, 0.05, false)
	_despawn_unit(e_temp)
	_bctx.advance(0.55, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame

	# 4. Session reset / cancel_all aborts pending repeats cleanly
	sk_tc.cool_down_timer.stop(); sk_tc.change_state(sk_tc.SKILL_STATE.Idle)
	t.mana = t.max_mana
	var e_sr := _spawn_enemy(Vector3(14.0, 0.165, 2.0), 5000.0)
	await _cast_skill_via_player_ui(t, "thunder_chain", e_sr, e_sr.global_position, 0.05, false)
	_sys_util.skill_system.combat_ticker.cancel_all(&"session_reset")
	var hp_sr: float = e_sr.health
	_bctx.advance(1.0, _sys_util.skill_system.combat_ticker, _bs)
	assert(is_equal_approx(e_sr.health, hp_sr), "Cancelled multicast must not fire after session reset")
	_despawn_unit(e_sr)

	# 5. Caster exit aborts cleanly
	sk_tc.cool_down_timer.stop(); sk_tc.change_state(sk_tc.SKILL_STATE.Idle)
	t.mana = t.max_mana
	var e_ex := _spawn_enemy(Vector3(14.0, 0.165, 2.0), 5000.0)
	await _cast_skill_via_player_ui(t, "thunder_chain", e_ex, e_ex.global_position, 0.05, false)
	_despawn_unit(t)
	await process_frame
	_bctx.advance(1.0, _sys_util.skill_system.combat_ticker, _bs)
	_despawn_unit(e_ex)
	print("  [PASS] Phase2-S4: Multicast Probs + 0-Mana/CD Echo + Retarget + Safe Abort")


func _test_omnislash_and_cleanup() -> void:
	var t := _spawn_tower(&"shen_jiang_general", Vector3(12.0, 0.165, 2.0))
	t.change_state(t.TurretState.FREEZEING)
	assert(t.skill_map.has("omnislash"), "shen_jiang_general missing omnislash")
	var home_pos: Vector3 = t.global_position
	var e1 := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	var e2 := _spawn_enemy(Vector3(17.5, 0.165, 2.0), 5000.0)
	e1.use_layered_defense = false
	e2.use_layered_defense = false

	# 1. Real UI cast omnislash -> multi-slash across targets -> return home
	await _cast_skill_via_player_ui(t, "omnislash", e1, e1.global_position, 0.05, true)
	assert(_bs.has_active_group(t, &"omnislash_invuln"), "omnislash_invuln must be active during slashes")
	assert(t.global_position.distance_to(home_pos) > 0.5, "Tower must blink toward enemy during omnislash")
	_bctx.advance(3.5, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(t.global_position.distance_to(home_pos) < 0.01, "Omnislash must return tower to exact home_pos")
	assert(not _bs.has_active_group(t, &"omnislash_invuln") and _bctx._get_control_service().is_allowed(t, &"CanAttack"), "omnislash_invuln must unlock CanAttack on finish")
	assert(e1.health < 4700.0 and e2.health < 4700.0, "Omnislash must jump and slash multiple enemies: e1=%.1f e2=%.1f" % [e1.health, e2.health])
	assert(_lvl.find_child("OmnislashAfterimage", true, false) == null, "Omnislash afterimages leaked")

	# 2. Session reset / cancel_all mid-slash restores home_pos & unlocks CanAttack via unified _cleanup
	var sk = t.skill_map["omnislash"]
	sk.cool_down_timer.stop(); sk.change_state(sk.SKILL_STATE.Idle)
	t.mana = t.max_mana
	await _cast_skill_via_player_ui(t, "omnislash", e1, e1.global_position, 0.05, false)
	assert(_bs.has_active_group(t, &"omnislash_invuln"))
	_sys_util.skill_system.combat_ticker.cancel_all(&"session_reset")
	await process_frame
	assert(t.global_position.distance_to(home_pos) < 0.01, "cancel_all must restore home_pos")
	assert(not _bs.has_active_group(t, &"omnislash_invuln") and _bctx._get_control_service().is_allowed(t, &"CanAttack"), "cancel_all must clear omnislash_invuln")
	assert(_lvl.find_child("OmnislashAfterimage", true, false) == null, "cancel_all leaked afterimages")

	# 3. Caster exit mid-slash cleans up cleanly with 0 leaks
	sk.cool_down_timer.stop(); sk.change_state(sk.SKILL_STATE.Idle)
	t.mana = t.max_mana
	await _cast_skill_via_player_ui(t, "omnislash", e1, e1.global_position, 0.05, false)
	_despawn_unit(t)
	await process_frame
	_bctx.advance(0.5, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(_lvl.find_child("OmnislashAfterimage", true, false) == null, "Caster exit leaked afterimages")

	_despawn_unit(e1)
	_despawn_unit(e2)
	print("  [PASS] Phase2-S1: Omnislash UI Cast + Multi-Slash + Unified Cleanup")


func _test_floating_text_merging_and_visuals() -> void:
	var ft_sys = _sys_util.floating_text_system
	assert(is_instance_valid(ft_sys), "Missing FloatingTextSystem")
	ft_sys.reset_session()
	var target := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	var pos: Vector3 = target.global_position + Vector3(0.0, 1.5, 0.0)

	# 1. Rapid hits on same target & same channel merge into 1 node
	var n1 = ft_sys.spawn_damage(target, pos, 120.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageCategory.PHYSICAL)
	var n2 = ft_sys.spawn_damage(target, pos, 180.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageCategory.PHYSICAL)
	var n3 = ft_sys.spawn_damage(target, pos, 200.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageCategory.PHYSICAL)
	assert(n1 == n2 and n2 == n3, "Same-channel hits must merge into single FloatingText3D instance")
	assert(n1.hit_count == 3 and is_equal_approx(n1.accumulated_value, 500.0), "Merged value/count wrong: %f / %d" % [n1.accumulated_value, n1.hit_count])
	assert(n1.label.text == "500 ×3", "Expected '500 ×3', got '%s'" % n1.label.text)
	assert(n1.label.no_depth_test and n1.label.outline_size >= 16, "FloatingText visual readability flags missing")

	# 2. Different channels (magic, phys_crit, spell_crit, pure) stay separate & fan-offset
	var n_mag = ft_sys.spawn_damage(target, pos, 250.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageCategory.MAGICAL)
	var n_sc = ft_sys.spawn_damage(target, pos, 600.0, _dmg_ctx_cls.DamageType.SPELL_CRITICAL, _dmg_ctx_cls.DamageCategory.MAGICAL)
	var n_pc = ft_sys.spawn_damage(target, pos, 450.0, _dmg_ctx_cls.DamageType.CRITICAL, _dmg_ctx_cls.DamageCategory.PHYSICAL)
	var n_pu = ft_sys.spawn_damage(target, pos, 300.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageCategory.PURE)
	assert(n_mag != n1 and n_sc != n_mag and n_pc != n_sc and n_pu != n_pc, "Distinct channels must not merge")
	assert("✦" in n_sc.label.text and "暴" in n_pc.label.text and "◆" in n_pu.label.text, "Channel prefixes missing: sc=%s pc=%s pu=%s" % [n_sc.label.text, n_pc.label.text, n_pu.label.text])
	assert(n_mag.global_position.distance_to(n1.global_position) > 0.1, "Fan anti-overlap offset missing")

	ft_sys.reset_session()
	assert(ft_sys._active_buckets.is_empty(), "reset_session must clear active buckets")
	_despawn_unit(target)
	print("  [PASS] Phase3: FloatingText Merge + 5 Channels + Readability + Pool Reset")


# =========================================================
# Helpers (Real Camera, Input, Player UI & Real Turret Combat)
# =========================================================
func _save_screenshot(filename: String) -> void:
	if DisplayServer.get_name() == "headless":
		return
	await process_frame
	var img := root.get_texture().get_image()
	if img != null:
		img.save_png(_shot_dir.path_join(filename))


func _frame_camera_on(world_pos: Vector3) -> void:
	var plane := Plane(Vector3.UP, world_pos.y)
	var desired_screen := Vector2(500.0, 320.0)
	var hit: Variant = plane.intersects_ray(_cam.project_ray_origin(desired_screen), _cam.project_ray_normal(desired_screen))
	if hit != null:
		var delta: Vector3 = world_pos - (hit as Vector3)
		_cam.global_position += Vector3(delta.x, 0.0, delta.z)


func _motion(point: Vector2) -> void:
	_sim_pointer = point
	if is_instance_valid(_main_node):
		_main_node.cursor_policy.invalidate_pointer_sample()
	var ev := InputEventMouseMotion.new()
	ev.position = point
	root.push_input(ev, true)


func _button(point: Vector2, pressed: bool, idx: MouseButton = MOUSE_BUTTON_LEFT) -> void:
	_sim_pointer = point
	var ev := InputEventMouseButton.new()
	ev.position = point
	ev.button_index = idx
	ev.pressed = pressed
	root.push_input(ev, true)


func _click_screen(point: Vector2) -> void:
	_motion(point)
	_button(point, true, MOUSE_BUTTON_LEFT)
	_button(point, false, MOUSE_BUTTON_LEFT)


func _select_unit_via_click(unit: Node) -> void:
	_frame_camera_on(unit.global_position)
	if unit.has_method(&"refresh_selection_bounds"):
		unit.refresh_selection_bounds()
	await physics_frame
	await process_frame
	if is_instance_valid(_lvl.draft_overlay) and _lvl.draft_overlay.visible:
		_lvl.draft_overlay.visible = false
		await process_frame
	var aabb: AABB = _rts_picker_cls.get_unit_world_aabb(unit)
	var pt: Vector2 = _cam.unproject_position(aabb.get_center())
	assert(_battle_input_cls.pointer_available(root, pt), "Unit screen pos blocked/offscreen: %s" % str(pt))
	_click_screen(pt)
	await process_frame
	await process_frame
	assert(_lvl.action_bar.active_unit == unit, "Clicking unit did not select it in ActionBar")


func _cast_skill_via_player_ui(caster, skill_code: String, target_unit, target_pos: Vector3, advance_sec: float, check_mana_gate: bool = true) -> void:
	assert(caster.skill_map.has(skill_code), "Caster %s missing skill %s" % [caster.title, skill_code])
	await _select_unit_via_click(caster)
	var sk = caster.skill_map[skill_code]
	assert(is_instance_valid(sk.slot) and sk.slot.is_visible_in_tree(), "Skill %s missing visible ActionBar slot" % skill_code)

	if check_mana_gate and sk.mana_cost > 0.0:
		var release_before = sk.skill_context.release_id
		caster.mana = 0.0
		await process_frame
		await process_frame
		assert(sk._is_disabled, "Skill %s must be disabled at 0 mana" % skill_code)
		_click_screen(sk.slot.get_global_rect().get_center())
		await process_frame
		assert(sk.current_state in [sk.SKILL_STATE.Idle, sk.SKILL_STATE.Disabled] and sk.cool_down_timer.is_stopped() and sk.skill_context.release_id == release_before, "Disabled skill %s must not cast" % skill_code)
		caster.mana = caster.max_mana
		await process_frame
		await process_frame
		assert(not sk._is_disabled, "Skill %s must re-enable when mana restored" % skill_code)

	var mana_before: float = caster.mana
	_click_screen(sk.slot.get_global_rect().get_center())
	await process_frame

	if (int(sk.release_type) & 1) != 0:
		assert(sk.current_state == sk.SKILL_STATE.Targeted_Indicate and sk.mouse_click_check)
		_frame_camera_on(target_unit.global_position)
		if target_unit.has_method(&"refresh_selection_bounds"):
			target_unit.refresh_selection_bounds()
		await physics_frame
		var tgt_pt: Vector2 = _cam.unproject_position(_rts_picker_cls.get_unit_world_aabb(target_unit).get_center())
		assert(_battle_input_cls.pointer_available(root, tgt_pt, sk))
		_click_screen(tgt_pt)
		await process_frame
	elif (int(sk.release_type) & 16) != 0:
		assert(sk.current_state == sk.SKILL_STATE.Circle_Range_Indicate and sk.mouse_click_check)
		_frame_camera_on(target_pos)
		await process_frame
		var gnd_pt: Vector2 = _cam.unproject_position(target_pos)
		assert(_battle_input_cls.pointer_available(root, gnd_pt, sk))
		_click_screen(gnd_pt)
		await process_frame

	if sk.mana_cost > 0.0:
		assert(caster.mana <= mana_before - sk.mana_cost + 1.0, "Mana not deducted for %s" % skill_code)
	assert(not sk.cool_down_timer.is_stopped(), "Cooldown timer not started for %s" % skill_code)
	var steps := maxi(1, int(ceilf(advance_sec / 0.05)))
	for _s in steps:
		_bctx.advance(0.05, _sys_util.skill_system.combat_ticker, _bs)
		await process_frame


func _drive_real_turret_attacks(tower, target, hits_needed: int, max_frames: int = 420) -> int:
	var hit_counter := [0]
	var rule := TriggerRuleDefinition.new()
	rule.rule_id = StringName("adv_real_hit_%d" % Time.get_ticks_usec())
	rule.event_name = &"on_primary_hit"
	rule.scope = TriggerRuleDefinition.RuleScope.UNIT
	var lease: CombatTypes.Lease = _bctx.rules.register_rule(rule, tower, "adv_hit_cnt", func(p: CombatEventPayload) -> void:
		if p.target == target:
			hit_counter[0] += 1
	)
	for _f in max_frames:
		_bctx.triggers.advance()
		if (hit_counter[0] >= hits_needed or not is_instance_valid(target) or not target.is_alive()) and _sys_util.barrage_system._active_projectiles.is_empty():
			break
		await physics_frame
		_bctx.triggers.advance()
		await process_frame
	_bctx.triggers.advance()
	_bctx.rules.release(lease)
	if is_instance_valid(target) and target.is_alive():
		assert(hit_counter[0] >= hits_needed, "Real turret attacks timed out (%d/%d hits)" % [hit_counter[0], hits_needed])
	return hit_counter[0]


func _spawn_tower(tower_id: StringName, pos: Vector3) -> Node:
	var tres = _registry.get_tower(tower_id)
	assert(tres != null, "Missing tower resource: %s" % String(tower_id))
	var t = _sys_util.unit_system.create_unit(tres, 0)
	# Activation attempts an immediate cast during add_child. Block that
	# synchronous attempt, then disable automatic releases for this tower.
	var limit: int = _sys_util.skill_system.auto_release_step_limit
	_sys_util.skill_system.auto_release_step_limit = 0
	_lvl.turret_manager.add_child(t)
	_sys_util.skill_system.auto_release_step_limit = limit
	for ability in t.skill_map.values():
		if ability.skill_meta_res.attack_orb == null:
			ability.auto_release = false
			_sys_util.skill_system.sync_skill_auto_release(ability)
	t.global_position = pos
	t.player_group = 0
	t.change_state(t.TurretState.IDLE)
	t.turn_speed = 60.0
	t.base_attack_rate = 6.0
	t.attack_rate = 6.0
	t.mana = t.max_mana
	t.refresh_selection_bounds()
	_bctx.register_unit(t)
	return t


func _spawn_enemy(pos: Vector3, hp_val: float) -> Node:
	var e = _sys_util.unit_system.create_unit(_enemy_res, 1)
	_lvl.add_child(e)
	e.global_position = pos
	e.set_physics_process(false)
	e.player_group = 1
	e.max_health = hp_val
	e.base_max_health = hp_val
	e.health = hp_val
	e.refresh_selection_bounds()
	_bctx.register_unit(e)
	return e


func _despawn_unit(u: Node) -> void:
	if is_instance_valid(u):
		u.remove_from_group("enemy")
		u.remove_from_group("turret")
		u.remove_from_group("selectable_units")
		if "_is_logic_alive" in u:
			u._is_logic_alive = false
		_bs.clear_target(u.get_instance_id())
		u.queue_free()
