"""Build trackers from plain config dictionaries (YAML-friendly)."""

from __future__ import annotations

from pathlib import Path

from ..types import HandTracker


def build_tracker(cfg: dict, base_dir: Path | None = None) -> HandTracker:
    """``cfg['type']`` selects the adapter; remaining keys are adapter arguments.
    Relative model paths are resolved against ``base_dir`` (the config file's folder)."""
    cfg = dict(cfg)
    kind = cfg.pop("type")
    base_dir = base_dir or Path.cwd()

    def path(key: str):
        if cfg.get(key):
            p = Path(cfg[key])
            cfg[key] = str(p if p.is_absolute() else (base_dir / p).resolve())

    if kind == "coreml_mp":
        from .coreml_mp import CoreMLMediaPipeTracker
        from .mp_pipeline import DetectorPolicy

        path("detector_path")
        path("landmark_path")
        path("landmark_b2_path")
        policy = DetectorPolicy(**cfg.pop("policy", {}))
        return CoreMLMediaPipeTracker(policy=policy, **cfg)
    if kind == "mediapipe_tasks":
        from .mediapipe_tasks import MediaPipeTasksTracker

        path("model_path")
        return MediaPipeTasksTracker(**cfg)
    if kind == "apple_vision":
        from .apple_vision import AppleVisionTracker

        return AppleVisionTracker(**cfg)
    if kind == "swift_replay":
        from .swift_replay import SwiftReplayTracker

        path("detector_path")
        path("landmark_path")
        path("landmark_b2_path")
        return SwiftReplayTracker(**cfg)
    raise ValueError(f"unknown tracker type {kind!r}")
