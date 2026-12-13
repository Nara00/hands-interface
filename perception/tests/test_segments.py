import numpy as np

from aircontrol.bench.runner import SequenceResult
from aircontrol.metrics.segments import evaluate, reentry_lag, segment_metrics, subset, windows
from aircontrol.types import TrackerInfo

FPS = 240.0


def _hand(aperture: float, centre=(960.0, 540.0), palm: float = 300.0) -> np.ndarray:
    """A schematic hand whose thumb-tip/index-tip distance is ``aperture`` hand sizes."""
    lm = np.zeros((21, 2))
    lm[0] = (0, 0)
    lm[5] = (0.35 * palm, -0.9 * palm)
    lm[9] = (0.0, -1.0 * palm)       # wrist -> middle MCP is the longest side: palm size == ``palm``
    lm[13] = (-0.2 * palm, -0.9 * palm)
    lm[17] = (-0.4 * palm, -0.8 * palm)
    lm[17] = (-0.35 * palm, -0.7 * palm)
    lm[8] = (0.3 * palm, -1.6 * palm)
    lm[4] = lm[8] + np.array([aperture * palm_scale(lm, palm), 0.0])
    return lm + np.array(centre)


def palm_scale(lm, palm):
    a = np.linalg.norm(lm[0] - lm[5])
    b = np.linalg.norm(lm[5] - lm[17])
    c = np.linalg.norm(lm[17] - lm[0])
    return max(a, b, c)


def _result(n_hands: np.ndarray, hands: np.ndarray | None = None, name: str = "t") -> SequenceResult:
    """``hands``: (N, S, 21, 2) landmarks for the slots that are present."""
    n = n_hands.size
    s = 2
    valid = np.zeros((n, s), dtype=bool)
    for k in range(s):
        valid[:, k] = n_hands > k
    lm = np.full((n, s, 21, 2), np.nan, dtype=np.float32)
    if hands is not None:
        lm[valid] = hands[valid]
    track = np.where(valid, np.arange(s)[None, :], -1).astype(np.int32)
    info = TrackerInfo(name=name, family="synthetic", runtime="none", compute="none", precision="fp32",
                       provides=("handedness",), max_hands=s, license="n/a")
    return SequenceResult(
        tracker=info, recording="synthetic", mode="every_frame", frame_w=1920, frame_h=1080, fps=FPS,
        frame_idx=np.arange(n), t_capture_s=np.arange(n) / FPS, t_start_s=np.full(n, np.nan), t_done_s=np.full(n, np.nan),
        n_source_frames=n, timings_ms={"total": np.ones(n)}, ran_detector=np.zeros(n, dtype=np.int8), n_hands=n_hands,
        valid=valid, landmarks_px=lm, z_rel_px=np.full((n, s, 21), np.nan, dtype=np.float32),
        world_m=np.full((n, s, 21, 3), np.nan, dtype=np.float32), landmark_conf=np.ones((n, s, 21), dtype=np.float32),
        presence=valid.astype(np.float32), handedness=np.where(valid, 1, 0).astype(np.int8), track_id=track)


def test_windows_use_action_start_when_present_and_trim_legacy_prompts():
    ann = {"segments": [
        {"label": "countdown", "t_start_s": 0.0, "t_end_s": 5.0},
        {"label": "pinch_slow", "t_start_s": 5.0, "t_action_s": 8.0, "t_end_s": 19.0, "expected_count": 8},
        {"label": "hover_still", "t_start_s": 19.0, "t_end_s": 26.0},
        {"label": "end", "t_start_s": 26.0, "t_end_s": 27.0}]}
    w = windows(ann)
    assert [x["label"] for x in w] == ["pinch_slow", "hover_still"]
    assert w[0]["t0"] == 8.0 and w[0]["t1"] == 19.0 and w[0]["expected_count"] == 8 and w[0]["asked_hands"] == 1
    assert w[1]["t0"] == 21.0


def test_subset_keeps_rows_and_timings_aligned():
    res = _result(np.array([1, 1, 0, 1, 1, 1], dtype=np.int64))
    sub = subset(res, np.array([0, 0, 1, 1, 0, 1], dtype=bool))
    assert sub.frame_idx.tolist() == [2, 3, 5] and sub.n_hands.tolist() == [0, 1, 1]
    assert sub.timings_ms["total"].shape == (3,) and sub.valid.shape == (3, 2)


