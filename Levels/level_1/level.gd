class_name Level extends Node3D

const CpuDetail = preload("res://System/combat/cpu_detail.gd")

@onready var ui: Node = $UI
@onready var action_bar: ActionBar = $ActionBar
@onready var builder: Turret = %JingweiBuilder
# Compatibility for existing level checks and review tools.
@onready var gdbot: Turret = builder
@onready var turret_manager: TurretManager = $TurretManager
@onready var wave_manager: WaveManager = $WaveManager

const JingweiRoster = preload("res://Unit/player/jingwei/jingwei_roster.gd")
const BattleContext = preload("res://System/combat/battle_context.gd")
const PantheonCatalogScript = preload("res://System/combat/pantheon_blessing_catalog.gd")
const PopulationHudScript = preload("res://Components/hud/population_hud.gd")
const TurretEvolutionHudScript = preload("res://Components/hud/turret_evolution_hud.gd")
const PlayerBuildOverviewHudScript = preload("res://Components/hud/player_build_overview_hud.gd")
const WarehouseTowerScript = preload("res://Unit/turret/scenes/warehouse_tower.gd")
const ItemTransferControllerScript = preload("res://Components/hud/item_transfer_controller.gd")
const CampaignSessionCoordinatorScript = preload("res://System/combat/campaign_session_coordinator.gd")
const PrototypeSandboxBootstrapScript = preload("res://Levels/level_1/prototype_sandbox_bootstrap.gd")
const CrowdVisualDirectorScript = preload("res://System/unit_system/crowd_visual_director.gd")
const EnemySimulationManagerScript = preload("res://System/unit_system/enemy_simulation_manager.gd")

@export var enable_pantheon_blessings: bool = false
var combat_context: BattleContext
var proxy_pool: Variant
var native_enemies: Variant
var draft_overlay: Control = null
var population_hud: Control = null
var forge_overlay: Control = null
var evolution_bar: HBoxContainer = null
var material_picker: PanelContainer = null
var campaign_start_wave_button: Button = null
var _evolution_hud: Control = null
var build_overview_hud: Control = null
var warehouse_tower: Node3D = null
var item_transfer_controller: Node = null
var _campaign_coordinator: Node = null
var _extra_builders: Array[Node] = []
var _picker_candidates: Array[Turret]:
	get:
		return _evolution_hud.get(&"_picker_candidates") if is_instance_valid(_evolution_hud) else []


func _enter_tree() -> void:
	combat_context = BattleContext.new(SOS.main.level_controller.session_id)
	combat_context.open_world()
	if SOS.main.level_controller._cur_scene == self:
		load("res://System/damage_system/damage_resolver.gd").set_active_battle(combat_context)
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.campaign_active:
		enable_pantheon_blessings = true
	if enable_pantheon_blessings:
		var deity_catalog := preload("res://System/combat/five_deity_catalog.gd")
		combat_context.draft.register_cards(deity_catalog.cards())
		for resonance in PantheonCatalogScript.build_resonances():
			combat_context.synergies.register_definition(resonance)
		combat_context.synergies.register_definition(deity_catalog.wood_resonance())
		combat_context.blessing_draft_requested.connect(_on_blessing_draft_requested)


func _on_blessing_draft_requested(kind: StringName, pick_count: int, min_rarity: int) -> void:
	if is_instance_valid(_campaign_coordinator):
		_campaign_coordinator.on_blessing_draft_requested(kind, pick_count, min_rarity)


func _physics_process(delta: float) -> void:
	if combat_context == null or not SOS.main.level_controller.battle_active:
		return
	var pressure := preload("res://System/combat/combat_pressure_metrics.gd")
	var started := pressure.begin()
	if CpuDetail.active: CpuDetail.push("level")
	combat_context.advance(delta, SystemUtil.skill_system.combat_ticker, SystemUtil.buff_system.buff_service)
	if CpuDetail.active: CpuDetail.pop()
	pressure.end("level_physics_total", started)


