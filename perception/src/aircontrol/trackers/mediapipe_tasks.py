"""Google's official MediaPipe Tasks Hand Landmarker runtime (the reference implementation)."""

from __future__ import annotations

import time
from pathlib import Path

import numpy as np

from ..types import HandObservation, HandTracker, TrackerInfo, TrackerOutput

_FLIP = {"Left": "Right", "Right": "Left"}


class MediaPipeTasksTracker(HandTracker):
    """``mp.tasks.vision.HandLandmarker`` in VIDEO mode.

    The pipeline is opaque: only the total per-frame cost is observable and we cannot
    tell whether the palm detector ran on a given frame.
    """

    def __init__(self, model_path: str | Path, name: str = "mediapipe-tasks-cpu", delegate: str = "CPU",
                 num_hands: int = 2, min_detection: float = 0.5, min_presence: float = 0.5,
                 min_tracking: float = 0.5, swap_handedness: bool = False):
        import mediapipe as mp
        from mediapipe.tasks import python as mpp
        from mediapipe.tasks.python import vision

        self._mp = mp
        self._vision = vision
        self._options = vision.HandLandmarkerOptions(
            base_options=mpp.BaseOptions(model_asset_path=str(model_path),
                                         delegate=getattr(mpp.BaseOptions.Delegate, delegate)),
            running_mode=vision.RunningMode.VIDEO, num_hands=num_hands,
            min_hand_detection_confidence=min_detection, min_hand_presence_confidence=min_presence,
            min_tracking_confidence=min_tracking)
        self._landmarker = vision.HandLandmarker.create_from_options(self._options)
        self._ts_ms = 0
        self.swap_handedness = swap_handedness  # see CoreMLMediaPipeTracker for why this defaults off
        self.info = TrackerInfo(
            name=name, family="mediapipe-hand-landmarker-full", runtime=f"mediapipe-tasks-{mp.__version__}",
            compute=delegate, precision="fp16-weights/fp32-compute", provides=("z_rel", "world", "handedness"),
            max_hands=num_hands, license="Apache-2.0", models={"task": Path(model_path).name})

    def reset(self) -> None:
        # VIDEO mode keeps tracking state and requires monotonically increasing timestamps,
        # so a new sequence needs a fresh graph.
        self._landmarker.close()
        self._landmarker = self._vision.HandLandmarker.create_from_options(self._options)
        self._ts_ms = 0

    def process(self, frame_rgb: np.ndarray, t_capture_s: float) -> TrackerOutput:
        mp = self._mp
        t0 = time.perf_counter()
        image = mp.Image(image_format=mp.ImageFormat.SRGB, data=frame_rgb)
        # Timestamps only need to be strictly increasing for the VIDEO graph.
        self._ts_ms = max(self._ts_ms + 1, int(round(t_capture_s * 1e3)))
        t1 = time.perf_counter()
        res = self._landmarker.detect_for_video(image, self._ts_ms)
        t2 = time.perf_counter()
        ih, iw = frame_rgb.shape[:2]
        hands = []
        for lms, world, cats in zip(res.hand_landmarks, res.hand_world_landmarks, res.handedness):
            arr = np.array([(p.x, p.y, p.z) for p in lms], dtype=np.float32)
            warr = np.array([(p.x, p.y, p.z) for p in world], dtype=np.float32)
            label = cats[0].category_name
            if self.swap_handedness:
                label = _FLIP.get(label, label)
            hands.append(HandObservation(
                landmarks_px=arr[:, :2] * np.float32((iw, ih)),
                presence=float("nan"),  # the Tasks API does not expose the presence score
                z_rel_px=arr[:, 2] * np.float32(iw), world_m=warr,
                handedness=label, handedness_score=float(cats[0].score)))
        t3 = time.perf_counter()
        return TrackerOutput(
            hands=hands,
            timings_ms={"preprocess": (t1 - t0) * 1e3, "pipeline": (t2 - t1) * 1e3,
                        "post": (t3 - t2) * 1e3, "total": (t3 - t0) * 1e3},
            ran_detector=None)

    def close(self) -> None:
        self._landmarker.close()
