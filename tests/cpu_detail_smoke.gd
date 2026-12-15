extends SceneTree

const Detail = preload("res://System/combat/cpu_detail.gd")


class Recipient extends RefCounted:
	var runtime := {"vitals_borrowed": false}
	var clazz := {"is_boss": false, "population_weight": 1}


func _coverage_contract() -> void:
	var target := Recipient.new()
	var ledger = Detail.CombatCoverage
	ledger.begin()
	assert(not Detail.active and ledger.identity(target) == "ordinary_actor")
	target.clazz.population_weight = 2
	assert(ledger.identity(target) == "elite")
	target.clazz.is_boss = true
	assert(ledger.identity(target) == "boss")
	target.runtime.vitals_borrowed = true
	assert(ledger.identity(target) == "proxy")
	ledger.add_event("hits", "native", 9)
	ledger.begin()
	assert(ledger.coverage.hits.native == 0)
	ledger.add_event("hits", "native", 2)
	var report: Dictionary = ledger.finish()
	assert(report.parts.hits.native == 2 and report.pending == 0 and not ledger.active)
	ledger.begin(true)
	ledger.add_event("hits", "native", 2)
	ledger.add_event("kills", "boss")
	assert(ledger.finish().parts == {"kills": {"native": 0, "elite": 0, "boss": 1}})


func _nested(depth: int) -> void:
	if not Detail.active:
		return
	Detail.push("resolve")
	if depth:
		_nested(depth - 1)
	Detail.pop()


func _initialize() -> void:
	assert(not Detail.active)
	_coverage_contract()
	_nested(2)
	Detail.CombatCoverage.begin()
	Detail.reset()
	Detail.CombatCoverage.pending_numeric[42] = true
	Detail.CombatCoverage.finish_numeric(42, "numeric")
	Detail.CombatCoverage.finish_numeric(42)
	Detail.CombatCoverage.pending_numeric[43] = true
	Detail.CombatCoverage.finish_numeric(43)
	assert(Detail.CombatCoverage.coverage.expirations.numeric == 1 and Detail.CombatCoverage.coverage.expirations.retired_during_expiry == 1)
	_nested(2)
	_nested(0)
	var data := Detail.finish()
	assert(data.errors == 0 and data.rows.size() == 3 and data.rows[0].calls == 2)
	assert(data.rows[0].us == data.rows[0].self_us + data.rows[1].us)
	assert(data.rows[1].us == data.rows[1].self_us + data.rows[2].us)
	Detail.CombatCoverage.begin()
	Detail.reset()
	Detail.push("unclosed")
	assert(Detail.finish().errors == 1)
	Detail.reset("core")
	assert(not Detail.damage and not Detail.aura)
	assert(Detail.finish().rows.is_empty())
	print("CPU_DETAIL_OK")
	quit()
