"""Metrics computed from saved ``SequenceResult`` data.

Naming discipline (these are different quantities and are reported separately):

* ``latency``      — wall-clock cost of processing one frame (compute only).
* ``sustained_hz`` — results actually produced per second under live scheduling.
* ``age_at_output``— how old the frame is when its result is ready, measured from
                      frame ARRIVAL (sensor/ISP delay is not in a recording).
* motion-to-photon — not computable here at all; needs an external physical rig.

Quality metrics that need no ground truth are named for what they are (``hf_noise``,
``disagreement``) rather than "accuracy". Agreement between models is not accuracy.
"""

from __future__ import annotations

import warnings

import numpy as np
from scipy.optimize import linear_sum_assignment

from ..bench.runner import SequenceResult
from ..types import BONES, INDEX_MCP, INDEX_TIP, PINKY_MCP, THUMB_TIP, WRIST

MAD_TO_SIGMA = 1.4826


def pct(x: np.ndarray) -> dict:
    """Distribution summary. Percentiles on fewer than ~100 samples are flagged, and the
    p99 of a short run is mostly noise — the sample count is always reported with it."""
    x = np.asarray(x, dtype=np.float64)
    x = x[np.isfinite(x)]
    if x.size == 0:
        return {"n": 0}
    return {"n": int(x.size), "mean": float(x.mean()), "p50": float(np.percentile(x, 50)),
            "p95": float(np.percentile(x, 95)), "p99": float(np.percentile(x, 99)), "max": float(x.max())}


# ---------------------------------------------------------------------------- geometry helpers
def palm_size(lm: np.ndarray) -> np.ndarray:
    """Orientation-robust hand scale: longest side of the wrist / index-MCP / pinky-MCP
    triangle (MediaPipe's own "baseline" definition). ``lm``: (..., 21, D)."""
    a = np.linalg.norm(lm[..., WRIST, :] - lm[..., INDEX_MCP, :], axis=-1)
    b = np.linalg.norm(lm[..., INDEX_MCP, :] - lm[..., PINKY_MCP, :], axis=-1)
    c = np.linalg.norm(lm[..., PINKY_MCP, :] - lm[..., WRIST, :], axis=-1)
    return np.maximum(np.maximum(a, b), c)


def tracks(res: SequenceResult, min_len: int = 8) -> list[dict]:
    """Per-track time series. Each entry: ``rows`` (indices into the result arrays),
    ``slot`` per row, and gathered ``lm`` (T,21,2), ``world`` (T,21,3), ``t`` (T,)."""
    out = []
    ids = np.unique(res.track_id[res.valid])
    for tid in ids:
        rows, slots = np.nonzero(res.track_id == tid)
        order = np.argsort(rows)
        rows, slots = rows[order], slots[order]
        if rows.size < min_len:
            continue
        out.append({"id": int(tid), "rows": rows, "slots": slots,
                    "lm": res.landmarks_px[rows, slots], "world": res.world_m[rows, slots],
                    "z": res.z_rel_px[rows, slots], "t": res.t_capture_s[rows],
                    "handedness": res.handedness[rows, slots], "frame_idx": res.frame_idx[rows]})
    return out


# ---------------------------------------------------------------------------- latency / rate
def latency_summary(res: SequenceResult) -> dict:
    out: dict = {"stages": {k: pct(v) for k, v in res.timings_ms.items()}}
    total = res.timings_ms["total"]
    out["total_by_n_hands"] = {str(k): pct(total[res.n_hands == k]) for k in np.unique(res.n_hands)}
    if (res.ran_detector >= 0).any():
        out["total_when_detector_ran"] = pct(total[res.ran_detector == 1])
        out["total_tracking_only"] = pct(total[res.ran_detector == 0])
        out["detector_run_fraction"] = float((res.ran_detector == 1).mean())
    return out


def live_summary(res: SequenceResult) -> dict:
    if res.mode != "live":
        return {}
    arrival = res.t_arrival_s
    age = (res.t_done_s - arrival) * 1e3
    wait = (res.t_start_s - arrival) * 1e3
    intervals = np.diff(res.t_done_s) * 1e3
    # Elapsed time runs from the first arrival to whichever comes last: the final result or the end
    # of the last source frame's period. Retention (frames kept) and rate (results per second) are
    # different questions and are reported separately.
    end = max(float(res.t_done_s[-1]) if res.t_done_s.size else 0.0,
              float(res.extra.get("last_arrival_s", arrival[-1] if arrival.size else 0.0)) + 1.0 / res.fps)
    return {
        "source_fps": res.fps, "source_frames": res.n_source_frames, "processed_frames": int(res.frame_idx.size),
        "dropped_frame_fraction": float(1.0 - res.frame_idx.size / max(res.n_source_frames, 1)),
        "sustained_hz": float(res.frame_idx.size / end) if end > 0 else float("nan"),
        "elapsed_s": end, "arrival_source": res.extra.get("arrival_source", "synthetic index / fps"),
        "age_at_output_ms_from_arrival": pct(age),
        "queue_wait_ms": pct(wait),
        "output_interval_ms": pct(intervals),
        "note": "age excludes exposure, readout, ISP and buffer delivery (not observable in a recording)",
    }


