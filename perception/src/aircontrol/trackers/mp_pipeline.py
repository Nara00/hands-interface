"""MediaPipe Hand Landmarker pipeline with injectable inference backends.

The geometry (SSD anchors, detection decode, weighted NMS, rect transforms, rotated
crop, landmark projection, landmark->ROI tracking, hand de-duplication) is derived
from ``fasthands.pipeline`` (MIT License, (c) 2026 Vimal Mollyn,
https://github.com/VimalMollyn/Mediapipe-Hands-PyTorch-CoreML), which is itself a
float32-faithful port of the MediaPipe calculators (Apache-2.0).

What this module adds on top, for Air Control's purposes:

* per-stage wall-clock timing (crop / inference / post-processing, detector vs landmark);
* the hand-presence score and the ROI are returned instead of being discarded;
* a configurable detector schedule. MediaPipe (and fasthands) re-run the palm detector
  on EVERY frame while fewer than ``num_hands`` hands are tracked, so a two-hand
  configuration with one visible hand pays the detector cost on every frame.
  ``DetectorPolicy`` makes that cadence explicit and measurable.

With ``DetectorPolicy()`` defaults the behaviour is identical to fasthands /
MediaPipe VIDEO mode; ``tests/test_mp_pipeline_parity.py`` checks that.
"""

from __future__ import annotations

import math
import time
from dataclasses import dataclass
from typing import Callable, Sequence

import cv2
import numpy as np

F = np.float32
Backend = Callable[[np.ndarray], Sequence[np.ndarray]]

# Constants from mediapipe/tasks/cc/vision/hand_detector/hand_detector_graph.cc and
# hand_landmarker/hand_landmarks_detector_graph.cc
DETECT_SIZE = 192
LANDMARK_SIZE = 224
NUM_KEYPOINTS = 7
MIN_DETECTION_CONFIDENCE = F(0.5)
MIN_HAND_PRESENCE_CONFIDENCE = F(0.5)
NMS_THRESHOLD = F(0.3)
SCORE_CLIPPING_THRESH = F(100.0)
RECT_SCALE = F(2.6)
RECT_SHIFT_Y = F(-0.5)
LANDMARKS_NORMALIZE_Z = 0.4
# The tasks graph sets rotation_vector_target_angle(90) on a field that is in RADIANS,
# so the effective target really is 90 rad. Reproduced for parity with MediaPipe.
ROTATION_TARGET_ANGLE = 90.0

PARTIAL_LANDMARK_IDS = [0, 1, 2, 3, 5, 6, 9, 10, 13, 14, 17, 18]
TRACK_RECT_SCALE = F(2.0)
TRACK_RECT_SHIFT_Y = F(-0.1)

Rect = tuple[float, float, float, float, float]  # cx, cy, w, h (normalised), rotation (rad)


@dataclass(frozen=True, slots=True)
class DetectorPolicy:
    """When the palm detector is allowed to run.

    ``fill_interval``: frames between detector runs while 0 < tracked < num_hands
    (looking for an additional hand). 1 = every frame = MediaPipe behaviour.
    ``search_interval``: frames between detector runs while nothing is tracked
    (looking for the first hand). 1 = every frame = MediaPipe behaviour.
    """

    fill_interval: int = 1
    search_interval: int = 1

    def __post_init__(self) -> None:
        if self.fill_interval < 1 or self.search_interval < 1:
            raise ValueError("detector intervals must be >= 1 frame")


def generate_anchors() -> np.ndarray:
    """SSD anchors for the hand detector (num_layers=4, strides 8,16,16,16). -> [2016, 4]."""
    num_layers = 4
    strides = [8, 16, 16, 16]
    anchors = []
    layer_id = 0
    while layer_id < num_layers:
        n_scales = 0
        last = layer_id
        while last < num_layers and strides[last] == strides[layer_id]:
            n_scales += 2  # aspect-ratio-1 anchor + interpolated anchor, same centre
            last += 1
        fm = math.ceil(DETECT_SIZE / strides[layer_id])
        for y in range(fm):
            for x in range(fm):
                for _ in range(n_scales):
                    anchors.append((F(x + 0.5) / F(fm), F(y + 0.5) / F(fm), 1.0, 1.0))
        layer_id = last
    return np.array(anchors, dtype=np.float32)


