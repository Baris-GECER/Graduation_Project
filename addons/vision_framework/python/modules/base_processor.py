import base64
import cv2
import json
import os


class BaseProcessor:
    def __init__(self, config_path=None):
        if config_path is None:
            base_dir = os.path.dirname(os.path.abspath(__file__))
            config_path = os.path.join(base_dir, "..", "config.json")

        with open(config_path, "r") as f:
            self.config = json.load(f)

        cam_cfg = self.config["camera"]
        device_id = cam_cfg["device_id"]

        if os.name == "nt":
            self.cap = cv2.VideoCapture(device_id, cv2.CAP_DSHOW)
        else:
            self.cap = cv2.VideoCapture(device_id)

        self.cap.set(cv2.CAP_PROP_FRAME_WIDTH, cam_cfg["width"])
        self.cap.set(cv2.CAP_PROP_FRAME_HEIGHT, cam_cfg["height"])
        self.cap.set(cv2.CAP_PROP_FPS, cam_cfg["fps"])

        if not self.cap.isOpened():
            print(f"[BaseProcessorError] Could not open webcam index {device_id}!")

    def get_frame(self):
        if not self.cap.isOpened():
            return None
        success, frame = self.cap.read()
        if not success:
            return None
        # Flip horizontally for natural mirror movement
        return cv2.flip(frame, 1)

    def encode_frame_base64(self, frame, width=800, height=450, quality=65):
        resized = cv2.resize(frame, (width, height), interpolation=cv2.INTER_AREA)
        ok, buffer = cv2.imencode(".jpg", resized, [int(cv2.IMWRITE_JPEG_QUALITY), quality])
        if not ok:
            return None
        return base64.b64encode(buffer).decode("ascii")

    def release(self):
        if self.cap.isOpened():
            self.cap.release()
        cv2.destroyAllWindows()