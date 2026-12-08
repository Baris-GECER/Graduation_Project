import asyncio
import base64
import traceback
import cv2
import json
import math
import os
import sys
import time
import numpy as np
import websockets
import mediapipe as mp
import pyautogui
from mediapipe.tasks import python
from mediapipe.tasks.python import vision

# ==================== CONFIGURATION & SETTINGS ====================
HOST = "127.0.0.1"
PORT = 8765

CURRENT_DIR = os.path.dirname(os.path.abspath(__file__))
MODEL_PATH = os.path.join(CURRENT_DIR, "hand_landmarker.task")

if not os.path.exists(MODEL_PATH):
    raise FileNotFoundError(f"CRITICAL ERROR: File not found at {MODEL_PATH}")

WINDOW_W, WINDOW_H = 640, 360
ANCHOR_X, ANCHOR_Y = 0.75, 0.56  # Az bir şey daha sağa alınmış konum
DEAD_ZONE = 0.11                 # Aşağı/yukarı hareketlerde daha dengeli tepki yarıçapı
JOYSTICK_SMOOTHING = 0.60        # Parmak pozisyonu yumuşatma (0.0 - 0.85)
DIRECTION_HOLD_SEC = 0.06        # Yön titremesini önleme süresi
HAND_HOLD_SEC = 0.30             # Alt kısımdaki anlık kopmalarda son pozisyonu koruma
SWAP_EYES = False                # False = kullanıcının gerçek sol/sağ gözü; True = ekran tarafı
JPEG_QUALITY = 75                # Gömülü kamera akışı için sıkıştırma kalitesi (1-100)

pyautogui.FAILSAFE = False
SCREEN_W, SCREEN_H = pyautogui.size()

# ==================== MEDIAPIPE SETUP ====================
# 1. Hands Setup
BaseOptions = mp.tasks.BaseOptions
HandLandmarker = vision.HandLandmarker
HandLandmarkerOptions = vision.HandLandmarkerOptions
VisionRunningMode = vision.RunningMode

hand_options = HandLandmarkerOptions(
    base_options=BaseOptions(model_asset_path=MODEL_PATH),
    running_mode=VisionRunningMode.VIDEO,
    num_hands=2,
    min_hand_detection_confidence=0.30,
    min_hand_presence_confidence=0.30,
    min_tracking_confidence=0.25
)
landmarker = HandLandmarker.create_from_options(hand_options)
INDEX_FINGER_TIP = 8

# 2. Face Setup
mp_face_mesh = mp.solutions.face_mesh
face_mesh = mp_face_mesh.FaceMesh(
    max_num_faces=1,
    refine_landmarks=True,
    min_detection_confidence=0.6,
    min_tracking_confidence=0.6
)

# ==================== STATE CONTROLLERS ====================
class WASDController:
    def __init__(self):
        self.calib_x, self.calib_y = ANCHOR_X, ANCHOR_Y
        self.smooth_x, self.smooth_y = ANCHOR_X, ANCHOR_Y
        self.last_index_x, self.last_index_y = ANCHOR_X, ANCHOR_Y
        self.last_seen_time = 0.0
        self.direction = "STOP"
        self.candidate_direction = "STOP"
        self.candidate_since = 0.0
        self.latest_payload = {
            "type": "frame_data",
            "hands": [],
            "right_wink": False,
            "head_calibrated": False,
            "camera_frame_b64": "",
        }
        self.is_running = True

class HeadMouseController:
    def __init__(self):
        self.calibrated = False
        self.calib_start_time = time.time()
        self.calib_duration = 5.0
        self.min_x, self.max_x = float("inf"), float("-inf")
        self.min_y, self.max_y = float("inf"), float("-inf")
        self.x_min_bound, self.x_max_bound = 0.4, 0.6
        self.y_min_bound, self.y_max_bound = 0.4, 0.6
        self.prev_target_x, self.prev_target_y = pyautogui.position()

        # === TUNING PARAMETERS ===
        self.smoothing = 0.88
        self.sensitivity = 1.00
        self.center_deadzone = 0.032

        self.blink_threshold = 0.018
        self.wink_latched = False
        self.last_click_time = 0.0
        self.click_cooldown = 0.5
        self.pending_right_wink = False

wasd_ctrl = WASDController()
face_ctrl = HeadMouseController()