# ---------------------------------------------------------------------------- tracking continuity
def _runs(mask: np.ndarray) -> list[tuple[int, int]]:
    """[start, stop) index runs where mask is True."""
    if mask.size == 0:
        return []
    d = np.diff(np.concatenate(([0], mask.astype(np.int8), [0])))
    return list(zip(np.nonzero(d == 1)[0], np.nonzero(d == -1)[0]))


def tracking_summary(res: SequenceResult, short_gap_s: float = 0.5) -> dict:
    n = res.frame_idx.size
    present = res.n_hands > 0
    dt = np.median(np.diff(res.t_capture_s)) if n > 1 else 1.0 / res.fps
    minutes = max(n * dt / 60.0, 1e-9)
    gaps = [(a, b) for a, b in _runs(~present) if a > 0 and b < n]  # interior gaps only
    short = [(a, b) for a, b in gaps if (b - a) * dt <= short_gap_s]
    trks = tracks(res, min_len=1)
    flips = sum(int((np.diff(t["handedness"][t["handedness"] != 0]) != 0).sum()) for t in trks)
    return {
        "frames": int(n),
        "frames_with_hand_fraction": float(present.mean()) if n else float("nan"),
        "hands_per_frame_hist": {str(int(k)): int((res.n_hands == k).sum()) for k in np.unique(res.n_hands)},
        "n_tracks": len(trks),
        "track_len_frames": pct(np.array([t["rows"].size for t in trks])),
        "interior_gaps": len(gaps),
        "short_gaps": len(short),
        "short_gap_frames": int(sum(b - a for a, b in short)),
        "short_gaps_per_min": float(len(short) / minutes),
        "handedness_flips": flips,
        "handedness_flips_per_min": float(flips / minutes),
        "note": "gaps are intervals with zero hands between detections; without visibility ground "
                "truth a gap can be a real dropout or the hand genuinely leaving the frame",
    }


def dropout_vs_reference(res: SequenceResult, ref_n_hands: np.ndarray, ref_frame_idx: np.ndarray) -> dict:
    """Frames where the reference signal says k hands are visible and the tracker reports fewer.
    ``ref`` is ground truth when it comes from annotations, and only a consensus proxy otherwise."""
    common, ia, ib = np.intersect1d(res.frame_idx, ref_frame_idx, return_indices=True)
    if common.size == 0:
        return {"n": 0}
    mine, ref = res.n_hands[ia], ref_n_hands[ib]
    need = ref > 0
    missed = need & (mine < ref)
    runs = _runs(missed)
    dt = 1.0 / res.fps
    return {"n": int(need.sum()), "missed_frame_fraction": float(missed[need].mean()) if need.any() else float("nan"),
            "missed_events": len(runs), "missed_event_duration_ms": pct(np.array([(b - a) * dt * 1e3 for a, b in runs])),
            "extra_hand_frame_fraction": float((mine > ref).mean())}


# ---------------------------------------------------------------------------- jitter
def hf_noise_sigma(x: np.ndarray, frame_step: np.ndarray | None = None) -> np.ndarray:
    """Robust per-axis estimate of the white-noise standard deviation of a trajectory.

    For samples ``x_t = s_t + e_t`` with white noise ``e`` of std sigma, the second
    difference has std ``sigma * sqrt(6)`` plus a term from true acceleration. Using the
    MAD makes the estimate insensitive to bursts of real motion, so on mostly slow or
    static motion it converges on the tracker's jitter. It is an upper bound when the
    hand is accelerating most of the time. ``x``: (T, ...). Returns (...).
    """
    if x.shape[0] < 5:
        return np.full(x.shape[1:], np.nan)
    ok = np.ones(x.shape[0] - 2, dtype=bool)
    if frame_step is not None:  # only triples of consecutive frames
        ok = (frame_step[:-1] == 1) & (frame_step[1:] == 1)
    d2 = (x[2:] - 2 * x[1:-1] + x[:-2])[ok]
    if d2.shape[0] < 3:
        return np.full(x.shape[1:], np.nan)
    med = np.nanmedian(d2, axis=0)
    return MAD_TO_SIGMA * np.nanmedian(np.abs(d2 - med), axis=0) / np.sqrt(6.0)


