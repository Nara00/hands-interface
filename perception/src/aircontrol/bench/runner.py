"""Run one tracker over one recording and capture everything needed for metrics.

Two scheduling modes, which answer different questions and must not be conflated:

``every_frame``
    The tracker is handed every frame in order, with no notion of real time. This
    isolates per-frame compute cost and gives every model identical input. The
    reciprocal of this latency is NOT a frame rate the system would achieve.

``live``
    Frames "arrive" on a virtual clock at the recording's cadence (or ``live_fps``).
    The tracker always takes the newest frame that has arrived and drops the ones
    it was too slow for (latest-frame-only, queue depth 1). Processing time is real
    wall-clock time; arrival time is virtual, so the result is repeatable and does
    not depend on sleeping accurately. This yields sustained tracking rate, dropped
    frames and how stale each result is when it is finished.

    ``age_at_output_ms`` here starts at frame ARRIVAL. It therefore excludes sensor
    exposure, readout, ISP and delivery, which a recording cannot tell us; those are
    measured on device by the capture probe and added separately.
"""

from __future__ import annotations

import json
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path

import numpy as np
from scipy.optimize import linear_sum_assignment

from ..recording.recording import Recording
from ..types import NUM_LANDMARKS, HandTracker, TrackerInfo

MAX_SLOTS = 4  # hands stored per frame (trackers are configured for <= 2; spare slots catch duplicates)


@dataclass(slots=True)
class SequenceResult:
    tracker: TrackerInfo
    recording: str
    mode: str
    frame_w: int
    frame_h: int
    fps: float
    frame_idx: np.ndarray  # (N,) source frame index of each processed frame
    t_capture_s: np.ndarray  # (N,)
    t_start_s: np.ndarray  # (N,) virtual clock at processing start (live) / nan
    t_done_s: np.ndarray  # (N,) virtual clock at processing end (live) / nan
    n_source_frames: int
    timings_ms: dict[str, np.ndarray]  # stage -> (N,)
    ran_detector: np.ndarray  # (N,) int8: 1 yes, 0 no, -1 unknown
    n_hands: np.ndarray  # (N,)
    valid: np.ndarray  # (N, S) bool
    landmarks_px: np.ndarray  # (N, S, 21, 2) float32, nan where invalid
    z_rel_px: np.ndarray  # (N, S, 21)
    world_m: np.ndarray  # (N, S, 21, 3)
    landmark_conf: np.ndarray  # (N, S, 21)
    presence: np.ndarray  # (N, S)
    handedness: np.ndarray  # (N, S) int8: +1 Right, -1 Left, 0 unknown
    track_id: np.ndarray  # (N, S) int32, -1 where invalid
    extra: dict = field(default_factory=dict)
    t_arrival_s: np.ndarray | None = None  # (N,) virtual clock at frame arrival (live mode)

    def __post_init__(self) -> None:
        if self.t_arrival_s is None:  # results saved before arrivals were stored: uniform cadence
            start = int(self.extra.get("start") or 0)
            self.t_arrival_s = (self.frame_idx - start) / self.fps

    # ------------------------------------------------------------------ persistence
    def save(self, out_dir: str | Path) -> Path:
        out_dir = Path(out_dir)
        out_dir.mkdir(parents=True, exist_ok=True)
        arrays = {k: getattr(self, k) for k in (
            "frame_idx", "t_capture_s", "t_start_s", "t_done_s", "t_arrival_s", "ran_detector", "n_hands", "valid",
            "landmarks_px", "z_rel_px", "world_m", "landmark_conf", "presence", "handedness", "track_id")}
        arrays.update({f"timing__{k}": v for k, v in self.timings_ms.items()})
        np.savez_compressed(out_dir / "frames.npz", **arrays)
        header = {"tracker": asdict(self.tracker), "recording": self.recording, "mode": self.mode,
                  "frame_w": self.frame_w, "frame_h": self.frame_h, "fps": self.fps,
                  "n_source_frames": self.n_source_frames, "extra": self.extra}
        (out_dir / "header.json").write_text(json.dumps(header, indent=2, default=str))
        return out_dir

    @classmethod
    def load(cls, out_dir: str | Path) -> "SequenceResult":
        out_dir = Path(out_dir)
        header = json.loads((out_dir / "header.json").read_text())
        z = np.load(out_dir / "frames.npz")
        info = header["tracker"]
        info["provides"] = tuple(info["provides"])
        timings = {k[len("timing__"):]: z[k] for k in z.files if k.startswith("timing__")}
        return cls(tracker=TrackerInfo(**info), recording=header["recording"], mode=header["mode"],
                   frame_w=header["frame_w"], frame_h=header["frame_h"], fps=header["fps"],
                   n_source_frames=header["n_source_frames"], timings_ms=timings, extra=header.get("extra", {}),
                   **{k: z[k] for k in z.files if not k.startswith("timing__")})


