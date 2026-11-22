extends Node3D

var _rules: RuleService
var _wave_lease: CombatTypes.Lease
var _unit: BaseUnit


func action(talent_context: TalentContext) -> void:
	var source_unit: BaseUnit = talent_context.source
	if not is_instance_valid(source_unit) or not source_unit.is_alive():
		return
	var level := SOS.main.level_controller._cur_scene as Level
	if not is_instance_valid(level) or level.combat_context == null:
		return
	_release_rule()
	_unit = source_unit
	_rules = level.combat_context.rules
	var rule := TriggerRuleDefinition.new()
	rule.rule_id = StringName("greedy_%d" % get_instance_id())
	rule.event_name = &"on_wave_start"
	rule.scope = TriggerRuleDefinition.RuleScope.GLOBAL
	_wave_lease = _rules.register_rule(rule, _unit, "", _grant_wave_income)
	if not tree_exiting.is_connected(_release_rule):
		tree_exiting.connect(_release_rule, CONNECT_ONE_SHOT)


func _grant_wave_income(event: CombatEventPayload) -> void:
	if not is_instance_valid(_unit) or not _unit.is_alive():
		return
	var player := SOS.main.player_controller
	var wave_index: int = int(event.meta.get("wave_index", 0))
	player.set_money(_unit, player.money + wave_index * 100)


func _release_rule() -> void:
	if _rules != null and _wave_lease != null and _wave_lease.is_valid():
		_rules.release(_wave_lease)
	_rules = null
	_wave_lease = null
