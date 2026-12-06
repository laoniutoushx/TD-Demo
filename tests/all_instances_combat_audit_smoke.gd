extends SceneTree

var _battle_input_cls
var _rts_picker_cls

var _tested_buffs: Dictionary = {}
var _tested_blessings: Dictionary = {}
var _tested_affixes: Dictionary = {}
var _tested_legendaries: Dictionary = {}
var _tested_skills: Dictionary = {}
var _tested_resonances: Dictionary = {}

var _main_node: Node
var _lvl: Node
var _sos: Node
var _sys_util: Node
var _bctx
var _bs
var _attr_svc
var _registry
var _merge_svc
var _item_sys
var _dmg_ctx_cls
var _dmg_res_cls
var _enemy_res: Resource
var _baked_path
var _cam: Camera3D
var _initial_global_stats: Dictionary = {}
var _sim_pointer: Vector2 = Vector2(540.0, 384.0)
var _resonances_count: int = 0


func _init() -> void:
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
	_battle_input_cls = load("res://Scripts/utils/BattleInput.gd")
	_rts_picker_cls = load("res://Scripts/utils/RTSPicker.gd")

	var validator = load("res://System/combat/content_validator.gd")
	assert(validator.scan_project(["res://Content"]).is_ok(), "ContentValidator Content failed")
	assert(validator.scan_project(["res://System/skill_system/resources"]).is_ok(), "ContentValidator Skills failed")

	var lc = _sos.main.level_controller
	lc.save_service.create_or_reset_slot(2, "逐实例全量验收档")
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

	var path_node := _lvl.get_node_or_null(^"Path3D") as Path3D
	if path_node != null:
		_baked_path = load("res://System/movement/baked_path_data.gd").for_path3d(path_node)

	# Close opening draft cleanly and snapshot baseline global_stats
	_lvl.draft_overlay._cards_box.get_child(0).pressed.emit()
	if not _bctx.draft.current_offer.is_empty():
		var first_c = _bctx.draft.current_offer[0]
		_bctx.draft.apply_card(first_c, _bctx, _lvl.builder, _lvl.builder)
	_lvl.draft_overlay.close_draft()
	await process_frame
	if _bctx.blessing_draft_requested.is_connected(_lvl._on_blessing_draft_requested):
		_bctx.blessing_draft_requested.disconnect(_lvl._on_blessing_draft_requested)
	_bctx.draft.offer_queue.clear()
	_bctx.draft.current_offer.clear()
	_lvl.draft_overlay.visible = false
	_reset_installed_cards()
	_initial_global_stats = _bctx.global_stats.duplicate(true)
	if is_instance_valid(_lvl.builder):
		_lvl.builder.change_state(_lvl.builder.TurretState.FREEZEING)
	var init_bt := _lvl.get_node_or_null(^"InitialBuilderTower")
	if is_instance_valid(init_bt):
		if init_bt.has_method(&"change_state"):
			init_bt.change_state(init_bt.TurretState.FREEZEING)
		init_bt.global_position = Vector3(-40.0, 0.165, -40.0)

	# Run all 5 audit sections
	await _audit_all_11_buffs()
	await _audit_all_12_affixes()
	await _audit_all_13_legendaries()
	await _audit_all_12_tower_skills()
	await _audit_all_48_blessings_and_5_resonances()

	# Verify exact 100% coverage against project registries
	var buff_dir := DirAccess.open("res://Content/buffs")
	var disk_buffs: Array[StringName] = []
	buff_dir.list_dir_begin()
	var bf := buff_dir.get_next()
	while bf != "":
		if bf.ends_with(".tres"):
			disk_buffs.append(StringName(bf.get_basename()))
		bf = buff_dir.get_next()
	buff_dir.list_dir_end()
	assert(disk_buffs.size() == 13 and _tested_buffs.size() == 13, "Expected 13/13 buffs tested, got %d/%d" % [_tested_buffs.size(), disk_buffs.size()])
	for bid in disk_buffs:
		assert(_tested_buffs.has(bid), "Untested buff: %s" % String(bid))

	var all_blessings: Array = _registry.get_blessings()
	assert(all_blessings.size() == 48 and _tested_blessings.size() == 48, "Expected 48/48 blessings tested, got %d/%d" % [_tested_blessings.size(), all_blessings.size()])
	for card in all_blessings:
		assert(_tested_blessings.has(card.card_id), "Untested blessing: %s" % String(card.card_id))

	assert(_tested_affixes.size() == 15, "Expected 15/15 affixes tested, got %d" % _tested_affixes.size())

	var all_legs: Dictionary = _registry.get_legendary_item_recipes()
	assert(all_legs.size() == 13 and _tested_legendaries.size() == 13, "Expected 13/13 legendaries tested, got %d/%d" % [_tested_legendaries.size(), all_legs.size()])
	for rid in all_legs.keys():
		assert(_tested_legendaries.has(rid), "Untested legendary: %s" % String(rid))

	assert(_tested_skills.size() == 16, "Expected 16/16 tower skills tested, got %d" % _tested_skills.size())
	assert(_tested_resonances.size() == 5 and _resonances_count == 5, "Expected 5/5 resonances tested, got %d" % _tested_resonances.size())

	print("AUDIT_LEDGER buffs=%d/13 blessings=%d/48 affixes=%d/15 legendaries=%d/13 skills=%d/16 resonances=%d/5" % [
		_tested_buffs.size(), _tested_blessings.size(), _tested_affixes.size(), _tested_legendaries.size(), _tested_skills.size(), _tested_resonances.size()
	])

	await _main_node.level_controller.return_to_menu()
	_main_node.queue_free()
	await process_frame
	await process_frame
	_registry.clear_cache()
	print("ALL_INSTANCES_COMBAT_AUDIT_OK")
	quit(0)


# =========================================================
# 1. 11/11 Formal Buffs
# =========================================================
func _audit_all_11_buffs() -> void:
	var tower := _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	tower.change_state(tower.TurretState.FREEZEING)
	await process_frame

	# 1. blitz_mark (accum_damage >= 80 -> detonates 120 AoE + removes)
	var e := _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	_bs.acquire(ResourceLoader.load("res://Content/buffs/blitz_mark.tres"), tower, e)
	assert(_bs.has_active_group(e, &"blitz_mark"))
	_deal_pure(tower, e, 90.0)
	assert(not _bs.has_active_group(e, &"blitz_mark"), "blitz_mark must detonate & consume at >= 80 dmg")
	assert(e.health <= 800.0, "blitz_mark detonation AoE must deal ~120 extra dmg, hp=%.1f" % e.health)
	_mark_buff(&"blitz_mark")
	_despawn_unit(e)

	# 2. bloodlust_frenzy_buff (+10% attack_rate, +5% crit_chance per stack)
	var ar0: float = tower.attack_rate
	var cc_bf0: float = tower.crit_chance
	_bs.acquire(ResourceLoader.load("res://Content/buffs/bloodlust_frenzy_buff.tres"), tower, tower)
	assert(tower.attack_rate > ar0 and tower.crit_chance >= cc_bf0 + 0.04)
	_bs.remove_group(tower, &"bloodlust_frenzy")
	assert(is_equal_approx(tower.attack_rate, ar0))
	_mark_buff(&"bloodlust_frenzy_buff")

	# 3. chill_ten_stack (10 stacks -> winter_harvest pure burst + consume)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	var b_chill = ResourceLoader.load("res://Content/buffs/chill_ten_stack.tres")
	for _s in 10:
		_bs.acquire(b_chill, tower, e)
	assert(not _bs.has_active_group(e, &"chill_ten"), "chill_ten_stack must consume on 10 stacks")
	assert(e.health <= 840.0, "chill_ten_stack winter_harvest must deal >= 160 pure dmg, hp=%.1f" % e.health)
	_mark_buff(&"chill_ten_stack")
	_despawn_unit(e)

	# 4. corrosive_armor_shred (negative armor_amount -> physical amplification)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	e.use_layered_defense = true
	e.armor_amount = 0.0
	e.base_armor_amount = 0.0
	var b_corr = ResourceLoader.load("res://Content/buffs/corrosive_armor_shred.tres")
	_bs.acquire(b_corr, tower, e)
	_bs.acquire(b_corr, tower, e)
	assert(e.armor_amount <= -7.5, "corrosive_armor_shred armor_amount=%.2f" % e.armor_amount)
	var phys_dmg: float = _deal_phys(tower, e, 100.0)
	assert(phys_dmg > 120.0, "Negative armor must amplify physical damage, got %.1f" % phys_dmg)
	_mark_buff(&"corrosive_armor_shred")
	_despawn_unit(e)

	# 5. doom_execution_mark (on_expire_effects missing HP execute)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	e.health = 400.0
	_bs.acquire(ResourceLoader.load("res://Content/buffs/doom_execution_mark.tres"), tower, e)
	assert(e.damage_taken_mult >= 1.14)
	_bs.advance(2.6)
	assert(e.health < 250.0, "doom_execution_mark expiry must execute missing HP, hp=%.1f" % e.health)
	_mark_buff(&"doom_execution_mark")
	_despawn_unit(e)

	# 6. frostbite_shatter (4 stacks -> freeze_stun + shatter AoE)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	var b_frost = ResourceLoader.load("res://Content/buffs/frostbite_shatter.tres")
	for _s in 4:
		_bs.acquire(b_frost, tower, e)
	assert(not _bs.has_active_group(e, &"frostbite_shatter"))
	assert(_bs.has_active_group(e, &"frost_stun") and e.health <= 930.0, "frostbite_shatter failed: stun=%s hp=%.1f" % [str(_bs.has_active_group(e, &"frost_stun")), e.health])
	_mark_buff(&"frostbite_shatter")
	_despawn_unit(e)

	# 7. hangover_wine_poison (periodic pure poison tick)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	_bs.acquire(ResourceLoader.load("res://Content/buffs/hangover_wine_poison.tres"), tower, e)
	_bs.advance(0.65)
	assert(e.health < 995.0, "hangover_wine_poison must tick poison damage")
	_mark_buff(&"hangover_wine_poison")
	_despawn_unit(e)

	# 8. hitch_soul_link (30% damage echo across linked enemies)
	var e1 := _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	var e2 := _spawn_enemy(Vector3(17.0, 0.165, 0.0), 1000.0)
	var b_hitch = ResourceLoader.load("res://Content/buffs/hitch_soul_link.tres")
	_bs.acquire(b_hitch, tower, e1)
	_bs.acquire(b_hitch, tower, e2)
	_deal_pure(tower, e1, 100.0)
	assert(is_equal_approx(1000.0 - e2.health, 30.0), "hitch_soul_link 30%% echo failed, e2 hp=%.1f" % e2.health)
	_mark_buff(&"hitch_soul_link")
	_despawn_unit(e1)
	_despawn_unit(e2)

	# 9. plague_blight (periodic tick + death burst + spread)
	var e3 := _spawn_enemy(Vector3(15.0, 0.165, 0.0), 50.0)
	var e4 := _spawn_enemy(Vector3(16.0, 0.165, 0.0), 1000.0)
	_bs.acquire(ResourceLoader.load("res://Content/buffs/plague_blight.tres"), tower, e3)
	_bs.advance(0.85)
	assert(e3.health < 50.0, "plague_blight periodic tick failed")
	_deal_pure(tower, e3, 80.0)
	assert(not e3.is_alive() and e4.health < 980.0 and _bs.has_active_group(e4, &"plague_blight"), "plague_blight failed: e3_alive=%s e4_hp=%.1f has_plague=%s" % [str(e3.is_alive()), e4.health, str(_bs.has_active_group(e4, &"plague_blight"))])
	_mark_buff(&"plague_blight")
	_despawn_unit(e3)
	_despawn_unit(e4)

	# 10. silence_hex_seal (CanCast lock + -0.25 MR)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	e.use_layered_defense = true
	e.magic_resistance = 0.0
	e.base_magic_resistance = 0.0
	_bs.acquire(ResourceLoader.load("res://Content/buffs/silence_hex_seal.tres"), tower, e)
	assert(not _bctx._get_control_service().is_allowed(e, &"CanCast"))
	assert(e.magic_resistance <= -0.24)
	assert(_deal_skill(tower, e, 100.0) >= 124.0)
	_mark_buff(&"silence_hex_seal")
	_despawn_unit(e)

	# 11. weak_curse_mark (+0.22 taken + -0.18 MR)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	e.use_layered_defense = true
	e.magic_resistance = 0.0
	e.base_magic_resistance = 0.0
	_bs.acquire(ResourceLoader.load("res://Content/buffs/weak_curse_mark.tres"), tower, e)
	assert(e.damage_taken_mult >= 1.21 and e.magic_resistance <= -0.17)
	assert(_deal_skill(tower, e, 100.0) > 135.0)
	_mark_buff(&"weak_curse_mark")
	_despawn_unit(e)

	# 12. omnislash_invuln (CanAttack lock while active, restored when removed)
	_bs.acquire(ResourceLoader.load("res://Content/buffs/omnislash_invuln.tres"), tower, tower)
	assert(_bs.has_active_group(tower, &"omnislash_invuln") and not _bctx._get_control_service().is_allowed(tower, &"CanAttack"))
	_bs.remove_group(tower, &"omnislash_invuln")
	assert(not _bs.has_active_group(tower, &"omnislash_invuln") and _bctx._get_control_service().is_allowed(tower, &"CanAttack"))
	_mark_buff(&"omnislash_invuln")

	# 13. time_lock_stun (CanMove lock + group stun)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	_bs.acquire(ResourceLoader.load("res://Content/buffs/time_lock_stun.tres"), tower, e)
	assert(_bs.has_active_group(e, &"stun") and not _bctx._get_control_service().is_allowed(e, &"CanMove"))
	_mark_buff(&"time_lock_stun")
	_despawn_unit(e)

	_despawn_unit(tower)