def jitter_summary(res: SequenceResult, assumed_palm_mm: float = 90.0) -> dict:
    """High-frequency noise per landmark, in pixels and as a fraction of hand size."""
    per_track = []
    for t in tracks(res, min_len=30):
        step = np.diff(t["frame_idx"])
        sig = hf_noise_sigma(t["lm"], step)  # (21, 2)
        iso = np.sqrt(np.nanmean(sig**2, axis=-1))  # (21,) isotropic per-axis RMS
        ps = float(np.nanmedian(palm_size(t["lm"])))
        per_track.append({"len": t["rows"].size, "px": iso, "rel": iso / ps, "palm_px": ps})
    if not per_track:
        return {"n_tracks": 0}
    w = np.array([p["len"] for p in per_track], dtype=np.float64)
    w /= w.sum()
    px = np.nansum(np.stack([p["px"] for p in per_track]) * w[:, None], axis=0)
    rel = np.nansum(np.stack([p["rel"] for p in per_track]) * w[:, None], axis=0)

    def grp(a, idx):
        return float(np.sqrt(np.mean(a[list(idx)] ** 2)))

    groups = {"all": range(21), "wrist": (0,), "mcps": (5, 9, 13, 17), "fingertips": (4, 8, 12, 16, 20),
              "thumb_tip": (4,), "index_tip": (8,)}
    out = {"n_tracks": len(per_track), "median_palm_px": float(np.median([p["palm_px"] for p in per_track])),
           "assumed_palm_mm": assumed_palm_mm,
           "note": "sigma of per-axis high-frequency noise (MAD of 2nd differences); mm values assume the "
                   "stated palm size and are indicative only"}
    for g, idx in groups.items():
        out[g] = {"px": grp(px, idx), "pct_of_palm": 100.0 * grp(rel, idx), "approx_mm": assumed_palm_mm * grp(rel, idx)}
    return out


# ---------------------------------------------------------------------------- pinch
def pinch_aperture_2d(lm: np.ndarray) -> np.ndarray:
    """Thumb-tip to index-tip distance over hand size. Scale-invariant, but shrinks when
    the pinch axis points along the camera's optical axis (foreshortening)."""
    with np.errstate(divide="ignore", invalid="ignore"):
        return np.linalg.norm(lm[..., THUMB_TIP, :] - lm[..., INDEX_TIP, :], axis=-1) / palm_size(lm)


def pinch_aperture_3d(world: np.ndarray) -> np.ndarray:
    """Same ratio in the model's hand-centred 3D output, where available."""
    with np.errstate(divide="ignore", invalid="ignore"):
        return np.linalg.norm(world[..., THUMB_TIP, :] - world[..., INDEX_TIP, :], axis=-1) / palm_size(world)


def hysteresis(x: np.ndarray, enter: float, leave: float, frames: int = 1) -> np.ndarray:
    """Schmitt trigger: True after ``frames`` consecutive samples below ``enter``, False
    after ``frames`` consecutive samples above ``leave``. NaN samples hold the state."""
    state = False
    run = 0
    out = np.zeros(x.shape[0], dtype=bool)
    for i, v in enumerate(x):
        if np.isfinite(v):
            hit = (v < enter) if not state else (v > leave)
            run = run + 1 if hit else 0
            if run >= frames:
                state, run = not state, 0
        out[i] = state
    return out


def pinch_summary(res: SequenceResult, enter: float = 0.22, leave: float = 0.32, frames: int = 1) -> dict:
    out = {"thresholds": {"enter": enter, "leave": leave, "frames": frames, "status": "uncalibrated initial values"},
           "tracks": []}
    for t in tracks(res, min_len=30):
        a2 = pinch_aperture_2d(t["lm"])
        has3d = np.isfinite(t["world"]).any()
        a3 = pinch_aperture_3d(t["world"]) if has3d else None
        entry = {"track": t["id"], "frames": int(t["rows"].size), "aperture_2d": pct(a2)}
        st2 = hysteresis(a2, enter, leave, frames)
        on2 = np.nonzero(np.diff(st2.astype(np.int8)) == 1)[0] + 1
        entry["events_2d"] = int(on2.size)
        entry["onset_frames_2d"] = t["frame_idx"][on2].tolist()
        if a3 is not None:
            st3 = hysteresis(a3, enter, leave, frames)
            on3 = np.nonzero(np.diff(st3.astype(np.int8)) == 1)[0] + 1
            entry["aperture_3d"] = pct(a3)
            entry["events_3d"] = int(on3.size)
            entry["onset_frames_3d"] = t["frame_idx"][on3].tolist()
            # aperture noise matters more than landmark noise for click stability
            entry["aperture_3d_hf_noise"] = float(hf_noise_sigma(a3[:, None], np.diff(t["frame_idx"]))[0])
        entry["aperture_2d_hf_noise"] = float(hf_noise_sigma(a2[:, None], np.diff(t["frame_idx"]))[0])
        out["tracks"].append(entry)
    out["total_events_2d"] = int(sum(e["events_2d"] for e in out["tracks"]))
    out["total_events_3d"] = int(sum(e.get("events_3d", 0) for e in out["tracks"]))
    return out


