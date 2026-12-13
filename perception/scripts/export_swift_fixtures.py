"""Export parity fixtures for the Swift port of mp_pipeline.py (swift/ACTrackingCore).

    cd perception && uv run python scripts/export_swift_fixtures.py

Runs the Python pipeline exactly as the ``mp-coreml-cpu`` tracker of configs/G0-target-geometry.yaml
is built (Core ML, CPU_ONLY for determinism, num_hands=2, fast_crop=True, default DetectorPolicy) on
PUBLIC footage only, and records every stage boundary as numbers (never image data):

* ``fixtures.bin``  little-endian float32, all arrays back to back;
* ``index.json``    offsets/counts into the blob plus every integer decision.

Contents:

* ``anchors``                       generate_anchors() [2016, 4]
* ``runs``     one continuous run per video (>= 300 frames). Per frame: detector due/ran, number of
                tracked ROIs before the frame, the ROIs given to the landmark model, the raw landmark
                outputs per ROI, the decoded-hand count before/after de-duplication and the next-frame
                ROIs. Detector outputs are stored SPARSELY: only the anchor rows whose raw score logit is
                >= -0.01 (or non-finite); every other row decodes to a score < 0.5 and is dropped by
                decode_detections, which this script asserts by re-decoding the sparse reconstruction.
                The raw landmark outputs and sparse detector rows are kept so the Swift state machine
                can be replayed over the whole run (a replay is impossible from decisions alone).
* ``details``  selected frames with EVERY stage: full raw detector tensors, decoded detections, NMS
                output, projected detections, detector ROIs, merged ROIs, crop affines (crop pixel ->
                image pixel, as used by cv2.warpAffine), raw landmark outputs, decoded hands,
                next-frame ROIs.
* ``dedup_synthetic``               deduplicate_hands on hand sets built from real landmarks (used
                                     only if the footage contains no natural duplicate).
"""

from __future__ import annotations

import json
from pathlib import Path

import cv2
import numpy as np
import yaml

from aircontrol.recording.recording import Recording
from aircontrol.trackers import mp_pipeline as mp
from aircontrol.trackers.registry import build_tracker

ROOT = Path(__file__).resolve().parents[2]
CONFIG = ROOT / "perception" / "configs" / "G0-target-geometry.yaml"
OUT = ROOT / "swift" / "ACTrackingCore" / "Tests" / "ACTrackingCoreTests" / "Fixtures"
VIDEOS = [("rubik-two-hands", 300), ("woman-finger-counting", 300)]
SPARSE_LOGIT = -0.01
F = np.float32


class Blob:
    def __init__(self) -> None:
        self.parts: list[np.ndarray] = []
        self.n = 0

    def add(self, arr) -> dict:
        a = np.ascontiguousarray(np.asarray(arr, dtype="<f4")).reshape(-1)
        ref = {"o": self.n, "n": int(a.size)}
        self.parts.append(a)
        self.n += a.size
        return ref

    def bytes(self) -> bytes:
        return np.concatenate(self.parts).astype("<f4").tobytes() if self.parts else b""


def det_row(d) -> list[float]:
    return [d["xmin"], d["ymin"], d["w"], d["h"], *[c for p in d["kp"] for c in p], d["score"]]


def rect_row(r) -> list[float]:
    return [float(v) for v in r]


def crop_inverse_affine(image_w, image_h, cx, cy, w, h, rotation_rad, dst_size) -> np.ndarray:
    """The crop-pixel -> image-pixel 2x3 matrix cv2.warpAffine uses inside crop_rotated_rect(affine=True)."""
    angle_deg = F(np.float64(F(rotation_rad) * F(180.0)) / np.pi)
    src = cv2.boxPoints(((float(cx), float(cy)), (float(w), float(h)), float(angle_deg)))
    dst = np.array([[0, dst_size], [0, 0], [dst_size, 0]], dtype=np.float32)
    m = cv2.getAffineTransform(src[:3].astype(np.float32), dst)
    return cv2.invertAffineTransform(m)


def landmark_crop_affine(rect, iw, ih) -> np.ndarray:
    cx, cy, rw, rh, rot = rect  # exactly the arguments MPHandPipeline._crop passes
    return crop_inverse_affine(iw, ih, F(cx) * F(iw), F(cy) * F(ih), F(rw) * F(iw), F(rh) * F(ih), rot, mp.LANDMARK_SIZE)