# =========================================================
# 2. 12/12 Random Affixes (Stat Delta + Real Combat Behavior)
# =========================================================
func _audit_all_12_affixes() -> void:
	var tower := _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	tower.runtime.acquire_slot_lease("audit_affix", 3, true)
	tower.base_attack_value_min = tower.base_attack_value
	tower.base_attack_value_max = tower.base_attack_value
	_bs.attribute_service.recalculate(tower, &"attack_value")
	await process_frame

	var prop_map := {
		&"attack_value": "attack_value",
		&"attack_rate": "attack_rate",
		&"crit_chance": "crit_chance",
		&"crit_multiplier": "crit_multiplier",
		&"damage_dealt_mult": "damage_dealt_mult",
		&"shell_damage_mult": "shell_damage_mult",
		&"splash_radius": "splash_radius",
		&"boss_dmg": "boss_dmg",
		&"armor_pen": "armor_pen",
		&"cooldown_scale": "cooldown_scale",
		&"attack_range": "attack_range",
		&"bounce_times": "bounce_times",
		&"spell_crit_chance": "spell_crit_chance",
		&"spell_crit_multiplier": "spell_crit_multiplier",
		&"magic_pen": "magic_pen",
	}

	for entry in _merge_svc.AFFIX_POOL:
		var aid: StringName = entry["id"]
		var prop: String = prop_map[aid]
		if aid == &"attack_rate":
			tower.base_attack_rate = 1.4
			_bs.attribute_service.recalculate(tower, &"attack_rate")
		var before_val := float(tower.get(prop))
		var it = _merge_svc.generate_random_item(2, null, aid)
		it.code = "audit_affix_" + String(aid)

		# Baseline combat behavior BEFORE equipping
		var base_metric: float = 0.0
		if aid == &"attack_value" or aid == &"damage_dealt_mult":
			tower.base_crit_chance = 0.0
			_bs.attribute_service.recalculate(tower, &"crit_chance")
			var eb := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, eb, 1)
			base_metric = 1000.0 - eb.health
			_despawn_unit(eb)
		elif aid == &"attack_rate":
			var eb_ar := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, eb_ar, 1)
			base_metric = tower.attack_speed
			_despawn_unit(eb_ar)
		elif aid == &"crit_multiplier":
			tower.base_crit_chance = 0.85
			tower.crit_chance = 0.85
			var eb_cm := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 2000.0)
			base_metric = await _measure_next_real_crit_damage(tower, eb_cm)
			_despawn_unit(eb_cm)
		elif aid == &"shell_damage_mult":
			tower.base_crit_chance = 0.0
			tower.crit_chance = 0.0
			var eb_sh := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			eb_sh.use_layered_defense = true
			eb_sh.armor_shell_remaining = 500.0
			await _drive_real_turret_attacks(tower, eb_sh, 1)
			base_metric = 500.0 - eb_sh.armor_shell_remaining
			_despawn_unit(eb_sh)
		elif aid == &"boss_dmg":
			tower.base_crit_chance = 0.0
			tower.crit_chance = 0.0
			var eb_bo := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			var bclz = eb_bo.clazz.duplicate()
			bclz.is_boss = true
			eb_bo.clazz = bclz
			await _drive_real_turret_attacks(tower, eb_bo, 1)
			base_metric = 1000.0 - eb_bo.health
			_despawn_unit(eb_bo)
		elif aid == &"armor_pen":
			tower.base_crit_chance = 0.0
			tower.crit_chance = 0.0
			var eb_ap := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			eb_ap.use_layered_defense = true
			eb_ap.armor_amount = 20.0
			eb_ap.armor_shell_remaining = 0.0
			await _drive_real_turret_attacks(tower, eb_ap, 1)
			base_metric = 1000.0 - eb_ap.health
			_despawn_unit(eb_ap)
		elif aid == &"cooldown_scale":
			var sk_base = tower.skill_map["silence_seal"]
			var e_cd := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _cast_skill_via_player_ui(tower, "silence_seal", e_cd, e_cd.global_position, 0.1, false)
			base_metric = sk_base.cool_down_timer.wait_time
			sk_base.cool_down_timer.stop()
			sk_base.change_state(sk_base.SKILL_STATE.Idle)
			_despawn_unit(e_cd)
		elif aid == &"spell_crit_multiplier":
			tower.base_spell_crit_chance = 1.0
			tower.spell_crit_chance = 1.0
			var eb_scm := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			eb_scm.use_layered_defense = false
			eb_scm.magic_resistance = 0.0
			var c_scm0 = _dmg_ctx_cls.new(tower, eb_scm, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
			var r_scm0 = _dmg_res_cls.resolve(c_scm0, true, true)
			base_metric = r_scm0.health_damage
			_despawn_unit(eb_scm)
		elif aid == &"magic_pen":
			tower.base_spell_crit_chance = 0.0
			tower.spell_crit_chance = 0.0
			var eb_mp := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			eb_mp.use_layered_defense = false
			eb_mp.magic_resistance = 0.50
			var c_mp0 = _dmg_ctx_cls.new(tower, eb_mp, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
			var r_mp0 = _dmg_res_cls.resolve(c_mp0, true, true)
			base_metric = r_mp0.health_damage
			_despawn_unit(eb_mp)

		var inst = _item_sys.grant_item(tower, it)
		assert(inst != null, "Failed to grant affix item: " + String(aid))
		var after_val := float(tower.get(prop))
		if aid == &"cooldown_scale":
			assert(after_val < before_val, "Affix cooldown_scale must reduce cooldown_scale")
		else:
			assert(after_val > before_val, "Affix %s must increase %s (%.3f -> %.3f)" % [String(aid), prop, before_val, after_val])

		# Live combat behavior AFTER equipping
		if aid == &"attack_value" or aid == &"damage_dealt_mult":
			var ea := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, ea, 1)
			assert(1000.0 - ea.health > base_metric + 1.0, "Affix %s must increase real attack damage" % String(aid))
			_despawn_unit(ea)
		elif aid == &"attack_rate":
			assert(tower.attack_speed < base_metric, "Affix attack_rate must shorten real attack interval")
		elif aid == &"crit_chance":
			tower.base_crit_chance = 0.0
			var crits := 0
			var e_cc := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			for _r in 80:
				var cctx = _dmg_ctx_cls.new(tower, e_cc, 20.0)
				_dmg_res_cls.roll_source_critical(cctx)
				if cctx.damage_type == _dmg_ctx_cls.DamageType.CRITICAL:
					crits += 1
			assert(crits > 0, "Affix crit_chance must produce real crits")
			_despawn_unit(e_cc)
		elif aid == &"crit_multiplier":
			var ea_cm := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 2000.0)
			var crit_aft: float = await _measure_next_real_crit_damage(tower, ea_cm)
			assert(crit_aft > base_metric + 1.0, "Affix crit_multiplier must increase real crit damage (%.1f -> %.1f)" % [base_metric, crit_aft])
			_despawn_unit(ea_cm)
			tower.base_crit_chance = 0.0
			tower.crit_chance = 0.0
		elif aid == &"shell_damage_mult":
			var ea_sh := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			ea_sh.use_layered_defense = true
			ea_sh.armor_shell_remaining = 500.0
			await _drive_real_turret_attacks(tower, ea_sh, 1)
			assert(500.0 - ea_sh.armor_shell_remaining > base_metric + 1.0, "Affix shell_damage_mult must break more shell")
			_despawn_unit(ea_sh)
		elif aid == &"splash_radius":
			var e_sp1 := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await physics_frame; await physics_frame
			var e_sp2 := _spawn_enemy(Vector3(14.8, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, e_sp1, 1)
			assert(e_sp2.health < 1000.0, "Affix splash_radius must splash real damage to nearby enemy (e2_hp=%.1f)" % e_sp2.health)
			_despawn_unit(e_sp1); _despawn_unit(e_sp2)
		elif aid == &"boss_dmg":
			var ea_bo := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			var bclz2 = ea_bo.clazz.duplicate()
			bclz2.is_boss = true
			ea_bo.clazz = bclz2
			await _drive_real_turret_attacks(tower, ea_bo, 1)
			assert(1000.0 - ea_bo.health > base_metric + 1.0, "Affix boss_dmg must increase real boss damage")
			_despawn_unit(ea_bo)
		elif aid == &"armor_pen":
			var ea_ap := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			ea_ap.use_layered_defense = true
			ea_ap.armor_amount = 20.0
			ea_ap.armor_shell_remaining = 0.0
			await _drive_real_turret_attacks(tower, ea_ap, 1)
			assert(1000.0 - ea_ap.health > base_metric + 1.0, "Affix armor_pen must pierce armor in real attack")
			_despawn_unit(ea_ap)
		elif aid == &"cooldown_scale":
			var sk_aft = tower.skill_map["silence_seal"]
			var e_cd2 := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _cast_skill_via_player_ui(tower, "silence_seal", e_cd2, e_cd2.global_position, 0.1, false)
			assert(sk_aft.cool_down_timer.wait_time < base_metric, "Affix cooldown_scale must shorten UI skill cooldown")
			sk_aft.cool_down_timer.stop()
			sk_aft.change_state(sk_aft.SKILL_STATE.Idle)
			_despawn_unit(e_cd2)
		elif aid == &"attack_range":
			var far_pos: Vector3 = tower.global_position + Vector3(before_val + 0.6, 0.0, 0.0)
			var e_rng := _spawn_enemy(far_pos, 1000.0)
			await physics_frame; await physics_frame; await physics_frame
			assert(tower.enemies.has(e_rng.get_instance_id()), "Affix attack_range must bring out-of-range enemy into AttackingScope")
			await _drive_real_turret_attacks(tower, e_rng, 1)
			assert(e_rng.health < 1000.0, "Affix attack_range must let real attack damage extended target")
			_despawn_unit(e_rng)
		elif aid == &"bounce_times":
			var e_bn1 := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0, 20.0)
			var pos_bn_save: Vector3 = tower.global_position
			tower.global_position = e_bn1.global_position + Vector3(-2.5, 0.0, 0.0)
			await physics_frame; await physics_frame
			var e_bn2 := _spawn_enemy(Vector3(16.0, 0.165, 2.0), 1000.0, 18.5)
			await _drive_real_turret_attacks(tower, e_bn1, 1)
			tower.set_physics_process(false)
			for _bf in 60:
				if _sys_util.barrage_system._flights.is_empty():
					break
				await physics_frame
			tower.set_physics_process(true)
			await process_frame; await process_frame
			assert(e_bn2.health < 1000.0, "Affix bounce_times must bounce real projectile to nearby enemy")
			tower.global_position = pos_bn_save
			_despawn_unit(e_bn1); _despawn_unit(e_bn2)
		elif aid == &"spell_crit_chance":
			var sc_crits := 0
			var e_scc := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			for _r in 80:
				var cctx = _dmg_ctx_cls.new(tower, e_scc, 20.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
				_dmg_res_cls.roll_source_critical(cctx)
				if cctx.damage_type == _dmg_ctx_cls.DamageType.SPELL_CRITICAL:
					sc_crits += 1
			assert(sc_crits > 0, "Affix spell_crit_chance must produce real SPELL_CRITICAL rolls")
			_despawn_unit(e_scc)
		elif aid == &"spell_crit_multiplier":
			var ea_scm := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			ea_scm.use_layered_defense = false
			ea_scm.magic_resistance = 0.0
			var c_scm1 = _dmg_ctx_cls.new(tower, ea_scm, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
			var r_scm1 = _dmg_res_cls.resolve(c_scm1, true, true)
			assert(r_scm1.spell_critical and r_scm1.health_damage > base_metric + 1.0, "Affix spell_crit_multiplier must increase spell crit damage")
			_despawn_unit(ea_scm)
			tower.base_spell_crit_chance = 0.0
			tower.spell_crit_chance = 0.0
		elif aid == &"magic_pen":
			var ea_mp := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			ea_mp.use_layered_defense = false
			ea_mp.magic_resistance = 0.50
			var c_mp1 = _dmg_ctx_cls.new(tower, ea_mp, 100.0, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
			var r_mp1 = _dmg_res_cls.resolve(c_mp1, true, true)
			assert(r_mp1.health_damage > base_metric + 1.0, "Affix magic_pen must pierce magic_resistance")
			_despawn_unit(ea_mp)

		_item_sys.remove_item_from_inventory(inst)
		await process_frame
		assert(is_equal_approx(float(tower.get(prop)), before_val), "Removing affix %s must restore base stat" % String(aid))
		if aid == &"attack_rate":
			tower.base_attack_rate = 6.0
			tower.attack_rate = 6.0
		_tested_affixes[aid] = true
		print("  [PASS] Affix: %s" % String(aid))

	tower.runtime.release_slot_lease("audit_affix")
	_despawn_unit(tower)


# =========================================================
# 3. 13/13 Legendary Item Recipes (Driven by Real Turret Attacks)
# =========================================================
func _audit_all_13_legendaries() -> void:
	var tower := _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	var ally := _spawn_tower(&"tai_ji_stele", Vector3(8.0, 0.165, 2.0))
	ally.change_state(ally.TurretState.FREEZEING)
	tower.runtime.acquire_slot_lease("audit_leg", 3, true)
	await process_frame

	# 1. basher_mace (4th real primary hit stuns 1.2s + 120 pure; hits 1-3 must NOT stun)
	tower.runtime.attack_counter = 0
	var leg = _equip_legendary(tower, &"basher_mace")
	var e := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e, 3)
	assert(not _bs.has_active_group(e, &"frost_stun"), "basher_mace must NOT stun before 4th hit")
	await _drive_real_turret_attacks(tower, e, 1)
	assert(_bs.has_active_group(e, &"frost_stun") and e.health < 820.0, "basher_mace 4th real hit stun failed: stun=%s hp=%.1f" % [str(_bs.has_active_group(e, &"frost_stun")), e.health])
	_unequip_item(leg)
	_despawn_unit(e)
	_mark_leg(&"basher_mace")

	# 2. butterfly_blade (attack_range, attack_rate, crit_chance + hits extended-range enemy)
	var r0: float = tower.attack_range
	var ar0: float = tower.attack_rate
	var cc0: float = tower.crit_chance
	leg = _equip_legendary(tower, &"butterfly_blade")
	assert(tower.attack_range >= r0 + 1.9 and tower.attack_rate > ar0 + 0.3 and tower.crit_chance >= cc0 + 0.17)
	e = _spawn_enemy(tower.global_position + Vector3(r0 + 1.0, 0.0, 0.0), 1000.0)
	await _drive_real_turret_attacks(tower, e, 1)
	assert(e.health < 1000.0, "butterfly_blade must hit extended-range enemy")
	_unequip_item(leg)
	_despawn_unit(e)
	_mark_leg(&"butterfly_blade")

	# 3. daedalus_cannon (crit_multiplier + guaranteed crit every 4th real round)
	var cm0: float = tower.crit_multiplier
	tower.base_crit_chance = 0.0
	tower.crit_chance = 0.0
	tower.runtime.attack_counter = 0
	leg = _equip_legendary(tower, &"daedalus_cannon")
	assert(tower.crit_multiplier >= cm0 + 0.6)
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 2000.0)
	var daed_r4_crit := [false]
	var daed_log := []
	var daed_rule := TriggerRuleDefinition.new()
	daed_rule.rule_id = &"audit_daed_r4"
	daed_rule.event_name = &"on_damage_dealt"
	daed_rule.scope = TriggerRuleDefinition.RuleScope.UNIT
	var daed_lease: CombatTypes.Lease = _bctx.rules.register_rule(daed_rule, tower, "audit_daed", func(p: CombatEventPayload) -> void:
		if p.damage_ctx != null:
			daed_log.append([p.damage_ctx.attack_round, p.damage_ctx.damage_type, p.damage_ctx.damage])
			if p.damage_ctx.attack_round == 4 and p.damage_ctx.damage_type == _dmg_ctx_cls.DamageType.CRITICAL:
				daed_r4_crit[0] = true
	)
	await _drive_real_turret_attacks(tower, e, 4)
	_bctx.rules.release(daed_lease)
	assert(daed_r4_crit[0], "daedalus_cannon 4th real hit must guarantee crit: %s" % str(daed_log))
	_unequip_item(leg)
	_despawn_unit(e)
	_mark_leg(&"daedalus_cannon")

	# 4. eye_of_skadi (4 real hits -> frostbite_shatter -> frost_stun)
	tower.runtime.attack_counter = 0
	leg = _equip_legendary(tower, &"eye_of_skadi")
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e, 4)
	assert(_bs.has_active_group(e, &"frost_stun"), "eye_of_skadi 4 real hits shatter failed")
	_unequip_item(leg)
	_despawn_unit(e)
	_mark_leg(&"eye_of_skadi")

	# 5. hellfire_cannon (splash_radius + attack_value + real splash damage)
	var sp0: float = tower.splash_radius
	leg = _equip_legendary(tower, &"hellfire_cannon")
	assert(tower.splash_radius >= sp0 + 3.5)
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await physics_frame; await physics_frame
	var e_hf2 := _spawn_enemy(Vector3(15.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e, 1)
	assert(e_hf2.health < 1000.0, "hellfire_cannon real splash failed")
	_unequip_item(leg)
	_despawn_unit(e); _despawn_unit(e_hf2)
	_mark_leg(&"hellfire_cannon")

	# 6. mask_of_madness (real attack fires on_attack_fired -> bloodlust_frenzy on source)
	tower.base_attack_rate = 1.4
	tower.attack_rate = 1.4
	leg = _equip_legendary(tower, &"mask_of_madness")
	var ar_mom: float = tower.attack_rate
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e, 1)
	assert(_bs.has_active_group(tower, &"bloodlust_frenzy") and tower.attack_rate > ar_mom, "mask_of_madness real attack buff failed: has=%s ar=%.2f vs %.2f" % [str(_bs.has_active_group(tower, &"bloodlust_frenzy")), tower.attack_rate, ar_mom])
	_bs.remove_group(tower, &"bloodlust_frenzy")
	_unequip_item(leg)
	tower.base_attack_rate = 6.0
	tower.attack_rate = 6.0
	_despawn_unit(e)
	_mark_leg(&"mask_of_madness")

	# 7. mjollnir_hammer (4th real non-crit hit -> AoE; AND real crit -> AoE)
	tower.base_crit_chance = -1.0
	tower.runtime.attack_counter = 0
	leg = _equip_legendary(tower, &"mjollnir_hammer")
	tower.crit_chance = 0.0
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 2000.0)
	await physics_frame; await physics_frame
	var e_mj2 := _spawn_enemy(Vector3(15.2, 0.165, 2.0), 1000.0)
	var mj_r4_fired := [false]
	var mj_crit_fired := [false]
	var mj_conn := func(rid: StringName, _p: CombatEventPayload) -> void:
		if rid == &"r_leg_mjollnir_round": mj_r4_fired[0] = true
		elif rid == &"r_leg_mjollnir": mj_crit_fired[0] = true
	_bctx.rules.rule_triggered.connect(mj_conn)
	await _drive_real_turret_attacks(tower, e, 3)
	assert(not mj_r4_fired[0] and not mj_crit_fired[0], "mjollnir_hammer must NOT AoE before 4th non-crit hit")
	var hp_pre_mj4: float = e_mj2.health
	await _drive_real_turret_attacks(tower, e, 1)
	assert(mj_r4_fired[0] and e_mj2.health <= hp_pre_mj4 - 50.0, "mjollnir_hammer 4th real hit AoE failed: fired=%s e2_drop=%.1f" % [str(mj_r4_fired[0]), hp_pre_mj4 - e_mj2.health])
	_bctx.advance(0.6, _sys_util.skill_system.combat_ticker, _bs)
	tower.base_crit_chance = 1.0
	tower.crit_chance = 1.0
	var hp_mj_crit: float = e_mj2.health
	await _drive_real_turret_attacks(tower, e, 1)
	assert(mj_crit_fired[0] and e_mj2.health <= hp_mj_crit - 50.0, "mjollnir_hammer real crit AoE failed")
	_bctx.rules.rule_triggered.disconnect(mj_conn)
	tower.base_crit_chance = 0.0
	tower.crit_chance = 0.0
	_unequip_item(leg)
	_despawn_unit(e); _despawn_unit(e_mj2)
	_mark_leg(&"mjollnir_hammer")

	# 8. orb_of_corruption (armor_pen + corrosive_armor_shred on real hit)
	var ap0: float = tower.armor_pen
	leg = _equip_legendary(tower, &"orb_of_corruption")
	assert(tower.armor_pen >= ap0 + 0.45)
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e.armor_amount = 10.0
	e.base_armor_amount = 10.0
	await _drive_real_turret_attacks(tower, e, 1)
	assert(_bs.has_active_group(e, &"corrosive_shred") and e.armor_amount < 10.0, "orb_of_corruption real shred failed")
	_unequip_item(leg)
	_despawn_unit(e)
	_mark_leg(&"orb_of_corruption")

	# 9. refresher_orb (cooldown_scale -0.30 + real kill CDR AND real crit CDR)
	var cds0: float = tower.cooldown_scale
	leg = _equip_legendary(tower, &"refresher_orb")
	assert(tower.cooldown_scale < cds0 - 0.25)
	var sk = tower.skill_map["silence_seal"]
	sk.cool_down_timer.wait_time = 8.0
	sk.cool_down_timer.start(8.0)
	var e_kill := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 10.0)
	await _drive_real_turret_attacks(tower, e_kill, 1)
	assert(not e_kill.is_alive() and sk.cool_down_timer.time_left < 7.2, "refresher_orb real kill CDR failed: alive=%s time_left=%.3f" % [str(e_kill.is_alive()), sk.cool_down_timer.time_left])
	_despawn_unit(e_kill)
	_bctx.advance(0.65, _sys_util.skill_system.combat_ticker, _bs)
	sk.cool_down_timer.start(8.0)
	tower.base_crit_chance = 1.0
	tower.crit_chance = 1.0
	var e_ref := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_ref, 1)
	assert(sk.cool_down_timer.time_left < 7.2, "refresher_orb real crit CDR failed")
	tower.base_crit_chance = 0.0
	tower.crit_chance = 0.0
	_despawn_unit(e_ref)
	sk.cool_down_timer.stop()
	_unequip_item(leg)
	_mark_leg(&"refresher_orb")

	# 10. shivas_guard (11m aura debuffs ENEMY, does NOT debuff ALLY)
	leg = _equip_legendary(tower, &"shivas_guard")
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	var spd0: float = e.move_speed
	await physics_frame
	await physics_frame
	_bctx.advance(0.6, _sys_util.skill_system.combat_ticker, _bs)
	assert(_bs.has_active_group(e, &"shiva_chill") and e.move_speed < spd0, "shivas_guard must chill & slow nearby enemy")
	assert(not _bs.has_active_group(ally, &"shiva_chill"), "shivas_guard must NOT chill ally")
	_unequip_item(leg)
	_despawn_unit(e)
	_mark_leg(&"shivas_guard")

	# 11. storm_crossbow (guaranteed crit every 5th real round)
	tower.base_crit_chance = 0.0
	tower.crit_chance = 0.0
	tower.runtime.attack_counter = 0
	leg = _equip_legendary(tower, &"storm_crossbow")
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 2000.0)
	var sc_r5_crit := [false]
	var sc_rule := TriggerRuleDefinition.new()
	sc_rule.rule_id = &"audit_storm_r5"
	sc_rule.event_name = &"on_damage_dealt"
	sc_rule.scope = TriggerRuleDefinition.RuleScope.UNIT
	var sc_lease: CombatTypes.Lease = _bctx.rules.register_rule(sc_rule, tower, "audit_storm", func(p: CombatEventPayload) -> void:
		if p.damage_ctx != null and p.damage_ctx.attack_round == 5 and p.damage_ctx.damage_type == _dmg_ctx_cls.DamageType.CRITICAL:
			sc_r5_crit[0] = true
	)
	await _drive_real_turret_attacks(tower, e, 5)
	_bctx.rules.release(sc_lease)
	assert(sc_r5_crit[0], "storm_crossbow 5th real round must guarantee crit")
	_unequip_item(leg)
	_despawn_unit(e)
	_mark_leg(&"storm_crossbow")

	# 12. venom_orb_censer (splash_radius + plague_blight on real hit)
	leg = _equip_legendary(tower, &"venom_orb_censer")
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await physics_frame; await physics_frame
	var e_v2 := _spawn_enemy(Vector3(15.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e, 1)
	assert(_bs.has_active_group(e, &"plague_blight") and e_v2.health < 1000.0, "venom_orb_censer real plague_blight + splash failed")
	_unequip_item(leg)
	_despawn_unit(e); _despawn_unit(e_v2)
	_mark_leg(&"venom_orb_censer")

	# 13. void_breaker (armor_pen + shell_damage_mult + boss_dmg verified in real boss attack)
	var bd0: float = tower.boss_dmg
	var sm0: float = tower.shell_damage_mult
	var e_vb0 := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	var vb_clz0 = e_vb0.clazz.duplicate()
	vb_clz0.is_boss = true
	e_vb0.clazz = vb_clz0
	e_vb0.use_layered_defense = true
	e_vb0.armor_shell_remaining = 300.0
	await _drive_real_turret_attacks(tower, e_vb0, 1)
	var vb_sh_base: float = 300.0 - e_vb0.armor_shell_remaining
	_despawn_unit(e_vb0)

	leg = _equip_legendary(tower, &"void_breaker")
	assert(tower.boss_dmg >= bd0 + 0.34 and tower.shell_damage_mult >= sm0 + 0.9)
	var e_vb1 := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	var vb_clz1 = e_vb1.clazz.duplicate()
	vb_clz1.is_boss = true
	e_vb1.clazz = vb_clz1
	e_vb1.use_layered_defense = true
	e_vb1.armor_shell_remaining = 300.0
	await _drive_real_turret_attacks(tower, e_vb1, 1)
	assert(300.0 - e_vb1.armor_shell_remaining > vb_sh_base + 5.0, "void_breaker real boss shell break failed")
	_unequip_item(leg)
	_despawn_unit(e_vb1)
	_mark_leg(&"void_breaker")

	await process_frame
	tower.runtime.release_slot_lease("audit_leg")
	_despawn_unit(tower)
	_despawn_unit(ally)


# =========================================================
# 4. 12/12 New Skills Cast via Real Player UI Click Pipeline
# =========================================================
func _audit_all_12_tower_skills() -> void:
	await process_frame

	# 1. zhu_xian_crossbow -> silence_seal (SELF_CAST)
	var t := _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	var e := _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	await _cast_skill_via_player_ui(t, "silence_seal", e, e.global_position, 0.25)
	assert(_bs.has_active_group(e, &"silence_seal") and e.health < 950.0, "silence_seal failed")
	_mark_skill("silence_seal")
	_despawn_unit(t); _despawn_unit(e)

	# 2. jiu_xiao_thunder -> chain_frost (TARGETED)
	t = _spawn_tower(&"jiu_xiao_thunder", Vector3(12.0, 0.165, 2.0))
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	var e_near := _spawn_enemy(Vector3(17.0, 0.165, 0.0), 1000.0)
	await _cast_skill_via_player_ui(t, "chain_frost", e, e.global_position, 0.75)
	assert(e.health < 950.0 and _bs.has_active_group(e, &"frostbite_shatter"), "chain_frost failed")
	_mark_skill("chain_frost")
	_despawn_unit(t); _despawn_unit(e); _despawn_unit(e_near)

	# 3. zhen_yue_cannon -> flame_strike (CIRCLE_RANGE)
	t = _spawn_tower(&"zhen_yue_cannon", Vector3(12.0, 0.165, 2.0))
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	await _cast_skill_via_player_ui(t, "flame_strike", null, e.global_position, 1.0)
	assert(_bs.has_active_group(e, &"doom_mark") and e.health < 950.0, "flame_strike failed: doom=%s hp=%.1f" % [str(_bs.has_active_group(e, &"doom_mark")), e.health])
	var hp_pre_doom_exp: float = e.health
	_bs.advance(2.6)
	assert(e.health < hp_pre_doom_exp - 40.0, "flame_strike doom_mark expiry execute failed")
	_mark_skill("flame_strike")
	_despawn_unit(t); _despawn_unit(e)

	# 4. shen_jiang_general -> blade_storm (CIRCLE_RANGE)
	t = _spawn_tower(&"shen_jiang_general", Vector3(12.0, 0.165, 2.0))
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 5000.0)
	await _cast_skill_via_player_ui(t, "blade_storm", null, e.global_position, 0.95)
	assert(_bs.has_active_group(e, &"corrosive_shred") and e.health < 4890.0, "blade_storm failed: hp=%.1f" % e.health)
	_mark_skill("blade_storm")
	_despawn_unit(t); _despawn_unit(e)

	# 5. xuan_ming_array -> chrono_rewind (SELF_CAST)
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0, 20.0)
	t = _spawn_tower(&"xuan_ming_array", e.global_position + Vector3(-2.0, 0.0, 0.0))
	var prog_before: float = e.progress
	await _cast_skill_via_player_ui(t, "chrono_rewind", t, t.global_position, 0.25)
	assert(_bs.has_active_group(e, &"chrono_slow") and e.progress < prog_before and e.health < 950.0, "chrono_rewind failed")
	_mark_skill("chrono_rewind")
	_despawn_unit(t); _despawn_unit(e)

	# 6. tai_ji_stele -> faerie_fire_sunder (SELF_CAST)
	t = _spawn_tower(&"tai_ji_stele", Vector3(12.0, 0.165, 2.0))
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	await _cast_skill_via_player_ui(t, "faerie_fire_sunder", t, t.global_position, 0.25)
	assert(_bs.has_active_group(e, &"faerie_fire") and e.armor_amount <= -15.5, "faerie_fire_sunder failed")
	_mark_skill("faerie_fire_sunder")
	_despawn_unit(t); _despawn_unit(e)

	# 7. nan_ming_furnace -> plague_cloud (CIRCLE_RANGE)
	t = _spawn_tower(&"nan_ming_furnace", Vector3(12.0, 0.165, 2.0))
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	await _cast_skill_via_player_ui(t, "plague_cloud", null, e.global_position, 1.35)
	assert(_bs.has_active_group(e, &"plague_blight") and e.health < 980.0, "plague_cloud failed")
	_mark_skill("plague_cloud")
	_despawn_unit(t); _despawn_unit(e)

	# 8 & 9. ba_gua_aura -> trueshot_honor_aura + bloodlust_frenzy (SELF_CAST)
	var ally_target := _spawn_tower(&"tai_ji_stele", Vector3(5.0, 0.165, 2.0))
	ally_target.change_state(ally_target.TurretState.FREEZEING)
	t = _spawn_tower(&"ba_gua_aura", Vector3(12.0, 0.165, 2.0))
	await _cast_skill_via_player_ui(t, "trueshot_honor_aura", t, t.global_position, 0.35)
	assert(_bs.has_active_group(ally_target, &"trueshot_honor"), "trueshot_honor_aura failed to buff ally")
	_mark_skill("trueshot_honor_aura")
	t.mana = t.max_mana
	await _cast_skill_via_player_ui(t, "bloodlust_frenzy", t, t.global_position, 0.35)
	assert(_bs.has_active_group(ally_target, &"bloodlust_frenzy_aura"), "bloodlust_frenzy failed to buff ally")
	_mark_skill("bloodlust_frenzy")
	_despawn_unit(t)

	# 10. ju_bao_shrine -> midas_transmute (TARGETED)
	t = _spawn_tower(&"ju_bao_shrine", Vector3(12.0, 0.165, 2.0))
	e = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0)
	var ally_sk = ally_target.skill_map.values()[0]
	ally_sk.cool_down_timer.wait_time = 8.0
	ally_sk.cool_down_timer.start(8.0)
	var money0: int = _sos.main.player_controller.money
	await _cast_skill_via_player_ui(t, "midas_transmute", e, e.global_position, 0.25)
	assert(_sos.main.player_controller.money - money0 == 35 and e.health <= 650.0 and ally_sk.cool_down_timer.time_left < 5.5, "midas_transmute failed")
	ally_sk.cool_down_timer.stop()
	_mark_skill("midas_transmute")
	_despawn_unit(t); _despawn_unit(e)

	# 11 & 12. you_ming_lich -> gravity_vortex (CIRCLE_RANGE) + hex_curse_wave (SELF_CAST)
	var center_prog := 20.0
	var center_pos: Vector3 = _baked_path.sample_at_distance(center_prog)["position"] if _baked_path != null else Vector3(15.0, 0.165, 0.0)
	t = _spawn_tower(&"you_ming_lich", center_pos + Vector3(-2.0, 0.0, 2.0))
	e = _spawn_enemy(center_pos, 1000.0, center_prog - 3.0)
	var e_ahead = _spawn_enemy(center_pos, 1000.0, center_prog + 3.0)
	var pre_pull: float = e.progress
	var pre_ahead: float = e_ahead.progress
	await _cast_skill_via_player_ui(t, "gravity_vortex", null, center_pos, 0.65)
	assert(_bs.has_active_group(e, &"weak_curse") and e.progress > pre_pull and e_ahead.progress < pre_ahead, "gravity_vortex pull/weak_curse failed")
	_mark_skill("gravity_vortex")

	t.mana = t.max_mana
	await _cast_skill_via_player_ui(t, "hex_curse_wave", t, t.global_position, 0.25)
	assert(_bs.has_active_group(e, &"hex_curse") and not _bctx._get_control_service().is_allowed(e, &"CanCast"), "hex_curse_wave failed")
	_mark_skill("hex_curse_wave")
	_despawn_unit(t); _despawn_unit(e); _despawn_unit(e_ahead)
	_despawn_unit(ally_target)

	# 13. shen_jiang_general -> omnislash (TARGETED)
	t = _spawn_tower(&"shen_jiang_general", Vector3(12.0, 0.165, 2.0))
	t.change_state(t.TurretState.FREEZEING)
	var omni_home: Vector3 = t.global_position
	var oe1 := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	var oe2 := _spawn_enemy(Vector3(17.5, 0.165, 2.0), 5000.0)
	oe1.use_layered_defense = false
	oe2.use_layered_defense = false
	await _cast_skill_via_player_ui(t, "omnislash", oe1, oe1.global_position, 0.05)
	assert(_bs.has_active_group(t, &"omnislash_invuln"), "omnislash_invuln not active")
	_bctx.advance(3.5, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(t.global_position.distance_to(omni_home) < 0.01 and not _bs.has_active_group(t, &"omnislash_invuln"), "omnislash cleanup failed")
	assert(oe1.health < 4700.0 and oe2.health < 4700.0, "omnislash multi-target slash failed")
	_mark_skill("omnislash")
	_despawn_unit(t); _despawn_unit(oe1); _despawn_unit(oe2)

	# 14. zhu_xian_crossbow -> mirror_image (SELF_CAST)
	t = _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	t.change_state(t.TurretState.FREEZEING)
	await _cast_skill_via_player_ui(t, "mirror_image", t, t.global_position, 0.2)
	var mi_clones := 0
	for n in get_nodes_in_group("selectable_units"):
		if is_instance_valid(n) and n.get(&"is_illusion") == true and n.get(&"illusion_owner_id") == t.get_instance_id():
			assert(n.skill_map.is_empty(), "Illusion must have 0 active skills")
			mi_clones += 1
	assert(mi_clones == 2, "mirror_image must spawn 2 clones, got %d" % mi_clones)
	_bctx.advance(12.5, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	_mark_skill("mirror_image")
	_despawn_unit(t)

	# 15. xuan_ming_array -> time_lock (PASSIVE, driven by real turret attack)
	t = _spawn_tower(&"xuan_ming_array", Vector3(12.0, 0.165, 2.0))
	assert(t.skill_map.has("time_lock"), "xuan_ming_array missing time_lock")
	t.set_meta(&"_time_lock_force_proc", true)
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	var tl_hp0: float = e.health
	await _drive_real_turret_attacks(t, e, 1)
	_bctx.advance(0.20, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(_bs.has_active_group(e, &"stun") and e.health < tl_hp0 - t.attack_value, "time_lock failed")
	_bctx.advance(0.35, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	_mark_skill("time_lock")
	_despawn_unit(t); _despawn_unit(e)

	# 16. hun_yuan_magic -> multicast (PASSIVE, driven by real UI cast)
	t = _spawn_tower(&"hun_yuan_magic", Vector3(12.0, 0.165, 2.0))
	t.change_state(t.TurretState.FREEZEING)
	assert(t.skill_map.has("multicast"), "hun_yuan_magic missing multicast")
	t.set_meta(&"_multicast_force_count", 2)
	e = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	e.use_layered_defense = false
	await _cast_skill_via_player_ui(t, "fire_rain", null, e.global_position, 0.15)
	var mc_hp1: float = e.health
	var mc_mana1: float = t.mana
	_bctx.advance(0.95, _sys_util.skill_system.combat_ticker, _bs)
	await process_frame
	assert(t.mana >= mc_mana1 - 0.01 and e.health < mc_hp1 - 20.0, "multicast failed")
	_mark_skill("multicast")
	_despawn_unit(t); _despawn_unit(e)


# =========================================================
# 5. 48/48 Blessings (Isolated + Pos/Neg) + 5/5 Resonances + 3/3 Command Skills
# =========================================================
func _audit_all_48_blessings_and_5_resonances() -> void:
	var tower := _spawn_tower(&"zhu_xian_crossbow", Vector3(12.0, 0.165, 2.0))
	var ally := _spawn_tower(&"tai_ji_stele", Vector3(8.0, 0.165, 2.0))
	ally.change_state(ally.TurretState.FREEZEING)
	await process_frame

	# A) 3 Chaos Boons (isolated)
	_reset_installed_cards()
	_apply_card(&"chaos_glass_cannon", null)
	assert(_bctx.global_stats.get(&"population_grace_delta", 0.0) < 0.0)
	_mark_blessing(&"chaos_glass_cannon")

	_reset_installed_cards()
	_apply_card(&"chaos_greed_pact", null)
	assert(_bctx.global_stats.get(&"wave_bonus_gold", 0.0) >= 35.0)
	_mark_blessing(&"chaos_greed_pact")

	_reset_installed_cards()
	_apply_card(&"chaos_haste_overclock", null)
	assert(is_equal_approx(float(_bctx.global_stats.get(&"sell_refund_ratio", 0.0)), 0.3))
	_mark_blessing(&"chaos_haste_overclock")

	# B) 3 Command Skills on JingweiBuilder (using real max_mana = 30.0 + real UI click)
	_reset_installed_cards()
	var saved_builder_pos: Vector3 = _lvl.builder.global_position
	var saved_tower_pos: Vector3 = tower.global_position
	var e_cmd = _spawn_enemy(Vector3(15.0, 0.165, 0.0), 1000.0, 12.0)
	_lvl.builder.global_position = e_cmd.global_position + Vector3(-3.0, 0.0, 3.0)
	tower.global_position = e_cmd.global_position + Vector3(-1.5, 0.0, 3.0)
	_lvl.builder.refresh_selection_bounds()
	tower.refresh_selection_bounds()

	_apply_card(&"command_bloodlust_frenzy", _lvl.builder)
	assert(_lvl.builder.skill_map.has("bloodlust_frenzy"))
	_lvl.builder.mana = _lvl.builder.max_mana
	await _cast_skill_via_player_ui(_lvl.builder, "bloodlust_frenzy", _lvl.builder, _lvl.builder.global_position, 0.35)
	assert(_bs.has_active_group(tower, &"bloodlust_frenzy_aura"))
	_mark_blessing(&"command_bloodlust_frenzy")

	_apply_card(&"command_chain_frost", _lvl.builder)
	assert(_lvl.builder.skill_map.has("chain_frost"))
	_lvl.builder.mana = _lvl.builder.max_mana
	await _cast_skill_via_player_ui(_lvl.builder, "chain_frost", e_cmd, e_cmd.global_position, 0.5)
	assert(_bs.has_active_group(e_cmd, &"frostbite_shatter"))
	_mark_blessing(&"command_chain_frost")

	_apply_card(&"command_gravity_vortex", _lvl.builder)
	assert(_lvl.builder.skill_map.has("gravity_vortex"))
	_lvl.builder.mana = _lvl.builder.max_mana
	await _cast_skill_via_player_ui(_lvl.builder, "gravity_vortex", null, e_cmd.global_position, 0.6)
	assert(_bs.has_active_group(e_cmd, &"weak_curse"))
	_mark_blessing(&"command_gravity_vortex")
	_despawn_unit(e_cmd)
	_lvl.builder.global_position = saved_builder_pos
	tower.global_position = saved_tower_pos
	_lvl.builder.refresh_selection_bounds()
	tower.refresh_selection_bounds()

	# C) 2 Slot Unlock Blessings (isolated)
	_reset_installed_cards()
	var slots_before: int = ally.runtime.get_unlocked_item_slots()
	_apply_card(&"houtu_slot_expand", null)
	assert(ally.runtime.get_unlocked_item_slots() == slots_before + 1)
	_mark_blessing(&"houtu_slot_expand")

	_reset_installed_cards()
	_apply_card(&"zhaogongming_slot_forge", tower)
	assert(tower.runtime.get_unlocked_item_slots() == 3)
	_mark_blessing(&"zhaogongming_slot_forge")

	# D) 2 Cross-System Cards (isolated, pos + neg)
	_reset_installed_cards()
	_apply_card(&"fate_origination_dual_curse", null)
	var e_orig := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	_bs.acquire(ResourceLoader.load("res://Content/buffs/weak_curse_mark.tres"), tower, e_orig)
	assert(is_equal_approx(_deal_pure(tower, e_orig, 100.0, false), 100.0), "origination must NOT proc with 1 curse")
	_bs.acquire(ResourceLoader.load("res://Content/buffs/corrosive_armor_shred.tres"), tower, e_orig)
	assert(is_equal_approx(_deal_pure(tower, e_orig, 100.0, false), 135.0), "origination must proc +35% with 2 curses")
	_despawn_unit(e_orig)
	_mark_blessing(&"fate_origination_dual_curse")

	_reset_installed_cards()
	var e_base_k := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5.0)
	var m_bk0: int = _sos.main.player_controller.money
	await _drive_real_turret_attacks(tower, e_base_k, 1)
	var base_kill_gold: int = _sos.main.player_controller.money - m_bk0
	_despawn_unit(e_base_k)
	_apply_card(&"zhaogongming_bounty_cdr", null)
	var e_norm := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5.0)
	var m_b: int = _sos.main.player_controller.money
	await _drive_real_turret_attacks(tower, e_norm, 1)
	assert(not e_norm.is_alive() and _sos.main.player_controller.money - m_b == base_kill_gold + 3, "bounty_cdr real normal kill must pay base(%d)+3, got %d" % [base_kill_gold, _sos.main.player_controller.money - m_b])
	_despawn_unit(e_norm)
	var e_elite := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5.0)
	var elite_clz: Resource = e_elite.clazz.duplicate()
	elite_clz.is_boss = true
	e_elite.clazz = elite_clz
	m_b = _sos.main.player_controller.money
	await _drive_real_turret_attacks(tower, e_elite, 1)
	assert(not e_elite.is_alive() and _sos.main.player_controller.money - m_b == base_kill_gold + 6, "bounty_cdr real boss kill must pay base(%d)+6, got %d" % [base_kill_gold, _sos.main.player_controller.money - m_b])
	_despawn_unit(e_elite)
	_bctx.advance(0.6, _sys_util.skill_system.combat_ticker, _bs)
	var b_sk = tower.skill_map["silence_seal"]
	b_sk.cool_down_timer.wait_time = 8.0
	b_sk.cool_down_timer.start(8.0)
	tower.base_crit_chance = 1.0
	tower.crit_chance = 1.0
	var e_bc_crit := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_bc_crit, 1)
	assert(b_sk.cool_down_timer.time_left < 7.4, "bounty_cdr real crit must reduce cooldown")
	tower.base_crit_chance = 0.0
	tower.crit_chance = 0.0
	b_sk.cool_down_timer.stop()
	_despawn_unit(e_bc_crit)
	_mark_blessing(&"zhaogongming_bounty_cdr")

	# E) 10 New Single-Pantheon Core Cards (isolated, real turret attacks)
	_reset_installed_cards()
	_apply_card(&"gonggong_frost_shatter", null)
	var e_t := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"frostbite_shatter"))
	_despawn_unit(e_t)
	_mark_blessing(&"gonggong_frost_shatter")

	_reset_installed_cards()
	tower.runtime.attack_counter = 0
	_apply_card(&"gonggong_wave_rewind", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0, 20.0)
	var pos_t_save: Vector3 = tower.global_position
	tower.global_position = e_t.global_position + Vector3(-2.5, 0.0, 0.0)
	var pb := float(e_t.progress)
	await _drive_real_turret_attacks(tower, e_t, 3)
	assert(is_equal_approx(e_t.progress, pb) and not _bs.has_active_group(e_t, &"weak_curse"), "wave_rewind must NOT proc on hits 1-3")
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(e_t.progress < pb and _bs.has_active_group(e_t, &"weak_curse"), "wave_rewind must proc on 4th real hit")
	tower.global_position = pos_t_save
	_despawn_unit(e_t)
	_mark_blessing(&"gonggong_wave_rewind")

	_reset_installed_cards()
	_apply_card(&"houtu_abyssal_reap", null)
	tower.base_crit_chance = 1.0
	tower.crit_chance = 1.0
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	var dmg_hi: float = 1000.0 - e_t.health
	assert(dmg_hi < 120.0, "abyssal_reap must NOT proc above 35% HP")
	e_t.health = 200.0
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(e_t.health <= 100.0, "houtu_abyssal_reap must execute below 35% HP")
	tower.base_crit_chance = 0.0
	tower.crit_chance = 0.0
	_despawn_unit(e_t)
	_mark_blessing(&"houtu_abyssal_reap")

	_reset_installed_cards()
	_apply_card(&"houtu_armor_corrode", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"corrosive_shred"))
	_despawn_unit(e_t)
	_mark_blessing(&"houtu_armor_corrode")

	_reset_installed_cards()
	_apply_card(&"houtu_soul_hitch", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 5000.0)
	await _drive_real_turret_attacks(tower, e_t, 6)
	assert(_bs.has_active_group(e_t, &"hitch_link"))
	_despawn_unit(e_t)
	_mark_blessing(&"houtu_soul_hitch")

	_reset_installed_cards()
	_apply_card(&"leizhenzi_blitz_strike", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"blitz_mark"))
	_despawn_unit(e_t)
	_mark_blessing(&"leizhenzi_blitz_strike")

	_reset_installed_cards()
	_apply_card(&"leizhenzi_crit_arc", null)
	tower.base_crit_chance = 0.0
	tower.crit_chance = 0.0
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await physics_frame; await physics_frame
	var e_ca2 := _spawn_enemy(Vector3(15.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(is_equal_approx(e_ca2.health, 1000.0), "crit_arc must NOT AoE on non-crit")
	tower.base_crit_chance = 1.0
	tower.crit_chance = 1.0
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(e_ca2.health < 970.0, "crit_arc must AoE on real crit")
	tower.base_crit_chance = 0.0
	tower.crit_chance = 0.0
	_despawn_unit(e_t); _despawn_unit(e_ca2)
	_mark_blessing(&"leizhenzi_crit_arc")

	_reset_installed_cards()
	var rr0: int = _bctx.draft.rerolls_remaining
	var bd_t0: float = tower.bounce_distance
	_apply_card(&"zhaogongming_hermes_flurry", null)
	assert(_bctx.draft.rerolls_remaining == rr0 + 1 and tower.bounce_distance > bd_t0)
	_mark_blessing(&"zhaogongming_hermes_flurry")

	_reset_installed_cards()
	_apply_card(&"zhurong_corpse_blast", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"plague_blight"))
	_despawn_unit(e_t)
	_mark_blessing(&"zhurong_corpse_blast")

	_reset_installed_cards()
	_apply_card(&"zhurong_doom_execute", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"doom_mark"))
	e_t.health = 250.0
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(e_t.health < 210.0, "zhurong_doom_execute must deal extra execute below 35% HP")
	_despawn_unit(e_t)
	_mark_blessing(&"zhurong_doom_execute")

	# F) 8 Duo Boons — STRICT PER-CARD ISOLATION + POSITIVE & NEGATIVE BRANCHES
	var duo_specs := [
		{&"id": &"duo_earth_fire_plaguefire", &"p1": &"earth", &"p2": &"flame"},
		{&"id": &"duo_fire_water_freezer_burn", &"p1": &"flame", &"p2": &"frost"},
		{&"id": &"duo_fire_wealth_heart_rend", &"p1": &"flame", &"p2": &"fate"},
		{&"id": &"duo_thunder_earth_scintillating", &"p1": &"thunder", &"p2": &"earth"},
		{&"id": &"duo_thunder_fire_thermal", &"p1": &"thunder", &"p2": &"flame"},
		{&"id": &"duo_thunder_water_storm", &"p1": &"thunder", &"p2": &"frost"},
		{&"id": &"duo_water_earth_ice_wine", &"p1": &"frost", &"p2": &"earth"},
		{&"id": &"duo_wealth_thunder_golden_arrow", &"p1": &"fate", &"p2": &"thunder"},
	]
	for ds in duo_specs:
		var did: StringName = ds[&"id"]
		var dcard = _registry.get_blessing(did)
		assert(dcard != null)
		_reset_installed_cards()
		assert(not _bctx.draft.is_card_eligible(dcard, {}), "Duo %s must fail with 0 pantheons" % String(did))
		_bctx.draft.pantheon_counts[ds[&"p1"]] = 1
		assert(not _bctx.draft.is_card_eligible(dcard, {}), "Duo %s must fail with 1 pantheon" % String(did))
		_bctx.draft.pantheon_counts[ds[&"p2"]] = 1
		assert(_bctx.draft.is_card_eligible(dcard, {}), "Duo %s must unlock with both pantheons" % String(did))
		_apply_card(did, null)

		if did == &"duo_earth_fire_plaguefire":
			# Neg: unbuffed real hit -> no doom_mark/plague_blight
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(not _bs.has_active_group(e_t, &"doom_mark") and not _bs.has_active_group(e_t, &"plague_blight"), "duo_ef neg failed")
			# Branch 1: corrosive_shred -> doom_mark + plague_blight
			_bs.acquire(ResourceLoader.load("res://Content/buffs/corrosive_armor_shred.tres"), tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(_bs.has_active_group(e_t, &"doom_mark") and _bs.has_active_group(e_t, &"plague_blight"), "duo_ef branch1 failed")
			_despawn_unit(e_t)
			# Branch 2: plague_blight only -> doom_mark
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			_bs.acquire(ResourceLoader.load("res://Content/buffs/plague_blight.tres"), tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(_bs.has_active_group(e_t, &"doom_mark"), "duo_ef branch2 failed")
			_despawn_unit(e_t)
		elif did == &"duo_fire_water_freezer_burn":
			# Neg 1: frostbite_shatter only + intact shell -> no 140 burst
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			e_t.use_layered_defense = true
			e_t.armor_shell_remaining = 500.0
			_bs.acquire(ResourceLoader.load("res://Content/buffs/frostbite_shatter.tres"), tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(is_equal_approx(e_t.health, 1000.0), "duo_fw neg1 failed")
			# Branch 2: frostbite_shatter + shell broken on hit -> 140 pure burst
			e_t.armor_shell_remaining = 5.0
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(e_t.health <= 860.0, "duo_fw branch_shell failed: hp=%.1f" % e_t.health)
			_despawn_unit(e_t)
			# Branch 1: frostbite_shatter + burn + intact shell -> 140 pure burst after 1.1s cd
			_bctx.advance(1.1, _sys_util.skill_system.combat_ticker, _bs)
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			e_t.use_layered_defense = true
			e_t.armor_shell_remaining = 500.0
			_bs.acquire(ResourceLoader.load("res://Content/buffs/frostbite_shatter.tres"), tower, e_t)
			var burn_def := BuffDefinition.new()
			burn_def.buff_id = &"burn"
			burn_def.group_id = &"burn"
			burn_def.duration = 5.0
			_bs.acquire(burn_def, tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(e_t.health <= 860.0, "duo_fw branch_burn failed")
			_despawn_unit(e_t)
		elif did == &"duo_fire_wealth_heart_rend":
			# Neg: non-crit on weak_curse -> no +65 burst
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			_bs.acquire(ResourceLoader.load("res://Content/buffs/weak_curse_mark.tres"), tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(e_t.health > 940.0, "duo_fw2 neg failed: hp=%.1f" % e_t.health)
			# Branch 1: crit + weak_curse -> +65 pure
			tower.base_crit_chance = 1.0; tower.crit_chance = 1.0
			var hp_pre_b1: float = e_t.health
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(hp_pre_b1 - e_t.health >= 90.0, "duo_fw2 branch_weak failed")
			_despawn_unit(e_t)
			# Branch 2: after 0.7s cd, crit + doom_mark -> +65 pure
			_bctx.advance(0.7, _sys_util.skill_system.combat_ticker, _bs)
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			_bs.acquire(ResourceLoader.load("res://Content/buffs/doom_execution_mark.tres"), tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(e_t.health < 915.0, "duo_fw2 branch_doom failed")
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			_despawn_unit(e_t)
		elif did == &"duo_thunder_earth_scintillating":
			# Branch 1: real hit applies hangover_poison AND does NOT zap with only 1 curse
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(_bs.has_active_group(e_t, &"hangover_poison") and e_t.health > 945.0, "duo_te branch1 failed: poison=%s hp=%.1f" % [str(_bs.has_active_group(e_t, &"hangover_poison")), e_t.health])
			# Branch 2: 2nd curse -> triggers 48 pure lightning zap
			_bs.acquire(ResourceLoader.load("res://Content/buffs/weak_curse_mark.tres"), tower, e_t)
			var hp_te2: float = e_t.health
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(hp_te2 - e_t.health >= 65.0, "duo_te branch2 zap failed")
			_despawn_unit(e_t)
		elif did == &"duo_thunder_fire_thermal":
			# Neg: round 1 non-crit -> no blitz_mark
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			tower.runtime.attack_counter = 0
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(not _bs.has_active_group(e_t, &"blitz_mark"), "duo_tf neg failed")
			# Branch 1: round 3 non-crit -> blitz_mark + AoE
			await _drive_real_turret_attacks(tower, e_t, 2)
			assert(_bs.has_active_group(e_t, &"blitz_mark"), "duo_tf round3 branch failed")
			_despawn_unit(e_t)
			# Branch 2: after 0.9s cd, crit -> blitz_mark
			_bctx.advance(0.9, _sys_util.skill_system.combat_ticker, _bs)
			tower.base_crit_chance = 1.0; tower.crit_chance = 1.0
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(_bs.has_active_group(e_t, &"blitz_mark"), "duo_tf crit branch failed")
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			_despawn_unit(e_t)
		elif did == &"duo_thunder_water_storm":
			# Neg: clean enemy -> no 65 AoE
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(e_t.health > 945.0, "duo_tw neg failed: hp=%.1f" % e_t.health)
			# Branch 1: frostbite_shatter -> 65 AoE
			_bs.acquire(ResourceLoader.load("res://Content/buffs/frostbite_shatter.tres"), tower, e_t)
			var hp_tw1: float = e_t.health
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(hp_tw1 - e_t.health >= 80.0, "duo_tw branch1 failed")
			_despawn_unit(e_t)
			# Branch 2: move_slow -> 65 AoE
			_bctx.advance(0.7, _sys_util.skill_system.combat_ticker, _bs)
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			var ms_def := BuffDefinition.new()
			ms_def.buff_id = &"test_ms"; ms_def.group_id = &"move_slow"; ms_def.duration = 4.0
			_bs.acquire(ms_def, tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(e_t.health <= 920.0, "duo_tw branch2 move_slow failed")
			_despawn_unit(e_t)
			# Branch 3: frost_stun -> 65 AoE
			_bctx.advance(0.7, _sys_util.skill_system.combat_ticker, _bs)
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			var fs_def := BuffDefinition.new()
			fs_def.buff_id = &"test_fs"; fs_def.group_id = &"frost_stun"; fs_def.duration = 4.0
			_bs.acquire(fs_def, tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(e_t.health <= 920.0, "duo_tw branch3 frost_stun failed")
			_despawn_unit(e_t)
		elif did == &"duo_water_earth_ice_wine":
			# Neg: clean enemy -> no chill_ten
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(not _bs.has_active_group(e_t, &"chill_ten") and e_t.health > 945.0, "duo_we neg failed: hp=%.1f" % e_t.health)
			# Branch 1: plague_blight -> chill_ten + 75 burst
			_bs.acquire(ResourceLoader.load("res://Content/buffs/plague_blight.tres"), tower, e_t)
			var hp_we1: float = e_t.health
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(_bs.has_active_group(e_t, &"chill_ten") and hp_we1 - e_t.health >= 85.0, "duo_we branch1 plague failed")
			_despawn_unit(e_t)
			# Branch 2: hangover_poison -> chill_ten + 75 burst
			_bctx.advance(1.0, _sys_util.skill_system.combat_ticker, _bs)
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			_bs.acquire(ResourceLoader.load("res://Content/buffs/hangover_wine_poison.tres"), tower, e_t)
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(_bs.has_active_group(e_t, &"chill_ten") and e_t.health <= 910.0, "duo_we branch2 wine failed")
			_despawn_unit(e_t)
		elif did == &"duo_wealth_thunder_golden_arrow":
			# Neg: non-crit -> 0 feathers, no 55 pure bolt
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
			var m_wt0: int = _sos.main.player_controller.money
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(_sos.main.player_controller.money == m_wt0 and e_t.health > 945.0, "duo_wt neg failed: hp=%.1f" % e_t.health)
			# Pos: real crit -> +2 feathers + 55 pure + CDR
			var sk_wt = tower.skill_map["silence_seal"]
			sk_wt.cool_down_timer.wait_time = 8.0
			sk_wt.cool_down_timer.start(8.0)
			tower.base_crit_chance = 1.0; tower.crit_chance = 1.0
			var hp_wt1: float = e_t.health
			await _drive_real_turret_attacks(tower, e_t, 1)
			assert(_sos.main.player_controller.money - m_wt0 == 2 and hp_wt1 - e_t.health >= 80.0 and sk_wt.cool_down_timer.time_left < 7.5, "duo_wt pos failed")
			tower.base_crit_chance = 0.0; tower.crit_chance = 0.0
			sk_wt.cool_down_timer.stop()
			_despawn_unit(e_t)

		_mark_blessing(did)

	# G) 20 Original Pantheon Cards — STRICT PER-CARD ISOLATION + RUNTIME EFFECT VERIFICATION
	# 1. gonggong_buzhou
	_reset_installed_cards()
	_apply_card(&"gonggong_buzhou", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.use_layered_defense = true; e_t.armor_shell_remaining = 5.0
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(not _bs.has_active_group(e_t, &"stun"), "gonggong_buzhou neg: un-slowed must not stun")
	e_t.armor_shell_remaining = 5.0
	var slow_def := BuffDefinition.new()
	slow_def.buff_id = &"test_ms_bz"; slow_def.group_id = &"move_slow"; slow_def.duration = 4.0
	_bs.acquire(slow_def, tower, e_t)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"stun") and not _bctx._get_control_service().is_allowed(e_t, &"CanMove"), "gonggong_buzhou pos failed")
	_despawn_unit(e_t)
	_mark_blessing(&"gonggong_buzhou")

	# 2. gonggong_chill
	_reset_installed_cards()
	_apply_card(&"gonggong_chill", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	var spd_gc0: float = e_t.move_speed
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"move_slow") and e_t.move_speed < spd_gc0, "gonggong_chill failed")
	_despawn_unit(e_t)
	_mark_blessing(&"gonggong_chill")

	# 3. gonggong_erode
	_reset_installed_cards()
	_apply_card(&"gonggong_erode", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.armor_amount = 30.0
	e_t.process_pantheon_debuffs(1.0)
	assert(is_equal_approx(e_t.armor_amount, 30.0), "gonggong_erode neg: un-slowed must not erode")
	var slow_er := BuffDefinition.new()
	slow_er.buff_id = &"test_ms_er"; slow_er.group_id = &"move_slow"; slow_er.duration = 4.0
	_bs.acquire(slow_er, tower, e_t)
	e_t.process_pantheon_debuffs(1.0)
	assert(e_t.armor_amount <= 26.6, "gonggong_erode pos failed: armor=%.2f" % e_t.armor_amount)
	_despawn_unit(e_t)
	_mark_blessing(&"gonggong_erode")

	# 4. gonggong_tide
	_reset_installed_cards()
	_apply_card(&"gonggong_tide", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	var slow_td := BuffDefinition.new()
	slow_td.buff_id = &"test_ms_td"; slow_td.group_id = &"move_slow"; slow_td.duration = 4.0
	_bs.acquire(slow_td, tower, e_t)
	var spd_td0: float = e_t.move_speed
	e_t.process_pantheon_debuffs(0.1)
	assert(is_equal_approx(e_t.move_speed, spd_td0), "gonggong_tide neg: below 60% pop must not slow")
	var pop_svc = _lvl.wave_manager.population_service
	pop_svc.register_unit(999001, int(ceil(pop_svc.max_population * 0.62)))
	e_t.process_pantheon_debuffs(0.1)
	assert(e_t.move_speed < spd_td0 * 0.85, "gonggong_tide pos failed: spd=%.2f vs %.2f" % [e_t.move_speed, spd_td0])
	pop_svc.unregister_unit(999001)
	_despawn_unit(e_t)
	_mark_blessing(&"gonggong_tide")

	# 5. houtu_kunyu
	_reset_installed_cards()
	var sh_k0: float = tower.shell_damage_mult
	_apply_card(&"houtu_kunyu", null)
	assert(tower.shell_damage_mult >= sh_k0 + 0.79)
	var jam_def := BuffDefinition.new()
	jam_def.buff_id = &"boss_jam"; jam_def.group_id = &"boss_jam"; jam_def.duration = 5.0
	jam_def.controls.assign([&"CanAttack"])
	_bs.acquire(jam_def, tower, tower)
	assert(_bs.has_active_group(tower, &"boss_jam"))
	var ally_k := _spawn_tower(&"zhu_xian_crossbow", Vector3(11.0, 0.165, 2.0))
	var e_boss_k := _spawn_enemy(Vector3(13.0, 0.165, 2.0), 5.0)
	var k_clz = e_boss_k.clazz.duplicate(); k_clz.is_boss = true; e_boss_k.clazz = k_clz
	await _drive_real_turret_attacks(ally_k, e_boss_k, 1)
	assert(not e_boss_k.is_alive() and not _bs.has_active_group(tower, &"boss_jam"), "houtu_kunyu must cleanse boss_jam on boss kill")
	_despawn_unit(ally_k); _despawn_unit(e_boss_k)
	_mark_blessing(&"houtu_kunyu")

	# 6. houtu_shell
	_reset_installed_cards()
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.use_layered_defense = true; e_t.armor_shell_remaining = 500.0
	await _drive_real_turret_attacks(tower, e_t, 1)
	var hs_base: float = 500.0 - e_t.armor_shell_remaining
	_despawn_unit(e_t)
	_apply_card(&"houtu_shell", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.use_layered_defense = true; e_t.armor_shell_remaining = 500.0
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(500.0 - e_t.armor_shell_remaining > hs_base + 5.0, "houtu_shell real shell damage failed")
	_despawn_unit(e_t)
	_mark_blessing(&"houtu_shell")

	# 7. houtu_steadfast
	_reset_installed_cards()
	var e_bs := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	_lvl.wave_manager._on_boss_jam_requested(e_bs, 10, 4.0)
	var jam_snap0: Dictionary = _bs.get_group_snapshot(tower, &"boss_jam")
	var dur_no_sf: float = float(jam_snap0.get("remaining", 0.0))
	assert(dur_no_sf > 3.5, "houtu_steadfast baseline jam missing: %.2f" % dur_no_sf)
	for u in _bctx.get_active_allies():
		_bs.remove_group(u, &"boss_jam")
	_apply_card(&"houtu_steadfast", null)
	_lvl.wave_manager._on_boss_jam_requested(e_bs, 10, 4.0)
	var jam_snap1: Dictionary = _bs.get_group_snapshot(tower, &"boss_jam")
	assert(float(jam_snap1.get("remaining", 99.0)) < dur_no_sf * 0.75, "houtu_steadfast jam duration reduction failed")
	for u in _bctx.get_active_allies():
		_bs.remove_group(u, &"boss_jam")
	ally.change_state(ally.TurretState.FREEZEING)
	if is_instance_valid(_lvl.builder):
		_lvl.builder.change_state(_lvl.builder.TurretState.FREEZEING)
	var _ibt := _lvl.get_node_or_null(^"InitialBuilderTower")
	if is_instance_valid(_ibt) and _ibt.has_method(&"change_state"):
		_ibt.change_state(_ibt.TurretState.FREEZEING)
	_despawn_unit(e_bs)
	_mark_blessing(&"houtu_steadfast")

	# 8. houtu_suppress
	_reset_installed_cards()
	_apply_card(&"houtu_suppress", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.use_layered_defense = true; e_t.armor_shell_remaining = 100.0
	_lvl.wave_manager.register_enemy(e_t, 99)
	assert(is_equal_approx(e_t.armor_shell_remaining, 82.0), "houtu_suppress failed: shell=%.1f" % e_t.armor_shell_remaining)
	_lvl.wave_manager.live_enemies.erase(e_t.get_instance_id())
	_lvl.wave_manager.wave_live_counts.erase(99)
	_lvl.wave_manager.population_service.unregister_unit(e_t.get_instance_id())
	_despawn_unit(e_t)
	_mark_blessing(&"houtu_suppress")

	# 9. leizhenzi_arc
	_reset_installed_cards()
	var rng_arc0: float = tower.attack_range
	var bd_arc0: float = tower.bounce_distance
	_apply_card(&"leizhenzi_arc", null)
	assert(tower.attack_range > rng_arc0 and tower.bounce_distance > bd_arc0)
	e_t = _spawn_enemy(tower.global_position + Vector3(rng_arc0 + 0.8, 0.0, 0.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(e_t.health < 1000.0, "leizhenzi_arc extended range hit failed")
	_despawn_unit(e_t)
	_mark_blessing(&"leizhenzi_arc")

	# 10. leizhenzi_chain
	_reset_installed_cards()
	_apply_card(&"leizhenzi_chain", null)
	assert(tower.bounce_times >= 1)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await physics_frame; await physics_frame
	var e_lc2 := _spawn_enemy(Vector3(16.0, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	tower.set_physics_process(false)
	for _bf in 60:
		if _sys_util.barrage_system._flights.is_empty():
			break
		await physics_frame
	tower.set_physics_process(true)
	await process_frame; await process_frame
	assert(e_lc2.health < 1000.0, "leizhenzi_chain real bounce failed")
	_despawn_unit(e_t); _despawn_unit(e_lc2)
	_mark_blessing(&"leizhenzi_chain")

	# 11. leizhenzi_god
	_reset_installed_cards()
	tower.change_state(tower.TurretState.IDLE)
	tower._attack_cooldown = 0.0
	tower.base_attack_rate = 2.0; tower.attack_rate = 2.0
	tower.runtime.attack_counter = 0
	_apply_card(&"leizhenzi_god", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 3)
	assert(not _bs.has_active_group(e_t, &"stun"), "leizhenzi_god must NOT stun on hits 1-3 (attack_counter=%d)" % tower.runtime.attack_counter)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"stun") and not _bctx._get_control_service().is_allowed(e_t, &"CanMove"), "leizhenzi_god 4th real hit stun failed")
	_despawn_unit(e_t)
	_mark_blessing(&"leizhenzi_god")

	# 12. leizhenzi_stun
	_reset_installed_cards()
	tower.change_state(tower.TurretState.IDLE)
	tower._attack_cooldown = 0.0
	tower.runtime.attack_counter = 0
	_apply_card(&"leizhenzi_stun", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 5)
	assert(not _bs.has_active_group(e_t, &"stun"), "leizhenzi_stun must NOT stun on hits 1-5 (attack_counter=%d stun=%s)" % [tower.runtime.attack_counter, str(_bs.get_group_snapshot(e_t, &"stun"))])
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"stun") and not _bctx._get_control_service().is_allowed(e_t, &"CanMove"), "leizhenzi_stun 6th real hit stun failed")
	_despawn_unit(e_t)
	tower.base_attack_rate = 6.0; tower.attack_rate = 6.0
	_mark_blessing(&"leizhenzi_stun")

	# 13. zhaogongming_forge
	_reset_installed_cards()
	var saved_bp: Array = _item_sys.backpack_items.duplicate()
	var base_greats := _run_merge_great_batch(false)
	_apply_card(&"zhaogongming_forge", null)
	assert(is_equal_approx(float(_bctx.global_stats.get(&"merge_great_bonus", 0.0)), 0.25))
	var card_greats := _run_merge_great_batch(true)
	assert(card_greats > base_greats, "zhaogongming_forge must increase merge great-success count (%d vs %d)" % [card_greats, base_greats])
	_item_sys.backpack_items = saved_bp
	_mark_blessing(&"zhaogongming_forge")

	# 14. zhaogongming_gold
	_reset_installed_cards()
	_apply_card(&"zhaogongming_gold", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.use_layered_defense = true; e_t.armor_shell_remaining = 5.0
	var m_zg0: int = _sos.main.player_controller.money
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_sos.main.player_controller.money - m_zg0 == 6, "zhaogongming_gold shell break must pay 6")
	_despawn_unit(e_t)
	_mark_blessing(&"zhaogongming_gold")

	# 15. zhaogongming_luck
	_reset_installed_cards()
	var rr_zl0: int = _bctx.draft.rerolls_remaining
	var drops_base := _run_drop_batch()
	_apply_card(&"zhaogongming_luck", null)
	assert(_bctx.draft.rerolls_remaining == rr_zl0 + 1)
	var drops_luck := _run_drop_batch()
	assert(drops_luck > drops_base, "zhaogongming_luck must increase real drop count (%d vs %d)" % [drops_luck, drops_base])
	_item_sys.backpack_items = saved_bp
	_mark_blessing(&"zhaogongming_luck")

	# 16. zhaogongming_miracle
	_reset_installed_cards()
	var e_zm := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 100.0)
	var kp0: float = _bctx.effective_kill_progress
	_bctx.record_kill(CombatEventPayload.create(&"on_unit_killed", "mir_base", tower, e_zm))
	var kp_step_base: float = _bctx.effective_kill_progress - kp0
	_apply_card(&"zhaogongming_miracle", null)
	assert(is_equal_approx(float(_bctx.global_stats.get(&"drop_rate_mult", 0.0)), 0.5))
	var kp1: float = _bctx.effective_kill_progress
	_bctx.record_kill(CombatEventPayload.create(&"on_unit_killed", "mir_card", tower, e_zm))
	assert(is_equal_approx(_bctx.effective_kill_progress - kp1, kp_step_base * 1.3), "zhaogongming_miracle kill milestone boost failed")
	_despawn_unit(e_zm)
	_mark_blessing(&"zhaogongming_miracle")

	# 17. zhurong_ember
	_reset_installed_cards()
	_apply_card(&"zhurong_ember", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"burn"), "zhurong_ember burn apply failed")
	var hp_ze0: float = e_t.health
	_bs.advance(1.1)
	assert(hp_ze0 - e_t.health >= 11.0, "zhurong_ember periodic burn failed")
	_despawn_unit(e_t)
	_mark_blessing(&"zhurong_ember")

	# 18. zhurong_inferno
	_reset_installed_cards()
	_apply_card(&"zhurong_inferno", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"burn"), "zhurong_inferno burn apply failed")
	var hp_zi0: float = e_t.health
	_bs.advance(1.1)
	assert(hp_zi0 - e_t.health >= 23.0, "zhurong_inferno periodic burn failed")
	_despawn_unit(e_t)
	_mark_blessing(&"zhurong_inferno")

	# 19. zhurong_melt
	_reset_installed_cards()
	_apply_card(&"zhurong_melt", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.use_layered_defense = true; e_t.armor_shell_remaining = 5.0
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(e_t.health <= 780.0, "zhurong_melt shell break burst failed: hp=%.1f" % e_t.health)
	_despawn_unit(e_t)
	_mark_blessing(&"zhurong_melt")

	# 20. zhurong_spread
	_reset_installed_cards()
	_apply_card(&"zhurong_spread", null)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 10.0)
	var sp_burn := BuffDefinition.new()
	sp_burn.buff_id = &"burn"; sp_burn.group_id = &"burn"; sp_burn.duration = 4.0
	_bs.acquire(sp_burn, tower, e_t)
	await physics_frame; await physics_frame
	var e_sp_n := _spawn_enemy(Vector3(15.5, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(not e_t.is_alive() and _bs.has_active_group(e_sp_n, &"burn"), "zhurong_spread death contagion failed")
	_despawn_unit(e_t); _despawn_unit(e_sp_n)
	_mark_blessing(&"zhurong_spread")

	# H) 5/5 Pantheon Resonances — STRICT PER-RESONANCE ISOLATION + RUNTIME EFFECT VERIFICATION
	# 1. zhurong_resonance: burn_blocks_regen + death burn spread (without zhurong_spread!)
	_reset_installed_cards()
	for cid in [&"zhurong_ember", &"zhurong_inferno", &"zhurong_melt"]:
		_apply_card(cid, null)
	assert(_bctx.synergies.get_active_tier(&"zhurong_resonance") == 0)
	var e_reg := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	var reg_clz = e_reg.clazz.duplicate(); reg_clz.affixes.assign([&"regen"]); e_reg.clazz = reg_clz
	e_reg.health = 500.0
	e_reg.process_affix_regen(1.0)
	assert(e_reg.health > 500.0, "regen must heal when not burning")
	var hp_reg_pre: float = e_reg.health
	var res_burn := BuffDefinition.new()
	res_burn.buff_id = &"burn"; res_burn.group_id = &"burn"; res_burn.duration = 4.0
	_bs.acquire(res_burn, tower, e_reg)
	e_reg.process_affix_regen(1.0)
	assert(is_equal_approx(e_reg.health, hp_reg_pre), "zhurong_resonance must block regen while burning")
	_despawn_unit(e_reg)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 10.0)
	await physics_frame; await physics_frame
	var e_zr2 := _spawn_enemy(Vector3(15.5, 0.165, 2.0), 1000.0)
	_bs.acquire(res_burn, tower, e_t)
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(not e_t.is_alive() and _bs.has_active_group(e_zr2, &"burn"), "zhurong_resonance must spread burn on kill")
	_despawn_unit(e_t); _despawn_unit(e_zr2)
	_tested_resonances[&"zhurong_resonance"] = true
	_resonances_count += 1
	print("  [PASS] Resonance: zhurong_resonance")

	# 2. leizhenzi_resonance: bounce_times +1 AND bounce_damage_retention +0.17
	_reset_installed_cards()
	var b_ret0: float = float(_bctx.global_stats.get(&"bounce_damage_retention", 0.65))
	for cid in [&"leizhenzi_arc", &"leizhenzi_chain", &"leizhenzi_stun"]:
		_apply_card(cid, null)
	assert(_bctx.synergies.get_active_tier(&"leizhenzi_resonance") == 0)
	assert(tower.bounce_times >= 2, "leizhenzi_resonance must grant +1 bounce_times beyond leizhenzi_chain")
	assert(float(_bctx.global_stats.get(&"bounce_damage_retention", 0.0)) > b_ret0 + 0.16)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	await physics_frame; await physics_frame
	var e_lr2 := _spawn_enemy(Vector3(16.0, 0.165, 2.0), 1000.0)
	await _drive_real_turret_attacks(tower, e_t, 1)
	tower.set_physics_process(false)
	for _bf in 60:
		if _sys_util.barrage_system._flights.is_empty():
			break
		await physics_frame
	tower.set_physics_process(true)
	await process_frame; await process_frame
	assert(e_lr2.health < 1000.0, "leizhenzi_resonance real bounce failed")
	_despawn_unit(e_t); _despawn_unit(e_lr2)
	_tested_resonances[&"leizhenzi_resonance"] = true
	_resonances_count += 1
	print("  [PASS] Resonance: leizhenzi_resonance")

	# 3. gonggong_resonance (WITHOUT gonggong_chill!): slow on primary hit + slow_armor_erode_bonus == 1.0
	_reset_installed_cards()
	for cid in [&"gonggong_buzhou", &"gonggong_erode", &"gonggong_tide"]:
		_apply_card(cid, null)
	assert(_bctx.synergies.get_active_tier(&"gonggong_resonance") == 0)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.armor_amount = 30.0
	var spd_gr0: float = e_t.move_speed
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"move_slow") and e_t.move_speed < spd_gr0, "gonggong_resonance must slow on hit")
	e_t.process_pantheon_debuffs(1.0)
	assert(e_t.armor_amount <= 23.2, "gonggong_resonance must double slow_armor_erode (3.5 -> 7.0/s), armor=%.2f" % e_t.armor_amount)
	_despawn_unit(e_t)
	_tested_resonances[&"gonggong_resonance"] = true
	_resonances_count += 1
	print("  [PASS] Resonance: gonggong_resonance")

	# 4. houtu_resonance: on_shell_broken -> stun (without gonggong_buzhou!)
	_reset_installed_cards()
	for cid in [&"houtu_shell", &"houtu_steadfast", &"houtu_suppress"]:
		_apply_card(cid, null)
	assert(_bctx.synergies.get_active_tier(&"houtu_resonance") == 0)
	e_t = _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	e_t.use_layered_defense = true; e_t.armor_shell_remaining = 5.0
	await _drive_real_turret_attacks(tower, e_t, 1)
	assert(_bs.has_active_group(e_t, &"stun") and not _bctx._get_control_service().is_allowed(e_t, &"CanMove"), "houtu_resonance shell break stun failed")
	_despawn_unit(e_t)
	_tested_resonances[&"houtu_resonance"] = true
	_resonances_count += 1
	print("  [PASS] Resonance: houtu_resonance")

	# 5. zhaogongming_resonance: cooldown_scale -0.15 + salvage_dust_bonus == 0.5
	_reset_installed_cards()
	var sk_zr = tower.skill_map["silence_seal"]
	var e_zr_cd := _spawn_enemy(Vector3(14.5, 0.165, 2.0), 1000.0)
	tower.mana = tower.max_mana
	await _cast_skill_via_player_ui(tower, "silence_seal", e_zr_cd, e_zr_cd.global_position, 0.1, false)
	var cd_base_zr: float = sk_zr.cool_down_timer.wait_time
	sk_zr.cool_down_timer.stop(); sk_zr.change_state(sk_zr.SKILL_STATE.Idle)
	_item_sys.backpack_items.append(_merge_svc.generate_random_item(2))
	var dust_base_zr: int = _item_sys.salvage_from_backpack(_item_sys.backpack_items.size() - 1, _bctx)
	for cid in [&"zhaogongming_forge", &"zhaogongming_gold", &"zhaogongming_luck"]:
		_apply_card(cid, null)
	assert(_bctx.synergies.get_active_tier(&"zhaogongming_resonance") == 0)
	tower.mana = tower.max_mana
	await _cast_skill_via_player_ui(tower, "silence_seal", e_zr_cd, e_zr_cd.global_position, 0.1, false)
	assert(sk_zr.cool_down_timer.wait_time < cd_base_zr * 0.9, "zhaogongming_resonance CDR failed")
	sk_zr.cool_down_timer.stop(); sk_zr.change_state(sk_zr.SKILL_STATE.Idle)
	_item_sys.backpack_items.append(_merge_svc.generate_random_item(2))
	var dust_res_zr: int = _item_sys.salvage_from_backpack(_item_sys.backpack_items.size() - 1, _bctx)
	assert(dust_res_zr > dust_base_zr, "zhaogongming_resonance salvage dust bonus failed")
	_despawn_unit(e_zr_cd)
	_tested_resonances[&"zhaogongming_resonance"] = true
	_resonances_count += 1
	print("  [PASS] Resonance: zhaogongming_resonance")

	_despawn_unit(tower)
	_despawn_unit(ally)


# =========================================================
# Helpers: Real Camera, Input, Player UI & Real Turret Combat
# =========================================================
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
	assert(_battle_input_cls.pointer_available(root, pt), "Unit screen pos blocked/offscreen: %s reason=%s over=%s" % [str(pt), _battle_input_cls.interaction_block_reason(root), str(_battle_input_cls.over_blocking_ui(root, pt))])
	_click_screen(pt)
	await process_frame
	await process_frame
	assert(_lvl.action_bar.active_unit == unit, "Clicking unit %s (id=%d) at %s did not select it in ActionBar (active=%s, picked=%s)" % [str(unit.title), unit.get_instance_id(), str(pt), str(_lvl.action_bar.active_unit), str(_rts_picker_cls.pick_unit(_cam, pt))])


func _cast_skill_via_player_ui(caster, skill_code: String, target_unit, target_pos: Vector3, advance_sec: float, check_mana_gate: bool = true) -> void:
	assert(caster.skill_map.has(skill_code), "Caster %s missing skill %s" % [caster.title, skill_code])
	await _select_unit_via_click(caster)
	var sk = caster.skill_map[skill_code]
	var sbc = _lvl.action_bar.skill_bar_comp
	if not is_instance_valid(sk.slot) and is_instance_valid(sbc) and sbc._skills.size() > sbc.PAGE_SIZE:
		var page_count := ceili(float(sbc._skills.size()) / float(sbc.PAGE_SIZE))
		for _p in page_count:
			if is_instance_valid(sk.slot):
				break
			sbc._change_page(1)
			await process_frame
	assert(is_instance_valid(sk.slot) and sk.slot.is_visible_in_tree(), "Skill %s missing visible ActionBar slot" % skill_code)

	if check_mana_gate and sk.mana_cost > 0.0:
		caster.mana = 0.0
		await process_frame
		await process_frame
		assert(sk._is_disabled, "Skill %s must be disabled at 0 mana" % skill_code)
		_click_screen(sk.slot.get_global_rect().get_center())
		await process_frame
		assert(sk.current_state == sk.SKILL_STATE.Idle and sk.cool_down_timer.is_stopped(), "Disabled skill %s must not cast on click" % skill_code)
		caster.mana = caster.max_mana
		await process_frame
		await process_frame
		assert(not sk._is_disabled, "Skill %s must re-enable when mana restored" % skill_code)

	assert(caster.mana >= sk.mana_cost, "Caster %s insufficient mana (%.1f < %.1f) for %s" % [caster.title, caster.mana, sk.mana_cost, skill_code])
	var mana_before: float = caster.mana
	_click_screen(sk.slot.get_global_rect().get_center())
	await process_frame

	if (int(sk.release_type) & 1) != 0:
		assert(sk.current_state == sk.SKILL_STATE.Targeted_Indicate and sk.mouse_click_check, "Skill %s must enter Targeted_Indicate" % skill_code)
		assert(_sos.main.player_controller.player_status == _sos.main.player_controller.PLAYER_STATUS.CHOOSING_TARGETED_UNIT)
		_frame_camera_on(target_unit.global_position)
		if target_unit.has_method(&"refresh_selection_bounds"):
			target_unit.refresh_selection_bounds()
		await physics_frame
		var tgt_pt: Vector2 = _cam.unproject_position(_rts_picker_cls.get_unit_world_aabb(target_unit).get_center())
		assert(_battle_input_cls.pointer_available(root, tgt_pt, sk), "Target screen pos blocked for %s" % skill_code)
		_click_screen(tgt_pt)
		await process_frame
		assert(sk.skill_context.target == target_unit, "Target click did not bind target for %s" % skill_code)
	elif (int(sk.release_type) & 16) != 0:
		assert(sk.current_state == sk.SKILL_STATE.Circle_Range_Indicate and sk.mouse_click_check, "Skill %s must enter Circle_Range_Indicate" % skill_code)
		_frame_camera_on(target_pos)
		await process_frame
		var gnd_pt: Vector2 = _cam.unproject_position(target_pos)
		assert(_battle_input_cls.pointer_available(root, gnd_pt, sk), "Ground screen pos blocked for %s" % skill_code)
		_click_screen(gnd_pt)
		await process_frame
		assert(sk.skill_context.target_position.distance_to(target_pos) <= 3.5, "Ground click missed target_pos for %s" % skill_code)

	if sk.mana_cost > 0.0:
		assert(caster.mana <= mana_before - sk.mana_cost + 1.0, "Mana not deducted for %s (mana=%.2f before=%.2f cost=%.2f state=%s disabled=%s rect=%s)" % [skill_code, caster.mana, mana_before, sk.mana_cost, str(sk.current_state), str(sk._is_disabled), str(sk.slot.get_global_rect())])
	assert(not sk.cool_down_timer.is_stopped(), "Cooldown timer not started for %s" % skill_code)
	assert(_sos.main.player_controller.player_status == _sos.main.player_controller.PLAYER_STATUS.DEFAULT)
	var steps := maxi(1, int(ceilf(advance_sec / 0.05)))
	for _s in steps:
		_bctx.advance(0.05, _sys_util.skill_system.combat_ticker, _bs)
		await process_frame


func _measure_next_real_crit_damage(tower, target) -> float:
	var crit_dmg := [-1.0]
	var rule := TriggerRuleDefinition.new()
	rule.rule_id = StringName("audit_crit_%d" % Time.get_ticks_usec())
	rule.event_name = &"on_damage_dealt"
	rule.scope = TriggerRuleDefinition.RuleScope.UNIT
	var lease: CombatTypes.Lease = _bctx.rules.register_rule(rule, tower, "audit_crit", func(p: CombatEventPayload) -> void:
		if p.target == target and p.damage_ctx != null and p.damage_ctx.damage_type == _dmg_ctx_cls.DamageType.CRITICAL and crit_dmg[0] < 0.0:
			crit_dmg[0] = p.damage_result.health_damage if p.damage_result != null else p.damage_ctx.damage
	)
	for _i in 20:
		await _drive_real_turret_attacks(tower, target, 1)
		if crit_dmg[0] >= 0.0:
			break
	_bctx.rules.release(lease)
	assert(crit_dmg[0] > 0.0, "Failed to land real crit")
	return crit_dmg[0]


func _drive_real_turret_attacks(tower, target, hits_needed: int, max_frames: int = 420) -> int:
	var hit_counter := [0]
	var rule := TriggerRuleDefinition.new()
	rule.rule_id = StringName("audit_real_hit_%d" % Time.get_ticks_usec())
	rule.event_name = &"on_primary_hit"
	rule.scope = TriggerRuleDefinition.RuleScope.UNIT
	var lease: CombatTypes.Lease = _bctx.rules.register_rule(rule, tower, "audit_hit_cnt", func(p: CombatEventPayload) -> void:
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


func _run_merge_great_batch(keep_existing: bool) -> int:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261201
	_item_sys._drop_rng = rng
	var greats := 0
	for _i in 40:
		var idx0: int = _item_sys.backpack_items.size()
		for _j in 3:
			_item_sys.backpack_items.append(_merge_svc.generate_random_item(1, rng))
		var merge_idxs: Array[int] = [idx0, idx0 + 1, idx0 + 2]
		var out = _item_sys.merge_three_from_backpack(merge_idxs, _bctx)
		if out != null and out.rarity_tier >= 3:
			greats += 1
	return greats


func _run_drop_batch() -> int:
	var rng := RandomNumberGenerator.new()
	rng.seed = 20261202
	_item_sys._drop_rng = rng
	_item_sys.pity_misses = 0
	var norm := _spawn_enemy(Vector3(15.0, 0.165, 0.0), 100.0)
	var total := 0
	for _i in 200:
		total += _item_sys.roll_roguelike_drop(norm, _bctx).size()
	_despawn_unit(norm)
	return total


func _spawn_tower(tower_id: StringName, pos: Vector3) -> Node:
	var tres = _registry.get_tower(tower_id)
	assert(tres != null, "Missing tower resource: %s" % String(tower_id))
	var t = _sys_util.unit_system.create_unit(tres, 0)
	_lvl.turret_manager.add_child(t)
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


func _spawn_enemy(pos: Vector3, hp_val: float, path_dist: float = -1.0) -> Node:
	var e = _sys_util.unit_system.create_unit(_enemy_res, 1)
	_lvl.add_child(e)
	if _baked_path != null and path_dist >= 0.0:
		e._mover.set_baked_path(_baked_path, 0.0, false)
		e._mover.set_progress_distance(path_dist)
	else:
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


func _deal_pure(src, tgt, dmg: float, tgt_mods: bool = true) -> float:
	var hp0: float = tgt.health
	var ctx = _dmg_ctx_cls.new(src, tgt, dmg, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.UNIT)
	ctx.ignore_defense = true
	_dmg_res_cls.resolve(ctx, false, tgt_mods)
	return hp0 - tgt.health


func _deal_phys(src, tgt, dmg: float) -> float:
	var hp0: float = tgt.health
	var ctx = _dmg_ctx_cls.new(src, tgt, dmg, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.UNIT)
	_dmg_res_cls.resolve(ctx, false, true)
	return hp0 - tgt.health


func _deal_skill(src, tgt, dmg: float) -> float:
	var hp0: float = tgt.health
	var ctx = _dmg_ctx_cls.new(src, tgt, dmg, _dmg_ctx_cls.DamageType.NORMAL, _dmg_ctx_cls.DamageSourceType.SKILL)
	_dmg_res_cls.resolve(ctx, false, true)
	return hp0 - tgt.health


func _equip_legendary(tower, rid: StringName):
	var m1 = _merge_svc.generate_random_item(4)
	var m2 = _merge_svc.generate_random_item(4)
	var res: Dictionary = _merge_svc.craft_legendary_recipe(m1, m2, rid, 500)
	var item_res = res.get("item")
	assert(item_res != null, "Failed to craft legendary: " + String(rid))
	var inst = _item_sys.grant_item(tower, item_res)
	assert(inst != null, "Failed to equip legendary: " + String(rid))
	return inst


func _unequip_item(inst) -> void:
	if is_instance_valid(inst):
		_item_sys.remove_item_from_inventory(inst)


func _apply_card(cid: StringName, target_unit: Object) -> void:
	var c = _registry.get_blessing(cid)
	assert(c != null, "Missing blessing: " + String(cid))
	assert(_bctx.draft.apply_card(c, _bctx, target_unit, _lvl.builder, true), "Failed to apply blessing: " + String(cid))


func _reset_installed_cards() -> void:
	for sub in _bctx._scoped_bundles.values():
		for sc in sub.mounts.values():
			sc.release_all()
	_bctx._scoped_bundles.clear()
	for sc in _bctx._persistent_scopes:
		if sc != null:
			sc.release_all()
	_bctx._persistent_scopes.clear()
	_bctx.draft.card_stacks.clear()
	_bctx.draft.taken_card_ids.clear()
	_bctx.draft.pantheon_counts.clear()
	_bctx.kill_streak = 0
	_bctx._wave_streak_reached.clear()
	_bctx.recompute_synergies()
	if not _initial_global_stats.is_empty():
		_bctx.global_stats.clear()
		for k in _initial_global_stats.keys():
			_bctx.global_stats[k] = _initial_global_stats[k]
	_bctx.advance(2.0, _sys_util.skill_system.combat_ticker, _bs)


func _mark_buff(id: StringName) -> void:
	_tested_buffs[id] = true
	print("  [PASS] Buff: %s" % String(id))


func _mark_leg(id: StringName) -> void:
	_tested_legendaries[id] = true
	print("  [PASS] Legendary: %s" % String(id))


func _mark_skill(id: String) -> void:
	_tested_skills[id] = true
	print("  [PASS] TowerSkill: %s" % id)


func _mark_blessing(id: StringName) -> void:
	_tested_blessings[id] = true
	print("  [PASS] Blessing: %s" % String(id))