cap = cv2.VideoCapture(0)
cap.set(cv2.CAP_PROP_FRAME_WIDTH, WINDOW_W)
cap.set(cv2.CAP_PROP_FRAME_HEIGHT, WINDOW_H)

print("[VisionService] Starting unified Hand and Face tracking (embedded stream mode)...", flush=True)

# ==================== CAMERA LOOP ====================
async def camera_loop():
    last_timestamp_ms = 0
    debug_counter = 0
    try:
        while wasd_ctrl.is_running:
            try:
                ret, frame = cap.read()
                if not ret or frame is None:
                    await asyncio.sleep(0.01)
                    continue

                frame = cv2.flip(frame, 1)
                h, w, _ = frame.shape
                rgb = np.ascontiguousarray(cv2.cvtColor(frame, cv2.COLOR_BGR2RGB))
                now_sec = time.time()
                timestamp_ms = int(now_sec * 1000)
                if timestamp_ms <= last_timestamp_ms:
                    timestamp_ms = last_timestamp_ms + 1
                last_timestamp_ms = timestamp_ms

                # --- PROCESS HANDS (WASD) ---
                raw_dir = "STOP"
                hand_detected = False
                raw_landmarks_list = []
                active_ix, active_iy = None, None

                mp_image = mp.Image(image_format=mp.ImageFormat.SRGB, data=rgb)
                hand_result = landmarker.detect_for_video(mp_image, timestamp_ms)

                if hand_result.hand_landmarks:
                    for hand_landmarks in hand_result.hand_landmarks:
                        hand_detected = True
                        raw_landmarks_list = [{"x": float(lm.x), "y": float(lm.y), "z": float(lm.z)} for lm in hand_landmarks]

                        index = hand_landmarks[INDEX_FINGER_TIP]
                        active_ix, active_iy = float(index.x), float(index.y)
                        wasd_ctrl.last_index_x, wasd_ctrl.last_index_y = active_ix, active_iy
                        wasd_ctrl.last_seen_time = now_sec
                        break
                elif (now_sec - wasd_ctrl.last_seen_time) <= HAND_HOLD_SEC:
                    hand_detected = True
                    active_ix, active_iy = wasd_ctrl.last_index_x, wasd_ctrl.last_index_y
                    raw_landmarks_list = [{"x": active_ix, "y": active_iy, "z": 0.0}]

                if hand_detected and active_ix is not None and active_iy is not None:
                    wasd_ctrl.smooth_x = (
                        JOYSTICK_SMOOTHING * wasd_ctrl.smooth_x
                        + (1.0 - JOYSTICK_SMOOTHING) * active_ix
                    )
                    wasd_ctrl.smooth_y = (
                        JOYSTICK_SMOOTHING * wasd_ctrl.smooth_y
                        + (1.0 - JOYSTICK_SMOOTHING) * active_iy
                    )

                    px_diff_x = (wasd_ctrl.smooth_x - wasd_ctrl.calib_x) * w
                    px_diff_y = (wasd_ctrl.smooth_y - wasd_ctrl.calib_y) * h
                    distance = math.hypot(px_diff_x, px_diff_y)
                    dead_zone_radius = int(DEAD_ZONE * min(w, h))

                    move_left = px_diff_x < -dead_zone_radius
                    move_right = px_diff_x > dead_zone_radius
                    move_up = px_diff_y < -dead_zone_radius
                    move_down = px_diff_y > dead_zone_radius

                    if distance < dead_zone_radius or (not (move_left or move_right or move_up or move_down)):
                        raw_dir = "STOP"
                    elif move_up and move_right:
                        raw_dir = "UP_RIGHT"      # W + D
                    elif move_up and move_left:
                        raw_dir = "UP_LEFT"       # W + A
                    elif move_down and move_right:
                        raw_dir = "DOWN_RIGHT"    # S + D
                    elif move_down and move_left:
                        raw_dir = "DOWN_LEFT"     # S + A
                    elif move_up:
                        raw_dir = "UP"            # W
                    elif move_down:
                        raw_dir = "DOWN"          # S
                    elif move_right:
                        raw_dir = "RIGHT"         # D
                    elif move_left:
                        raw_dir = "LEFT"          # A

                    tip_px = (int(active_ix * w), int(active_iy * h))
                    cv2.circle(frame, tip_px, 8, (255, 0, 0), -1)
                else:
                    wasd_ctrl.smooth_x, wasd_ctrl.smooth_y = ANCHOR_X, ANCHOR_Y
                    raw_dir = "STOP"

                if raw_dir != wasd_ctrl.candidate_direction:
                    wasd_ctrl.candidate_direction = raw_dir
                    wasd_ctrl.candidate_since = now_sec
                elif (now_sec - wasd_ctrl.candidate_since) >= DIRECTION_HOLD_SEC:
                    wasd_ctrl.direction = wasd_ctrl.candidate_direction

                virtual_x, virtual_y = 0.0, 0.0
                if wasd_ctrl.direction in ("LEFT", "UP_LEFT", "DOWN_LEFT"):
                    virtual_x = -1.0
                elif wasd_ctrl.direction in ("RIGHT", "UP_RIGHT", "DOWN_RIGHT"):
                    virtual_x = 1.0

                if wasd_ctrl.direction in ("UP", "UP_LEFT", "UP_RIGHT"):
                    virtual_y = -1.0
                elif wasd_ctrl.direction in ("DOWN", "DOWN_LEFT", "DOWN_RIGHT"):
                    virtual_y = 1.0

                if raw_landmarks_list:
                    raw_landmarks_list[0]["x"] = virtual_x
                    raw_landmarks_list[0]["y"] = virtual_y

                # --- PROCESS FACE (HEAD MOUSE & WINK ACTIONS) ---
                face_result = face_mesh.process(rgb)
                if face_result.multi_face_landmarks:
                    f_marks = face_result.multi_face_landmarks[0].landmark

                    nose = f_marks[4]
                    nx, ny = float(nose.x), float(nose.y)

                    if not face_ctrl.calibrated:
                        face_ctrl.min_x = min(face_ctrl.min_x, nx)
                        face_ctrl.max_x = max(face_ctrl.max_x, nx)
                        face_ctrl.min_y = min(face_ctrl.min_y, ny)
                        face_ctrl.max_y = max(face_ctrl.max_y, ny)

                        elapsed = time.time() - face_ctrl.calib_start_time
                        remaining = max(0, int(face_ctrl.calib_duration - elapsed))
                        cv2.putText(
                            frame,
                            f"CALIBRATING HEAD: Look corners ({remaining}s)",
                            (20, 70),
                            cv2.FONT_HERSHEY_SIMPLEX,
                            0.6,
                            (0, 0, 255),
                            2,
                        )

                        if elapsed >= face_ctrl.calib_duration:
                            if math.isinf(face_ctrl.min_x) or math.isinf(face_ctrl.max_x):
                                face_ctrl.min_x, face_ctrl.max_x = 0.35, 0.65
                            if math.isinf(face_ctrl.min_y) or math.isinf(face_ctrl.max_y):
                                face_ctrl.min_y, face_ctrl.max_y = 0.35, 0.65

                            span_x = face_ctrl.max_x - face_ctrl.min_x
                            span_y = face_ctrl.max_y - face_ctrl.min_y

                            if span_x < 0.02:
                                center_x = (face_ctrl.min_x + face_ctrl.max_x) * 0.5
                                face_ctrl.min_x, face_ctrl.max_x = center_x - 0.05, center_x + 0.05
                                span_x = face_ctrl.max_x - face_ctrl.min_x

                            if span_y < 0.02:
                                center_y = (face_ctrl.min_y + face_ctrl.max_y) * 0.5
                                face_ctrl.min_y, face_ctrl.max_y = center_y - 0.05, center_y + 0.05
                                span_y = face_ctrl.max_y - face_ctrl.min_y

                            margin_x = span_x * 0.08
                            margin_y = span_y * 0.08
                            face_ctrl.x_min_bound = face_ctrl.min_x + margin_x
                            face_ctrl.x_max_bound = face_ctrl.max_x - margin_x
                            face_ctrl.y_min_bound = face_ctrl.min_y + margin_y
                            face_ctrl.y_max_bound = face_ctrl.max_y - margin_y
                            face_ctrl.calibrated = True
                            print("[VisionService] Head Mouse Calibration Complete.", flush=True)
                    else:
                        denom_x = face_ctrl.x_max_bound - face_ctrl.x_min_bound
                        denom_y = face_ctrl.y_max_bound - face_ctrl.y_min_bound

                        norm_x = (nx - face_ctrl.x_min_bound) / denom_x if abs(denom_x) > 1e-6 else 0.5
                        norm_y = (ny - face_ctrl.y_min_bound) / denom_y if abs(denom_y) > 1e-6 else 0.5
                        norm_x = max(0.0, min(1.0, norm_x))
                        norm_y = max(0.0, min(1.0, norm_y))

                        dx = norm_x - 0.5
                        dy = norm_y - 0.5
                        if abs(dx) < face_ctrl.center_deadzone:
                            norm_x = 0.5
                        if abs(dy) < face_ctrl.center_deadzone:
                            norm_y = 0.5

                        norm_x = 0.5 + (norm_x - 0.5) * face_ctrl.sensitivity
                        norm_y = 0.5 + (norm_y - 0.5) * face_ctrl.sensitivity
                        norm_x = max(0.0, min(1.0, norm_x))
                        norm_y = max(0.0, min(1.0, norm_y))

                        target_x = norm_x * (SCREEN_W - 1)
                        target_y = norm_y * (SCREEN_H - 1)

                        alpha = 1.0 - face_ctrl.smoothing
                        target_x = alpha * target_x + face_ctrl.smoothing * face_ctrl.prev_target_x
                        target_y = alpha * target_y + face_ctrl.smoothing * face_ctrl.prev_target_y

                        face_ctrl.prev_target_x, face_ctrl.prev_target_y = target_x, target_y
                        pyautogui.moveTo(int(target_x), int(target_y), _pause=False)

                    l_top, l_bottom = f_marks[159], f_marks[145]
                    r_top, r_bottom = f_marks[386], f_marks[374]

                    eye_a_closed = math.hypot(l_top.x - l_bottom.x, l_top.y - l_bottom.y) < face_ctrl.blink_threshold
                    eye_b_closed = math.hypot(r_top.x - r_bottom.x, r_top.y - r_bottom.y) < face_ctrl.blink_threshold

                    if SWAP_EYES:
                        user_left_closed = eye_b_closed
                        user_right_closed = eye_a_closed
                    else:
                        user_left_closed = eye_a_closed
                        user_right_closed = eye_b_closed

                    wink_now = (user_left_closed and not user_right_closed) or (user_right_closed and not user_left_closed)

                    now = time.time()
                    if wink_now:
                        if not face_ctrl.wink_latched and now - face_ctrl.last_click_time >= face_ctrl.click_cooldown:
                            if user_left_closed:
                                pyautogui.click(button="left")
                            elif user_right_closed:
                                face_ctrl.pending_right_wink = True
                            face_ctrl.last_click_time = now
                        face_ctrl.wink_latched = True
                    else:
                        face_ctrl.wink_latched = False

                    if not eye_a_closed:
                        cv2.circle(frame, (int(f_marks[468].x * w), int(f_marks[468].y * h)), 4, (0, 255, 0), -1)
                    if not eye_b_closed:
                        cv2.circle(frame, (int(f_marks[473].x * w), int(f_marks[473].y * h)), 4, (0, 255, 0), -1)

                right_wink_event = bool(face_ctrl.pending_right_wink)
                face_ctrl.pending_right_wink = False

                if raw_landmarks_list:
                    raw_landmarks_list[0]["right_wink"] = right_wink_event
                    raw_landmarks_list[0]["head_calibrated"] = bool(face_ctrl.calibrated)

                # --- DRAW UI OVERLAYS ---
                cx, cy = int(wasd_ctrl.calib_x * w), int(wasd_ctrl.calib_y * h)
                radius = int(DEAD_ZONE * min(w, h))
                cv2.circle(frame, (cx, cy), radius, (0, 255, 0), 2)
                cv2.circle(frame, (cx, cy), 4, (0, 255, 0), -1)
                offset = int(radius * 0.707)
                cv2.line(frame, (cx - offset, cy - offset), (cx + offset, cy + offset), (0, 140, 0), 1)
                cv2.line(frame, (cx + offset, cy - offset), (cx - offset, cy + offset), (0, 140, 0), 1)

                w_active = wasd_ctrl.direction in ("UP", "UP_LEFT", "UP_RIGHT")
                s_active = wasd_ctrl.direction in ("DOWN", "DOWN_LEFT", "DOWN_RIGHT")
                a_active = wasd_ctrl.direction in ("LEFT", "UP_LEFT", "DOWN_LEFT")
                d_active = wasd_ctrl.direction in ("RIGHT", "UP_RIGHT", "DOWN_RIGHT")

                label_map = {
                    "UP_RIGHT": "W + D",
                    "UP_LEFT": "W + A",
                    "DOWN_RIGHT": "S + D",
                    "DOWN_LEFT": "S + A",
                }
                dir_label = label_map.get(wasd_ctrl.direction, wasd_ctrl.direction)

                cv2.putText(frame, "W", (cx - 8, cy - radius - 6), cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 255) if w_active else (0, 255, 0), 2)
                cv2.putText(frame, "S", (cx - 6, cy + radius + 18), cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 255) if s_active else (0, 255, 0), 2)
                cv2.putText(frame, "A", (cx - radius - 18, cy + 6), cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 255) if a_active else (0, 255, 0), 2)
                cv2.putText(frame, "D", (cx + radius + 6, cy + 6), cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 255) if d_active else (0, 255, 0), 2)
                cv2.putText(frame, f"WASD: {dir_label}", (15, 25), cv2.FONT_HERSHEY_SIMPLEX, 0.6, (0, 255, 255) if wasd_ctrl.direction != "STOP" else (0, 255, 0), 2)

                # --- ENCODE FRAME FOR EMBEDDED GODOT VIEW ---
                ok, jpg_buf = cv2.imencode(".jpg", frame, [int(cv2.IMWRITE_JPEG_QUALITY), JPEG_QUALITY])
                frame_b64 = base64.b64encode(jpg_buf.tobytes()).decode("ascii") if ok else ""

                debug_counter += 1
                if debug_counter % 60 == 1:
                    print(f"[PY] ret={ret} ok={ok} b64_len={len(frame_b64)}", flush=True)

                wasd_ctrl.latest_payload = {
                    "type": "frame_data",
                    "right_wink": right_wink_event,
                    "head_calibrated": bool(face_ctrl.calibrated),
                    "camera_frame_b64": frame_b64,
                    "hands": [{
                        "hand_id": 0, "id": 0, "handedness": "Right", "is_pinching": False,
                        "landmarks": raw_landmarks_list
                    }] if hand_detected else []
                }

                await asyncio.sleep(0.005)
            except Exception:
                print("[VisionService] camera_loop exact traceback:", flush=True)
                traceback.print_exc()
                wasd_ctrl.is_running = False
                break
    finally:
        try:
            cap.release()
        except Exception:
            pass
        try:
            landmarker.close()
        except Exception:
            pass
        try:
            face_mesh.close()
        except Exception:
            pass

