import time

import cv2
import numpy as np
import pytest

from aircontrol.bench.runner import SequenceResult, _TrackAssigner, run_sequence
from aircontrol.metrics.core import live_summary
from aircontrol.recording.recording import Recording
from aircontrol.types import HandObservation, HandTracker, TrackerInfo, TrackerOutput


class FakeTracker(HandTracker):
    """Reports one hand whose wrist x equals the frame's mean brightness; costs `cost_s` per frame."""

    def __init__(self, cost_s=0.0):
        self.cost_s = cost_s
        self.seen = []
        self.info = TrackerInfo(name="fake", family="fake", runtime="none", compute="none", precision="none",
                                provides=(), max_hands=1, license="n/a")

    def reset(self):
        self.seen = []

    def process(self, frame_rgb, t_capture_s):
        t0 = time.perf_counter()
        while time.perf_counter() - t0 < self.cost_s:  # busy-wait: sleep() is too coarse for this
            pass
        v = float(frame_rgb.mean())
        self.seen.append(v)
        lm = np.zeros((21, 2), dtype=np.float32)
        lm[:, 0] = v
        lm[9] = (v, 50.0)
        return TrackerOutput(hands=[HandObservation(landmarks_px=lm, presence=1.0)],
                             timings_ms={"total": (time.perf_counter() - t0) * 1e3}, ran_detector=False)


@pytest.fixture()
def recording(tmp_path):
    d = tmp_path / "clip"
    d.mkdir()
    w = cv2.VideoWriter(str(d / "video.mp4"), cv2.VideoWriter_fourcc(*"mp4v"), 60.0, (64, 48))
    for i in range(120):
        w.write(np.full((48, 64, 3), i, dtype=np.uint8))
    w.release()
    return Recording.load(d)


def test_every_frame_processes_all_frames_in_order(recording):
    res = run_sequence(FakeTracker(), recording, mode="every_frame", warmup=False)
    assert res.frame_idx.tolist() == list(range(120))
    assert res.n_hands.tolist() == [1] * 120
    assert recording.timestamps_synthetic and res.extra["timestamps_synthetic"]


def test_live_mode_keeps_up_when_tracker_is_fast(recording):
    res = run_sequence(FakeTracker(cost_s=0.001), recording, mode="live", warmup=False)
    s = live_summary(res)
    assert s["dropped_frame_fraction"] == 0.0
    assert s["age_at_output_ms_from_arrival"]["p50"] < 5.0


def test_live_mode_drops_stale_frames_and_takes_the_newest(recording):
    # 40 ms per frame against a 16.7 ms cadence: roughly every third frame can be processed.
    res = run_sequence(FakeTracker(cost_s=0.040), recording, mode="live", warmup=False)
    s = live_summary(res)
    assert 0.5 < s["dropped_frame_fraction"] < 0.75
    assert 20.0 < s["sustained_hz"] < 28.0
    assert np.all(np.diff(res.frame_idx) > 0)
    # queue depth 1: a frame that is processed waited less than one period, because a newer arrival
    # would have replaced it. The last frame of the recording is the exception: nothing replaces it.
    wait = (res.t_start_s - res.t_arrival_s) * 1e3
    assert wait[:-1].max() <= 1000.0 / 60.0 + 1.0
    # and a result is older than the compute time alone
    assert s["age_at_output_ms_from_arrival"]["p50"] >= 40.0


def test_result_roundtrip(recording, tmp_path):
    res = run_sequence(FakeTracker(), recording, mode="every_frame", warmup=False)
    res.save(tmp_path / "out")
    back = SequenceResult.load(tmp_path / "out")
    assert np.array_equal(back.frame_idx, res.frame_idx)
    assert np.allclose(back.landmarks_px, res.landmarks_px, equal_nan=True)
    assert back.tracker.name == "fake"


def test_track_assigner_keeps_identity_and_retires_stale_tracks():
    a = _TrackAssigner(max_gap_s=0.5)

    def hand(x):
        lm = np.zeros((21, 2), dtype=np.float32)
        lm[:, 0] = x
        lm[9] = (x, 80.0)
        return lm

    assert a.assign([hand(100), hand(600)], 0.00) == [0, 1]
    assert a.assign([hand(605), hand(104)], 0.02) == [1, 0]  # order swapped by the model
    assert a.assign([hand(108)], 0.04) == [0]
    assert a.assign([hand(610)], 0.30) == [1]  # still within the gap
    assert a.assign([hand(610)], 2.00) == [2]  # both old tracks expired


# ---- deterministic scheduling tests: service time is injected, so nothing depends on wall-clock speed
def _live(recording, cost_ms, **kw):
    costs = cost_ms if callable(cost_ms) else (lambda i: cost_ms)
    return run_sequence(FakeTracker(), recording, mode="live", warmup=False,
                        service_time_s=lambda i: costs(i) / 1e3, **kw)


def test_live_drains_the_last_waiting_frame(recording):
    # 2 frames at 0 and 16.7 ms, first call takes 25 ms: the second frame must start at 25 ms, not vanish.
    res = _live(recording, 25.0, stop=2)
    assert res.frame_idx.tolist() == [0, 1]
    assert np.isclose(res.t_start_s[1], 0.025) and np.isclose(res.t_done_s[1], 0.050)


def test_live_exact_schedule_with_slow_tracker(recording):
    # period 1/60 s, service 40 ms. Worker starts 0 -> free 40 ms -> newest arrived is frame 2 (33.3 ms)
    # -> free 80 ms -> newest is frame 4 (66.7 ms) -> ...
    res = _live(recording, 40.0, stop=13)
    assert res.frame_idx.tolist() == [0, 2, 4, 7, 9, 12]
    assert np.allclose(res.t_start_s, [0.0, 0.040, 0.080, 0.120, 0.160, 0.200])
    age = (res.t_done_s - res.t_arrival_s) * 1e3
    assert np.allclose(age, [40.0, 80 - 33.333, 120 - 66.667, 160 - 116.667, 200 - 150.0, 240 - 200.0], atol=0.01)


def test_live_tie_takes_the_newest_frame(recording):
    # Service time exactly 2 periods: at t = 2/60 the worker frees up exactly as frame 2 arrives while
    # frame 1 is waiting. The newer frame must win.
    res = _live(recording, 2000.0 / 60.0, stop=7)
    assert res.frame_idx.tolist() == [0, 2, 4, 6]


def test_live_uses_recorded_timestamps_and_handles_a_gap(recording, tmp_path):
    ts = np.arange(120) / 60.0
    ts[60:] += 0.5  # a half-second capture gap
    np.save(recording.video_path.parent / "timestamps.npy", ts)
    rec = Recording.load(recording.video_path.parent)
    assert not rec.timestamps_synthetic
    res = _live(rec, 5.0)
    assert res.frame_idx.size == 120  # fast tracker keeps every frame
    assert np.isclose(res.t_arrival_s[60] - res.t_arrival_s[59], 0.5 + 1 / 60.0, atol=1e-3)
    assert res.extra["arrival_source"] == "recorded timestamps"


def test_live_nonzero_start(recording):
    res = _live(recording, 1.0, start=30, stop=40)
    assert res.frame_idx.tolist() == list(range(30, 40))
    assert np.isclose(res.t_arrival_s[0], 0.0) and np.all((res.t_done_s - res.t_arrival_s) * 1e3 < 1.01)