class _TrackAssigner:
    """Harness-side identity assignment so metrics can follow one physical hand.

    Deliberately simple and model-independent: Hungarian matching on palm-centre
    distance against the last known position of each live track, gated by a fraction
    of the hand's own size. A track that is unmatched for ``max_gap_s`` is retired.
    """

    def __init__(self, max_gap_s: float = 0.5, gate_hand_sizes: float = 1.5):
        self.max_gap_s = max_gap_s
        self.gate = gate_hand_sizes
        self.tracks: dict[int, tuple[np.ndarray, float, float]] = {}  # id -> (centre, size, t_last)
        self.next_id = 0

    def reset(self) -> None:
        self.tracks.clear()

    def assign(self, hands_px: list[np.ndarray], t: float) -> list[int]:
        self.tracks = {k: v for k, v in self.tracks.items() if t - v[2] <= self.max_gap_s}
        # Trackers may leave unrecognised joints as NaN: use whatever palm joints exist, then any joint.
        centres, sizes = [], []
        for h in hands_px:
            palm = h[[0, 5, 9, 13, 17]]
            src = palm if np.isfinite(palm).all(axis=1).any() else h
            centres.append(np.nanmean(src, axis=0))
            size = float(np.linalg.norm(h[0] - h[9]))
            if not np.isfinite(size):  # fall back to the extent of the joints that were found
                size = float(np.linalg.norm(np.nanmax(h, axis=0) - np.nanmin(h, axis=0))) / 2.0
            sizes.append(size + 1e-6)
        ids = [-1] * len(hands_px)
        if self.tracks and hands_px:
            keys = list(self.tracks)
            cost = np.array([[np.linalg.norm(c - self.tracks[k][0]) for k in keys] for c in centres])
            cost = np.nan_to_num(cost, nan=1e12, posinf=1e12)
            rows, cols = linear_sum_assignment(cost)
            for r, c in zip(rows, cols):
                if cost[r, c] <= self.gate * max(sizes[r], self.tracks[keys[c]][1]):
                    ids[r] = keys[c]
        for i in range(len(hands_px)):
            if ids[i] < 0:
                ids[i] = self.next_id
                self.next_id += 1
            self.tracks[ids[i]] = (centres[i], sizes[i], t)
        return ids


