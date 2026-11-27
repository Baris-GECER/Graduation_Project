extends CanvasLayer
class_name VisionCameraOverlay

signal mode_changed(mode_index: int, mode_label: String)
signal debug_toggled(enabled: bool)

enum Placement {
	HIDDEN,
	BACKGROUND,
	TOP_LEFT,
	TOP_RIGHT,
	BOTTOM_LEFT,
	BOTTOM_RIGHT,
	CUSTOM
}

const HAND_CONNECTIONS: Array[Array] = [
	[0, 1], [1, 2], [2, 3], [3, 4],        # Thumb
	[0, 5], [5, 6], [6, 7], [7, 8],        # Index
	[5, 9], [9, 10], [10, 11], [11, 12],   # Middle
	[9, 13], [13, 14], [14, 15], [15, 16], # Ring
	[13, 17], [17, 18], [18, 19], [19, 20],# Pinky
	[0, 17]                                # Palm base
]

@export var cycle_keycode: Key = KEY_F9
@export var debug_toggle_keycode: Key = KEY_F10
@export var show_debug_overlay: bool = true:
	set(value):
		show_debug_overlay = value
		_sync_debug_canvas_rect()
		if _debug_canvas:
			_debug_canvas.queue_redraw()
		emit_signal("debug_toggled", show_debug_overlay)

@export var margin_px: int = 16
@export var corner_size: Vector2 = Vector2(280, 158)
@export var background_modulate: Color = Color(1.0, 1.0, 1.0, 0.35)
@export var corner_modulate: Color = Color(1.0, 1.0, 1.0, 0.92)
@export var current_mode_index: int = 1

@export var modes: Array[Dictionary] = [
	{"label": "Hidden", "placement": Placement.HIDDEN, "custom_rect": Rect2(0.0, 0.0, 1.0, 1.0)},
	{"label": "Background", "placement": Placement.BACKGROUND, "custom_rect": Rect2(0.0, 0.0, 1.0, 1.0)},
	{"label": "Top Left", "placement": Placement.TOP_LEFT, "custom_rect": Rect2(0.0, 0.0, 1.0, 1.0)},
	{"label": "Top Right", "placement": Placement.TOP_RIGHT, "custom_rect": Rect2(0.0, 0.0, 1.0, 1.0)},
	{"label": "Bottom Left", "placement": Placement.BOTTOM_LEFT, "custom_rect": Rect2(0.0, 0.0, 1.0, 1.0)},
	{"label": "Bottom Right", "placement": Placement.BOTTOM_RIGHT, "custom_rect": Rect2(0.0, 0.0, 1.0, 1.0)},
]

var _texture_rect: TextureRect
var _debug_canvas: Control
var _latest_debug: Dictionary = {}

func _ready() -> void:
	layer = -10

	_texture_rect = TextureRect.new()
	_texture_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_texture_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	add_child(_texture_rect)

	_debug_canvas = Control.new()
	_debug_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_debug_canvas.visible = show_debug_overlay
	_debug_canvas.draw.connect(_on_draw_debug)
	add_child(_debug_canvas)

	if not Engine.is_editor_hint() and VisionBridge:
		VisionBridge.connect("camera_frame_updated", _on_camera_frame_updated)
		VisionBridge.connect("debug_overlay_updated", _on_debug_overlay_updated)

	get_viewport().size_changed.connect(_apply_current_mode)
	_apply_current_mode()

func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == cycle_keycode:
			cycle_next_mode()
		elif event.keycode == debug_toggle_keycode:
			toggle_debug_overlay()

func toggle_debug_overlay() -> void:
	show_debug_overlay = not show_debug_overlay

func set_debug_overlay_enabled(enabled: bool) -> void:
	show_debug_overlay = enabled

func cycle_next_mode() -> void:
	if modes.is_empty():
		return
	current_mode_index = (current_mode_index + 1) % modes.size()
	_apply_current_mode()
	var mode_dict: Dictionary = modes[current_mode_index]
	emit_signal("mode_changed", current_mode_index, str(mode_dict.get("label", "Mode")))

func set_mode_by_index(index: int) -> void:
	if modes.is_empty():
		return
	current_mode_index = clampi(index, 0, modes.size() - 1)
	_apply_current_mode()

func _on_camera_frame_updated(tex: ImageTexture) -> void:
	if _texture_rect and _texture_rect.visible:
		_texture_rect.texture = tex

func _on_debug_overlay_updated(debug_data: Dictionary) -> void:
	_latest_debug = debug_data
	if show_debug_overlay and _debug_canvas and _debug_canvas.visible:
		_debug_canvas.queue_redraw()

