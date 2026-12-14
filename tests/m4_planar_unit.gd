extends "res://tests/m4_proxy_unit.gd"

var record: Callable


func take_damage(_damage_ctx: DamageCtx) -> bool:
	record.call(self)
	return true


func take_skill_damage(_damage_ctx: DamageCtx) -> bool:
	record.call(self)
	return true