def crop_rotated_rect(image_rgb, cx, cy, w, h, rotation_rad, dst_size, border, affine=False):
    """Rotated sub-rect -> square float32 crop in [0, 1] (ImageToTensorCalculator).

    ``affine=False`` reproduces MediaPipe's warpPerspective exactly; ``affine=True``
    uses warpAffine (the map is affine anyway), which is faster and differs by
    ~1e-4 at borders.
    """
    angle_deg = F(np.float64(F(rotation_rad) * F(180.0)) / math.pi)
    src = cv2.boxPoints(((float(cx), float(cy)), (float(w), float(h)), float(angle_deg)))
    if affine:
        dst = np.array([[0, dst_size], [0, 0], [dst_size, 0]], dtype=np.float32)
        m = cv2.getAffineTransform(src[:3].astype(np.float32), dst)
        crop = cv2.warpAffine(image_rgb, m, (dst_size, dst_size), flags=cv2.INTER_LINEAR, borderMode=border)
    else:
        dst = np.array([[0, dst_size], [0, 0], [dst_size, 0], [dst_size, dst_size]], dtype=np.float32)
        m = cv2.getPerspectiveTransform(src.astype(np.float32), dst)
        crop = cv2.warpPerspective(image_rgb, m, (dst_size, dst_size), flags=cv2.INTER_LINEAR, borderMode=border)
    return crop.astype(np.float32) * F(1.0 / 255.0)


def normalize_radians(angle: float) -> float:
    return angle - 2 * math.pi * math.floor((angle + math.pi) / (2 * math.pi))


def compute_rotation(x0, y0, x1, y1) -> F:
    a = F(ROTATION_TARGET_ANGLE) - F(math.atan2(-(F(y1) - F(y0)), F(x1) - F(x0)))
    return F(normalize_radians(float(a)))


def decode_detections(raw_boxes, raw_scores, anchors):
    """raw_boxes [2016,18], raw_scores [2016,1] -> detections in 192x192 tensor space."""
    logits = np.clip(raw_scores.reshape(-1), -SCORE_CLIPPING_THRESH, SCORE_CLIPPING_THRESH)
    scores = (1.0 / (1.0 + np.exp(-logits.astype(np.float64)))).astype(np.float32)
    scale = F(DETECT_SIZE)
    rb = raw_boxes
    xc = rb[:, 0] / scale * anchors[:, 2] + anchors[:, 0]
    yc = rb[:, 1] / scale * anchors[:, 3] + anchors[:, 1]
    w = rb[:, 2] / scale * anchors[:, 2]
    h = rb[:, 3] / scale * anchors[:, 3]
    xmin = xc - w / F(2.0)
    ymin = yc - h / F(2.0)
    width = (xc + w / F(2.0)) - xmin
    height = (yc + h / F(2.0)) - ymin
    kx = rb[:, 4:4 + NUM_KEYPOINTS * 2:2] / scale * anchors[:, 2:3] + anchors[:, 0:1]
    ky = rb[:, 5:5 + NUM_KEYPOINTS * 2:2] / scale * anchors[:, 3:4] + anchors[:, 1:2]
    dets = []
    # As MediaPipe's TensorsToDetectionsCalculator: boxes decoded with negative extents are dropped.
    # Non-finite values are dropped too, so nothing downstream has to defend against them.
    # DELIBERATE DIVERGENCE from upstream (review 02): a box with zero width or height is dropped as
    # well. Upstream keeps it; such a box has no overlap even with itself, and when it was the best
    # scoring one the suppression step stopped there and every real detection below it was lost.
    ok = (scores >= MIN_DETECTION_CONFIDENCE) & np.isfinite(xmin) & np.isfinite(ymin)
    ok &= np.isfinite(width) & np.isfinite(height) & (width > 0) & (height > 0)
    ok &= np.isfinite(kx).all(axis=1) & np.isfinite(ky).all(axis=1)
    for i in np.nonzero(ok)[0]:
        dets.append({
            "xmin": xmin[i], "ymin": ymin[i], "w": width[i], "h": height[i],
            "kp": [(kx[i, k], ky[i, k]) for k in range(NUM_KEYPOINTS)],
            "score": scores[i],
        })
    return dets


