extends Node

signal landmark_updated(hand_id: int, landmarks: Array)
signal hand_detected(hand_id: int, handedness: String, is_pinching: bool)
signal right_wink()
signal head_calibrated(calibrated: bool)
signal camera_frame_updated(texture: Texture2D)

@export var ws_url: String = "ws://127.0.0.1:8765"

var _socket := WebSocketPeer.new()
var _connected_logged := false
var _last_calibrated := false
var _debug_msg_count := 0

func _ready() -> void:
	print("[VisionBridge] _ready running, target ws_url=", ws_url)
	_connect_socket()

func _connect_socket() -> void:
	_socket = WebSocketPeer.new()
	var err := _socket.connect_to_url(ws_url)
	if err != OK:
		push_warning("[VisionBridge] WebSocket connect error: %s" % err)

func _process(_delta: float) -> void:
	_socket.poll()
	var state := _socket.get_ready_state()

	match state:
		WebSocketPeer.STATE_OPEN:
			if not _connected_logged:
				print("[VisionBridge] Connected to ", ws_url)
				_connected_logged = true

			while _socket.get_available_packet_count() > 0:
				var pkt := _socket.get_packet()
				var raw_text := pkt.get_string_from_utf8()
				_handle_message(raw_text)

		WebSocketPeer.STATE_CLOSING:
			pass

		WebSocketPeer.STATE_CLOSED:
			if _connected_logged:
				print("[VisionBridge] Disconnected from ", ws_url)
				_connected_logged = false

func _handle_message(raw_text: String) -> void:
	var parsed = JSON.parse_string(raw_text)
	if typeof(parsed) != TYPE_DICTIONARY:
		return

	var data: Dictionary = parsed
	if _debug_msg_count < 5:
		_debug_msg_count += 1
		print("[VisionBridge] MSG keys: ", data.keys(), " b64 len: ", str(data.get("camera_frame_b64", "")).length())

	if str(data.get("type", "")) != "frame_data":
		return

	var b64_str: String = str(data.get("camera_frame_b64", ""))
	if b64_str != "":
		var jpg_bytes: PackedByteArray = Marshalls.base64_to_raw(b64_str)
		var img := Image.new()
		if img.load_jpg_from_buffer(jpg_bytes) == OK:
			var tex := ImageTexture.create_from_image(img)
			camera_frame_updated.emit(tex)

	var head_cal := bool(data.get("head_calibrated", false))
	if head_cal and not _last_calibrated:
		_last_calibrated = true
		head_calibrated.emit(true)

	if bool(data.get("right_wink", false)):
		right_wink.emit()

	var hands: Array = data.get("hands", [])
	if hands.is_empty():
		landmark_updated.emit(0, [])
		return

	for h_item in hands:
		if typeof(h_item) != TYPE_DICTIONARY:
			continue
		var h_dict: Dictionary = h_item
		var hand_id := int(h_dict.get("hand_id", 0))
		var handedness := str(h_dict.get("handedness", "Right"))
		var is_pinching := bool(h_dict.get("is_pinching", false))
		var landmarks: Array = h_dict.get("landmarks", [])

		hand_detected.emit(hand_id, handedness, is_pinching)
		landmark_updated.emit(hand_id, landmarks)
