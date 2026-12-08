extends Node2D

@onready var hand_pointer: ColorRect = $HandPointer
@onready var pinch_indicator: ColorRect = get_node_or_null("PinchIndicator")
@onready var status_label: Label = get_node_or_null("UI/StatusLabel")

@export var keyboard_speed: float = 400.0
@export var virtual_speed: float = 280.0
@export var virtual_smoothing: float = 10.0
@export var turn_speed: float = 12.0
@export var dot_speed: float = 750.0
@export var dot_size: float = 20.0
@export var dot_lifetime: float = 2.5

@export var player_size: Vector2 = Vector2(72, 72)
@export var enemy_speed: float = 42.0
@export var enemy_size: float = 48.0
@export var enemy_spawn_interval: float = 4.5
@export var max_enemies: int = 4
@export var keep_game_on_top: bool = false
@export var start_borderless: bool = false
@export var fit_to_usable_screen: bool = true

# Piksel art sprite ve arka plan yolları
@export var player_sprite_path: String = "res://assets/sprites/player_topdown.png"
@export var enemy_sprite_path: String = "res://assets/sprites/enemy_topdown.png"
@export var bullet_sprite_path: String = "res://assets/sprites/bullet_topdown.png"
@export var background_sprite_path: String = "res://assets/sprites/bg_space.jpeg"

# Gömülü kamera arayüz ayarları (sol üst konum - dikdörtgen)
@export var cam_view_size: Vector2 = Vector2(480, 270)
@export var cam_view_margin: Vector2 = Vector2(16, 16)

# Python VisionService otomatik başlatma/kapatma ayarları
@export var auto_start_python: bool = true
@export var python_executable: String = "python"
@export var python_script_path: String = "res://addons/vision_framework/python/main.py"

var virtual_input := Vector2.ZERO
var _smoothed_virtual := Vector2.ZERO
var _head_calibrated := false
var _prev_right_wink := false
var _space_latched := false
var _f11_latched := false
var _is_game_over := false
var _active_dots: Array[Dictionary] = []
var _enemy_nodes: Array[TextureRect] = []
var _spawn_timer := 0.0
var _rng := RandomNumberGenerator.new()
var _python_pid: int = -1

var _player_tex: Texture2D
var _enemy_tex: Texture2D
var _bullet_tex: Texture2D
var _bg_tex: Texture2D
var _player_sprite: TextureRect
var _bg_rect: TextureRect

var _game_over_panel: Control
var _game_over_label: Label
var _try_again_btn: Button
var _close_game_btn: Button

var _cam_layer: CanvasLayer
var _cam_panel: PanelContainer
var _cam_rect: TextureRect
var _cam_status_label: Label

func _ready() -> void:
	_rng.randomize()
	_load_pixel_textures()
	_start_python_service()
	_create_background()
	_setup_player_sprite()

	var win := get_window()
	if win != null:
		win.borderless = false
		win.mode = Window.MODE_WINDOWED
		win.always_on_top = keep_game_on_top
		win.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
		win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND
		if fit_to_usable_screen:
			_fit_window_to_usable_area(win)

	_position_background()
	_reset_player_to_center()
	_create_embedded_camera_view()
	_create_game_over_ui()

	var bridge := get_node_or_null("/root/VisionBridge")
	if Engine.has_singleton("VisionBridge") or bridge != null:
		if bridge != null:
			if bridge.has_signal("landmark_updated"):
				bridge.connect("landmark_updated", _on_landmark_updated)
			if bridge.has_signal("hand_detected"):
				bridge.connect("hand_detected", _on_hand_detected)
			if bridge.has_signal("right_wink"):
				bridge.connect("right_wink", _on_right_wink)
			if bridge.has_signal("head_calibrated"):
				bridge.connect("head_calibrated", _on_head_calibrated)
			if bridge.has_signal("camera_frame_updated"):
				bridge.connect("camera_frame_updated", _on_camera_frame_updated)
		_set_status("VisionBridge Connected. Waiting for calibration...")
	else:
		_set_status("Error: VisionBridge Autoload not found!")

