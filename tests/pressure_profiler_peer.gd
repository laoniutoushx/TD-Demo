extends SceneTree

var _server := TCPServer.new()
var _socket: StreamPeerTCP
var _packets := PacketPeerStream.new()
var _output: String
var _collecting := false
var _frames: Array = []
var _signatures: Dictionary = {}


func _initialize() -> void:
	var args := OS.get_cmdline_user_args()
	if args.size() != 1 or _server.listen(0, "127.0.0.1") != OK:
		quit(1)
		return
	_output = args[0]
	var port_file := FileAccess.open(_output + ".port", FileAccess.WRITE)
	if port_file == null:
		quit(1)
		return
	port_file.store_string(str(_server.get_local_port()))
	_packets.input_buffer_max_size = 8 << 20
	process_frame.connect(_poll)


func _poll() -> void:
	if _socket == null:
		if not _server.is_connection_available():
			return
		_socket = _server.take_connection()
		_server.stop()
		_packets.stream_peer = _socket
	_socket.poll()
	while _packets.get_available_packet_count() > 0:
		var packet: Variant = _packets.get_var(false)
		if not packet is Array or packet.size() != 3 or not packet[2] is Array:
			continue
		match packet[0]:
			"pressure:sample_start":
				_collecting = true
			"servers:profile_frame":
				if _collecting:
					_frames.append(packet[2])
			"servers:function_signature":
				var signature_data: Array = packet[2]
				if _collecting and signature_data.size() == 2:
					_signatures[signature_data[1]] = signature_data[0]
			"pressure:sample_end":
				var output := FileAccess.open(_output, FileAccess.WRITE)
				if output == null:
					quit(1)
					return
				output.store_string(JSON.stringify({"frames": _frames, "functions": _signatures}))
				quit()
				return
	if _socket.get_status() != StreamPeerTCP.STATUS_CONNECTED:
		quit(1)