def detector_crop_affine(iw, ih) -> np.ndarray:
    side = max(iw, ih)  # exactly the arguments MPHandPipeline._detect_rects passes
    return crop_inverse_affine(iw, ih, F(0.5) * F(iw), F(0.5) * F(ih), side, side, 0.0, mp.DETECT_SIZE)


def check_affine_describes_warp(rgb, rect, iw, ih) -> float:
    """warpAffine(forward M) must equal warpAffine(our matrix, WARP_INVERSE_MAP) byte for byte."""
    cx, cy, rw, rh, rot = rect
    ref = mp.crop_rotated_rect(rgb, F(cx) * F(iw), F(cy) * F(ih), F(rw) * F(iw), F(rh) * F(ih), rot,
                               mp.LANDMARK_SIZE, cv2.BORDER_REPLICATE, affine=True)
    inv = landmark_crop_affine(rect, iw, ih)
    ours = cv2.warpAffine(rgb, inv, (mp.LANDMARK_SIZE, mp.LANDMARK_SIZE), flags=cv2.INTER_LINEAR | cv2.WARP_INVERSE_MAP,
                          borderMode=cv2.BORDER_REPLICATE).astype(np.float32) * F(1.0 / 255.0)
    return float(np.abs(ref - ours).max())


def build_pipeline() -> mp.MPHandPipeline:
    cfg = yaml.safe_load(CONFIG.read_text())
    tcfg = next(t for t in cfg["trackers"] if t["name"] == "mp-coreml-cpu")
    assert tcfg["compute_units"] == "CPU_ONLY"
    return build_tracker(dict(tcfg), base_dir=CONFIG.parent).pipeline


def run_video(slug: str, n_frames: int):
    """Process the first n_frames and record everything (full tensors kept in memory only)."""
    pipe = build_pipeline()
    assert pipe.num_hands == 2 and pipe.fast_crop and pipe.policy == mp.DetectorPolicy() and pipe.landmarker_b2 is None
    rec = Recording.load(ROOT / "data" / "public" / slug)
    frames = []
    cur: dict = {}
    det_backend, lm_backend = pipe.detector, pipe.landmarker
    orig_crop, orig_decode, orig_detect = pipe._crop, pipe._decode, pipe._detect_rects

    def det(x):
        out = det_backend(x)
        cur["det_raw"] = [np.asarray(o, dtype=np.float32).copy() for o in out]
        return out

    def lm(x):
        out = lm_backend(x)
        cur["lm_raw"].append([np.asarray(o, dtype=np.float32).reshape(-1).copy() for o in out])
        return out

    def crop(img, rect):
        cur["rois"].append(tuple(rect))
        return orig_crop(img, rect)

    def decode(rect, raw):
        h = orig_decode(rect, raw)
        cur["decoded"].append(h)
        return h

    def detect(img, t):
        r = orig_detect(img, t)
        cur["det_rects"] = list(r)
        return r

    pipe.detector, pipe.landmarker, pipe._crop, pipe._decode, pipe._detect_rects = det, lm, crop, decode, detect
    first_rgb = {}
    for i, _, rgb in rec.frames(stop=n_frames):
        ih, iw = rgb.shape[:2]
        cur = {"rois": [], "lm_raw": [], "decoded": [], "det_raw": None, "det_rects": None,
               "tracked_before": list(pipe._tracked_rects), "fsd_before": pipe._frames_since_detect}
        hands, stats = pipe.process(rgb)
        cur.update(index=i, ran_detector=bool(stats["ran_detector"]), hands=hands,
                   next_rois=list(pipe._tracked_rects), iw=iw, ih=ih)
        assert stats["n_landmark_passes"] == len(cur["rois"]) == len(cur["lm_raw"])
        if cur["rois"] and not first_rgb:
            first_rgb.update(rgb=rgb, rect=cur["rois"][0], iw=iw, ih=ih)
        frames.append(cur)
    assert len(frames) == n_frames, (slug, len(frames))
    warp_err = check_affine_describes_warp(first_rgb["rgb"], first_rgb["rect"], first_rgb["iw"], first_rgb["ih"])
    assert warp_err == 0.0, warp_err
    return frames


def n_decoded(f) -> int:
    return sum(h is not None for h in f["decoded"])