func _fit_window_to_usable_area(win: Window) -> void:
	var screen_idx := win.current_screen
	if screen_idx < 0:
		screen_idx = 0
	var usable := DisplayServer.screen_get_usable_rect(screen_idx)
	if usable.size.x > 0 and usable.size.y > 0:
		var top_pad := 32
		var target_size := Vector2i(
			usable.size.x,
			max(400, usable.size.y - top_pad)
		)
		win.size = target_size
		win.position = Vector2i(usable.position.x, usable.position.y + top_pad)

func _load_pixel_textures() -> void:
	if ResourceLoader.exists(player_sprite_path):
		_player_tex = load(player_sprite_path)
	if ResourceLoader.exists(enemy_sprite_path):
		_enemy_tex = load(enemy_sprite_path)
	if ResourceLoader.exists(bullet_sprite_path):
		_bullet_tex = load(bullet_sprite_path)
	if ResourceLoader.exists(background_sprite_path):
		_bg_tex = load(background_sprite_path)

func _create_background() -> void:
	_bg_rect = TextureRect.new()
	_bg_rect.name = "SpaceBackground"
	_bg_rect.texture = _bg_tex
	_bg_rect.z_index = -10
	_bg_rect.custom_minimum_size = Vector2.ZERO
	_bg_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_bg_rect.stretch_mode = TextureRect.STRETCH_SCALE
	_bg_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_bg_rect)
	_position_background()

func _position_background() -> void:
	if _bg_rect == null:
		return
	var vp_size := get_viewport_rect().size
	_bg_rect.position = Vector2.ZERO
	_bg_rect.size = vp_size

func _setup_player_sprite() -> void:
	if hand_pointer == null:
		return
	hand_pointer.custom_minimum_size = Vector2.ZERO
	hand_pointer.size = player_size
	hand_pointer.pivot_offset = hand_pointer.size * 0.5
	hand_pointer.self_modulate = Color(1.0, 1.0, 1.0, 0.0)
	_player_sprite = TextureRect.new()
	_player_sprite.name = "PixelSprite"
	_player_sprite.texture = _player_tex
	_player_sprite.custom_minimum_size = Vector2.ZERO
	_player_sprite.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_player_sprite.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_player_sprite.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hand_pointer.add_child(_player_sprite)
	_player_sprite.size = hand_pointer.size

func _start_python_service() -> void:
	if not auto_start_python:
		return

	var abs_script := ProjectSettings.globalize_path(python_script_path)
	if not FileAccess.file_exists(abs_script):
		push_warning("[VisionService] Python script not found: %s" % abs_script)
		return

	var args := PackedStringArray([abs_script])
	_python_pid = OS.create_process(python_executable, args, false)
	if _python_pid <= 0:
		push_warning("[VisionService] Failed to start Python process. Executable: %s" % python_executable)
	else:
		print("[VisionService] Started Python process PID=", _python_pid)

func _stop_python_service() -> void:
	if _python_pid > 0:
		if OS.is_process_running(_python_pid):
			OS.kill(_python_pid)
		_python_pid = -1

func _exit_tree() -> void:
	_stop_python_service()

func _reset_player_to_center() -> void:
	var vp_size := get_viewport_rect().size
	hand_pointer.size = player_size
	hand_pointer.pivot_offset = hand_pointer.size * 0.5
	if _player_sprite != null:
		_player_sprite.size = hand_pointer.size
	hand_pointer.position = (vp_size - hand_pointer.size) * 0.5
	hand_pointer.rotation = 0.0

func _create_embedded_camera_view() -> void:
	_cam_layer = CanvasLayer.new()
	_cam_layer.layer = 50
	add_child(_cam_layer)

	_cam_panel = PanelContainer.new()
	_cam_panel.size = cam_view_size
	_cam_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.08, 0.08, 0.88)
	style.border_color = Color(0.35, 0.35, 0.35, 0.95)
	style.set_border_width_all(2)
	style.set_corner_radius_all(6)
	_cam_panel.add_theme_stylebox_override("panel", style)
	_cam_layer.add_child(_cam_panel)

	var overlay_root := Control.new()
	overlay_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	overlay_root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	overlay_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_cam_panel.add_child(overlay_root)

	_cam_rect = TextureRect.new()
	_cam_rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	_cam_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_cam_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_cam_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay_root.add_child(_cam_rect)

	_cam_status_label = Label.new()
	_cam_status_label.text = "Camera Feed Waiting..."
	_cam_status_label.set_anchors_preset(Control.PRESET_CENTER)
	_cam_status_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_cam_status_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_cam_status_label.add_theme_font_size_override("font_size", 13)
	_cam_status_label.add_theme_color_override("font_color", Color(0.8, 0.8, 0.8))
	_cam_status_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	overlay_root.add_child(_cam_status_label)

	_position_camera_view()