# ---------------------------------------------------------------------------- anatomical consistency
def bone_consistency(res: SequenceResult) -> dict:
    """Coefficient of variation of each 3D bone length over a track. A rigid hand has
    constant bone lengths, so this measures how anatomically stable the model's 3D is."""
    cvs = []
    for t in tracks(res, min_len=30):
        w = t["world"]
        if not np.isfinite(w).any():
            continue
        lengths = np.stack([np.linalg.norm(w[:, a] - w[:, b], axis=-1) for a, b in BONES], axis=1)  # (T, 20)
        cvs.append(np.nanstd(lengths, axis=0) / np.nanmean(lengths, axis=0))
    if not cvs:
        return {"available": False}
    cv = np.nanmean(np.stack(cvs), axis=0)
    return {"available": True, "bone_length_cv_pct": {"mean": float(100 * cv.mean()), "max": float(100 * cv.max())}}


# ---------------------------------------------------------------------------- model-to-model
def disagreement(a: SequenceResult, b: SequenceResult) -> dict:
    """Per-landmark distance between two trackers on the same frames, in units of hand
    size. This is a comparison, NOT an accuracy measurement: both can be wrong together."""
    common, ia, ib = np.intersect1d(a.frame_idx, b.frame_idx, return_indices=True)
    dists, tip_d, ap_diff = [], [], []
    count_mismatch = 0
    for ra, rb in zip(ia, ib):
        sa, sb = np.nonzero(a.valid[ra])[0], np.nonzero(b.valid[rb])[0]
        if sa.size != sb.size:
            count_mismatch += 1
        if sa.size == 0 or sb.size == 0:
            continue
        la, lb = a.landmarks_px[ra, sa], b.landmarks_px[rb, sb]
        with np.errstate(invalid="ignore"), warnings.catch_warnings():
            warnings.simplefilter("ignore", RuntimeWarning)  # a hand whose palm joints are all missing
            ca, cb = np.nanmean(la[:, [0, 5, 9, 13, 17]], axis=1), np.nanmean(lb[:, [0, 5, 9, 13, 17]], axis=1)
        cost = np.nan_to_num(np.linalg.norm(ca[:, None] - cb[None], axis=-1), nan=1e12)
        rows, cols = linear_sum_assignment(cost)
        for r, c in zip(rows, cols):
            scale = 0.5 * (palm_size(la[r]) + palm_size(lb[c]))
            if not np.isfinite(scale) or cost[r, c] > 1.5 * scale:
                continue  # not the same physical hand, or a hand without the joints that define its size
            d = np.linalg.norm(la[r] - lb[c], axis=-1) / scale
            dists.append(d)
            tip_d.append(d[[THUMB_TIP, INDEX_TIP]])
            ap_diff.append(abs(float(pinch_aperture_2d(la[r]) - pinch_aperture_2d(lb[c]))))
    if not dists:
        return {"n_common_frames": int(common.size), "n_matched_hands": 0,
                "hand_count_mismatch_fraction": float(count_mismatch / max(common.size, 1))}
    d = np.stack(dists)
    return {"n_common_frames": int(common.size), "n_matched_hands": int(d.shape[0]),
            "hand_count_mismatch_fraction": float(count_mismatch / max(common.size, 1)),
            "all_landmarks_pct_of_palm": {k: 100 * v if k != "n" else v for k, v in pct(d.ravel()).items()},
            "thumb_index_tips_pct_of_palm": {k: 100 * v if k != "n" else v for k, v in pct(np.stack(tip_d).ravel()).items()},
            "pinch_aperture_abs_diff": pct(np.array(ap_diff))}


def summarize(res: SequenceResult) -> dict:
    return {"tracker": res.tracker.name, "recording": res.recording, "mode": res.mode,
            "frame": [res.frame_w, res.frame_h], "fps": res.fps,
            "latency_ms": latency_summary(res), "live": live_summary(res),
            "tracking": tracking_summary(res), "jitter": jitter_summary(res),
            "pinch": pinch_summary(res), "bones": bone_consistency(res)}