def select_details(frames) -> dict[int, list[str]]:
    """Frame index -> reasons. Deterministic rules, first match each."""
    rules = {
        "detector_two_hands": lambda f: f["ran_detector"] and len(f["det_rects"]) >= 2,
        "detector_none": lambda f: f["ran_detector"] and len(f["det_rects"]) == 0,
        "detector_rect_rejected_by_iou": lambda f: f["ran_detector"] and len(f["rois"]) < min(
            2, len(f["tracked_before"]) + len(f["det_rects"])),
        "tracking_only_two": lambda f: not f["ran_detector"] and len(f["rois"]) == 2,
        "tracking_only_one": lambda f: not f["ran_detector"] and len(f["rois"]) == 1,
        "hand_lost": lambda f: n_decoded(f) < len(f["rois"]),
        "duplicate_suppressed": lambda f: len(f["hands"]) < n_decoded(f),
    }
    chosen: dict[int, list[str]] = {}
    for name, rule in rules.items():
        for k, f in enumerate(frames):
            if rule(f):
                chosen.setdefault(k, []).append(name)
                break
    return chosen


def sparse_detector(raw_boxes, raw_scores, anchors):
    boxes, scores = raw_boxes.reshape(2016, 18), raw_scores.reshape(2016)
    keep = np.nonzero((scores >= SPARSE_LOGIT) | ~np.isfinite(scores) | ~np.isfinite(boxes).all(axis=1))[0]
    # The sparse form must decode exactly like the full tensor.
    fb = np.zeros_like(boxes)
    fs = np.full_like(scores, -100.0)
    fb[keep], fs[keep] = boxes[keep], scores[keep]
    a = mp.weighted_nms(mp.decode_detections(boxes, scores.reshape(-1, 1), anchors))
    b = mp.weighted_nms(mp.decode_detections(fb, fs.reshape(-1, 1), anchors))
    assert len(a) == len(b) and all(np.array_equal(det_row(x), det_row(y)) for x, y in zip(a, b))
    return keep, np.concatenate([boxes[keep], scores[keep, None]], axis=1)


def hand_record(blob: Blob, h) -> dict:
    return {"valid": 1, "presence": h["presence"], "handedness_right": int(h["handedness"] == "Right"),
            "handedness_score": h["score"], "landmarks": blob.add(h["landmarks"]),
            "world": blob.add(h["world_landmarks"]), "rect": rect_row(h["rect"])}


def export_detail(blob: Blob, slug: str, k: int, f, reasons, anchors) -> dict:
    iw, ih = f["iw"], f["ih"]
    d = {"video": slug, "frame": k, "reasons": reasons, "width": iw, "height": ih,
         "ran_detector": int(f["ran_detector"]), "frames_since_detect_before": int(min(f["fsd_before"], 2**31 - 1)),
         "tracked_before": [rect_row(r) for r in f["tracked_before"]],
         "rois": [rect_row(r) for r in f["rois"]],
         "roi_affines": [landmark_crop_affine(r, iw, ih).reshape(-1).tolist() for r in f["rois"]],
         "lm_raw": [blob.add(np.concatenate(r)) for r in f["lm_raw"]],
         "decoded": [hand_record(blob, h) if h is not None else {"valid": 0} for h in f["decoded"]],
         "hands": [hand_record(blob, h) for h in f["hands"]],
         "next_rois": [rect_row(r) for r in f["next_rois"]]}
    if f["ran_detector"]:
        boxes, scores = f["det_raw"]
        decoded = mp.decode_detections(boxes[0], scores[0], anchors)
        nms = mp.weighted_nms(decoded)
        project = mp.letterbox_projection(iw, ih)
        projected = [mp.project_detection(x, project) for x in nms]
        d.update(det_crop_affine=detector_crop_affine(iw, ih).reshape(-1).tolist(),
                 det_raw_boxes=blob.add(boxes), det_raw_scores=blob.add(scores),
                 decoded_count=len(decoded), decoded_dets=blob.add([det_row(x) for x in decoded]),
                 nms_count=len(nms), nms_dets=blob.add([det_row(x) for x in nms]),
                 projected_dets=blob.add([det_row(x) for x in projected]),
                 det_rects=[rect_row(r) for r in f["det_rects"]])
    return d