def _iou(a, b):
    xa, ya = max(a["xmin"], b["xmin"]), max(a["ymin"], b["ymin"])
    xb = min(a["xmin"] + a["w"], b["xmin"] + b["w"])
    yb = min(a["ymin"] + a["h"], b["ymin"] + b["h"])
    if xb <= xa or yb <= ya:
        return F(0.0)
    inter = (xb - xa) * (yb - ya)
    return inter / (a["w"] * a["h"] + b["w"] * b["h"] - inter)


def weighted_nms(dets):
    """NonMaxSuppressionCalculator, algorithm=WEIGHTED, IoU > 0.3 (float32, C++ order)."""
    remained = sorted(dets, key=lambda d: -d["score"])
    out = []
    while remained:
        top = remained[0]
        sims = [_iou(d, top) for d in remained]
        candidates = [d for d, s in zip(remained, sims) if s > NMS_THRESHOLD]
        rest = [d for d, s in zip(remained, sims) if not s > NMS_THRESHOLD]
        # A degenerate box (zero area, or non-finite) overlaps nothing, not even itself, and would
        # never leave `remained`. MediaPipe's NonMaxSuppressionCalculator stops at that point, which
        # discards every detection below it. DELIBERATE DIVERGENCE (review 02): the degenerate box is
        # discarded and the loop goes on with the rest. `decode_detections` no longer produces such
        # boxes; this covers direct callers.
        if len(rest) == len(remained):
            remained = rest[1:]
            continue
        remained = rest
        merged = dict(top)
        if candidates:
            w_xmin = w_ymin = w_xmax = w_ymax = F(0.0)
            kp_acc = [[F(0.0), F(0.0)] for _ in range(NUM_KEYPOINTS)]
            total = F(0.0)
            for c in candidates:
                total = total + c["score"]
                w_xmin = w_xmin + c["xmin"] * c["score"]
                w_ymin = w_ymin + c["ymin"] * c["score"]
                w_xmax = w_xmax + (c["xmin"] + c["w"]) * c["score"]
                w_ymax = w_ymax + (c["ymin"] + c["h"]) * c["score"]
                for k in range(NUM_KEYPOINTS):
                    kp_acc[k][0] = kp_acc[k][0] + c["kp"][k][0] * c["score"]
                    kp_acc[k][1] = kp_acc[k][1] + c["kp"][k][1] * c["score"]
            merged["xmin"] = w_xmin / total
            merged["ymin"] = w_ymin / total
            merged["w"] = (w_xmax / total) - merged["xmin"]
            merged["h"] = (w_ymax / total) - merged["ymin"]
            merged["kp"] = [(kp_acc[k][0] / total, kp_acc[k][1] / total) for k in range(NUM_KEYPOINTS)]
        out.append(merged)
    return out


def letterbox_projection(iw, ih):
    """Tensor space -> normalised image space for the full-image keep-aspect ROI."""
    side = F(max(iw, ih))
    e, f = F(0.5) * F(iw), F(0.5) * F(ih)
    g, h = F(1.0) / F(iw), F(1.0) / F(ih)
    m0 = side * F(1.0) * g
    m3 = (F(-0.5) * side * F(1.0) + e) * g
    m5 = side * F(1.0) * h
    m7 = (F(-0.5) * side * F(1.0) + f) * h

    def project(x, y):
        return F(F(x * m0) + m3), F(F(y * m5) + m7)

    return project


def project_detection(det, project):
    corners = [(det["xmin"], det["ymin"]), (det["xmin"] + det["w"], det["ymin"]),
               (det["xmin"] + det["w"], det["ymin"] + det["h"]), (det["xmin"], det["ymin"] + det["h"])]
    pts = [project(x, y) for x, y in corners]
    xmin = min(p[0] for p in pts)
    ymin = min(p[1] for p in pts)
    return {
        "xmin": xmin, "ymin": ymin,
        "w": max(p[0] for p in pts) - xmin, "h": max(p[1] for p in pts) - ymin,
        "kp": [project(x, y) for x, y in det["kp"]],
        "score": det["score"],
    }


