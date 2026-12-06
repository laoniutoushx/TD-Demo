extends SceneTree

const MAIN_SCENE_PATH := "res://Main.tscn"

var ContentReg: Variant
var ContentVal: Variant
var DmgCtx: Variant
var DmgRes: Variant
var ItemFmt: Variant
var ExecCtx: Variant

var _sos: Node
var _sys_util: Node
var _lvl: Node
var _bctx: Object
var _bs: Object
var _attr_svc: Object
var _ctrl_svc: Object
var _dmg_sys: Object


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	# 1. Boot Main & Stage 1 (autoloads ready)
	var main_scene: PackedScene = ResourceLoader.load(MAIN_SCENE_PATH)
	var main := main_scene.instantiate()
	root.add_child(main)
	for _i in 4:
		await process_frame

	_sos = root.get_node("SOS")
	_sys_util = root.get_node("SystemUtil")
	ContentReg = load("res://System/combat/content_registry.gd")
	ContentVal = load("res://System/combat/content_validator.gd")
	DmgCtx = load("res://System/damage_system/damage_ctx.gd")
	DmgRes = load("res://System/damage_system/damage_resolver.gd")
	ItemFmt = load("res://System/item_system/item_description_formatter.gd")
	ExecCtx = load("res://System/combat/execution_context.gd")

	# 2. ContentValidator gates
	var reg_diag: Variant = ContentReg.reload()
	assert((reg_diag is int and reg_diag == OK) or (reg_diag is Object and reg_diag.is_ok()), "ContentRegistry reload failed")
	var cv_c: Variant = ContentVal.scan_project(["res://Content"])
	assert(cv_c.is_ok(), "ContentValidator Content failed")
	var cv_s: Variant = ContentVal.scan_project(["res://System/skill_system/resources"])
	assert(cv_s.is_ok(), "ContentValidator Skills failed")

	var lc: Variant = _sos.main.level_controller
	lc.save_service.create_or_reset_slot(2, "数值平衡验收档")
	_lvl = lc.start_campaign_20(1)
	assert(is_instance_valid(_lvl), "start_campaign_20(1) failed")
	for _i in 4:
		await process_frame

	_bctx = _lvl.combat_context
	_bs = _bctx.resolve_buff_service()
	_attr_svc = _bs.attribute_service
	_ctrl_svc = _bctx._get_control_service()
	_dmg_sys = _sys_util.damage_system
	_lvl.wave_manager.auto_start_waves = false
	assert(_lvl != null and _bctx != null and _bs != null, "BattleContext not ready")

	# 3. Campaign & Hybrid Win/Loss checks
	var c1: Resource = ContentReg.get_campaign(&"stage_01_campaign_20")
	var c2: Resource = ContentReg.get_campaign(&"stage_02_embers_20")
	assert(c1 != null and int(c1.get(&"starting_gold")) == 240 and int(c1.get(&"base_life")) == 30 and int(c1.get(&"max_population")) == 55 and bool(c1.get(&"boss_loop_path")), "Stage 1 campaign config mismatch")
	assert(c2 != null and int(c2.get(&"starting_gold")) == 260 and int(c2.get(&"base_life")) == 30 and int(c2.get(&"max_population")) == 50 and bool(c2.get(&"boss_loop_path")), "Stage 2 campaign config mismatch")

	var wm: Node = _lvl.wave_manager
	var base_node: Node = get_first_node_in_group("base")
	assert(wm != null and is_instance_valid(base_node) and int(base_node.get(&"life")) == 30 and wm.boss_loop_path, "WaveManager Stage 1 life/loop mismatch")
	assert(is_equal_approx(float(_bctx.global_stats.get(&"wave_reward_base", 0.0)), 45.0) and is_equal_approx(float(_bctx.global_stats.get(&"wave_reward_per_wave", 0.0)), 7.0), "Wave clear gold escalation mismatch")

	var norm_leak : Variant = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 500.0)
	wm.register_enemy(norm_leak, 1)
	assert(not norm_leak.has_meta(&"loop_path"), "Normal enemy must NOT have loop_path")
	_despawn_unit(norm_leak)

	var boss_res: Resource = ResourceLoader.load("res://Content/bosses/skullcrusher.tres")
	var boss_leak : Variant = _spawn_enemy_from_res(boss_res, Vector3(15.0, 0.165, 0.0))
	wm.register_enemy(boss_leak, 5)
	assert(boss_leak.get_meta(&"loop_path") == true and boss_leak.is_alive(), "Boss with boss_loop_path must loop instead of damaging World Tree")
	_despawn_unit(boss_leak)

	# 4. 11 Towers stats, 4D leases & star-up
	var towers_dict: Dictionary = ContentReg.get_towers()
	assert(towers_dict.size() == 29, "Expected 29 towers")
	for tid in towers_dict.keys():
		var tres: Resource = towers_dict[tid]
		var spd: float = float(tres.get(&"attack_speed"))
		assert(spd >= 0.40 and spd <= 1.70, "Invalid tower attack_speed interval %s: %.2f" % [String(tid), spd])
	var t_xb : Variant = _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	assert(t_xb.attack_value > float(t_xb.clazz.get(&"attack_value")), "Initial 4D STR lease must apply on spawn")
	var atk_1star: float = t_xb.attack_value
	t_xb.runtime.star_level = 2
	t_xb.runtime.sync_attribute_leases(t_xb, _attr_svc)
	assert(t_xb.attack_value > atk_1star * 1.25, "2-star multiplier must boost attack_value")
	_despawn_unit(t_xb)

	# 5. Boss 4 defensive attributes + enemy gear zero-lease-leak
	var b_def : Variant = _spawn_enemy(Vector3(16.0, 0.165, 0.0), 10000.0)
	b_def.use_layered_defense = false
	b_def.crit_chance_resist = 0.25
	b_def.crit_damage_reduction = 0.25
	b_def.percent_hp_damage_resist = 0.60
	b_def.max_hit_hp_ratio = 0.05
	var atk_u : Variant = _spawn_tower(&"zhu_xian_crossbow", Vector3(10.0, 0.165, 2.0))
	atk_u.change_state(atk_u.TurretState.FREEZEING)
	atk_u.crit_chance = 0.25
	atk_u.crit_multiplier = 2.6
	var ctx_cc: Variant = DmgCtx.new(atk_u, b_def, 100.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.UNIT)
	DmgRes.roll_source_critical(ctx_cc)
	assert(ctx_cc.damage_type != DmgCtx.DamageType.CRITICAL, "crit_chance_resist=0.25 must negate 0.25 crit_chance")
	atk_u.crit_chance = 1.25
	var ctx_gcrit: Variant = DmgCtx.new(atk_u, b_def, 100.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.UNIT)
	DmgRes.roll_source_critical(ctx_gcrit)
	var res_gcrit: Variant = DmgRes.resolve(ctx_gcrit, false, false)
	assert(res_gcrit.critical and is_equal_approx(res_gcrit.health_damage, 100.0 * (1.0 + (2.6 - 1.0) * 0.75)), "crit_damage_reduction math mismatch: %.2f" % res_gcrit.health_damage)

	b_def.max_hit_hp_ratio = 0.0
	b_def.percent_hp_damage_resist = 0.0
	var pct_eff: Variant = load("res://System/combat/effects/damage_effect.gd").new()
	pct_eff.damage_multiplier = 0.0; pct_eff.target_max_hp_ratio = 0.10; pct_eff.ignore_defense = true; pct_eff.apply_source_modifiers = false
	var hp_pre_pct0: float = b_def.health
	_exec_effect(pct_eff, ExecCtx.create_for_cast(0, 0, atk_u, b_def, b_def.global_position))
	var dmg_no_pct_res: float = hp_pre_pct0 - b_def.health
	b_def.percent_hp_damage_resist = 0.60
	var hp_pre_pct1: float = b_def.health
	_exec_effect(pct_eff, ExecCtx.create_for_cast(0, 0, atk_u, b_def, b_def.global_position))
	var dmg_with_pct_res: float = hp_pre_pct1 - b_def.health
	assert(is_equal_approx(dmg_with_pct_res / maxf(dmg_no_pct_res, 0.001), 0.40), "percent_hp_damage_resist=0.60 must leave 40%% dmg, got %.3f" % (dmg_with_pct_res / maxf(dmg_no_pct_res, 0.001)))
	b_def.max_hit_hp_ratio = 0.05

	var ctx_cap: Variant = DmgCtx.new(atk_u, b_def, 5000.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.SKILL)
	ctx_cap.damage_category = DmgCtx.DamageCategory.PURE
	var res_cap: Variant = DmgRes.resolve(ctx_cap, false, true)
	assert(is_equal_approx(res_cap.health_damage, 500.0), "max_hit_hp_ratio=0.05 on 10k HP must cap at 500, got %.1f" % res_cap.health_damage)
	_despawn_unit(b_def)

	var gear_boss : Variant = _spawn_enemy_from_res(boss_res, Vector3(16.0, 0.165, 0.0))
	assert(gear_boss.item_map.size() >= 1, "Boss must equip enemy gear on spawn")
	var g_inst: Variant = gear_boss.item_map.values()[0]
	var g_desc: String = ItemFmt.format_item_bbcode(g_inst)
	assert(g_desc.contains("敌方单位专属") and g_desc.contains("仅可查看"), "Enemy gear must format read-only")
	var gid: int = gear_boss.get_instance_id()
	_despawn_unit(gear_boss)
	await process_frame
	assert(_attr_svc._target_leases.get(gid, {}).is_empty(), "Enemy gear must release all attribute leases on death")

	# 6. Skill 1: Physical Immune Disk
	var e_disk : Variant = _spawn_enemy(Vector3(16.0, 0.165, 0.0), 1000.0)
	e_disk.use_layered_defense = false
	_bs.acquire(ResourceLoader.load("res://Content/buffs/mechanics/physical_immune_disk.tres"), e_disk, e_disk)
	assert(e_disk.is_physical_immune(), "physical_immune_disk must set is_physical_immune()")
	var c_phys: Variant = DmgCtx.new(atk_u, e_disk, 200.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.UNIT)
	c_phys.damage_category = DmgCtx.DamageCategory.PHYSICAL
	var r_phys: Variant = DmgRes.resolve(c_phys, false, true)
	assert(r_phys.immune and r_phys.immune_reason == &"physical_immune" and is_zero_approx(r_phys.health_damage), "Disk must block PHYSICAL")
	var c_mag: Variant = DmgCtx.new(atk_u, e_disk, 200.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.SKILL)
	c_mag.damage_category = DmgCtx.DamageCategory.MAGICAL
	var r_mag: Variant = DmgRes.resolve(c_mag, false, true)
	assert(not r_mag.immune and r_mag.health_damage > 100.0, "Disk must pass MAGICAL")
	_bs.advance(4.2)
	assert(not e_disk.is_physical_immune(), "Disk must expire cleanly")
	# TARGET_ONLY (match_owner_role == 2) check: must only fire when owner is target
	var rule_def := TriggerRuleDefinition.new()
	rule_def.rule_id = &"test_target_only_disk"
	rule_def.event_name = &"on_damage_taken"
	rule_def.match_owner_role = 2
	var rule_eff := AcquireBuffEffect.new()
	rule_eff.buff_definition = ResourceLoader.load("res://Content/buffs/mechanics/physical_immune_disk_minor.tres")
	rule_def.effects.assign([rule_eff])
	var rule_bundle := ModifierBundle.new()
	rule_bundle.bundle_id = &"test_to_bundle"
	rule_bundle.trigger_rules.assign([rule_def])
	_bctx.apply_unit_bundle(rule_bundle, atk_u, "test_to")
	var to_ev := CombatEventPayload.new()
	to_ev.event_name = &"on_damage_taken"; to_ev.source = atk_u; to_ev.target = e_disk; to_ev.damage_ctx = DmgCtx.new(atk_u, e_disk, 50.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.UNIT)
	_bctx.rules.dispatch(to_ev, _bctx.triggers)
	assert(not atk_u.is_physical_immune() and not e_disk.is_physical_immune(), "TARGET_ONLY rule must NOT fire when owner is attacker")
	_despawn_unit(e_disk)

	# 7. Skill 2: Divine Invulnerability
	var e_inv : Variant = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	var e_other : Variant = _spawn_enemy(Vector3(15.5, 0.165, 2.0), 1000.0)
	atk_u.enemies[e_inv.get_instance_id()] = e_inv
	atk_u.enemies[e_other.get_instance_id()] = e_other
	atk_u.current_enemy = e_inv
	_bs.acquire(ResourceLoader.load("res://Content/buffs/mechanics/divine_invulnerability.tres"), e_inv, e_inv)
	assert(e_inv.is_invulnerable() and not e_inv.is_targetable() and not _ctrl_svc.is_allowed(e_inv, &"CanAttack"), "Invuln flags/CanAttack mismatch")
	atk_u._physics_process(0.016)
	assert(atk_u.current_enemy != e_inv, "Turret must drop lock on invulnerable target")
	var c_inv_pure: Variant = DmgCtx.new(atk_u, e_inv, 500.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.SKILL)
	c_inv_pure.damage_category = DmgCtx.DamageCategory.PURE
	var r_inv_pure: Variant = DmgRes.resolve(c_inv_pure, false, true)
	assert(r_inv_pure.immune and r_inv_pure.immune_reason == &"invulnerable", "Invuln must block PURE")
	_bs.acquire(ResourceLoader.load("res://Content/buffs/corrosive_armor_shred.tres"), atk_u, e_inv)
	assert(not _bs.has_active_group(e_inv, &"corrosive_shred"), "Invuln must block negative debuffs")
	_despawn_unit(e_inv); _despawn_unit(e_other)

	# 8. Skill 3: Magic Immune
	var e_mi : Variant = _spawn_enemy(Vector3(16.0, 0.165, 0.0), 1000.0)
	e_mi.use_layered_defense = false
	_bs.acquire(ResourceLoader.load("res://Content/buffs/mechanics/magic_immune.tres"), e_mi, e_mi)
	assert(e_mi.is_magic_immune() and not e_mi.is_targetable_by_magic(false) and e_mi.is_targetable_by_magic(true), "Magic immune targetability mismatch")
	var c_mi_mag: Variant = DmgCtx.new(atk_u, e_mi, 200.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.SKILL)
	c_mi_mag.damage_category = DmgCtx.DamageCategory.MAGICAL
	var r_mi_mag: Variant = DmgRes.resolve(c_mi_mag, false, true)
	assert(r_mi_mag.immune and r_mi_mag.immune_reason == &"magic_immune", "Magic immune must block normal MAGICAL")
	c_mi_mag.pierces_magic_immune = true
	var r_mi_pierce: Variant = DmgRes.resolve(c_mi_mag, false, true)
	assert(not r_mi_pierce.immune and r_mi_pierce.health_damage > 100.0, "Magic immune must allow pierces_magic_immune")
	_bs.acquire(ResourceLoader.load("res://Content/buffs/weak_curse_mark.tres"), atk_u, e_mi)
	assert(not _bs.has_active_group(e_mi, &"weak_curse"), "Magic immune must block normal debuffs")
	_despawn_unit(e_mi)

	# 9. Skill 4: Mana Shield (2 mana per 5 dmg, 70% absorb)
	var e_ms : Variant = _spawn_enemy(Vector3(16.0, 0.165, 0.0), 1000.0)
	e_ms.use_layered_defense = false
	e_ms.max_mana = 100.0
	e_ms.mana = 100.0
	e_ms.mana_recove_rate_factor = 10.0
	var ms_def := BuffDefinition.new()
	ms_def.buff_id = &"test_ms"; ms_def.group_id = &"mana_shield"; ms_def.duration = 10.0
	ms_def.mana_shield_absorb_ratio = 0.70; ms_def.mana_shield_mana_cost = 2.0; ms_def.mana_shield_damage_blocked = 5.0
	_bs.acquire(ms_def, e_ms, e_ms)
	var c_ms: Variant = DmgCtx.new(atk_u, e_ms, 100.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.SKILL)
	c_ms.damage_category = DmgCtx.DamageCategory.PURE
	var r_ms: Variant = DmgRes.resolve(c_ms, false, true)
	assert(is_equal_approx(r_ms.mana_shield_damage, 70.0) and is_equal_approx(r_ms.mana_consumed, 28.0) and is_equal_approx(r_ms.health_damage, 30.0), "Mana Shield math mismatch: blk=%.1f mp=%.1f hp=%.1f" % [r_ms.mana_shield_damage, r_ms.mana_consumed, r_ms.health_damage])
	e_ms._process(1.0)
	assert(e_ms.mana > 72.0, "Enemy._process() must regenerate enemy mana")
	_despawn_unit(e_ms)

	# 10. Skill 5: Attack Orb + Mana Cost + Mana Burn + OOM fallback + Toggle
	var t_orb : Variant = _spawn_tower(&"jiu_xiao_thunder", Vector3(12.0, 0.165, 2.0))
	t_orb.change_state(t_orb.TurretState.FREEZEING)
	var e_orb : Variant = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	e_orb.max_mana = 200.0
	e_orb.mana = 200.0
	var orb_sk: Variant = t_orb.skill_map.get("orb_mana_break")
	assert(orb_sk != null and t_orb.runtime.get_best_enabled_orb() != null, "jiu_xiao_thunder must register orb_mana_break")
	var mp0: float = t_orb.mana
	var emp0: float = e_orb.mana
	await _fire_scheduled_attack(t_orb, e_orb)
	assert(t_orb.mana < mp0, "orb_mana_break must consume caster mana")
	var orb_steps: int = 0
	while e_orb.mana >= emp0 and orb_steps < 60:
		await physics_frame
		orb_steps += 1
	assert(e_orb.mana < emp0, "orb_mana_break must burn target mana on hit")
	t_orb.mana = 0.0
	assert(t_orb.runtime.consume_orb_for_attack("test_oom", t_orb) == null, "OOM must not empower attack orb")
	var hp_pre_oom: float = e_orb.health
	await _fire_scheduled_attack(t_orb, e_orb)
	for _i in 20:
		await physics_frame
	assert(e_orb.health < hp_pre_oom, "OOM must seamlessly fall back to normal attack")
	t_orb.mana = t_orb.max_mana
	for ok in t_orb.runtime._attack_orbs.keys():
		t_orb.runtime.set_attack_orb_enabled(ok, false)
	var mp_off: float = t_orb.mana
	await _fire_scheduled_attack(t_orb, e_orb)
	assert(t_orb.mana >= mp_off and t_orb.runtime.get_best_enabled_orb() == null, "Toggled-off orb must not spend mana")
	_despawn_unit(t_orb); _despawn_unit(e_orb)

	# 11. Skill 6: Impale (line + v_offset knockup + stun)
	var t_imp : Variant = _spawn_tower(&"nan_ming_furnace", Vector3(12.0, 0.165, 2.0))
	t_imp.change_state(t_imp.TurretState.FREEZEING)
	var e_imp1 : Variant = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	var e_imp2 : Variant = _spawn_enemy(Vector3(18.0, 0.165, 2.0), 5000.0)
	var imp_eff: Variant = ResourceLoader.load("res://System/skill_system/resources/damage/impale_ability.tres").phases[0].sustained[0]
	var imp_ctx: Variant = ExecCtx.create_for_cast(0, 0, t_imp, e_imp1, e_imp1.global_position)
	var imp_rt: Variant = imp_eff.create_runtime(imp_ctx)
	imp_rt.start(imp_ctx)
	imp_rt.advance(0.15)
	assert(e_imp1.v_offset > 0.0 and e_imp2.v_offset > 0.0 and _bs.has_active_group(e_imp1, &"impale_stun"), "Impale must knock up line targets and stun")
	imp_rt.advance(1.0)
	assert(is_zero_approx(e_imp1.v_offset), "Impale must reset v_offset to 0 on landing")
	imp_rt.dispose()
	_despawn_unit(t_imp); _despawn_unit(e_imp1); _despawn_unit(e_imp2)

	# 12. Skill 7: Blade Storm (spin + restore + ticks + armor shred)
	var t_bs : Variant = _spawn_tower(&"shen_jiang_general", Vector3(12.0, 0.165, 2.0))
	t_bs.change_state(t_bs.TurretState.FREEZEING)
	var rot0: float = t_bs.turret_top.rotation.y if is_instance_valid(t_bs.turret_top) else t_bs.rotation.y
	var e_bs : Variant = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	var bs_eff: Variant = ResourceLoader.load("res://System/skill_system/resources/damage/blade_storm_ability.tres").phases[0].on_enter[0]
	var bs_ctx: Variant = ExecCtx.create_for_cast(0, 0, t_bs, null, t_bs.global_position)
	var bs_rt: Variant = bs_eff.create_runtime(bs_ctx)
	bs_rt.start(bs_ctx)
	bs_rt.advance(0.30)
	var rot_mid: float = t_bs.turret_top.rotation.y if is_instance_valid(t_bs.turret_top) else t_bs.rotation.y
	assert(not is_equal_approx(rot_mid, rot0) and e_bs.health < 5000.0 and _bs.has_active_group(e_bs, &"corrosive_shred"), "Blade Storm must spin, deal tick dmg & shred armor")
	bs_rt.dispose()
	var rot_end: float = t_bs.turret_top.rotation.y if is_instance_valid(t_bs.turret_top) else t_bs.rotation.y
	assert(is_equal_approx(rot_end, rot0), "Blade Storm must restore rotation on stop")
	_despawn_unit(t_bs); _despawn_unit(e_bs)

	# 13. Skill 8: Ghost Ship (delayed crash AoE + stun)
	var t_gs : Variant = _spawn_tower(&"zhen_yue_cannon", Vector3(12.0, 0.165, 2.0))
	t_gs.change_state(t_gs.TurretState.FREEZEING)
	var e_gs : Variant = _spawn_enemy(Vector3(16.0, 0.165, 2.0), 5000.0)
	var gs_eff: Variant = ResourceLoader.load("res://System/skill_system/resources/damage/ghost_ship_ability.tres").phases[0].sustained[0]
	var gs_ctx: Variant = ExecCtx.create_for_cast(0, 0, t_gs, null, e_gs.global_position)
	var gs_rt: Variant = gs_eff.create_runtime(gs_ctx)
	gs_rt.start(gs_ctx)
	gs_rt.advance(0.5)
	assert(is_equal_approx(e_gs.health, 5000.0), "Ghost Ship must not damage before arrival")
	gs_rt.advance(1.5)
	assert(e_gs.health < 5000.0 and _bs.has_active_group(e_gs, &"ghost_ship_stun"), "Ghost Ship must deal AoE dmg & stun on impact")
	gs_rt.dispose()
	_despawn_unit(t_gs); _despawn_unit(e_gs)

	# 14. Skills 9 & 10: Tidebringer & Cleave (forward fan cone + 5.0s cooldown)
	var e_front : Variant = _spawn_enemy(Vector3(16.0, 0.165, 2.0), 5000.0)
	var e_cone : Variant = _spawn_enemy(Vector3(16.5, 0.165, 3.0), 5000.0)
	var e_back : Variant = _spawn_enemy(Vector3(9.0, 0.165, 2.0), 5000.0)
	var tb_res: Resource = ResourceLoader.load("res://System/skill_system/resources/effect/tidebringer.tres")
	var tb_bundle: Variant = tb_res.get(&"modifier_bundle")
	_bctx.apply_unit_bundle(tb_bundle, atk_u, "test_tidebringer")
	var c_ev1 := CombatEventPayload.new()
	c_ev1.event_name = &"on_primary_hit"; c_ev1.source = atk_u; c_ev1.target = e_front
	c_ev1.damage_ctx = DmgCtx.new(atk_u, e_front, 100.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.UNIT)
	var c_res: Variant = DmgRes.DamageResult.new()
	c_res.health_damage = 100.0
	c_ev1.damage_result = c_res
	_bctx.rules.dispatch(c_ev1, _bctx.triggers)
	_bctx.advance(0.05, _sys_util.skill_system.combat_ticker, _bs)
	assert(e_cone.health < 5000.0 and is_equal_approx(e_back.health, 5000.0) and e_front.health < 5000.0, "Fan cleave must hit forward cone & primary bonus, ignore behind")
	var hp_cone_mid: float = e_cone.health
	_bctx.rules.dispatch(c_ev1, _bctx.triggers)
	_bctx.advance(0.05, _sys_util.skill_system.combat_ticker, _bs)
	assert(is_equal_approx(e_cone.health, hp_cone_mid), "Tidebringer 5.0s cooldown must block immediate second cleave")
	_despawn_unit(e_front); _despawn_unit(e_cone); _despawn_unit(e_back)

	# 15. Skill 11: Psi Blades (strict behind-target ray, PURE)
	var e_pb_main : Variant = _spawn_enemy(Vector3(14.0, 0.165, 2.0), 5000.0)
	var e_pb_behind : Variant = _spawn_enemy(Vector3(17.5, 0.165, 2.0), 5000.0)
	var e_pb_front : Variant = _spawn_enemy(Vector3(12.0, 0.165, 2.0), 5000.0)
	var e_pb_side : Variant = _spawn_enemy(Vector3(16.0, 0.165, 6.0), 5000.0)
	var pb_eff: Variant = load("res://System/combat/effects/line_pierce_spill_effect.gd").new()
	pb_eff.spill_length = 8.0; pb_eff.spill_width = 2.0; pb_eff.spill_damage_ratio = 1.0
	var pb_ev := CombatEventPayload.new()
	pb_ev.event_name = &"on_primary_hit"; pb_ev.source = atk_u; pb_ev.target = e_pb_main
	pb_ev.damage_ctx = DmgCtx.new(atk_u, e_pb_main, 120.0, DmgCtx.DamageType.NORMAL, DmgCtx.DamageSourceType.UNIT)
	var pb_res: Variant = DmgRes.DamageResult.new()
	pb_res.health_damage = 120.0
	pb_ev.damage_result = pb_res
	var pb_ctx: Variant = ExecCtx.create_for_cast(0, 0, atk_u, e_pb_main, e_pb_main.global_position)
	pb_ctx.source_snapshot["event_payload"] = pb_ev
	_exec_effect(pb_eff, pb_ctx)
	assert(e_pb_behind.health < 5000.0 and is_equal_approx(e_pb_front.health, 5000.0) and is_equal_approx(e_pb_side.health, 5000.0), "Psi Blades must only hit ray strictly behind primary target")
	_despawn_unit(e_pb_main); _despawn_unit(e_pb_behind); _despawn_unit(e_pb_front); _despawn_unit(e_pb_side)

	# 16. Skill 12: Distant Strike (隔山打牛 customizable multi-source formula)
	await process_frame
	var e_ds_main : Variant = _spawn_enemy(Vector3(14.0, 0.165, 2.0), 1000.0)
	var e_ds_near : Variant = _spawn_enemy(Vector3(16.0, 0.165, 2.0), 2000.0)
	e_ds_near.use_layered_defense = false
	atk_u.mana = 50.0; atk_u.max_mana = 120.0; atk_u.health = 200.0
	var ds_eff: Variant = load("res://System/combat/effects/custom_formula_random_strike_effect.gd").new()
	ds_eff.trigger_chance = 1.0; ds_eff.target_count = 1; ds_eff.search_radius = 10.0; ds_eff.damage_category = 3; ds_eff.can_spell_crit = false
	ds_eff.flat_damage = 10.0; ds_eff.source_attack_ratio = 0.5; ds_eff.source_str_ratio = 1.0; ds_eff.source_mana_ratio = 0.2; ds_eff.target_health_ratio = 0.05
	var expected_ds: float = (10.0 + atk_u.attack_value * 0.5 + atk_u.runtime.strength * 1.0 + 50.0 * 0.2 + 2000.0 * 0.05) * 0.45
	var ds_ctx: Variant = ExecCtx.create_for_cast(0, 0, atk_u, e_ds_main, e_ds_main.global_position)
	_exec_effect(ds_eff, ds_ctx)
	assert(2000.0 - e_ds_near.health >= expected_ds - 0.1, "Distant strike formula mismatch: got %.2f expected >= %.2f" % [2000.0 - e_ds_near.health, expected_ds])
	_despawn_unit(e_ds_main); _despawn_unit(e_ds_near)

	# 17. Stage 1 40-Wave Expansion & Mythic Bosses (W25/30/35/40)
	var s1_waves: Array = c1.get(&"waves")
	var s1_bosses: Array = c1.get(&"bosses")
	assert(s1_waves.size() == 40 and s1_bosses.size() == 8 and str(c1.get(&"title")).contains("40波"), "Stage 1 must have 40 waves & 8 bosses")
	assert(39 in _bctx.WAVE_BLESSING_TRIGGERS and _bctx.KILL_BLESSING_THRESHOLDS.size() == 24, "40-wave blessing milestones mismatch")
	for bid_hp in [
		[&"fenrir_devourer", 900000.0, 1, false],
		[&"jormungandr_serpent", 1800000.0, 1, true],
		[&"surtr_muspel_lord", 3400000.0, 1, true],
		[&"odin_allfather_true", 6400000.0, 2, true],
	]:
		var b_res: Resource = ResourceLoader.load("res://Content/bosses/%s.tres" % String(bid_hp[0]))
		var b_u: Variant = _spawn_enemy_from_res(b_res, Vector3(16.0, 0.165, 0.0))
		assert(b_u.max_health >= float(bid_hp[1]), "Boss %s max_health must NOT be clamped: %.1f" % [String(bid_hp[0]), b_u.max_health])
		assert(b_u.item_map.size() == int(bid_hp[2]), "Boss %s gear count mismatch: %d" % [String(bid_hp[0]), b_u.item_map.size()])
		if bool(bid_hp[3]):
			assert(_bs.has_active_group(b_u, &"mana_shield"), "Boss %s must start with mana_shield" % String(bid_hp[0]))
		var b_uid: int = b_u.get_instance_id()
		_despawn_unit(b_u)
		await process_frame
		assert(_attr_svc._target_leases.get(b_uid, {}).is_empty(), "Boss %s must release all leases on death" % String(bid_hp[0]))

	var lv_unit: Variant = _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	lv_unit.runtime.grant_exp(1000000.0)
	assert(lv_unit.runtime.unit_level == 25, "Tower max level must reach Lv.25, got %d" % lv_unit.runtime.unit_level)
	_despawn_unit(lv_unit)
	var growth_item: Variant = load("res://System/item_system/domain/Item.gd").new()
	growth_item.is_growth_equip = true
	growth_item.grant_equip_exp(1000000.0)
	assert(growth_item.equip_level == 15, "Growth item max level must reach Lv.15, got %d" % growth_item.equip_level)
	growth_item.free()
	var exhausted_offer: Array = _bctx.draft.roll_weighted_offer(4, 39, 2, {}, {})
	assert(not exhausted_offer.is_empty(), "Weighted offer at W39 must return cards")

	# 18. WC3 Min-Max Attack Damage Range
	for tid in towers_dict.keys():
		var tres: Resource = towers_dict[tid]
		var vmin: float = float(tres.get(&"attack_value_min"))
		var vmax: float = float(tres.get(&"attack_value_max"))
		var vmid: float = float(tres.get(&"attack_value"))
		assert(vmin > 0.0 and vmax > vmin and is_equal_approx((vmin + vmax) * 0.5, vmid), "Tower %s attack bounds mismatch: %.1f..%.1f vs %.1f" % [String(tid), vmin, vmax, vmid])

	var t_rng: Variant = _spawn_tower(&"zhen_yue_cannon", Vector3(12.0, 0.165, 2.0))
	t_rng.change_state(t_rng.TurretState.FREEZEING)
	t_rng.base_crit_chance = 0.0
	_attr_svc.recalculate(t_rng, &"crit_chance")
	t_rng.crit_chance = 0.0
	var b0: Vector2 = t_rng.get_attack_damage_bounds()
	assert(b0.y > b0.x + 10.0, "Cannon must have spread bounds, got %s" % str(b0))
	var flat_l: Variant = _attr_svc.acquire_modifier(t_rng, &"attack_value", CombatTypes.ModOp.FLAT_ADD, 50.0, &"test_rng_flat")
	var b1: Vector2 = t_rng.get_attack_damage_bounds()
	assert(is_equal_approx(b1.x, b0.x + 50.0) and is_equal_approx(b1.y, b0.y + 50.0), "FLAT_ADD must shift both bounds equally")
	var mult_l: Variant = _attr_svc.acquire_modifier(t_rng, &"attack_value", CombatTypes.ModOp.MULTIPLY, 2.0, &"test_rng_mult")
	var b2: Vector2 = t_rng.get_attack_damage_bounds()
	assert(is_equal_approx(b2.x, b1.x * 2.0) and is_equal_approx(b2.y, b1.y * 2.0), "MULTIPLY must scale both bounds equally")
	var e_rng: Variant = _spawn_enemy(Vector3(16.0, 0.165, 2.0), 100000.0)
	var min_seen := INF
	var max_seen := -INF
	for r_idx in range(60):
		var snap: Variant = _dmg_sys._create_attack_snapshot(t_rng, e_rng, "rng_%d" % r_idx, &"primary")
		assert(snap.damage >= b2.x - 0.01 and snap.damage <= b2.y + 0.01, "Rolled damage %.2f out of bounds [%.2f, %.2f]" % [snap.damage, b2.x, b2.y])
		min_seen = minf(min_seen, snap.damage)
		max_seen = maxf(max_seen, snap.damage)
	assert(max_seen > min_seen + 5.0, "60 attacks must produce random spread (min=%.1f max=%.1f)" % [min_seen, max_seen])
	_attr_svc.release(flat_l)
	_attr_svc.release(mult_l)
	_despawn_unit(e_rng)
	_despawn_unit(t_rng)

	# 19. Random Enemy Aura Carriers (Armor / Health / Speed / Regen / Resist)
	var enemy_auras: Array = ContentReg.get_enemy_auras()
	assert(enemy_auras.size() == 5, "Expected 5 enemy auras, got %d" % enemy_auras.size())
	assert(float(c1.get(&"enemy_aura_chance")) > 0.0 and int(c1.get(&"enemy_aura_min_wave")) == 2, "Stage 1 enemy aura config mismatch")

	var e_carrier: Variant = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	var e_near: Variant = _spawn_enemy(Vector3(17.0, 0.165, 0.0), 1000.0)
	var e_far: Variant = _spawn_enemy(Vector3(35.0, 0.165, 0.0), 1000.0)
	var t_near: Variant = _spawn_tower(&"zhu_xian_crossbow", Vector3(15.0, 0.165, 2.5))
	var base_arm: float = e_near.armor_amount
	var base_mhp: float = e_near.max_health
	var base_spd: float = e_near.move_speed
	var base_mr: float = e_near.magic_resistance
	var base_t_arm: float = t_near.armor_amount

	var armor_aura: Resource = ContentReg.get_enemy_aura(&"enemy_aura_armor")
	assert(wm.apply_enemy_aura_bundle(e_carrier, armor_aura, _lvl), "Failed to apply armor aura")
	await physics_frame; await physics_frame
	_bctx.advance(0.35, _sys_util.skill_system.combat_ticker, _bs)
	assert(e_near.armor_amount > base_arm + 15.0 and is_equal_approx(e_far.armor_amount, base_arm) and is_equal_approx(t_near.armor_amount, base_t_arm), "Armor aura must buff nearby ally enemy only")
	e_carrier.do_logical_death(&"killed")
	await process_frame
	assert(is_equal_approx(e_near.armor_amount, base_arm), "Armor aura must clear when carrier dies")
	e_carrier.queue_free()

	for aura_id in [&"enemy_aura_health", &"enemy_aura_speed", &"enemy_aura_regen", &"enemy_aura_resist"]:
		var ec: Variant = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
		var ab: Resource = ContentReg.get_enemy_aura(aura_id)
		wm.apply_enemy_aura_bundle(ec, ab, _lvl)
		await physics_frame; await physics_frame
		_bctx.advance(0.35, _sys_util.skill_system.combat_ticker, _bs)
		if aura_id == &"enemy_aura_health":
			assert(e_near.max_health > base_mhp * 1.25 and e_near.health > base_mhp * 1.25, "Health aura must boost max_health & current health")
		elif aura_id == &"enemy_aura_speed":
			assert(e_near.move_speed > base_spd * 1.20, "Speed aura must boost move_speed")
		elif aura_id == &"enemy_aura_regen":
			e_near.health = e_near.max_health * 0.5
			var hp_pre_reg: float = e_near.health
			e_near._process(1.0)
			assert(e_near.health > hp_pre_reg + 20.0, "Regen aura must heal ally enemy")
			e_near.burn_blocks_regen = true
			e_near.is_burning = true
			var hp_burn_reg: float = e_near.health
			e_near._process(1.0)
			assert(is_equal_approx(e_near.health, hp_burn_reg), "Burn must block regen aura when burn_blocks_regen is active")
			e_near.burn_blocks_regen = false
			e_near.is_burning = false
			e_near.health = e_near.max_health
		elif aura_id == &"enemy_aura_resist":
			assert(e_near.magic_resistance > base_mr + 0.15, "Resist aura must boost magic_resistance")
		ec.do_logical_death(&"killed")
		await process_frame
		ec.queue_free()

	var mix_aura_cnt := 0
	for _mi in range(50):
		var emix: Variant = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 500.0)
		wm.register_enemy(emix, 5)
		if emix.has_meta(&"enemy_aura_id"):
			mix_aura_cnt += 1
		_despawn_unit(emix)
	assert(mix_aura_cnt > 0 and mix_aura_cnt < 50, "Wave 5 must randomly mix aura carriers (got %d/50)" % mix_aura_cnt)
	for _w1i in range(10):
		var ew1: Variant = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 500.0)
		wm.register_enemy(ew1, 1)
		assert(not ew1.has_meta(&"enemy_aura_id"), "Wave 1 must NOT spawn aura carriers")
		_despawn_unit(ew1)
	var b_no_aura: Variant = _spawn_enemy_from_res(boss_res, Vector3(15.0, 0.165, 0.0))
	wm.register_enemy(b_no_aura, 5)
	assert(not b_no_aura.has_meta(&"enemy_aura_id"), "Boss must NOT roll random enemy aura")
	_despawn_unit(b_no_aura)
	_despawn_unit(e_near); _despawn_unit(e_far); _despawn_unit(t_near)

	_despawn_unit(atk_u)
	main.queue_free()
	await process_frame
	await process_frame
	load("res://System/combat/effects/area_effect_emitter.gd").clear_pool()
	print("NUMERICAL_BALANCE_AND_BOSS_DEFENSE_OK")
	quit(0)


