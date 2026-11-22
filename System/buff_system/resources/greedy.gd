extends Buff

var _rules: RuleService
var _wave_lease: CombatTypes.Lease


func _ready() -> void:
	super._ready()
	var level := SOS.main.level_controller._cur_scene as Level
	if not is_instance_valid(level) or level.combat_context == null:
		return
	_rules = level.combat_context.rules
	var rule := TriggerRuleDefinition.new()
	rule.rule_id = StringName("greedy_%d" % get_instance_id())
	rule.event_name = &"on_wave_start"
	rule.scope = TriggerRuleDefinition.RuleScope.GLOBAL
	_wave_lease = _rules.register_rule(rule, unit, "", _grant_wave_income)
	tree_exiting.connect(_release_wave_rule, CONNECT_ONE_SHOT)


func _grant_wave_income(event: CombatEventPayload) -> void:
	if not is_instance_valid(unit) or not unit.is_alive():
		return
	var player := SOS.main.player_controller
	var wave_index: int = event.meta.get("wave_index", 0)
	player.set_money(unit, player.money + wave_index * 100)


func _release_wave_rule() -> void:
	_rules.release(_wave_lease)
	_rules = null
	_wave_lease = null
