extends RefCounted

# A source can have many distinct WeakRef wrappers. Group by live object
# identity without keeping the owner alive. Rebinding never changes lease order.
var owners := {}
var by_lease := {}
var free_frames: Array[Frame] = []

class Frame:
	var expired: Array[int] = []
	var due: Dictionary[int, bool] = {}
	var compacted: Dictionary[int, bool] = {}
	var removed := -1
	var updated := -1
	var attribute := -1
	var control := -1

	func invalidate() -> void:
		removed = -1
		updated = -1
		attribute = -1
		control = -1


func bind(lid: int, reference: WeakRef) -> void:
	unbind(lid)
	if reference == null:
		return
	var source: Object = reference.get_ref()
	var key := source.get_instance_id() if source != null else -lid
	if not owners.has(key):
		owners[key] = [reference, {}]
	owners[key][1][lid] = true
	by_lease[lid] = key


func unbind(lid: int) -> void:
	if not by_lease.has(lid):
		return
	var key: int = by_lease[lid]
	by_lease.erase(lid)
	var leases: Dictionary = owners[key][1]
	leases.erase(lid)
	if leases.is_empty():
		owners.erase(key)


func begin() -> Frame:
	var frame: Frame = Frame.new() if free_frames.is_empty() else free_frames.pop_back()
	for key in owners:
		var bucket: Array = owners[key]
		if bucket[0].get_ref() == null:
			for lid: int in bucket[1]:
				frame.expired.append(lid)
	if frame.expired.size() > 1:
		frame.expired.sort()
	return frame


func finish(frame: Frame) -> void:
	frame.expired.clear()
	frame.due.clear()
	frame.compacted.clear()
	frame.invalidate()
	free_frames.append(frame)


func clear() -> void:
	owners.clear()
	by_lease.clear()
	free_frames.clear()
