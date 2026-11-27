extends Node

signal hand_detected(hand_id: int, handedness: String, is_pinching: bool)
signal gesture_triggered(gesture_name: String)
signal landmark_updated(hand_id: int, landmarks: Array)
signal camera_frame_updated(texture: ImageTexture)
signal debug_overlay_updated(debug_data: Dictionary)

@export var use_standalone_binary: bool = false
@export var server_port: int = 8765

var socket := WebSocketPeer.new()
var python_process_id: int = -1
var is_connected_to_server := false
var ws_url := "ws://127.0.0.1:8765"

var _camera_texture: ImageTexture = null
var _preview_enabled: bool = true
var _preview_width: int = 800
var _preview_height: int = 450
var _preview_quality: int = 65
var _preview_fps: float = 24.0

func _ready() -> void:
	get_tree().set_auto_accept_quit(false)
	ws_url = "ws://127.0.0.1:%d" % server_port

	_launch_python_process()
	_connect_to_server()

func _process(_delta: float) -> void:
	socket.poll()
	var state := socket.get_ready_state()

	if state == WebSocketPeer.STATE_OPEN:
		if not is_connected_to_server:
			is_connected_to_server = true
			print("[VisionBridge] Connected to Python Vision Service.")
			set_preview_stream_enabled(
				_preview_enabled,
				_preview_width,
				_preview_height,
				_preview_quality,
				_preview_fps
			)

		while socket.get_available_packet_count() > 0:
			var packet := socket.get_packet()
			var text_packet := packet.get_string_from_utf8()
			_parse_packet(text_packet)

	elif state == WebSocketPeer.STATE_CLOSING:
		pass
	elif state == WebSocketPeer.STATE_CLOSED:
		if is_connected_to_server:
			is_connected_to_server = false
			print("[VisionBridge] Disconnected from Vision Service.")

func set_preview_stream_enabled(enabled: bool, width: int = 800, height: int = 450, quality: int = 65, fps: float = 24.0) -> void:
	_preview_enabled = enabled
	_preview_width = width
	_preview_height = height
	_preview_quality = quality
	_preview_fps = fps

	if socket.get_ready_state() == WebSocketPeer.STATE_OPEN:
		socket.send_text(JSON.stringify({
			"type": "set_preview",
			"enabled": enabled,
			"width": width,
			"height": height,
			"quality": quality,
			"fps": fps
		}))

func _connect_to_server() -> void:
	print("[VisionBridge] Connecting to %s..." % ws_url)
	socket.connect_to_url(ws_url)

func _parse_packet(json_str: String) -> void:
	var json := JSON.new()
	var error := json.parse(json_str)
	if error != OK:
		return

	var data = json.get_data()
	if typeof(data) != TYPE_DICTIONARY:
		return

	if data.has("hands"):
		for hand in data["hands"]:
			var h_id: int = int(hand.get("id", 0))
			var h_side: String = str(hand.get("handedness", "Unknown"))
			var pinching: bool = bool(hand.get("is_pinching", false))
			var lms: Array = hand.get("landmarks", [])

			emit_signal("hand_detected", h_id, h_side, pinching)
			emit_signal("landmark_updated", h_id, lms)

			if pinching:
				emit_signal("gesture_triggered", "pinch_" + h_side.to_lower())

	if data.has("debug") and typeof(data["debug"]) == TYPE_DICTIONARY:
		emit_signal("debug_overlay_updated", data["debug"])

	if data.has("frame_b64") and _preview_enabled:
		var bytes := Marshalls.base64_to_raw(str(data["frame_b64"]))
		var img := Image.new()
		if img.load_jpg_from_buffer(bytes) == OK:
			if _camera_texture == null or _camera_texture.get_width() != img.get_width() or _camera_texture.get_height() != img.get_height():
				_camera_texture = ImageTexture.create_from_image(img)
			else:
				_camera_texture.update(img)
			emit_signal("camera_frame_updated", _camera_texture)

func _launch_python_process() -> void:
	var script_path := ProjectSettings.globalize_path("res://addons/vision_framework/python/main.py")
	var python_executable := "python3" if not OS.has_feature("windows") else "python"
	var args: PackedStringArray = [script_path]

	if use_standalone_binary:
		if OS.has_feature("windows"):
			python_executable = ProjectSettings.globalize_path("res://addons/vision_framework/bin/vision_service.exe")
		else:
			python_executable = ProjectSettings.globalize_path("res://addons/vision_framework/bin/vision_service")
		args = []

	print("[VisionBridge] Launching Python process: ", python_executable, " ", args)
	python_process_id = OS.create_process(python_executable, args, true)

	if python_process_id == -1:
		push_error("[VisionBridge] Failed to launch Python process! Check Python PATH or binary path.")

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_EXIT_TREE:
		_cleanup_process()
		get_tree().quit()

func _cleanup_process() -> void:
	if python_process_id != -1:
		print("[VisionBridge] Terminating Python process (PID: %d)..." % python_process_id)
		if OS.has_feature("windows"):
			OS.execute("taskkill", ["/pid", str(python_process_id), "/f", "/t"])
		else:
			OS.execute("kill", ["-9", str(python_process_id)])
		python_process_id = -1
	socket.close()