def synthetic_dedup(blob: Blob, frames, iw, ih) -> list[dict]:
    """Hand sets for deduplicate_hands made from one real hand: near copies (duplicates), a shifted copy
    (not a duplicate), and a 2-hand set from a real frame. Inputs and kept indices are recorded."""
    src = next(f for f in frames if len(f["hands"]) >= 1)
    base = src["hands"][0]["landmarks"]
    rng = np.random.default_rng(7)
    cases = []
    variants = [
        [base, base + F(0.002)],                                    # near copy -> duplicate
        [base, base + np.array([0.3, 0.0, 0.0], np.float32)],       # far copy -> kept
        [base, base + rng.normal(0, 0.004, base.shape).astype(np.float32), base + F(0.5)],
    ]
    two = next((f for f in frames if len(f["hands"]) == 2), None)
    if two is not None:
        variants.append([h["landmarks"] for h in two["hands"]])
    for lms in variants:
        hands = [{"landmarks": np.asarray(lm, np.float32), "i": i} for i, lm in enumerate(lms)]
        kept = mp.deduplicate_hands(hands, iw, ih)
        cases.append({"width": iw, "height": ih, "landmarks": [blob.add(h["landmarks"]) for h in hands],
                      "kept": [h["i"] for h in kept]})
    return cases


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    blob = Blob()
    anchors = mp.generate_anchors()
    index: dict = {"format": "float32 little-endian blob fixtures.bin; refs are {o: offset in floats, n: count}",
                   "source": "perception/scripts/export_swift_fixtures.py (mp-coreml-cpu construction, CPU_ONLY)",
                   "sparse_logit_threshold": SPARSE_LOGIT, "anchors": blob.add(anchors),
                   "runs": [], "details": []}
    any_dup = False
    last_frames = None
    for slug, n in VIDEOS:
        frames = run_video(slug, n)
        last_frames = frames
        iw, ih = frames[0]["iw"], frames[0]["ih"]
        run = {"video": slug, "width": iw, "height": ih, "n_frames": n,
               "ran_detector": [], "n_tracked_before": [], "n_rois": [], "n_decoded": [], "n_hands": [],
               "det_rows_count": [], "det_rows_index": [], "rois": [], "next_rois": [], "lm_raw": [], "det_rows": []}
        rois, nxt, lms, rows = [], [], [], []
        for f in frames:
            run["ran_detector"].append(int(f["ran_detector"]))
            run["n_tracked_before"].append(len(f["tracked_before"]))
            run["n_rois"].append(len(f["rois"]))
            run["n_decoded"].append(n_decoded(f))
            run["n_hands"].append(len(f["hands"]))
            rois += [rect_row(r) for r in f["rois"]]
            nxt += [rect_row(r) for r in f["next_rois"]]
            lms += [np.concatenate(r) for r in f["lm_raw"]]
            if f["ran_detector"]:
                keep, r = sparse_detector(f["det_raw"][0], f["det_raw"][1], anchors)
                run["det_rows_count"].append(len(keep))
                run["det_rows_index"] += [int(x) for x in keep]
                rows.append(r)
            else:
                run["det_rows_count"].append(0)
        run["rois"] = blob.add(rois)
        run["next_rois"] = blob.add(nxt)
        run["lm_raw"] = blob.add(lms)
        run["det_rows"] = blob.add(np.concatenate(rows) if rows else np.zeros((0, 19)))
        index["runs"].append(run)
        chosen = select_details(frames)
        any_dup |= any("duplicate_suppressed" in r for r in chosen.values())
        for k in sorted(chosen):
            index["details"].append(export_detail(blob, slug, k, frames[k], chosen[k], anchors))
        print(f"{slug}: {n} frames, detector runs {sum(run['ran_detector'])}, details "
              + ", ".join(f"{k}:{'+'.join(v)}" for k, v in sorted(chosen.items())))
    index["natural_duplicate_found"] = any_dup
    index["dedup_synthetic"] = synthetic_dedup(blob, last_frames, last_frames[0]["iw"], last_frames[0]["ih"])
    (OUT / "fixtures.bin").write_bytes(blob.bytes())
    (OUT / "index.json").write_text(json.dumps(index, separators=(",", ":"), default=float))
    size = (OUT / "fixtures.bin").stat().st_size + (OUT / "index.json").stat().st_size
    print(f"wrote {OUT} ({size / 1e6:.2f} MB), natural duplicate found: {any_dup}")


if __name__ == "__main__":
    main()
