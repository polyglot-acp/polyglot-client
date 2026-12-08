extends Node

## Optional localhost NDJSON listener for Polyglot AgentStateEvent & runtime config updates.
## Wire format matches app/lib/session/agent_state_event.dart:
##   {"sessionId":"...","agentId":"...","state":"idle|thinking|talking|working|needs_permission|done|error",...}
## Also accepts host runtime config patches:
##   {"type":"config","preset":"eco|balanced|high","physics":"off|lite|full","interaction":"off|look|full"}

signal agent_state_received(state_name: String, detail: String)
signal config_patch_received(patch: Dictionary)

var _server: TCPServer
var _clients: Array[StreamPeerTCP] = []
var _buffers: Array[String] = []
var _port: int = 0


func start_listening(port: int) -> bool:
	stop_listening()
	if port <= 0:
		return false
	_server = TCPServer.new()
	var err: int = _server.listen(port, "127.0.0.1")
	if err != OK:
		push_warning("[PetIpcBridge] Failed to bind 127.0.0.1:%d (err=%d)" % [port, err])
		_server = null
		return false
	_port = port
	return true


func stop_listening() -> void:
	for c in _clients:
		c.disconnect_from_host()
	_clients.clear()
	_buffers.clear()
	if _server != null:
		_server.stop()
		_server = null
	_port = 0


func _process(_delta: float) -> void:
	if _server == null:
		return
	while _server.is_connection_available():
		var peer: StreamPeerTCP = _server.take_connection()
		if peer != null:
			peer.set_no_delay(true)
			_clients.append(peer)
			_buffers.append("")

	var i: int = _clients.size() - 1
	while i >= 0:
		var peer: StreamPeerTCP = _clients[i]
		peer.poll()
		var st: int = peer.get_status()
		if st == StreamPeerTCP.STATUS_NONE or st == StreamPeerTCP.STATUS_ERROR:
			_clients.remove_at(i)
			_buffers.remove_at(i)
			i -= 1
			continue
		var avail: int = peer.get_available_bytes()
		if avail > 0:
			var chunk: String = peer.get_utf8_string(avail)
			_buffers[i] += chunk
			var lines: PackedStringArray = _buffers[i].split("\n")
			_buffers[i] = lines[lines.size() - 1]
			for li in range(lines.size() - 1):
				_dispatch_line(lines[li].strip_edges())
		i -= 1


func _dispatch_line(line: String) -> void:
	if line == "":
		return
	var parsed: Variant = JSON.parse_string(line)
	if not (parsed is Dictionary):
		return
	var d: Dictionary = parsed
	if String(d.get("type", "")) == "config":
		config_patch_received.emit(d)
	elif d.has("state"):
		agent_state_received.emit(String(d["state"]), String(d.get("detail", "")))