func _sync_debug_canvas_rect() -> void:
	if _debug_canvas == null or _texture_rect == null:
		return
	_debug_canvas.position = _texture_rect.position
	_debug_canvas.size = _texture_rect.size
	_debug_canvas.visible = _texture_rect.visible and show_debug_overlay

func _on_draw_debug() -> void:
	if not show_debug_overlay or _latest_debug.is_empty():
		return

	var canvas_size: Vector2 = _debug_canvas.size
	if canvas_size.x <= 0.0 or canvas_size.y <= 0.0:
		return

	var eyes: Array = _latest_debug.get("eyes", [])
	for pt in eyes:
		if typeof(pt) == TYPE_DICTIONARY:
			var pos := Vector2(float(pt.get("x", 0.0)) * canvas_size.x, float(pt.get("y", 0.0)) * canvas_size.y)
			_debug_canvas.draw_circle(pos, 5.0, Color.CYAN)

	var hands: Array = _latest_debug.get("hands", [])
	for hand in hands:
		if typeof(hand) != TYPE_DICTIONARY:
			continue
		var lms: Array = hand.get("landmarks", [])
		if lms.size() < 21:
			continue

		var is_pinching: bool = bool(hand.get("is_pinching", false))
		var bone_color: Color = Color.RED if is_pinching else Color.GREEN
		var joint_color: Color = Color.YELLOW if is_pinching else Color.WHITE

		var points: Array[Vector2] = []
		points.resize(lms.size())
		for i in range(lms.size()):
			var lm = lms[i]
			points[i] = Vector2(float(lm.get("x", 0.0)) * canvas_size.x, float(lm.get("y", 0.0)) * canvas_size.y)

		for pair in HAND_CONNECTIONS:
			_debug_canvas.draw_line(points[pair[0]], points[pair[1]], bone_color, 2.0)

		for pt in points:
			_debug_canvas.draw_circle(pt, 3.5, joint_color)

func _apply_current_mode() -> void:
	if _texture_rect == null or modes.is_empty():
		return

	current_mode_index = wrapi(current_mode_index, 0, modes.size())
	var mode_dict: Dictionary = modes[current_mode_index]
	var placement: int = int(mode_dict.get("placement", Placement.HIDDEN))
	var vp_size: Vector2 = get_viewport().get_visible_rect().size

	if placement == Placement.HIDDEN:
		_texture_rect.visible = false
		if _debug_canvas:
			_debug_canvas.visible = false
		if not Engine.is_editor_hint() and VisionBridge:
			VisionBridge.set_preview_stream_enabled(false)
		return

	_texture_rect.visible = true
	if not Engine.is_editor_hint() and VisionBridge:
		if placement == Placement.BACKGROUND:
			VisionBridge.set_preview_stream_enabled(true, 800, 450, 65, 24.0)
		else:
			VisionBridge.set_preview_stream_enabled(true, 480, 270, 65, 24.0)

	match placement:
		Placement.BACKGROUND:
			_texture_rect.position = Vector2.ZERO
			_texture_rect.size = vp_size
			_texture_rect.modulate = background_modulate

		Placement.TOP_LEFT:
			_texture_rect.size = corner_size
			_texture_rect.position = Vector2(margin_px, margin_px)
			_texture_rect.modulate = corner_modulate

		Placement.TOP_RIGHT:
			_texture_rect.size = corner_size
			_texture_rect.position = Vector2(vp_size.x - corner_size.x - margin_px, margin_px)
			_texture_rect.modulate = corner_modulate

		Placement.BOTTOM_LEFT:
			_texture_rect.size = corner_size
			_texture_rect.position = Vector2(margin_px, vp_size.y - corner_size.y - margin_px)
			_texture_rect.modulate = corner_modulate

		Placement.BOTTOM_RIGHT:
			_texture_rect.size = corner_size
			_texture_rect.position = Vector2(
				vp_size.x - corner_size.x - margin_px,
				vp_size.y - corner_size.y - margin_px
			)
			_texture_rect.modulate = corner_modulate

		Placement.CUSTOM:
			var r: Rect2 = mode_dict.get("custom_rect", Rect2(0.0, 0.0, 1.0, 1.0))
			_texture_rect.position = Vector2(r.position.x * vp_size.x, r.position.y * vp_size.y)
			_texture_rect.size = Vector2(r.size.x * vp_size.x, r.size.y * vp_size.y)
			_texture_rect.modulate = corner_modulate

	_sync_debug_canvas_rect()
