extends Node2D

@onready var hand_pointer: ColorRect = $HandPointer
@onready var pinch_indicator: ColorRect = $PinchIndicator
@onready var status_label: Label = $UI/StatusLabel

@export var keyboard_speed: float = 400.0
@export var turn_speed: float = 12.0
@export var dot_speed: float = 750.0
@export var dot_size: float = 12.0
@export var dot_lifetime: float = 2.5

@export var enemy_speed: float = 42.0
@export var enemy_size: float = 28.0
@export var enemy_spawn_interval: float = 4.5
@export var max_enemies: int = 4
@export var keep_game_on_top: bool = true

var virtual_input := Vector2.ZERO
var _head_calibrated := false
var _prev_right_wink := false
var _space_latched := false
var _active_dots: Array[Dictionary] = []
var _enemy_blocks: Array[ColorRect] = []
var _spawn_timer := 0.0
var _rng := RandomNumberGenerator.new()

func _ready() -> void:
	_rng.randomize()
	hand_pointer.pivot_offset = hand_pointer.size * 0.5

	var win := get_window()
	if win != null:
		win.always_on_top = keep_game_on_top
		win.content_scale_mode = Window.CONTENT_SCALE_MODE_CANVAS_ITEMS
		win.content_scale_aspect = Window.CONTENT_SCALE_ASPECT_EXPAND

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
		status_label.text = "VisionBridge Connected. Waiting for calibration..."
	else:
		status_label.text = "Error: VisionBridge Autoload not found!"

func _process(delta: float) -> void:
	var input_dir := Vector2.ZERO

	# 1. Hardware Keyboard Support
	if Input.is_key_pressed(KEY_W): input_dir.y -= 1.0
	if Input.is_key_pressed(KEY_S): input_dir.y += 1.0
	if Input.is_key_pressed(KEY_A): input_dir.x -= 1.0
	if Input.is_key_pressed(KEY_D): input_dir.x += 1.0

	# Quick manual test key (Space) for yellow dot spawning
	if Input.is_key_pressed(KEY_SPACE) and not _space_latched:
		_spawn_yellow_dot()
		_space_latched = true
	elif not Input.is_key_pressed(KEY_SPACE):
		_space_latched = false

	# 2. Virtual Camera Joystick Support
	if virtual_input.y < -0.5: input_dir.y -= 1.0
	if virtual_input.y > 0.5:  input_dir.y += 1.0
	if virtual_input.x < -0.5: input_dir.x -= 1.0
	if virtual_input.x > 0.5:  input_dir.x += 1.0

	if input_dir != Vector2.ZERO:
		input_dir = input_dir.normalized()
		hand_pointer.pivot_offset = hand_pointer.size * 0.5

		var target_angle := input_dir.angle()
		hand_pointer.rotation = lerp_angle(hand_pointer.rotation, target_angle, turn_speed * delta)

		hand_pointer.position += input_dir * keyboard_speed * delta
		var viewport_size := get_viewport_rect().size
		hand_pointer.position.x = clamp(hand_pointer.position.x, 0.0, viewport_size.x - hand_pointer.size.x)
		hand_pointer.position.y = clamp(hand_pointer.position.y, 0.0, viewport_size.y - hand_pointer.size.y)

	# 3. Spawn red blocks only after Python head calibration completes
	if _head_calibrated and _enemy_blocks.size() < max_enemies:
		_spawn_timer += delta
		if _spawn_timer >= enemy_spawn_interval:
			_spawn_timer = 0.0
			_spawn_enemy_block()

	_update_enemies(delta)
	_update_yellow_dots(delta)
	_check_dot_enemy_collisions()

func _spawn_enemy_block() -> void:
	var viewport_size := get_viewport_rect().size
	var enemy := ColorRect.new()
	enemy.color = Color.RED
	enemy.size = Vector2(enemy_size, enemy_size)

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

	enemy.position = pos
	add_child(enemy)
	_enemy_blocks.append(enemy)

func _update_enemies(delta: float) -> void:
	var player_center := hand_pointer.position + hand_pointer.size * 0.5
	for i in range(_enemy_blocks.size() - 1, -1, -1):
		var enemy: ColorRect = _enemy_blocks[i]
		if not is_instance_valid(enemy):
			_enemy_blocks.remove_at(i)
			continue

		var enemy_center := enemy.position + enemy.size * 0.5
		var to_player := player_center - enemy_center
		if to_player.length() > 1.0:
			enemy.position += to_player.normalized() * enemy_speed * delta

func _spawn_yellow_dot() -> void:
	var dot := ColorRect.new()
	dot.color = Color.YELLOW
	dot.size = Vector2(dot_size, dot_size)

	var cube_center := hand_pointer.position + hand_pointer.size * 0.5
	dot.position = cube_center - dot.size * 0.5
	add_child(dot)

	var facing_dir := Vector2.RIGHT.rotated(hand_pointer.rotation).normalized()

	_active_dots.append({
		"node": dot,
		"dir": facing_dir,
		"age": 0.0
	})

func _update_yellow_dots(delta: float) -> void:
	var viewport_size := get_viewport_rect().size
	for i in range(_active_dots.size() - 1, -1, -1):
		var item: Dictionary = _active_dots[i]
		var dot: ColorRect = item["node"]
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
		var dot: ColorRect = _active_dots[d_idx]["node"]
		if not is_instance_valid(dot):
			_active_dots.remove_at(d_idx)
			continue

		var dot_rect := Rect2(dot.position, dot.size)
		var hit := false

		for e_idx in range(_enemy_blocks.size() - 1, -1, -1):
			var enemy: ColorRect = _enemy_blocks[e_idx]
			if not is_instance_valid(enemy):
				_enemy_blocks.remove_at(e_idx)
				continue

			var enemy_rect := Rect2(enemy.position, enemy.size)
			if dot_rect.intersects(enemy_rect):
				enemy.queue_free()
				_enemy_blocks.remove_at(e_idx)
				hit = true
				break

		if hit:
			dot.queue_free()
			_active_dots.remove_at(d_idx)

func _on_head_calibrated(calibrated: bool = true) -> void:
	if calibrated:
		_head_calibrated = true

func _on_right_wink() -> void:
	_spawn_yellow_dot()

func _on_landmark_updated(_hand_id: int, landmarks: Array) -> void:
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
		pinch_indicator.color = Color.RED
		status_label.text = "Hand: %s | State: WASD HELD" % handedness
	else:
		pinch_indicator.color = Color.DARK_GRAY
		status_label.text = "Hand: %s | Pinch to drive" % handedness