func _spawn_tower(tid: StringName, pos: Vector3) -> Variant:
	var tres: Resource = ContentReg.get_towers()[tid]
	var t: Node3D = _sys_util.unit_system.create_unit(tres, 0) as Node3D
	_lvl.add_child(t)
	t.global_position = pos
	_bctx.register_unit(t)
	return t


func _spawn_enemy(pos: Vector3, hp: float) -> Variant:
	var wave: Resource = ResourceLoader.load("res://Content/waves/campaign_20/wave_01.tres")
	var eres: Resource = wave.enemy_spawner_resource[0].enemy_resource.duplicate()
	eres.max_health = hp
	var e: Node3D = _sys_util.unit_system.create_unit(eres, 1) as Node3D
	_lvl.add_child(e)
	e.global_position = pos
	_bctx.register_unit(e)
	return e


func _spawn_enemy_from_res(eres: Resource, pos: Vector3) -> Variant:
	var e: Node3D = _sys_util.unit_system.create_unit(eres, 1) as Node3D
	_lvl.add_child(e)
	e.global_position = pos
	_bctx.register_unit(e)
	return e


func _despawn_unit(u: Node) -> void:
	if is_instance_valid(u):
		if u.is_in_group("enemy"):
			u.remove_from_group("enemy")
		if _bs != null:
			_bs.clear_target(u.get_instance_id())
		if _attr_svc != null:
			_attr_svc.clear_target(u.get_instance_id())
		u.queue_free()

func _fire_scheduled_attack(src: Variant, tgt: Variant) -> void:
	_dmg_sys.action(src, tgt)
	for _i in 60:
		await physics_frame
		if _dmg_sys._scheduled_attacks.is_empty():
			break


func _exec_effect(eff: Variant, ctx: Variant) -> void:
	var rt: Variant = eff.create_runtime(ctx)
	if rt != null:
		rt.start(ctx)
		rt.dispose()
