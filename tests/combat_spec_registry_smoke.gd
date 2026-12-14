extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var specs = load("res://System/combat/combat_spec_registry.gd").new()
	var enemy = load("res://Unit/enemy/resources/prototype_ash_cluster.tres")
	var plague = load("res://Content/buffs/plague_blight.tres")
	var stun = load("res://Content/buffs/time_lock_stun.tres")
	var aura = load("res://Content/buffs/enemy_auras/enemy_aura_speed_buff.tres")
	var shield = load("res://Content/buffs/mechanics/mana_shield_odin.tres")
	var roots := [enemy, plague, stun, aura, shield, enemy]
	assert(specs.compile_resources(roots), str(specs.errors))
	assert(specs.enemy_id(enemy) == 1 and specs.enemy_rows.size() == specs.ENEMY_STRIDE)
	assert(specs.enemy_rows[0] == enemy.max_health and specs.enemy_rows[2] == enemy.move_speed)
	var i: int = (specs.buff_id(stun) - 1) * specs.BUFF_STRIDE
	assert(i >= 0 and specs.buff_rows[i + 6] == 96)
	i = (specs.buff_id(plague) - 1) * specs.BUFF_STRIDE
	assert(i >= 0 and int(specs.buff_rows[i + 7]) & specs.BuffFlags.SCRIPT_REQUIRED)
	assert(specs.dynamic_paths.has(plague.resource_path))
	i = (specs.buff_id(shield) - 1) * specs.BUFF_STRIDE
	assert(i >= 0 and specs.buff_rows[i + 1] == 2 and int(specs.buff_rows[i + 7]) & specs.BuffFlags.SCRIPT_REQUIRED)
	assert(specs.inventory().legacy_shields.has(shield.resource_path))
	assert(specs.inventory().script_buffs.has(shield.resource_path))
	i = (specs.buff_id(aura) - 1) * specs.BUFF_STRIDE
	assert(i >= 0 and specs.buff_rows[i + 9] == 1)
	var mi: int = int(specs.buff_rows[i + 8]) * specs.MODIFIER_STRIDE
	assert(specs.modifier_rows[mi] == 1 and specs.modifier_rows[mi + 1] == 1 and specs.modifier_rows[mi + 2] == 0.25)
	var buff_bytes: PackedByteArray = specs.buff_rows.to_byte_array()
	roots.reverse()
	assert(specs.compile_resources(roots) and specs.buff_rows.to_byte_array() == buff_bytes)
	var attrs = load("res://System/combat/attribute_service.gd").ATTRIBUTE_BASE_MAP
	assert(specs.ATTRIBUTES.size() == attrs.size())
	for k in attrs:
		assert(k in specs.ATTRIBUTES)
	var wave = load("res://Waves/WaveResource.gd").new()
	var direct = load("res://Unit/enemy/EnemySpawnResource.gd").new()
	direct.enemy_resource = enemy.duplicate(false)
	var named = load("res://Unit/enemy/EnemySpawnResource.gd").new()
	named.enemy_res_name = "prototype_ash_cluster"
	wave.enemy_spawner_resource.append(direct)
	wave.enemy_spawner_resource.append(named)
	assert(specs.compile_waves([wave]))
	assert(specs.enemy_id(direct.enemy_resource) == 1 and specs.enemy_id(enemy) == 2)
	assert(specs.enemy_resource(1) == direct.enemy_resource and specs.enemy_resource(2) == enemy)
	assert(specs.enemy_resource(0) == null and specs.enemy_resource(3) == null)
	assert(specs.buff_id(stun) == 0)
	assert(specs.inventory().legacy_shields.is_empty())
	direct.enemy_resource.move_speed = NAN
	assert(not specs.compile_waves([wave]) and specs.enemy_rows.is_empty() and specs.enemy_id(enemy) == 0)
	assert(specs.enemy_resource(1) == null)
	var campaign: Array = load("res://System/combat/campaign_20wave_factory.gd").build_20_wave_campaign()
	assert(campaign.size() == 40)
	assert(specs.compile_waves(campaign), str(specs.errors))
	assert(specs.inventory().enemies >= 20)
	var campaign_rows: PackedFloat64Array = specs.enemy_rows.duplicate()
	var auras: Array = load("res://System/combat/content_registry.gd").get_enemy_auras()
	assert(not auras.is_empty() and specs.compile_waves(campaign, auras), str(specs.errors))
	assert(specs.enemy_rows == campaign_rows)
	for bundle in auras:
		assert(specs.buff_id(bundle.aura_buff) != 0)
	var aura_prefix: PackedFloat64Array = specs.buff_rows.duplicate()
	var towers: Array = load("res://System/combat/content_registry.gd").combat_tower_roots()
	assert(not towers.is_empty() and specs.compile_waves(campaign, auras + towers), str(specs.errors))
	assert(specs.buff_rows.slice(0, aura_prefix.size()) == aura_prefix)
	assert(specs.buff_rows.size() > aura_prefix.size())
	assert(specs.enemy_rows == campaign_rows)
	assert(not specs.compile_waves(campaign, [null]) and specs.enemy_rows.is_empty())
	var malformed = shield.duplicate(false)
	malformed.group_id = &"other_lifetime"
	assert(not specs.compile_resources([malformed]) and specs.errors[0].contains("lifetime"))
	malformed.group_id = shield.group_id
	malformed.mana_shield_damage_blocked = INF
	assert(not specs.compile_resources([malformed]) and specs.errors[0].contains("shield"))
	malformed = stun.duplicate(true)
	malformed.duration = -1.0
	assert(not specs.compile_resources([malformed]) and specs.errors[0].contains("timer"))
	malformed.duration = 1.0
	malformed.controls.append(&"new_custom_control")
	assert(specs.compile_resources([malformed]) and int(specs.buff_rows[7]) & specs.BuffFlags.SCRIPT_REQUIRED)
	malformed.modifiers.append(null)
	assert(not specs.compile_resources([malformed]) and specs.errors[0].contains("modifier"))
	var pulse = load("res://System/combat/effects/starfall_effect.gd").new()
	pulse.wave_interval = 0
	assert(not specs.compile_resources([pulse]) and specs.errors[0].contains("wave_interval"))
	var splash = load("res://System/combat/effects/splash_area_effect.gd").new()
	splash.sub_effects.append(splash)
	assert(not specs.compile_resources([splash]) and specs.errors[0].contains("recursive synchronous"))
	splash.sub_effects.clear()
	assert(not specs.compile_resources([load("res://System/combat/effect_definition.gd").new()]))
	assert(specs.errors[0].contains("unclassified"))
	print("M4_COMBAT_SPECS_OK")
	quit()
