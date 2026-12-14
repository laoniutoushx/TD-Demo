# SignalBufferSystem.gd
extends Node

var _signal_buffers = {}

func buffer_signal(source: Signal, payload: Callable) -> void:
	if source.has_connections():
		source.emit(payload)
		return
	if not _signal_buffers.has(source):
		_signal_buffers[source] = []
	_signal_buffers[source].append(payload)


func connect_buffered(source: Signal, listener: Callable, cf: ConnectFlags = 0) -> void:
	if source.is_connected(listener) or source.connect(listener, cf) != OK:
		return
	var pending: Array = _signal_buffers.get(source, [])
	_signal_buffers.erase(source)
	for payload in pending:
		if not listener.is_valid() or not source.is_connected(listener):
			break
		if cf & CONNECT_ONE_SHOT:
			source.disconnect(listener)
		if cf & CONNECT_DEFERRED:
			listener.call_deferred(payload)
		else:
			listener.call(payload)
