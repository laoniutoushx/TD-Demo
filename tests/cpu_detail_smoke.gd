extends SceneTree

const Detail = preload("res://System/combat/cpu_detail.gd")


func _nested(depth: int) -> void:
	if not Detail.active:
		return
	Detail.push("resolve")
	if depth:
		_nested(depth - 1)
	Detail.pop()


func _initialize() -> void:
	assert(not Detail.active)
	_nested(2)
	Detail.reset()
	_nested(2)
	_nested(0)
	var data := Detail.finish()
	assert(data.errors == 0 and data.rows.size() == 3 and data.rows[0].calls == 2)
	assert(data.rows[0].us == data.rows[0].self_us + data.rows[1].us)
	assert(data.rows[1].us == data.rows[1].self_us + data.rows[2].us)
	Detail.reset()
	Detail.push("unclosed")
	assert(Detail.finish().errors == 1)
	Detail.reset("core")
	assert(not Detail.damage and not Detail.aura)
	assert(Detail.finish().rows.is_empty())
	print("CPU_DETAIL_OK")
	quit()