func _create_game_over_ui() -> void:
	var layer := CanvasLayer.new()
	layer.layer = 101
	add_child(layer)

	_game_over_panel = Control.new()
	_game_over_panel.visible = false
	layer.add_child(_game_over_panel)

	_game_over_label = Label.new()
	_game_over_label.text = "GAME OVER"
	_game_over_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_game_over_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_game_over_label.size = Vector2(600, 100)
	_game_over_label.position = Vector2(0, 0)
	_game_over_label.add_theme_font_size_override("font_size", 68)
	_game_over_label.add_theme_color_override("font_color", Color.RED)
	_game_over_panel.add_child(_game_over_label)

	_try_again_btn = Button.new()
	_try_again_btn.text = "Try again?"
	_try_again_btn.size = Vector2(220, 56)
	_try_again_btn.position = Vector2(70, 120)
	_try_again_btn.pressed.connect(_restart_game)
	_game_over_panel.add_child(_try_again_btn)

	_close_game_btn = Button.new()
	_close_game_btn.text = "Close the game."
	_close_game_btn.size = Vector2(220, 56)
	_close_game_btn.position = Vector2(310, 120)
	_close_game_btn.pressed.connect(_quit_game)
	_game_over_panel.add_child(_close_game_btn)

	_position_game_over_ui()

func _position_camera_view() -> void:
	if _cam_panel == null:
		return
	_cam_panel.size = cam_view_size
	_cam_panel.position = cam_view_margin

func _position_game_over_ui() -> void:
	if _game_over_panel == null:
		return
	var vp_size := get_viewport_rect().size
	var panel_size := Vector2(600, 190)
	_game_over_panel.size = panel_size
	_game_over_panel.position = (vp_size - panel_size) * 0.5

func _quit_game() -> void:
	_stop_python_service()
	get_tree().quit()

func _restart_game() -> void:
	for enemy in _enemy_nodes:
		if is_instance_valid(enemy):
			enemy.queue_free()
	_enemy_nodes.clear()

	for item in _active_dots:
		var dot: TextureRect = item.get("node")
		if is_instance_valid(dot):
			dot.queue_free()
	_active_dots.clear()

	_reset_player_to_center()
	virtual_input = Vector2.ZERO
	_smoothed_virtual = Vector2.ZERO
	_spawn_timer = 0.0
	_is_game_over = false

	if _game_over_panel != null:
		_game_over_panel.visible = false

func _trigger_game_over() -> void:
	if _is_game_over:
		return
	_is_game_over = true
	virtual_input = Vector2.ZERO
	_smoothed_virtual = Vector2.ZERO

	_position_game_over_ui()
	if _game_over_panel != null:
		_game_over_panel.visible = true

func _set_status(msg: String) -> void:
	if status_label != null:
		status_label.text = msg

