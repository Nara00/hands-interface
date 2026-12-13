"""MediaPipe Hand Landmarker models executed through Core ML (CPU / GPU / Neural Engine)."""

from __future__ import annotations

import time
from pathlib import Path

import numpy as np

from ..types import HandObservation, HandTracker, TrackerInfo, TrackerOutput
from .mp_pipeline import DetectorPolicy, MPHandPipeline

_FLIP = {"Left": "Right", "Right": "Left"}


class CoreMLBackend:
    """A Core ML model as a callable: float32 NHWC [1,H,W,3] -> list of output arrays."""

    def __init__(self, path: str | Path, compute_units: str = "CPU_AND_NE", input_name: str = "image"):
        import coremltools as ct

        self.path = str(path)
        self.compute_units = compute_units
        self.input_name = input_name
        self.model = ct.models.MLModel(self.path, compute_units=ct.ComputeUnit[compute_units])
        self.output_names = [o.name for o in self.model.get_spec().description.output]

    def __call__(self, x: np.ndarray):
        out = self.model.predict({self.input_name: x})
        return [out[n] for n in self.output_names]


def _portable(path: str | Path) -> str:
    """A model path for result files: repo-relative or package-relative, never a home directory."""
    p = Path(path).resolve()
    repo = Path(__file__).resolve().parents[4]
    if p.is_relative_to(repo):
        return str(p.relative_to(repo))
    parts = p.parts
    if "site-packages" in parts:
        return "site-packages/" + "/".join(parts[parts.index("site-packages") + 1:])
    return "/".join(parts[-2:])


def default_model_dir() -> Path:
    """The fp16 .mlpackage pair bundled with the fasthands wheel (converted Google weights)."""
    import fasthands.coreml as fc

    return Path(fc.MODELS_DIR)


class CoreMLMediaPipeTracker(HandTracker):
    """Hand Landmarker Full on Core ML with our instrumented pipeline."""

    def __init__(self, name: str = "mp-coreml-ane", compute_units: str = "CPU_AND_NE", num_hands: int = 2,
                 detector_path: str | Path | None = None, landmark_path: str | Path | None = None,
                 landmark_b2_path: str | Path | None = None, precision: str = "fp16", fast_crop: bool = True,
                 policy: DetectorPolicy = DetectorPolicy(), swap_handedness: bool = False):
        model_dir = default_model_dir()
        detector_path = Path(detector_path) if detector_path else model_dir / "hand_detector.mlpackage"
        landmark_path = Path(landmark_path) if landmark_path else model_dir / "hand_landmarks_detector.mlpackage"
        self.pipeline = MPHandPipeline(
            CoreMLBackend(detector_path, compute_units), CoreMLBackend(landmark_path, compute_units),
            num_hands=num_hands, fast_crop=fast_crop, policy=policy,
            landmarker_b2=CoreMLBackend(landmark_b2_path, compute_units) if landmark_b2_path else None)
        # MediaPipe's documentation says its labels assume a mirrored (selfie) image. On an
        # un-mirrored photo of a known left hand the RAW label was correct and agreed with
        # Apple Vision (docs/experiments/LEDGER.md, E-0001), so no swap is applied by default.
        self.swap_handedness = swap_handedness
        self.info = TrackerInfo(
            name=name, family="mediapipe-hand-landmarker-full", runtime="coreml", compute=compute_units,
            precision=precision, provides=("z_rel", "world", "handedness"), max_hands=num_hands,
            license="Apache-2.0 (weights, Google) + MIT (pipeline port, fasthands)",
            models={"detector": _portable(detector_path), "landmark": _portable(landmark_path),
                    **({"landmark_b2": _portable(landmark_b2_path)} if landmark_b2_path else {})},
            notes=f"policy={policy}, fast_crop={fast_crop}, batched_two_hands={bool(landmark_b2_path)}")

    def reset(self) -> None:
        self.pipeline.reset()

    def process(self, frame_rgb: np.ndarray, t_capture_s: float) -> TrackerOutput:
        t0 = time.perf_counter()
        hands, stats = self.pipeline.process(frame_rgb)
        ih, iw = frame_rgb.shape[:2]
        out = []
        for h in hands:
            lm = h["landmarks"]
            cx, cy, rw, rh, rot = h["rect"]
            label = _FLIP[h["handedness"]] if self.swap_handedness else h["handedness"]
            out.append(HandObservation(
                landmarks_px=(lm[:, :2] * np.float32((iw, ih))).astype(np.float32),
                presence=h["presence"],
                z_rel_px=(lm[:, 2] * np.float32(iw)).astype(np.float32),
                world_m=h["world_landmarks"],
                handedness=label, handedness_score=h["score"],
                roi=(cx * iw, cy * ih, rw * iw, rh * ih, rot)))
        timings = dict(stats["timings_ms"])
        timings["total"] = (time.perf_counter() - t0) * 1e3
        return TrackerOutput(hands=out, timings_ms=timings, ran_detector=stats["ran_detector"])
