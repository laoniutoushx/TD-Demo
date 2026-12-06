extends RefCounted

static var current: RandomNumberGenerator = null


static func next_float() -> float:
	return current.randf() if current != null else randf()


static func range_float(from_val: float, to_val: float) -> float:
	return current.randf_range(from_val, to_val) if current != null else randf_range(from_val, to_val)


static func range_int(from_val: int, to_val: int) -> int:
	return current.randi_range(from_val, to_val) if current != null else randi_range(from_val, to_val)
