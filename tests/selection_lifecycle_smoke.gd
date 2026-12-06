extends SceneTree

func _initialize() -> void:
	call_deferred("_run")

func _require(condition: bool, message: String) -> void:
	if not condition:
		push_error(message)
		quit(1)

func _run() -> void:
	var main = load("res://Main.tscn").instantiate()
	root.add_child(main)
	await process_frame
	var level = main.level_controller.start_prototype()
	var player = main.player_controller
	var definition = level.builder.skill_map["prototype_repeater"].skill_meta_res.building_res
	var tower = main.unit_system.create_unit(definition, 0)
	level.turret_manager.add_child(tower)
	tower.set_meta(&"paid_feathers", 60)
	player.refresh_selection_units({tower.get_instance_id(): tower}, Vector3.ZERO, 0)
	_require(player.PlayerSelect.units() == [tower], "Tower must be selected before sale")
	_require(level.turret_manager.sell_prototype_tower(tower), "Selected tower must sell")
	_require(player.PlayerSelect.unit_map().is_empty(), "Sale must evict selection immediately")
	await process_frame
	_require(not is_instance_valid(tower) and level.action_bar.active_unit == null, "Sale must release the tower and clear the command bar")

	var draft = level.combat_context.draft
	var grant = null
	var gear = null
	for card in draft.pool:
		if card.card_id == &"sandbox_unlock_fox":
			grant = card
		elif card.card_id == &"sandbox_gear_overclock":
			gear = card
	draft.current_offer.assign([grant])
	_require(level.draft_overlay.open_draft(level), "Grant offer must open")
	level.draft_overlay._on_pick_card(grant)
	_require(draft.taken_card_ids.has(grant.card_id), "Grant must use the default builder after sale")

	var removed = main.unit_system.create_unit(definition, 0)
	level.turret_manager.add_child(removed)
	var builder = level.builder
	player.refresh_selection_units({removed.get_instance_id(): removed, builder.get_instance_id(): builder}, Vector3.ZERO, 0)
	removed.free()
	_require(player.PlayerSelect.units() == [builder], "Direct free must preserve the other selected unit")
	await process_frame
	_require(level.action_bar.active_unit == builder, "Command bar must activate the surviving unit")
	var survivor = main.unit_system.create_unit(definition, 0)
	level.turret_manager.add_child(survivor)
	survivor.set_meta(&"paid_feathers", 60)
	level.combat_context.register_unit(survivor)
	player.refresh_selection_units({builder.get_instance_id(): builder, survivor.get_instance_id(): survivor}, Vector3.ZERO, 0)
	draft.current_offer.assign([gear])
	_require(level.draft_overlay.open_draft(level), "Equipment offer must open")
	level.draft_overlay._on_pick_card(gear)
	builder.do_logical_death()
	_require(player.PlayerSelect.units() == [survivor], "Ordinary death must evict the builder immediately")
	await process_frame
	_require(draft.current_offer.has(gear) and level.draft_overlay.visible, "Lifecycle refresh must not select a draft target")
	level.draft_overlay._commit_target(survivor, false)
	_require(draft.taken_card_ids.has(gear.card_id), "Explicit selection must apply the pending equipment")
	await main.level_controller.restart_current_level()
	_require(main.player_controller.PlayerSelect.unit_map().is_empty(), "Restart must clear selection")
	await main.level_controller.return_to_menu()
	main.queue_free()
	await process_frame
	print("SELECTION_LIFECYCLE_OK")
	quit()
