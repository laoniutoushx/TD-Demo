extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var attr_svc = load("res://System/combat/attribute_service.gd").new()
	var ctrl_svc = load("res://System/combat/control_service.gd").new()
	var ctx = load("res://System/combat/battle_context.gd").new(1, 777, attr_svc, ctrl_svc)
	var catalog = load("res://System/combat/pantheon_blessing_catalog.gd")

	catalog.install_into(ctx)
	assert(ctx.draft.pool.size() == 48, "Expected 48 pantheon cards")

	var triggers: Array = []
	ctx.blessing_draft_requested.connect(func(kind: StringName, count: int, min_rarity: int):
		triggers.append({"kind": kind, "count": count, "min_rarity": min_rarity})
	)

	# 25 kills -> triggers kill_milestone 3-pick-1
	for i in range(25):
		var p = load("res://System/combat/combat_event_payload.gd").new()
		ctx.record_kill(p)
	assert(triggers.size() == 1 and triggers[0]["kind"] == &"kill_milestone" and triggers[0]["count"] == 3)

	# Wave 3 clear -> triggers wave_clear 4-pick-1 with min_rarity=1 (RARE)
	ctx.on_wave_cleared_check(3)
	assert(triggers.size() == 2 and triggers[1]["kind"] == &"wave_clear" and triggers[1]["count"] == 4 and triggers[1]["min_rarity"] == 1)

	# Roll weighted offer & verify slot 0 respects min_rarity
	var offer = ctx.draft.roll_weighted_offer(4, 3, 1)
	assert(offer.size() == 4 and offer[0].rarity >= 1)

	print("PANTHEON_BLESSING_DRAFT_OK")
	quit(0)