def run_sequence(tracker: HandTracker, recording: Recording, mode: str = "every_frame",
                 max_side: int | None = None, live_fps: float | None = None,
                 start: int = 0, stop: int | None = None, warmup: bool = True,
                 service_time_s=None) -> SequenceResult:
    """``service_time_s(frame_index) -> seconds`` replaces the measured processing time on the
    virtual clock (the tracker still runs); it exists so scheduling can be tested deterministically."""
    if mode not in ("every_frame", "live"):
        raise ValueError(mode)
    fw, fh = recording.frame_size(max_side)
    fps = float(live_fps or recording.fps)

    rows: list[dict] = []
    assigner = _TrackAssigner()
    tracker.reset()
    first = True
    clock = 0.0  # virtual time at which the worker is next free (live mode)
    pending: tuple[int, float, float, np.ndarray] | None = None  # (index, t_capture, arrival, frame)
    seq_index = -1  # position of the frame within the played sequence
    t0_capture = None
    last_arrival = 0.0

    def process(i: int, t_cap: float, rgb: np.ndarray, arrival: float, t_start: float) -> float:
        t0 = time.perf_counter()
        out = tracker.process(rgb, t_cap)
        dt = time.perf_counter() - t0
        ids = assigner.assign([h.landmarks_px for h in out.hands], t_cap)
        cost = dt if service_time_s is None else float(service_time_s(i))
        rows.append({"i": i, "t": t_cap, "arrival": arrival, "t_start": t_start, "t_done": t_start + cost,
                     "wall_ms": dt * 1e3, "out": out, "ids": ids})
        return cost

    for i, t_cap, rgb in recording.frames(max_side=max_side, start=start, stop=stop):
        seq_index += 1
        if first:
            if warmup:
                tracker.warmup(rgb)
            first = False
            t0_capture = t_cap
        if mode == "every_frame":
            process(i, t_cap, rgb, float("nan"), float("nan"))
            continue
        # Live: one worker, a one-slot mailbox, newest frame wins. Arrival follows the recording's
        # own timestamps (measured ones when it has them), or an explicit cadence override.
        arrival = seq_index / live_fps if live_fps else t_cap - t0_capture
        last_arrival = arrival
        if pending is not None and clock < arrival:
            # the worker became free strictly before this frame arrived: it took the waiting frame then
            pi, pt, pa, prgb = pending
            pending = None
            clock = clock + process(pi, pt, prgb, pa, clock)
        if pending is None and clock <= arrival:
            clock = arrival + process(i, t_cap, rgb, arrival, arrival)  # worker idle: start on arrival
        else:
            pending = (i, t_cap, arrival, rgb)  # worker busy (or a tie with an older waiting frame): newest wins
    if pending is not None:  # the last waiting frame is processed when the worker frees up, not lost
        pi, pt, pa, prgb = pending
        clock = max(clock, pa) + process(pi, pt, prgb, pa, max(clock, pa))

    n = len(rows)
    S = MAX_SLOTS
    res = SequenceResult(
        tracker=tracker.info, recording=recording.slug, mode=mode, frame_w=fw, frame_h=fh, fps=fps,
        frame_idx=np.array([r["i"] for r in rows], dtype=np.int32),
        t_capture_s=np.array([r["t"] for r in rows], dtype=np.float64),
        t_start_s=np.array([r["t_start"] for r in rows], dtype=np.float64),
        t_done_s=np.array([r["t_done"] for r in rows], dtype=np.float64),
        t_arrival_s=np.array([r["arrival"] for r in rows], dtype=np.float64),
        n_source_frames=seq_index + 1,
        timings_ms={}, ran_detector=np.full(n, -1, dtype=np.int8), n_hands=np.zeros(n, dtype=np.int16),
        valid=np.zeros((n, S), dtype=bool),
        landmarks_px=np.full((n, S, NUM_LANDMARKS, 2), np.nan, dtype=np.float32),
        z_rel_px=np.full((n, S, NUM_LANDMARKS), np.nan, dtype=np.float32),
        world_m=np.full((n, S, NUM_LANDMARKS, 3), np.nan, dtype=np.float32),
        landmark_conf=np.full((n, S, NUM_LANDMARKS), np.nan, dtype=np.float32),
        presence=np.full((n, S), np.nan, dtype=np.float32),
        handedness=np.zeros((n, S), dtype=np.int8), track_id=np.full((n, S), -1, dtype=np.int32),
        extra={"timestamps_synthetic": recording.timestamps_synthetic, "max_side": max_side,
               "start": start, "stop": stop, "last_arrival_s": last_arrival,
               "arrival_source": "cadence override" if live_fps else
               ("synthetic index / fps" if recording.timestamps_synthetic else "recorded timestamps")})
    keys = sorted({k for r in rows for k in r["out"].timings_ms})
    res.timings_ms = {k: np.array([r["out"].timings_ms.get(k, np.nan) for r in rows], dtype=np.float64) for k in keys}
    res.timings_ms["wall"] = np.array([r["wall_ms"] for r in rows], dtype=np.float64)
    for j, r in enumerate(rows):
        out = r["out"]
        res.n_hands[j] = len(out.hands)
        if out.ran_detector is not None:
            res.ran_detector[j] = int(out.ran_detector)
        for s, (h, tid) in enumerate(zip(out.hands[:S], r["ids"][:S])):
            res.valid[j, s] = True
            res.landmarks_px[j, s] = h.landmarks_px
            res.presence[j, s] = h.presence
            res.track_id[j, s] = tid
            if h.z_rel_px is not None:
                res.z_rel_px[j, s] = h.z_rel_px
            if h.world_m is not None:
                res.world_m[j, s] = h.world_m
            if h.landmark_conf is not None:
                res.landmark_conf[j, s] = h.landmark_conf
            res.handedness[j, s] = {"Right": 1, "Left": -1}.get(h.handedness, 0)
    return res
