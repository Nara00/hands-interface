"""The Swift tracker (``swift/ACTrackingCore``: the code that will run on the phone), driven on recorded frames.

The ``actrack-replay`` tool is started once and fed one RGB frame at a time over a pipe, so the Swift
implementation is benchmarked on byte-identical input by the same harness and metrics as every other
tracker. Stage timings are measured inside the Swift process; the pipe round trip is reported
separately (``harness_io``) and is not part of ``total``.
"""

from __future__ import annotations

import subprocess
import time
from pathlib import Path

import numpy as np

from ..types import HandObservation, TrackerInfo, TrackerOutput

REPO = Path(__file__).resolve().parents[4]
PACKAGE = REPO / "swift" / "ACTrackingCore"
HEADER = 10
SLOT = 2 + 5 + 63 + 63
MAGIC = 4242.0


def _portable(p: str | Path) -> str:
    p = Path(p).resolve()
    try:
        return str(p.relative_to(REPO))
    except ValueError:
        return p.name


class SwiftReplayTracker:
    def __init__(self, name: str = "swift-cpu", detector_path: str | None = None, landmark_path: str | None = None,
                 landmark_b2_path: str | None = None, compute_units: str = "CPU_ONLY", num_hands: int = 2,
                 build: bool = True):
        self.units = {"CPU_ONLY": "cpu", "CPU_AND_NE": "ne", "CPU_AND_GPU": "gpu", "ALL": "all"}[compute_units]
        self.paths = {"detector": detector_path, "landmark": landmark_path, "landmark_b2": landmark_b2_path}
        if not detector_path or not landmark_path:
            raise ValueError("swift_replay needs detector_path and landmark_path")
        self.num_hands = num_hands
        if build:
            subprocess.run(["swift", "build", "-c", "release", "--product", "actrack-replay"], cwd=PACKAGE, check=True,
                           capture_output=True)
        self.binary = PACKAGE / ".build" / "release" / "actrack-replay"
        self.proc: subprocess.Popen | None = None
        self.size: tuple[int, int] | None = None
        self.record = HEADER + num_hands * SLOT
        self.info = TrackerInfo(
            name=name, family="mediapipe-hand-landmarker-full", runtime="coreml (Swift, ACTracking)", compute=compute_units,
            precision="fp16", provides=("z_rel", "world", "handedness"), max_hands=num_hands,
            license="Apache-2.0 (weights, Google) + MIT (pipeline port, fasthands)",
            models={k: _portable(v) for k, v in self.paths.items() if v},
            notes="Swift port of mp_pipeline.py; float bilinear crop rounded to 8 bits; batched two-hand landmark call"
                  if landmark_b2_path else "Swift port of mp_pipeline.py; float bilinear crop rounded to 8 bits")

    # ------------------------------------------------------------------ process management
    def _start(self, w: int, h: int) -> None:
        cmd = [str(self.binary), "--width", str(w), "--height", str(h), "--units", self.units,
               "--max-hands", str(self.num_hands), "--detector", self.paths["detector"], "--landmark", self.paths["landmark"]]
        if self.paths["landmark_b2"]:
            cmd += ["--landmark2", self.paths["landmark_b2"]]
        self.proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0)
        head = self._read()
        if head[0] != MAGIC or int(head[1]) != self.record:
            raise RuntimeError(f"actrack-replay protocol mismatch: {head[:3]}")
        self.size = (w, h)

    def _read(self) -> np.ndarray:
        need, chunks = self.record * 4, []
        while need:
            b = self.proc.stdout.read(need)
            if not b:
                raise RuntimeError(f"actrack-replay exited (code {self.proc.poll()})")
            chunks.append(b)
            need -= len(b)
        return np.frombuffer(b"".join(chunks), dtype=np.float32)

    def warmup(self, frame_rgb: np.ndarray, n: int = 5) -> None:
        for _ in range(n):
            self.process(frame_rgb, 0.0)
        self.reset()

    def reset(self) -> None:
        if self.proc is not None:
            self.proc.stdin.write(b"R")

    def close(self) -> None:
        if self.proc is not None:
            self.proc.stdin.close()
            self.proc.wait(timeout=10)
            self.proc = None

    # ------------------------------------------------------------------ one frame
    def process(self, frame_rgb: np.ndarray, t_capture_s: float) -> TrackerOutput:
        ih, iw = frame_rgb.shape[:2]
        if self.proc is None:
            self._start(iw, ih)
        elif self.size != (iw, ih):
            raise ValueError("frame size changed during a run")
        t0 = time.perf_counter()
        self.proc.stdin.write(b"F")
        self.proc.stdin.write(memoryview(np.ascontiguousarray(frame_rgb)).cast("B"))
        r = self._read()
        wall = (time.perf_counter() - t0) * 1e3
        hands = []
        for s in range(int(r[0])):
            o = HEADER + s * SLOT
            lm = r[o + 7:o + 70].reshape(21, 3)
            raw = float(r[o + 1])
            cx, cy, rw, rh, rot = (float(v) for v in r[o + 2:o + 7])
            hands.append(HandObservation(
                landmarks_px=(lm[:, :2] * np.float32((iw, ih))).astype(np.float32), presence=float(r[o]),
                z_rel_px=(lm[:, 2] * np.float32(iw)).astype(np.float32), world_m=r[o + 70:o + 133].reshape(21, 3).copy(),
                handedness="Right" if raw >= 0.5 else "Left", handedness_score=raw if raw >= 0.5 else 1.0 - raw,
                roi=(cx * iw, cy * ih, rw * iw, rh * ih, rot)))
        total = float(r[8])
        return TrackerOutput(
            hands=hands,
            timings_ms={"detect_crop": float(r[3]), "detect": float(r[4]), "landmark_crop": float(r[5]), "landmark": float(r[6]),
                        "logic": float(r[7]), "total": total, "harness_io": max(wall - total, 0.0)},
            ran_detector=bool(r[1]))
