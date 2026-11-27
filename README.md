# Godot 4.x Real-Time Vision Control Framework

A modular computer vision control framework for **Godot 4.x** powered by a **Python** background service (**OpenCV**, **MediaPipe**, and **WebSockets**). It streams real-time tracking data (hand landmarks, pinch gestures, and extensible tracking modules) alongside an optional low-latency in-game camera preview and toggleable debug overlay.

---

## Features

- **Real-Time WebSocket Bridge (`VisionBridge`):** Streams JSON tracking packets and JPEG preview frames over `ws://127.0.0.1:8765` to a global Godot Autoload singleton.
- **Automatic Process Lifecycle:** Launches the Python vision service from Godot (`OS.create_process` with console visibility) and terminates it cleanly when closing the game.
- **In-Game Camera Overlay (`VisionCameraOverlay`):** Renders camera frames inside a `CanvasLayer` via `ImageTexture` with support for:
  - `HIDDEN` (disables preview streaming to save bandwidth)
  - `BACKGROUND` (full-screen background)
  - `TOP_LEFT`, `TOP_RIGHT`, `BOTTOM_LEFT`, `BOTTOM_RIGHT` (corner picture-in-picture)
  - `CUSTOM` (normalized screen `Rect2` placement)
  - Key-based mode cycling (`F9` by default) and Inspector-editable mode presets
- **Toggleable In-Game Debug Overlay:** Draws hand skeletons, joint markers, and pinch states directly over the camera feed with a key (`F10` by default) or UI button/signal.
- **Extensible Module Architecture:** Add new tracking modules (face, eye gaze, posture, gestures) in Python and subscribe to typed signals in GDScript.

---

## Project Structure

```text
your_godot_project/
├── .gitignore
├── project.godot
└── addons/
    └── vision_framework/
        ├── autoloads/
        │   └── vision_bridge.gd          # WebSocket client, process spawner & signals
        ├── nodes/
        │   └── vision_camera_overlay.gd  # CanvasLayer camera preview & debug renderer
        ├── python/
        │   ├── config.json               # Camera, preview, server & module settings
        │   ├── main.py                   # Async WebSocket server & frame loop
        │   ├── requirements.txt          # Python dependencies
        │   └── modules/
        │       ├── base_processor.py     # Webcam capture, mirroring & JPEG encoding
        │       └── hand_tracker.py       # MediaPipe hand tracking & pinch logic
        └── bin/                          # Optional standalone binaries (production mode)