func _exit_tree() -> void:
	# Release the two shared skinned models while their materials are
	# still valid. Detached levels can be reattached without rebuilding.
	if is_queued_for_deletion():
		for actor in [builder, get_node_or_null("InitialBuilderTower")]:
			if is_instance_valid(actor):
				var visual := (actor as Node).get_node_or_null(^"Pivot/Visual")
				if visual != null:
					for body in visual.find_children("*", "MeshInstance3D", true, false):
						body.mesh = null
	if native_enemies != null:
		native_enemies.close()
	if combat_context != null:
		combat_context.clear()
		if combat_context.world != null:
			combat_context.world.end_session()
		load("res://System/damage_system/damage_resolver.gd").clear_active_battle(combat_context)


func _ready() -> void:
	var health_layer := CanvasLayer.new()
	health_layer.layer = 0
	add_child(health_layer)
	var health_bars := Control.new()
	health_bars.set_script(preload("res://Components/health_bar/screen_health_bars.gd"))
	health_layer.add_child(health_bars)

	var crowd_director := CrowdVisualDirectorScript.new()
	crowd_director.name = "CrowdVisualDirector"
	add_child(crowd_director)

	var enemy_sim_mgr := EnemySimulationManagerScript.new()
	enemy_sim_mgr.battle = combat_context
	enemy_sim_mgr.name = "EnemySimulationManager"
	add_child(enemy_sim_mgr)

	SOS.main.apply_graphics(self)
	var hterrain := get_node_or_null("Ground/HTerrain")
	if is_instance_valid(hterrain) and not hterrain.visible:
		hterrain.set_process(false)
		hterrain.set_physics_process(false)
	SignalBus.bgm_volume_changed.connect(self._on_bgm_volume_changed)

	# Inject domain service ports into BattleContext so combat rules stay decoupled from scene tree globals.
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.player_controller):
		combat_context.set_economy_port(SOS.main.player_controller)
	if is_instance_valid(wave_manager):
		combat_context.set_population_port(wave_manager.population_service)
	if is_instance_valid(SystemUtil.buff_system):
		combat_context.set_buff_service(SystemUtil.buff_system.buff_service)

	var is_campaign: bool = is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.campaign_active
	if not is_campaign:
		JingweiRoster.grant_to(builder)
	combat_context.register_unit(builder)
	var initial_builder_tower := get_node_or_null("InitialBuilderTower") as BaseUnit
	if is_instance_valid(initial_builder_tower):
		if not is_campaign:
			JingweiRoster.grant_to(initial_builder_tower)
		combat_context.register_unit(initial_builder_tower)

	var modal_layer := CanvasLayer.new()
	modal_layer.layer = 30
	add_child(modal_layer)

	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.campaign_active and is_instance_valid(wave_manager):
		_campaign_coordinator = CampaignSessionCoordinatorScript.new()
		_campaign_coordinator.name = "CampaignSessionCoordinator"
		add_child(_campaign_coordinator)
		var active_campaign_id: StringName = SOS.main.level_controller.current_campaign_id
		_campaign_coordinator.setup_campaign(self, modal_layer, active_campaign_id)
		draft_overlay = _campaign_coordinator.draft_overlay
		campaign_start_wave_button = _campaign_coordinator.start_wave_button

	if is_instance_valid(wave_manager) and combat_context.world != null:
		combat_context.register_wave_specs(wave_manager.wave_resources, wave_manager.native_spec_roots())
		if combat_context.combat_specs != null:
			proxy_pool = load("res://System/unit_system/combat_proxy_pool.gd").attach_level(self, combat_context)
			if is_instance_valid(proxy_pool):
				var director: Variant = load("res://System/combat/native_enemy_director.gd").new()
				if director.configure(self, crowd_director):
					native_enemies = director
					enemy_sim_mgr.native_enemies = director

	if is_instance_valid(wave_manager) and wave_manager.use_population_cap_mode:
		combat_context.global_stats[&"armor_min_damage_ratio"] = 0.15
		population_hud = PopulationHudScript.new()
		health_layer.add_child(population_hud)
		population_hud.set_anchors_and_offsets_preset(Control.PRESET_TOP_LEFT)
		population_hud.offset_left = 176.0
		population_hud.offset_top = 12.0
		population_hud.bind_service(wave_manager.population_service)

	_evolution_hud = TurretEvolutionHudScript.new()
	_evolution_hud.name = "TurretEvolutionHud"
	modal_layer.add_child(_evolution_hud)
	_evolution_hud.setup(self, modal_layer)
	forge_overlay = _evolution_hud.forge_overlay
	evolution_bar = _evolution_hud.evolution_bar

	build_overview_hud = PlayerBuildOverviewHudScript.new()
	build_overview_hud.name = "PlayerBuildOverviewHud"
	modal_layer.add_child(build_overview_hud)
	build_overview_hud.setup(self, modal_layer)

	warehouse_tower = WarehouseTowerScript.new()
	warehouse_tower.name = "WarehouseTower"
	add_child(warehouse_tower)
	warehouse_tower.global_position = Vector3(5.0, 0.165, 0.0)
	if SOS.main.level_controller.campaign_active:
		var gate := preload("res://Unit/turret/scenes/challenge_gate.gd").new() as Node3D
		gate.name = "ChallengeGate"
		add_child(gate)
		gate.global_position = warehouse_tower.global_position + Vector3(0.0, 0.0, 3.6)

	item_transfer_controller = ItemTransferControllerScript.new()
	item_transfer_controller.name = "ItemTransferController"
	add_child(item_transfer_controller)
	item_transfer_controller.setup(self, modal_layer)

	if wave_manager.manual_waves and is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.prototype_active:
		draft_overlay = PrototypeSandboxBootstrapScript.setup_prototype_mode(self)

	$BGMPlayer.bus = "Music"
	$BGMPlayer.volume_db = 0.0