func _process(delta: float) -> void:
	_position_background()
	_position_camera_view()

	if _is_game_over:
		_position_game_over_ui()
		return

	if Input.is_key_pressed(KEY_ESCAPE) or Input.is_key_pressed(KEY_F12):
		_quit_game()
		return

	var win := get_window()
	if win != null:
		if Input.is_key_pressed(KEY_F11) and not _f11_latched:
			if win.mode == Window.MODE_FULLSCREEN:
				win.borderless = false
				win.mode = Window.MODE_WINDOWED
				if fit_to_usable_screen:
					_fit_window_to_usable_area(win)
			else:
				win.mode = Window.MODE_FULLSCREEN
			_f11_latched = true
		elif not Input.is_key_pressed(KEY_F11):
			_f11_latched = false

	var key_dir := Vector2.ZERO

	# 1. Hardware Keyboard Support
	if Input.is_key_pressed(KEY_W): key_dir.y -= 1.0
	if Input.is_key_pressed(KEY_S): key_dir.y += 1.0
	if Input.is_key_pressed(KEY_A): key_dir.x -= 1.0
	if Input.is_key_pressed(KEY_D): key_dir.x += 1.0

	# Quick manual test key (Space) for projectile spawning
	if Input.is_key_pressed(KEY_SPACE) and not _space_latched:
		_spawn_yellow_dot()
		_space_latched = true
	elif not Input.is_key_pressed(KEY_SPACE):
		_space_latched = false

	# 2. Virtual Camera Joystick Support (smoothed + lower speed for steadier control)
	_smoothed_virtual = _smoothed_virtual.lerp(virtual_input, clamp(virtual_smoothing * delta, 0.0, 1.0))
	var cam_dir := Vector2.ZERO
	if _smoothed_virtual.length() > 0.15:
		cam_dir = _smoothed_virtual

	var combined_velocity := Vector2.ZERO
	if key_dir != Vector2.ZERO:
		combined_velocity += key_dir.normalized() * keyboard_speed
	if cam_dir != Vector2.ZERO:
		combined_velocity += cam_dir.normalized() * virtual_speed

	if combined_velocity != Vector2.ZERO:
		var move_dir := combined_velocity.normalized()
		hand_pointer.pivot_offset = hand_pointer.size * 0.5

		var target_angle := move_dir.angle()
		hand_pointer.rotation = lerp_angle(hand_pointer.rotation, target_angle, turn_speed * delta)

		hand_pointer.position += combined_velocity * delta
		var viewport_size := get_viewport_rect().size
		hand_pointer.position.x = clamp(hand_pointer.position.x, 0.0, viewport_size.x - hand_pointer.size.x)
		hand_pointer.position.y = clamp(hand_pointer.position.y, 0.0, viewport_size.y - hand_pointer.size.y)

	# 3. Spawn enemies only after Python head calibration completes
	if _head_calibrated and _enemy_nodes.size() < max_enemies:
		_spawn_timer += delta
		if _spawn_timer >= enemy_spawn_interval:
			_spawn_timer = 0.0
			_spawn_enemy_block()

	_update_enemies(delta)
	_update_yellow_dots(delta)
	_check_dot_enemy_collisions()
	_check_player_enemy_collisions()

func _spawn_enemy_block() -> void:
	var viewport_size := get_viewport_rect().size
	var enemy := TextureRect.new()
	enemy.texture = _enemy_tex
	enemy.custom_minimum_size = Vector2.ZERO
	enemy.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	enemy.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	enemy.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var edge := _rng.randi_range(0, 3)
	var pos := Vector2.ZERO
	match edge:
		0: # Top edge
			pos = Vector2(_rng.randf_range(0.0, max(0.0, viewport_size.x - enemy_size)), -enemy_size)
		1: # Bottom edge
			pos = Vector2(_rng.randf_range(0.0, max(0.0, viewport_size.x - enemy_size)), viewport_size.y)
		2: # Left edge
			pos = Vector2(-enemy_size, _rng.randf_range(0.0, max(0.0, viewport_size.y - enemy_size)))
		3: # Right edge
			pos = Vector2(viewport_size.x, _rng.randf_range(0.0, max(0.0, viewport_size.y - enemy_size)))

	add_child(enemy)
	enemy.size = Vector2(enemy_size, enemy_size)
	enemy.pivot_offset = enemy.size * 0.5
	enemy.position = pos
	_enemy_nodes.append(enemy)

func _update_enemies(delta: float) -> void:
	var player_center := hand_pointer.position + hand_pointer.size * 0.5
	for i in range(_enemy_nodes.size() - 1, -1, -1):
		var enemy: TextureRect = _enemy_nodes[i]
		if not is_instance_valid(enemy):
			_enemy_nodes.remove_at(i)
			continue

		enemy.pivot_offset = enemy.size * 0.5
		var enemy_center := enemy.position + enemy.size * 0.5
		var to_player := player_center - enemy_center
		if to_player.length() > 1.0:
			var dir := to_player.normalized()
			enemy.position += dir * enemy_speed * delta
			enemy.rotation = dir.angle() + PI

