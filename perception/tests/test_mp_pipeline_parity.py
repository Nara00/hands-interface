"""Our instrumented pipeline must reproduce the fasthands package it was derived from."""

from pathlib import Path

import cv2
import numpy as np
import pytest

IMG = Path(__file__).resolve().parents[2] / "data" / "testimages"


@pytest.mark.parametrize("name", ["woman_hands.jpg", "left_hands.jpg", "pointing_up.jpg"])
def test_matches_fasthands_with_google_palm_detector(name):
    fasthands = pytest.importorskip("fasthands")
    path = IMG / name
    if not path.exists():
        pytest.skip(f"{path} not downloaded")
    from aircontrol.trackers.coreml_mp import CoreMLBackend, default_model_dir
    from aircontrol.trackers.mp_pipeline import MPHandPipeline

    rgb = np.ascontiguousarray(cv2.cvtColor(cv2.imread(str(path)), cv2.COLOR_BGR2RGB))
    ref = fasthands.load(num_hands=2, detector="mediapipe")
    d = default_model_dir()
    ours = MPHandPipeline(CoreMLBackend(d / "hand_detector.mlpackage"), CoreMLBackend(d / "hand_landmarks_detector.mlpackage"),
                          num_hands=2, fast_crop=True)
    for _ in range(3):  # tracking state must evolve identically too
        a = ref.detect_video(rgb)
        b, stats = ours.process(rgb)
        assert len(a) == len(b) > 0
        for ha, hb in zip(a, b):
            assert np.allclose(ha["landmarks"], hb["landmarks"], atol=1e-5)
            assert np.allclose(ha["world_landmarks"], hb["world_landmarks"], atol=1e-5)
            assert ha["handedness"] == hb["handedness"]


def test_detector_policy_limits_detector_runs():
    from aircontrol.trackers.mp_pipeline import DetectorPolicy, MPHandPipeline

    calls = {"det": 0}

    def det(x):
        calls["det"] += 1
        return np.zeros((1, 2016, 18), np.float32), np.full((1, 2016, 1), -50.0, np.float32)  # nothing found

    def lm(x):
        raise AssertionError("landmark model must not run when nothing is detected")

    frame = np.zeros((120, 160, 3), np.uint8)
    p = MPHandPipeline(det, lm, num_hands=2, policy=DetectorPolicy(search_interval=5))
    for _ in range(20):
        p.process(frame)
    assert calls["det"] == 4  # frames 0, 5, 10, 15
    calls["det"] = 0
    p = MPHandPipeline(det, lm, num_hands=2)  # MediaPipe default: every frame
    for _ in range(20):
        p.process(frame)
    assert calls["det"] == 20


def test_weighted_nms_terminates_on_a_degenerate_box_and_keeps_the_valid_one():
    from aircontrol.trackers.mp_pipeline import NUM_KEYPOINTS, weighted_nms

    kp = [(0.5, 0.5)] * NUM_KEYPOINTS
    f = np.float32
    degenerate = {"xmin": f(0.2), "ymin": f(0.2), "w": f(0.0), "h": f(0.0), "kp": kp, "score": f(0.99)}
    valid = {"xmin": f(0.5), "ymin": f(0.5), "w": f(0.2), "h": f(0.2), "kp": kp, "score": f(0.9)}
    for order in ([valid, degenerate], [degenerate, valid]):      # the degenerate box scores highest
        out = weighted_nms(order)                                  # must return, not spin
        assert len(out) == 1 and np.isclose(out[0]["w"], 0.2) and np.isclose(out[0]["xmin"], 0.5)
    assert weighted_nms([degenerate]) == []
    out2 = weighted_nms([valid, dict(valid, score=f(0.8))])
    assert len(out2) == 1 and np.isclose(out2[0]["w"], 0.2)


def test_decode_drops_negative_and_non_finite_boxes():
    from aircontrol.trackers.mp_pipeline import decode_detections, generate_anchors

    anchors = generate_anchors()
    boxes = np.zeros((2016, 18), np.float32)
    scores = np.full((2016, 1), -50.0, np.float32)
    scores[:3] = 50.0
    boxes[0, 2:4] = (40.0, 40.0)   # valid
    boxes[1, 2:4] = (-40.0, 40.0)  # negative width
    boxes[2, 0] = np.nan           # non-finite
    dets = decode_detections(boxes, scores, anchors)
    assert len(dets) == 1 and dets[0]["w"] > 0
    # zero width or height: dropped at decode, whichever of the two scores higher
    scores[:] = -50.0
    scores[10], scores[11] = 60.0, 50.0
    boxes[10, 2:4] = (0.0, 40.0)   # zero width, best score
    boxes[11, 2:4] = (40.0, 40.0)  # valid
    dets = decode_detections(boxes, scores, anchors)
    assert len(dets) == 1 and dets[0]["w"] > 0 and dets[0]["h"] > 0