func open_challenge_menu() -> void:
	if is_instance_valid(_evolution_hud):
		_evolution_hud.open_challenge_menu()


func _on_bgm_volume_changed(_value: float) -> void:
	$BGMPlayer.volume_db = 0.0


func spawn_extra_builder() -> BaseUnit:
	var extra: BaseUnit = (load("res://Unit/player/jingwei/jingwei_builder.tscn") as PackedScene).instantiate() as BaseUnit
	add_child(extra)
	var offset := Vector3(2.5 * float(_extra_builders.size() + 1), 0.0, 0.0)
	extra.global_position = builder.global_position + offset
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.level_controller) and SOS.main.level_controller.campaign_active and is_instance_valid(_campaign_coordinator):
		_campaign_coordinator.register_campaign_towers_on_builder(extra, SOS.main.level_controller.current_campaign_id)
	else:
		JingweiRoster.grant_to(extra)
	_extra_builders.append(extra)
	if combat_context != null:
		combat_context.register_unit(extra)
	if is_instance_valid(SOS.main) and is_instance_valid(SOS.main.message_bar):
		SOS.main.message_bar.set_message("已增派测试管理人 #%d" % _extra_builders.size())
	return extra


# Thin compatibility forwarders for tests and external callers.
func _trigger_selected_star_up() -> bool:
	return is_instance_valid(_evolution_hud) and _evolution_hud.trigger_star_up()


func _trigger_selected_branch() -> bool:
	return is_instance_valid(_evolution_hud) and _evolution_hud.trigger_branch()


func _trigger_selected_switch_form() -> bool:
	return is_instance_valid(_evolution_hud) and _evolution_hud.trigger_switch_form()


func _trigger_selected_sell() -> bool:
	return is_instance_valid(_evolution_hud) and _evolution_hud.trigger_sell()


func _trigger_selected_devour() -> bool:
	var ok: bool = is_instance_valid(_evolution_hud) and bool(_evolution_hud.call(&"trigger_devour"))
	if is_instance_valid(_evolution_hud):
		material_picker = _evolution_hud.get(&"material_picker") as PanelContainer
	return ok


func _trigger_selected_fuse() -> bool:
	var ok: bool = is_instance_valid(_evolution_hud) and bool(_evolution_hud.call(&"trigger_fuse"))
	if is_instance_valid(_evolution_hud):
		material_picker = _evolution_hud.get(&"material_picker") as PanelContainer
	return ok


func confirm_material_picker(candidate_idx: int = -1, recipe_id: StringName = &"") -> bool:
	return is_instance_valid(_evolution_hud) and _evolution_hud.confirm_material_picker(candidate_idx, recipe_id)
