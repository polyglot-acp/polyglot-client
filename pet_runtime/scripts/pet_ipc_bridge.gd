extends Node

## Bidirectional localhost NDJSON listener for Polyglot AgentStateEvent,
## multi-session Status HUD payloads, runtime config patches, and outbound
## user actions (e.g. clicking the pet/HUD to open Quick-Prompt or main window).
##
## Inbound wire messages (Flutter -> Godot):
##   {"sessionId":"...","agentId":"...","state":"idle|thinking|talking|working|needs_permission|done|error",...}
##   {"type":"status_hud","state":"...","primary":{...},"sessions":[...],"activeCount":2,"theme":"dark|light"}
##   {"type":"config","preset":"eco|balanced|high","physics":"off|lite|full","interaction":"off|look|full","status_hud":{...}}
##
## Outbound wire messages (Godot -> Flutter):
##   {"type":"action","action":"open_chat|open_main|...","payload":{...},"windowRect":[x,y,w,h]}

signal agent_state_received(state_name: String, detail: String)
signal status_hud_received(payload: Dictionary)
signal config_patch_received(patch: Dictionary)
signal client_connected
signal host_disconnected

const HOST_CONNECT_TIMEOUT_SEC := 12.0

var _server: TCPServer
var _clients: Array[StreamPeerTCP] = []
var _buffers: Array[String] = []
var _nodelay_applied: Array[bool] = []
var _port: int = 0
var _host_mode: bool = false
var _host_ever_connected: bool = false
var _host_connect_elapsed: float = 0.0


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
	print("[PolyglotPet] IPC listening on 127.0.0.1:%d" % port)
	return true


func connect_to_host(port: int) -> bool:
	stop_listening()
	if port <= 0:
		return false
	var peer := StreamPeerTCP.new()
	var err: int = peer.connect_to_host("127.0.0.1", port)
	if err != OK:
		push_warning("[PetIpcBridge] Failed to connect to host 127.0.0.1:%d (err=%d)" % [port, err])
		return false
	_clients.append(peer)
	_buffers.append("")
	_nodelay_applied.append(false)
	_port = port
	_host_mode = true
	_host_ever_connected = false
	_host_connect_elapsed = 0.0
	print("[PolyglotPet] IPC connecting to host 127.0.0.1:%d" % port)
	return true


func send_event(payload: Dictionary) -> void:
	if _clients.is_empty():
		return
	var line: String = JSON.stringify(payload) + "\n"
	var bytes: PackedByteArray = line.to_utf8_buffer()
	var i: int = _clients.size() - 1
	while i >= 0:
		var peer: StreamPeerTCP = _clients[i]
		peer.poll()
		if peer.get_status() == StreamPeerTCP.STATUS_CONNECTED:
			peer.put_data(bytes)
		i -= 1


func stop_listening() -> void:
	for c in _clients:
		c.disconnect_from_host()
	_clients.clear()
	_buffers.clear()
	_nodelay_applied.clear()
	if _server != null:
		_server.stop()
		_server = null
	_port = 0
	_host_mode = false
	_host_ever_connected = false
	_host_connect_elapsed = 0.0


func _process(delta: float) -> void:
	if _server == null and _clients.is_empty():
		return
	if _server != null:
		while _server.is_connection_available():
			var peer: StreamPeerTCP = _server.take_connection()
			if peer != null:
				peer.set_no_delay(true)
				_clients.append(peer)
				_buffers.append("")
				_nodelay_applied.append(true)
				client_connected.emit()

	var host_dropped: bool = false
	var i: int = _clients.size() - 1
	while i >= 0:
		var peer: StreamPeerTCP = _clients[i]
		peer.poll()
		var st: int = peer.get_status()
		if st == StreamPeerTCP.STATUS_NONE or st == StreamPeerTCP.STATUS_ERROR:
			_clients.remove_at(i)
			_buffers.remove_at(i)
			_nodelay_applied.remove_at(i)
			if _host_mode:
				host_dropped = true
			i -= 1
			continue
		if st == StreamPeerTCP.STATUS_CONNECTED and not _nodelay_applied[i]:
			peer.set_no_delay(true)
			_nodelay_applied[i] = true
			if _host_mode:
				_host_ever_connected = true
			client_connected.emit()
		if st == StreamPeerTCP.STATUS_CONNECTED:
			var avail: int = peer.get_available_bytes()
			if avail > 0:
				var chunk: String = peer.get_utf8_string(avail)
				_buffers[i] += chunk
				var lines: PackedStringArray = _buffers[i].split("\n")
				_buffers[i] = lines[lines.size() - 1]
				for li in range(lines.size() - 1):
					_dispatch_line(lines[li].strip_edges())
		i -= 1

	if host_dropped:
		_host_mode = false
		host_disconnected.emit()
		return
	if _host_mode and not _host_ever_connected:
		_host_connect_elapsed += delta
		if _host_connect_elapsed >= HOST_CONNECT_TIMEOUT_SEC:
			stop_listening()
			host_disconnected.emit()


func _dispatch_line(line: String) -> void:
	if line == "":
		return
	var parsed: Variant = JSON.parse_string(line)
	if not (parsed is Dictionary):
		return
	var d: Dictionary = parsed
	var msg_type: String = String(d.get("type", ""))
	if msg_type == "config":
		config_patch_received.emit(d)
	elif msg_type == "status_hud":
		status_hud_received.emit(d)
	elif d.has("state"):
		agent_state_received.emit(String(d["state"]), String(d.get("detail", "")))