def rect_from_landmarks(landmarks, iw, ih) -> Rect:
    """HandLandmarksToRectCalculator + RectTransformation(2.0, shift_y -0.1, square_long)."""
    lm = landmarks[PARTIAL_LANDMARK_IDS][:, :2]
    x0, y0 = lm[0, 0] * F(iw), lm[0, 1] * F(ih)
    x1 = (lm[4, 0] + lm[8, 0]) / F(2.0)
    y1 = (lm[4, 1] + lm[8, 1]) / F(2.0)
    x1 = (x1 + lm[6, 0]) / F(2.0) * F(iw)
    y1 = (y1 + lm[6, 1]) / F(2.0) * F(ih)
    rotation = F(normalize_radians(float(F(math.pi * 0.5) - F(math.atan2(-(y1 - y0), x1 - x0)))))
    rev = -rotation

    cax = (lm[:, 0].max() + lm[:, 0].min()) / F(2.0)
    cay = (lm[:, 1].max() + lm[:, 1].min()) / F(2.0)
    ox = (lm[:, 0] - cax) * F(iw)
    oy = (lm[:, 1] - cay) * F(ih)
    px = ox * F(math.cos(rev)) - oy * F(math.sin(rev))
    py = ox * F(math.sin(rev)) + oy * F(math.cos(rev))
    pcx = (px.max() + px.min()) / F(2.0)
    pcy = (py.max() + py.min()) / F(2.0)
    cx = (pcx * F(math.cos(rotation)) - pcy * F(math.sin(rotation)) + F(iw) * cax) / F(iw)
    cy = (pcx * F(math.sin(rotation)) + pcy * F(math.cos(rotation)) + F(ih) * cay) / F(ih)
    w = (px.max() - px.min()) / F(iw)
    h = (py.max() - py.min()) / F(ih)

    sin_a, cos_a = F(math.sin(rotation)), F(math.cos(rotation))
    x_shift = (-F(ih) * h * TRACK_RECT_SHIFT_Y * sin_a) / F(iw)
    y_shift = (F(ih) * h * TRACK_RECT_SHIFT_Y * cos_a) / F(ih)
    cx, cy = cx + x_shift, cy + y_shift
    long_side = max(w * F(iw), h * F(ih))
    return (cx, cy, long_side / F(iw) * TRACK_RECT_SCALE, long_side / F(ih) * TRACK_RECT_SCALE, rotation)


def deduplicate_hands(hands, iw, ih):
    """HandLandmarksDeduplicationCalculator."""

    def baseline(lm):
        px = lm[:, :2] * (iw, ih)
        return max(np.linalg.norm(px[0] - px[5]), np.linalg.norm(px[5] - px[17]), np.linalg.norm(px[17] - px[0]))

    def bbox_iou(a, b):
        ax0, ay0, ax1, ay1 = a[:, 0].min(), a[:, 1].min(), a[:, 0].max(), a[:, 1].max()
        bx0, by0, bx1, by1 = b[:, 0].min(), b[:, 1].min(), b[:, 0].max(), b[:, 1].max()
        xa, ya, xb, yb = max(ax0, bx0), max(ay0, by0), min(ax1, bx1), min(ay1, by1)
        if xb <= xa or yb <= ya:
            return 0.0
        inter = (xb - xa) * (yb - ya)
        return inter / ((ax1 - ax0) * (ay1 - ay0) + (bx1 - bx0) * (by1 - by0) - inter)

    kept = []
    for h in hands:
        lm = h["landmarks"]
        dup = False
        for k in kept:
            klm = k["landmarks"]
            thresh = max(baseline(lm), baseline(klm)) * 0.2
            dists = np.linalg.norm((lm[:, :2] - klm[:, :2]) * (iw, ih), axis=1)
            if (dists < thresh).sum() >= 10 and bbox_iou(lm, klm) > 0.2:
                dup = True
                break
        if not dup:
            kept.append(h)
    return kept


def _rect_iou(a: Rect, b: Rect) -> float:
    ax0, ay0 = a[0] - a[2] / 2, a[1] - a[3] / 2
    bx0, by0 = b[0] - b[2] / 2, b[1] - b[3] / 2
    xa, ya = max(ax0, bx0), max(ay0, by0)
    xb, yb = min(ax0 + a[2], bx0 + b[2]), min(ay0 + a[3], by0 + b[3])
    if xb <= xa or yb <= ya:
        return 0.0
    inter = (xb - xa) * (yb - ya)
    return float(inter / (a[2] * a[3] + b[2] * b[3] - inter))


