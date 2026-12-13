"""Canonical data model shared by every tracker, metric and visualiser.

Every tracker adapter converts its native output into these types so that the
evaluation code never has to know which model produced an observation.

Conventions
-----------
* Landmark order is the 21-keypoint MediaPipe order (see ``LANDMARK_NAMES``).
* ``landmarks_px`` are pixel coordinates in the frame handed to the tracker,
  origin top-left, x right, y down.
* ``handedness`` is ANATOMICAL: "Right" means the person's right hand as seen in
  an un-mirrored camera image. Adapters are responsible for converting from
  their model's convention (MediaPipe assumes a mirrored selfie image).
* Anything a model does not provide is ``None`` — never a fabricated default.
"""

from __future__ import annotations

from dataclasses import dataclass, field

import numpy as np

LANDMARK_NAMES: tuple[str, ...] = (
    "wrist",
    "thumb_cmc", "thumb_mcp", "thumb_ip", "thumb_tip",
    "index_mcp", "index_pip", "index_dip", "index_tip",
    "middle_mcp", "middle_pip", "middle_dip", "middle_tip",
    "ring_mcp", "ring_pip", "ring_dip", "ring_tip",
    "pinky_mcp", "pinky_pip", "pinky_dip", "pinky_tip",
)
NUM_LANDMARKS = 21

WRIST = 0
THUMB_TIP = 4
INDEX_MCP = 5
INDEX_TIP = 8
MIDDLE_MCP = 9
MIDDLE_TIP = 12
RING_TIP = 16
PINKY_MCP = 17
PINKY_TIP = 20
FINGERTIPS: tuple[int, ...] = (4, 8, 12, 16, 20)

HAND_CONNECTIONS: tuple[tuple[int, int], ...] = (
    (0, 1), (1, 2), (2, 3), (3, 4),
    (0, 5), (5, 6), (6, 7), (7, 8),
    (5, 9), (9, 10), (10, 11), (11, 12),
    (9, 13), (13, 14), (14, 15), (15, 16),
    (13, 17), (17, 18), (18, 19), (19, 20),
    (0, 17),
)
# Bones used for anatomical-consistency metrics (the palm-closing 0-17 edge is not a bone).
BONES: tuple[tuple[int, int], ...] = HAND_CONNECTIONS[:-1]


@dataclass(slots=True)
class HandObservation:
    """One hand as reported by one tracker for one frame."""

    landmarks_px: np.ndarray  # (21, 2) float32
    presence: float  # model's own hand-presence / detection score, [0, 1]
    z_rel_px: np.ndarray | None = None  # (21,) wrist-relative depth, pixel-equivalent units
    world_m: np.ndarray | None = None  # (21, 3) hand-centred metres AS CLAIMED by the model
    landmark_conf: np.ndarray | None = None  # (21,) per-landmark confidence
    handedness: str | None = None  # "Left" | "Right" (anatomical) | None
    handedness_score: float | None = None
    roi: tuple[float, float, float, float, float] | None = None  # (cx, cy, w, h, rot_rad) px
    track_id: int = -1  # filled by the harness, never by the model


@dataclass(slots=True)
class TrackerOutput:
    """Result of processing one frame."""

    hands: list[HandObservation]
    # Wall-clock stage timings in milliseconds. "total" is always present and is the
    # full ``process()`` cost including pre/post-processing. Other keys are optional
    # and adapter-specific ("preprocess", "detect", "landmark", "post").
    timings_ms: dict[str, float]
    # True if the palm/hand detector ran for this frame, False if tracking only,
    # None if the pipeline is opaque and cannot tell.
    ran_detector: bool | None = None


@dataclass(slots=True)
class TrackerInfo:
    """Static description of a tracker configuration, written into every result file."""

    name: str  # unique within a benchmark run, e.g. "fasthands-ane"
    family: str  # model family, e.g. "mediapipe-hand-landmarker-full"
    runtime: str  # e.g. "coreml", "litert-xnnpack", "apple-vision"
    compute: str  # e.g. "CPU_AND_NE", "CPU", "GPU", "system-chosen"
    precision: str  # "fp16" | "fp32" | "int8" | "unknown"
    provides: tuple[str, ...]  # subset of {"z_rel", "world", "landmark_conf", "handedness"}
    max_hands: int
    license: str
    models: dict[str, str] = field(default_factory=dict)  # logical name -> path
    notes: str = ""


class HandTracker:
    """Interface every model adapter implements.

    A tracker is stateful across frames of one sequence (ROI tracking); call
    ``reset()`` between sequences. ``process`` must be synchronous: when it
    returns, all work attributable to that frame is finished, so the caller's
    wall-clock measurement is the real per-frame cost.
    """

    info: TrackerInfo

    def warmup(self, frame_rgb: np.ndarray, n: int = 5) -> None:
        """Run a few throw-away frames so model compilation/JIT is excluded from timing."""
        for i in range(n):
            self.process(frame_rgb, float(i) * 1e-3)
        self.reset()

    def reset(self) -> None:
        raise NotImplementedError

    def process(self, frame_rgb: np.ndarray, t_capture_s: float) -> TrackerOutput:
        """``frame_rgb``: (H, W, 3) uint8, C-contiguous. ``t_capture_s``: frame timestamp."""
        raise NotImplementedError

    def close(self) -> None:
        pass