func _spawn_yellow_dot() -> void:
	var dot := TextureRect.new()
	dot.texture = _bullet_tex
	dot.custom_minimum_size = Vector2.ZERO
	dot.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	dot.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE

	add_child(dot)
	dot.size = Vector2(dot_size, dot_size)
	dot.pivot_offset = dot.size * 0.5

	var cube_center := hand_pointer.position + hand_pointer.size * 0.5
	dot.position = cube_center - dot.size * 0.5

	var facing_dir := Vector2.RIGHT.rotated(hand_pointer.rotation).normalized()
	dot.rotation = facing_dir.angle()

	_active_dots.append({
		"node": dot,
		"dir": facing_dir,
		"age": 0.0
	})

func _update_yellow_dots(delta: float) -> void:
	var viewport_size := get_viewport_rect().size
	for i in range(_active_dots.size() - 1, -1, -1):
		var item: Dictionary = _active_dots[i]
		var dot: TextureRect = item["node"]
		var dir: Vector2 = item["dir"]
		var age: float = float(item["age"]) + delta

		if not is_instance_valid(dot):
			_active_dots.remove_at(i)
			continue

		dot.position += dir * dot_speed * delta
		item["age"] = age

		var out_of_bounds := (
			dot.position.x < -dot.size.x or dot.position.x > viewport_size.x + dot.size.x or
			dot.position.y < -dot.size.y or dot.position.y > viewport_size.y + dot.size.y
		)

		if age >= dot_lifetime or out_of_bounds:
			dot.queue_free()
			_active_dots.remove_at(i)

func _check_dot_enemy_collisions() -> void:
	for d_idx in range(_active_dots.size() - 1, -1, -1):
		var dot: TextureRect = _active_dots[d_idx]["node"]
		if not is_instance_valid(dot):
			_active_dots.remove_at(d_idx)
			continue

		var dot_rect := Rect2(dot.position, dot.size)
		var hit := false

		for e_idx in range(_enemy_nodes.size() - 1, -1, -1):
			var enemy: TextureRect = _enemy_nodes[e_idx]
			if not is_instance_valid(enemy):
				_enemy_nodes.remove_at(e_idx)
				continue

			var enemy_rect := Rect2(enemy.position, enemy.size)
			if dot_rect.intersects(enemy_rect):
				enemy.queue_free()
				_enemy_nodes.remove_at(e_idx)
				hit = true
				break

		if hit:
			dot.queue_free()
			_active_dots.remove_at(d_idx)

func _check_player_enemy_collisions() -> void:
	if not is_instance_valid(hand_pointer):
		return
	var player_rect := Rect2(hand_pointer.position, hand_pointer.size)
	for enemy in _enemy_nodes:
		if not is_instance_valid(enemy):
			continue
		var enemy_rect := Rect2(enemy.position, enemy.size)
		if player_rect.intersects(enemy_rect):
			_trigger_game_over()
			return

func _on_camera_frame_updated(tex: Texture2D) -> void:
	if _cam_rect != null and tex != null:
		_cam_rect.texture = tex
		if _cam_status_label != null:
			_cam_status_label.visible = false

func _on_head_calibrated(calibrated: bool = true) -> void:
	if calibrated:
		_head_calibrated = true

func _on_right_wink() -> void:
	_spawn_yellow_dot()

func _on_landmark_updated(_hand_id: int, landmarks: Array) -> void:
	if _is_game_over:
		return
	if landmarks.size() > 0:
		virtual_input.x = float(landmarks[0]["x"])
		virtual_input.y = float(landmarks[0]["y"])
		if bool(landmarks[0].get("head_calibrated", false)):
			_head_calibrated = true
		var rw := bool(landmarks[0].get("right_wink", false))
		if rw and not _prev_right_wink:
			_spawn_yellow_dot()
		_prev_right_wink = rw
	else:
		virtual_input = Vector2.ZERO
		_prev_right_wink = false

func _on_hand_detected(_hand_id: int, handedness: String, is_pinching: bool) -> void:
	if is_pinching:
		if pinch_indicator != null:
			pinch_indicator.color = Color.RED
		_set_status("Hand: %s | State: WASD HELD" % handedness)
	else:
		if pinch_indicator != null:
			pinch_indicator.color = Color.DARK_GRAY
		_set_status("Hand: %s | Pinch to drive" % handedness)