class MPHandPipeline:
    """Palm detector + ROI landmark model + landmark->ROI tracking.

    ``detector`` / ``landmarker``: callables mapping a float32 NHWC array [1,H,W,3]
    in [0,1] to the model's raw outputs in model output order.
    """

    def __init__(self, detector: Backend, landmarker: Backend, num_hands: int = 2,
                 fast_crop: bool = True, policy: DetectorPolicy = DetectorPolicy(),
                 landmarker_b2: Backend | None = None):
        self.detector = detector
        self.landmarker = landmarker
        # Optional static batch-2 variant of the landmark model: when exactly two ROIs are processed
        # in a frame they go through one call instead of two (ledger E-0006: one call costs far less
        # than two at camera cadence).
        self.landmarker_b2 = landmarker_b2
        self.anchors = generate_anchors()
        self.num_hands = num_hands
        self.fast_crop = fast_crop
        self.policy = policy
        self._tracked_rects: list[Rect] = []
        self._frames_since_detect = 10**9

    def reset(self) -> None:
        self._tracked_rects = []
        self._frames_since_detect = 10**9

    # ------------------------------------------------------------------ scheduling
    def _detector_due(self, n_tracked: int) -> bool:
        if n_tracked >= self.num_hands:
            return False
        interval = self.policy.search_interval if n_tracked == 0 else self.policy.fill_interval
        return self._frames_since_detect >= interval

    # ------------------------------------------------------------------ main entry
    def process(self, image_rgb: np.ndarray) -> tuple[list[dict], dict]:
        """One VIDEO-mode step. Returns (hands, stats).

        ``stats`` has ``timings_ms`` (det_pre, det_infer, det_post, lm_pre, lm_infer,
        lm_post), ``ran_detector``, ``n_landmark_passes`` (ROIs) and ``n_landmark_calls``.
        """
        t = dict.fromkeys(("det_pre", "det_infer", "det_post", "lm_pre", "lm_infer", "lm_post"), 0.0)
        ih, iw = image_rgb.shape[:2]
        rects = list(self._tracked_rects)
        ran_detector = False
        self._frames_since_detect += 1
        if self._detector_due(len(rects)):
            ran_detector = True
            self._frames_since_detect = 0
            for r in self._detect_rects(image_rgb, t):
                if all(_rect_iou(r, tr) <= 0.5 for tr in rects):
                    rects.append(r)
            rects = rects[: self.num_hands]

        t0 = time.perf_counter()
        crops = [self._crop(image_rgb, rect) for rect in rects]
        t1 = time.perf_counter()
        n_calls = len(crops)
        if len(crops) == 2 and self.landmarker_b2 is not None:
            outs = [np.asarray(o) for o in self.landmarker_b2(np.stack(crops))]
            raws = [tuple(o[i:i + 1] for o in outs) for i in range(2)]
            n_calls = 1
        else:
            raws = [self.landmarker(c[None]) for c in crops]
        t2 = time.perf_counter()
        t["lm_pre"] += (t1 - t0) * 1e3
        t["lm_infer"] += (t2 - t1) * 1e3
        hands = []
        for rect, raw in zip(rects, raws):
            hand = self._decode(rect, raw)
            if hand is not None:
                hands.append(hand)
        hands = deduplicate_hands(hands, iw, ih)
        self._tracked_rects = [rect_from_landmarks(h["landmarks"], iw, ih) for h in hands]
        t["lm_post"] += (time.perf_counter() - t2) * 1e3
        return hands, {"timings_ms": t, "ran_detector": ran_detector, "n_landmark_passes": len(rects),
                       "n_landmark_calls": n_calls}

    # ------------------------------------------------------------------ stages
    def _detect_rects(self, image_rgb, t) -> list[Rect]:
        ih, iw = image_rgb.shape[:2]
        t0 = time.perf_counter()
        side = max(iw, ih)
        crop = crop_rotated_rect(image_rgb, F(0.5) * F(iw), F(0.5) * F(ih), side, side, 0.0,
                                 DETECT_SIZE, cv2.BORDER_CONSTANT, affine=self.fast_crop)
        t1 = time.perf_counter()
        raw_boxes, raw_scores = self.detector(crop[None])
        t2 = time.perf_counter()
        dets = weighted_nms(decode_detections(raw_boxes[0], raw_scores[0], self.anchors))

        project = letterbox_projection(iw, ih)
        rects: list[Rect] = []
        for det in [project_detection(d, project) for d in dets]:
            cx = det["xmin"] + det["w"] / F(2.0)
            cy = det["ymin"] + det["h"] / F(2.0)
            w, h = det["w"], det["h"]
            rotation = compute_rotation(det["kp"][0][0] * F(iw), det["kp"][0][1] * F(ih),
                                        det["kp"][2][0] * F(iw), det["kp"][2][1] * F(ih))
            sin_a, cos_a = F(math.sin(rotation)), F(math.cos(rotation))
            if float(rotation) == 0.0:
                cx, cy = cx + w * F(0.0), cy + h * RECT_SHIFT_Y
            else:
                x_shift = (F(iw) * w * F(0.0) * cos_a - F(ih) * h * RECT_SHIFT_Y * sin_a) / F(iw)
                y_shift = (F(iw) * w * F(0.0) * sin_a + F(ih) * h * RECT_SHIFT_Y * cos_a) / F(ih)
                cx, cy = cx + x_shift, cy + y_shift
            long_side = max(w * F(iw), h * F(ih))
            rects.append((cx, cy, long_side / F(iw) * RECT_SCALE, long_side / F(ih) * RECT_SCALE, rotation))
        t3 = time.perf_counter()
        t["det_pre"] += (t1 - t0) * 1e3
        t["det_infer"] += (t2 - t1) * 1e3
        t["det_post"] += (t3 - t2) * 1e3
        return rects

    def _crop(self, image_rgb, rect: Rect) -> np.ndarray:
        cx, cy, rect_w, rect_h, rotation = rect
        ih, iw = image_rgb.shape[:2]
        return crop_rotated_rect(image_rgb, F(cx) * F(iw), F(cy) * F(ih), F(rect_w) * F(iw), F(rect_h) * F(ih),
                                 rotation, LANDMARK_SIZE, cv2.BORDER_REPLICATE, affine=self.fast_crop)

    def _decode(self, rect: Rect, raw) -> dict | None:
        """Raw landmark-model outputs for one ROI -> hand in image coordinates (None if no hand)."""
        cx, cy, rect_w, rect_h, rotation = rect
        lm_raw, presence, handedness_raw, world_raw = raw
        presence_score = F(np.asarray(presence).reshape(-1)[0])
        if not presence_score > MIN_HAND_PRESENCE_CONFIDENCE:
            return None

        # MediaPipe label convention (assumes a mirrored image): Right = s, Left = 1 - s
        s = F(np.asarray(handedness_raw).reshape(-1)[0])
        label, score = ("Right", s) if s >= F(0.5) else ("Left", F(1.0) - s)

        lm = np.asarray(lm_raw, dtype=np.float32).reshape(21, 3)
        size = F(LANDMARK_SIZE)
        sin_a, cos_a = F(math.sin(rotation)), F(math.cos(rotation))
        x = lm[:, 0] / size - F(0.5)
        y = lm[:, 1] / size - F(0.5)
        z = lm[:, 2] / size / F(LANDMARKS_NORMALIZE_Z)
        nx = cos_a * x - sin_a * y
        ny = sin_a * x + cos_a * y
        landmarks = np.stack([nx * F(rect_w) + F(cx), ny * F(rect_h) + F(cy), z * F(rect_w)], axis=1).astype(np.float32)

        wl = np.asarray(world_raw, dtype=np.float32).reshape(21, 3)
        world = np.stack([cos_a * wl[:, 0] - sin_a * wl[:, 1], sin_a * wl[:, 0] + cos_a * wl[:, 1], wl[:, 2]],
                         axis=1).astype(np.float32)
        return {"handedness": label, "score": float(score), "presence": float(presence_score),
                "landmarks": landmarks, "world_landmarks": world,
                "rect": (float(cx), float(cy), float(rect_w), float(rect_h), float(rotation))}