def test_presence_counts_frames_short_of_what_was_asked():
    n = int(4 * FPS)
    nh = np.ones(n, dtype=np.int64)
    nh[200:260] = 0                      # one 250 ms dropout
    nh[600:603] = 0                      # one 12.5 ms dropout
    hands = np.broadcast_to(_hand(0.6), (n, 2, 21, 2)).copy()
    res = _result(nh, hands)
    m = segment_metrics(res, {"label": "hover_still", "t0": 0.0, "t1": 4.0, "expected_count": None, "asked_hands": 1})
    p = m["presence"]
    assert p["frames_with_fewer_hands_than_asked"] == 63 and p["gaps"] == 2
    assert abs(p["longest_gap_ms"] - 250.0) < 1e-6
    assert p["extra_hands"] == {"frames": 0, "episodes": 0, "longest_ms": 0.0}
    nh2 = np.ones(n, dtype=np.int64)
    nh2[100:124] = 2                      # a phantom second hand for 100 ms
    extra = segment_metrics(_result(nh2, hands), {"label": "hover_still", "t0": 0.0, "t1": 4.0, "expected_count": None,
                                                  "asked_hands": 1})["presence"]["extra_hands"]
    assert extra["frames"] == 24 and extra["episodes"] == 1 and abs(extra["longest_ms"] - 100.0) < 1e-6
    two = segment_metrics(res, {"label": "two_hands", "t0": 0.0, "t1": 4.0, "expected_count": None, "asked_hands": 2})
    assert two["presence"]["frames_with_fewer_hands_than_asked"] == n   # never two hands


def test_pinch_count_and_threshold_range_recover_the_scripted_count():
    n = int(8 * FPS)
    t = np.arange(n) / FPS
    aperture = 1.00 - 0.95 * np.clip(np.sin(2 * np.pi * 1.0 * t), 0, None) ** 4   # 8 dips to 0.05, open at 1.0
    aperture += np.random.default_rng(0).normal(0, 0.004, n)
    hands = np.stack([np.stack([_hand(a), _hand(a)]) for a in aperture])
    res = _result(np.ones(n, dtype=np.int64), hands)
    m = segment_metrics(res, {"label": "pinch_slow", "t0": 0.0, "t1": 8.0, "expected_count": 8, "asked_hands": 1})
    p2 = m["pinch"]["tracks"][0]["2d"]
    assert m["pinch"]["events_2d"] == 8 and m["pinch"]["expected_total"] == 8
    assert p2["dips_by_prominence"] == 8
    rng = p2["threshold_range_matching_expected"]
    assert rng["exists"] and rng["enter_lo"] <= 0.10 and rng["enter_hi"] >= 0.66 and rng["leave_hi"] >= 0.90
    # a clean signal does not care about the thresholds, except a leave level above the open hand (1.0)
    assert rng["pairs_matching"] >= 0.85 * rng["pairs_tried"]
    assert p2["margin_open_min_minus_closed_max"] > 0.3


def test_open_hand_segments_report_false_pinches():
    n = int(3 * FPS)
    aperture = np.full(n, 0.6)
    aperture[300:330] = 0.1               # the tracker collapses the tips once
    hands = np.stack([np.stack([_hand(a), _hand(a)]) for a in aperture])
    res = _result(np.ones(n, dtype=np.int64), hands)
    m = segment_metrics(res, {"label": "slow_move", "t0": 0.0, "t1": 3.0, "expected_count": None, "asked_hands": 1})
    assert m["false_pinch_events_vs_script"]["2d"] == 1 and "pinch" not in m


def test_reentry_lag_is_relative_to_the_earliest_tracker():
    n = int(6 * FPS)
    base = np.ones(n, dtype=np.int64)
    fast, slow = base.copy(), base.copy()
    for start in (300, 800, 1200):
        fast[start:start + 120] = 0       # hand away for 0.5 s
        slow[start:start + 144] = 0       # the slower tracker needs 24 more frames = 100 ms
    win = {"label": "exit_reenter", "t0": 0.0, "t1": 6.0, "expected_count": 3, "asked_hands": None}
    r = reentry_lag({"fast": _result(fast, name="fast"), "slow": _result(slow, name="slow")}, win)
    assert r["re_entries_seen_by_any_tracker"] == 3
    assert r["lag_ms_vs_earliest"]["fast"]["max"] == 0.0
    assert abs(r["lag_ms_vs_earliest"]["slow"]["p50"] - 100.0) < 1e-6
    ev = evaluate({"fast": _result(fast, name="fast")},
                  {"segments": [{"label": "exit_reenter", "t_start_s": 0.0, "t_action_s": 0.0, "t_end_s": 6.0, "expected_count": 3}]})
    assert ev["segments"][0]["trackers"]["fast"]["exits"]["absences_of_100ms_or_more"] == 3


def test_track_assignment_and_disagreement_survive_missing_joints():
    from aircontrol.bench.runner import _TrackAssigner
    from aircontrol.metrics.core import disagreement

    full = _hand(0.5).astype(np.float32)
    holed = full.copy()
    holed[[9, 13]] = np.nan                       # joints a tracker did not recognise
    assigner = _TrackAssigner()
    first = assigner.assign([full], 0.0)
    assert assigner.assign([holed + 3.0], 1 / FPS) == first          # same physical hand keeps its id
    n = 40
    hands_a = np.broadcast_to(full, (n, 2, 21, 2)).copy()
    hands_b = np.broadcast_to(holed, (n, 2, 21, 2)).copy()
    d = disagreement(_result(np.ones(n, dtype=np.int64), hands_a), _result(np.ones(n, dtype=np.int64), hands_b))
    assert d["n_matched_hands"] == n
    assert d["all_landmarks_pct_of_palm"]["n"] == n * 19 and d["all_landmarks_pct_of_palm"]["max"] < 1e-3