# ==================== WEBSOCKET SERVER ====================
async def vision_handler(websocket):
    print("[VisionService] Godot client connected.", flush=True)
    try:
        while wasd_ctrl.is_running:
            payload = dict(wasd_ctrl.latest_payload)
            await websocket.send(json.dumps(payload))
            wasd_ctrl.latest_payload["right_wink"] = False
            await asyncio.sleep(0.016)
    except websockets.exceptions.ConnectionClosed:
        print("[VisionService] Godot client disconnected. Shutting down camera...", flush=True)
        wasd_ctrl.is_running = False
    except Exception as e:
        print(f"[VisionService Error] {e}", flush=True)
        wasd_ctrl.is_running = False

def _on_camera_task_done(task: asyncio.Task) -> None:
    if task.cancelled():
        return
    exc = task.exception()
    if exc is not None:
        print(f"[VisionService] camera_loop crashed: {exc}", flush=True)
        wasd_ctrl.is_running = False

async def main():
    cam_task = asyncio.create_task(camera_loop())
    cam_task.add_done_callback(_on_camera_task_done)
    async with websockets.serve(vision_handler, HOST, PORT):
        print(f"[VisionService] WebSocket server listening on ws://{HOST}:{PORT}", flush=True)
        while wasd_ctrl.is_running:
            await asyncio.sleep(0.1)
    if not cam_task.done():
        cam_task.cancel()
    sys.exit(0)

if __name__ == "__main__":
    try:
        asyncio.run(main())
    except (KeyboardInterrupt, SystemExit):
        wasd_ctrl.is_running = False
        try:
            cap.release()
        except Exception:
            pass
        try:
            landmarker.close()
        except Exception:
            pass
        try:
            face_mesh.close()
        except Exception:
            pass
        print("[VisionService] Shutdown complete.", flush=True)