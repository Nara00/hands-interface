"""Recorded input: a video plus everything known about how it was captured.

A recording is a directory containing ``video.mp4`` and, optionally:

* ``meta.json``       — capture metadata (device, format, fps, exposure, placement, tags)
* ``timestamps.npy``  — per-frame capture timestamps in seconds (sensor clock), shape (N,)
* ``annotations.json``— hand-labelled or sensor-derived ground truth (segments, events)

When ``timestamps.npy`` is missing, timestamps are ``index / fps`` and the recording is
marked ``timestamps_synthetic`` so no metric silently treats them as measured.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterator

import cv2
import numpy as np


_ROTATE = {90: cv2.ROTATE_90_CLOCKWISE, 180: cv2.ROTATE_180, 270: cv2.ROTATE_90_COUNTERCLOCKWISE}


@dataclass(slots=True)
class Recording:
    slug: str
    video_path: Path
    width: int
    height: int
    fps: float
    n_frames: int
    timestamps_s: np.ndarray  # (n_frames,)
    timestamps_synthetic: bool
    meta: dict = field(default_factory=dict)
    annotations: dict = field(default_factory=dict)

    @property
    def duration_s(self) -> float:
        return float(self.n_frames / self.fps) if self.fps > 0 else 0.0

    @classmethod
    def load(cls, path: str | Path) -> "Recording":
        path = Path(path)
        root = path if path.is_dir() else path.parent
        video = root / "video.mp4" if path.is_dir() else path
        if not video.exists():
            raise FileNotFoundError(video)
        cap = cv2.VideoCapture(str(video))
        if not cap.isOpened():
            raise RuntimeError(f"cannot open {video}")
        width = int(cap.get(cv2.CAP_PROP_FRAME_WIDTH))
        height = int(cap.get(cv2.CAP_PROP_FRAME_HEIGHT))
        fps = float(cap.get(cv2.CAP_PROP_FPS))
        n_frames = int(cap.get(cv2.CAP_PROP_FRAME_COUNT))
        cap.release()

        meta = json.loads((root / "meta.json").read_text()) if (root / "meta.json").exists() else {}
        ann = json.loads((root / "annotations.json").read_text()) if (root / "annotations.json").exists() else {}
        ts_path = root / "timestamps.npy"
        if ts_path.exists():
            ts = np.load(ts_path).astype(np.float64)
            ts = ts - ts[0]
            n_frames = min(n_frames, len(ts))
            ts = ts[:n_frames]
            synthetic = False
            if len(ts) > 1:
                fps = float(1.0 / np.median(np.diff(ts)))
        else:
            ts = np.arange(n_frames, dtype=np.float64) / fps
            synthetic = True
        return cls(slug=root.name if path.is_dir() else path.stem, video_path=video, width=width, height=height,
                   fps=fps, n_frames=n_frames, timestamps_s=ts, timestamps_synthetic=synthetic,
                   meta=meta, annotations=ann)

    def frames(self, max_side: int | None = None, start: int = 0,
               stop: int | None = None) -> Iterator[tuple[int, float, np.ndarray]]:
        """Yield ``(index, t_capture_s, rgb_uint8)``. Decoding is deterministic, so every
        tracker sees byte-identical input. ``max_side`` downsizes with INTER_AREA."""
        cap = cv2.VideoCapture(str(self.video_path))
        stop = self.n_frames if stop is None else min(stop, self.n_frames)
        rot = _ROTATE.get(self.rotate_cw_deg)
        try:
            # Never seek: on variable-frame-rate H.264 (every phone capture) CAP_PROP_POS_FRAMES lands a
            # few frames off, which would silently pair frames with the wrong timestamps. Frames before
            # ``start`` are decoded and discarded instead.
            for _ in range(start):
                if not cap.grab():
                    return
            for i in range(start, stop):
                ok, bgr = cap.read()
                if not ok:
                    break
                if max_side and max(bgr.shape[:2]) > max_side:
                    s = max_side / max(bgr.shape[:2])
                    bgr = cv2.resize(bgr, (round(bgr.shape[1] * s), round(bgr.shape[0] * s)),
                                     interpolation=cv2.INTER_AREA)
                if rot is not None:
                    bgr = cv2.rotate(bgr, rot)
                yield i, float(self.timestamps_s[i]), np.ascontiguousarray(cv2.cvtColor(bgr, cv2.COLOR_BGR2RGB))
        finally:
            cap.release()

    @property
    def rotate_cw_deg(self) -> int:
        """Clockwise rotation applied to every frame (``meta.json`` ``rotate_cw_deg``), e.g. for a
        phone that recorded in sensor-native landscape while standing in portrait."""
        return int(self.meta.get("rotate_cw_deg", 0) or 0)

    def frame_size(self, max_side: int | None = None) -> tuple[int, int]:
        """(width, height) of the frames ``frames(max_side)`` yields."""
        w, h = self.width, self.height
        if max_side and max(w, h) > max_side:
            s = max_side / max(w, h)
            w, h = round(w * s), round(h * s)
        return (h, w) if self.rotate_cw_deg in (90, 270) else (w, h)
