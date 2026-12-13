"""Per-segment evaluation of scripted captures.

A scripted capture records what the hands were ASKED to do in each segment (the phone speaks a
prompt; ``annotations.json`` stores the windows on the camera clock). That is weak ground truth:

* how many hands should be in view (``ASKED_HANDS``),
* whether the hand was asked to stay open (so any detected pinch is a false activation),
* how many repetitions were asked for (``expected_count``: pinches, re-entries).

Everything derived from it is named "vs script". A person can miscount or leave the frame, so a
mismatch is a reason to look at the footage, not a verdict. Nothing here measures landmark accuracy;
that needs human labels (``aircontrol.labels``).
"""

from __future__ import annotations

from dataclasses import fields, replace

import numpy as np
from scipy.signal import find_peaks

from ..bench.runner import SequenceResult
from ..types import INDEX_MCP, INDEX_TIP, MIDDLE_MCP, PINKY_MCP, THUMB_TIP, WRIST
from .core import (
    _runs,
    disagreement,
    hf_noise_sigma,
    hysteresis,
    palm_size,
    pct,
    pinch_aperture_2d,
    pinch_aperture_3d,
    tracks,
)

#: hands the prompt asks for; ``None`` = the script does not pin it down.
ASKED_HANDS: dict[str, int | None] = {
    "hover_still": 1, "hover_braced": 1, "slow_move": 1, "fast_move": 1, "height": 1,
    "pinch_slow": 1, "pinch_fast": 1, "pinch_drag": 1, "fist": 1, "rotate_palm": 1,
    "pinch_curled": 1, "half_pinch": 1,
    "two_hands": 2, "two_pinch": 2, "cross": 2, "desk_rest": 2,
    "exit_reenter": None, "natural": None, "desk_tap": None, "countdown": None, "end": None,
    "desk_typing": None, "desk_mouse": None, "desk_reach": None, "desk_point": None, "desk_talk": None,
}
#: the prompt asks for an open hand, so a detected pinch is a false activation vs script.
OPEN_HAND = {"hover_still", "hover_braced", "slow_move", "fast_move", "height", "two_hands"}
STILL = {"hover_still", "hover_braced", "desk_rest"}
PINCH = {"pinch_slow", "pinch_fast", "pinch_drag", "two_pinch", "pinch_curled"}
SKIP = {"countdown", "end"}
PALM_CENTRE = (WRIST, INDEX_MCP, MIDDLE_MCP, 13, PINKY_MCP)


def windows(annotations: dict, reaction_s: float = 0.0, legacy_prompt_s: float = 2.0) -> list[dict]:
    """Usable window of every segment. Newer captures store ``t_action_s`` (the moment the spoken
    prompt ended); older ones spoke the prompt inside the segment, so its first seconds are skipped.

    No reaction time is trimmed by default: on the first scripted take the person started the first
    repetition 0.34-0.38 s after the prompt ended, so trimming 0.5 s removed a real, counted event."""
    out = []
    for s in annotations.get("segments", []):
        if s["label"] in SKIP:
            continue
        t0 = s["t_action_s"] + reaction_s if "t_action_s" in s else s["t_start_s"] + legacy_prompt_s
        if s["t_end_s"] - t0 < 0.5:
            continue
        # Repetitions are counted from the START of the prompt: on both scripted takes of 2026-12-04 the
        # person began the first repetition 0.7-1.2 s before the voice had finished the sentence.
        out.append({"label": s["label"], "t0": float(t0), "t1": float(s["t_end_s"]), "t_count0": float(s["t_start_s"]),
                    "expected_count": s.get("expected_count"), "asked_hands": ASKED_HANDS.get(s["label"])})
    return out


def subset(res: SequenceResult, mask: np.ndarray) -> SequenceResult:
    """The rows of a result selected by ``mask``, as a result every other metric can consume."""
    n = res.frame_idx.shape[0]
    changes = {f.name: getattr(res, f.name)[mask] for f in fields(res)
               if isinstance(getattr(res, f.name), np.ndarray) and getattr(res, f.name).shape[:1] == (n,)}
    changes["timings_ms"] = {k: v[mask] for k, v in res.timings_ms.items()}
    return replace(res, **changes)


def _in_window(res: SequenceResult, win: dict) -> np.ndarray:
    return (res.t_capture_s >= win["t0"]) & (res.t_capture_s < win["t1"])


def _dt(res: SequenceResult) -> float:
    return float(np.median(np.diff(res.t_capture_s))) if res.t_capture_s.size > 1 else 1.0 / res.fps


def _presence(sub: SequenceResult, asked: int | None, min_gap_s: float = 0.0) -> dict:
    n = int(sub.frame_idx.size)
    need = asked if asked else 1
    short = sub.n_hands < need
    dt = _dt(sub)
    runs = [(a, b) for a, b in _runs(short) if (b - a) * dt >= min_gap_s]
    dur = np.array([(b - a) * dt * 1e3 for a, b in runs])
    # More hands than asked for: a phantom (first seen as the hand's own shadow on the ceiling under
    # the phone's LED, take air-flash) or a second real hand the prompt did not ask for.
    extra_runs = _runs(sub.n_hands > asked) if asked else []
    extra = {"frames": int((sub.n_hands > asked).sum()) if asked else None, "episodes": len(extra_runs),
             "longest_ms": float(max((b - a for a, b in extra_runs), default=0) * dt * 1e3)}
    return {"frames": n, "asked_hands": asked, "extra_hands": extra,
            "frames_with_fewer_hands_than_asked" if asked else "frames_with_no_hand": int(short.sum()),
            "fraction": float(short.mean()) if n else float("nan"),
            "frames_with_more_hands_than_asked": int((sub.n_hands > asked).sum()) if asked else None,
            "gaps": len(runs), "gap_ms": pct(dur), "longest_gap_ms": float(dur.max()) if dur.size else 0.0,
            "hands_per_frame_hist": {str(int(k)): int((sub.n_hands == k).sum()) for k in np.unique(sub.n_hands)}}


def _identity(sub: SequenceResult) -> dict:
    trks = tracks(sub, min_len=1)
    flips = sum(int((np.diff(t["handedness"][t["handedness"] != 0]) != 0).sum()) for t in trks)
    return {"tracks": len(trks), "handedness_flips": flips,
            "longest_track_fraction": float(max((t["rows"].size for t in trks), default=0) / max(sub.frame_idx.size, 1))}


def _motion(sub: SequenceResult, k: int = 4) -> dict:
    """Palm-centre speed in hand sizes per second over ``k``-frame steps (one-frame steps would be
    dominated by landmark noise at 240 fps), and the range of apparent hand size."""
    speeds, sizes = [], []
    for t in tracks(sub, min_len=k + 2):
        c = t["lm"][:, PALM_CENTRE].mean(axis=1)      # NaN where a palm joint is missing: that step is dropped
        ps = palm_size(t["lm"])
        ok = (t["frame_idx"][k:] - t["frame_idx"][:-k]) == k
        dt = t["t"][k:] - t["t"][:-k]
        with np.errstate(divide="ignore", invalid="ignore"):
            v = np.linalg.norm(c[k:] - c[:-k], axis=-1) / dt / ps[k:]
        speeds.append(v[ok & (dt > 0)])
        sizes.append(ps)
    if not speeds:
        return {}
    s, z = np.concatenate(speeds), np.concatenate(sizes)
    return {"palm_speed_hand_sizes_per_s": pct(s),
            "palm_px": {"p5": float(np.nanpercentile(z, 5)), "p50": float(np.nanmedian(z)), "p95": float(np.nanpercentile(z, 95))}}


def _noise(sub: SequenceResult) -> dict:
    """High-frequency noise (2nd-difference sigma) and, for comparison, the total spread about the
    window mean, both as % of hand size. On a still hand the first is the tracker's jitter (upper
    bound), the second adds tremor and drift of the real hand."""
    rows = []
    for t in tracks(sub, min_len=30):
        step = np.diff(t["frame_idx"])
        ps = float(np.nanmedian(palm_size(t["lm"])))
        pts = {"index_tip": t["lm"][:, INDEX_TIP], "thumb_tip": t["lm"][:, THUMB_TIP], "wrist": t["lm"][:, WRIST],
               "palm_centre": t["lm"][:, PALM_CENTRE].mean(axis=1)}
        row = {"len": t["rows"].size, "palm_px": ps}
        for name, x in pts.items():
            sig = hf_noise_sigma(x, step)
            row[f"{name}_hf"] = float(np.sqrt(np.nanmean(sig**2))) / ps
            row[f"{name}_spread"] = float(np.sqrt(np.nanmean(np.nanvar(x, axis=0)))) / ps
        rows.append(row)
    if not rows:
        return {}
    w = np.array([r["len"] for r in rows], dtype=np.float64)
    w /= w.sum()
    out = {"palm_px": float(np.sum(w * [r["palm_px"] for r in rows]))}
    for key in rows[0]:
        if key.endswith(("_hf", "_spread")):
            out[f"{key}_pct_of_palm"] = float(100 * np.sum(w * [r[key] for r in rows]))
    return out


def _count_events(a: np.ndarray, enter: float, leave: float) -> int:
    st = hysteresis(a, enter, leave)
    return int((np.diff(st.astype(np.int8)) == 1).sum() + int(st[0]))


ENTER_GRID = np.round(np.arange(0.10, 0.71, 0.04), 2)
LEAVE_GRID = np.round(np.arange(0.14, 1.07, 0.04), 2)


def threshold_grid(a: np.ndarray) -> np.ndarray:
    """Number of pinch events for every (enter, leave) pair of the grid; -1 where leave <= enter."""
    out = np.full((ENTER_GRID.size, LEAVE_GRID.size), -1, dtype=np.int32)
    for i, e in enumerate(ENTER_GRID):
        for j, lv in enumerate(LEAVE_GRID):
            if lv > e + 1e-9:
                out[i, j] = _count_events(a, float(e), float(lv))
    return out


def _threshold_range(a: np.ndarray, expected: int) -> dict:
    """(enter, leave) threshold pairs for which the number of pinch events equals the number asked
    for. Many pairs over a wide range means the click does not depend on tuning; none means no
    two-threshold trigger reproduces the script on this clip."""
    counts = threshold_grid(a)
    valid = counts >= 0
    hit = valid & (counts == expected)
    out = {"exists": bool(hit.any()), "pairs_matching": int(hit.sum()), "pairs_tried": int(valid.sum())}
    if hit.any():
        ei, li = np.nonzero(hit)
        out |= {"enter_lo": float(ENTER_GRID[ei.min()]), "enter_hi": float(ENTER_GRID[ei.max()]),
                "leave_lo": float(LEAVE_GRID[li.min()]), "leave_hi": float(LEAVE_GRID[li.max()])}
    return out


def _longest_hold(a: np.ndarray, enter: float, leave: float) -> int:
    return max((b - c for c, b in _runs(hysteresis(a, enter, leave))), default=0)


def _pinch_one(a: np.ndarray, fps: float, expected: int | None, enter: float, leave: float) -> dict:
    a = np.asarray(a, dtype=np.float64)
    fin = np.isfinite(a)
    if fin.sum() < 10:
        return {"usable": False}
    filled = np.interp(np.arange(a.size), np.nonzero(fin)[0], a[fin])
    dips, _ = find_peaks(-filled, prominence=0.15, distance=max(1, int(0.06 * fps)))
    tops, _ = find_peaks(filled, prominence=0.15, distance=max(1, int(0.06 * fps)))
    out = {"usable": True, "aperture": pct(a), "events_at_default_thresholds": _count_events(a, enter, leave),
           "longest_hold_s": _longest_hold(a, enter, leave) / fps,
           "dips_by_prominence": int(dips.size)}
    if dips.size:
        closed, opened = filled[dips], (filled[tops] if tops.size else np.array([np.nanmax(filled)]))
        out["closed_aperture"] = {"p50": float(np.median(closed)), "max": float(closed.max())}
        out["open_aperture"] = {"p50": float(np.median(opened)), "min": float(opened.min())}
        out["margin_open_min_minus_closed_max"] = float(opened.min() - closed.max())
    if expected is not None:
        out["expected"] = expected
        out["threshold_range_matching_expected"] = _threshold_range(a, expected)
    return out


#: Two-threshold trigger on thumb-tip/index-tip distance over hand size. Frozen on 2026-12-04 from the
#: first scripted take (`air-flash`, ledger G0-2) BEFORE any other take was evaluated: every later take
#: is an out-of-sample check of these two numbers.
PINCH_ENTER, PINCH_LEAVE = 0.30, 0.70
PINCH_STATUS = "frozen from take air-flash (n = 1 person, 1 take); not yet validated out of sample"


def _pinch(sub: SequenceResult, label: str, expected: int | None, enter: float = PINCH_ENTER,
           leave: float = PINCH_LEAVE) -> dict:
    """Pinch statistics per track fragment, 2D (image) and 3D (model's hand-centred output)."""
    out = {"thresholds": {"enter": enter, "leave": leave, "status": PINCH_STATUS}, "tracks": []}
    for t in tracks(sub, min_len=30):
        entry = {"track": t["id"], "frames": int(t["rows"].size),
                 "2d": _pinch_one(pinch_aperture_2d(t["lm"]), sub.fps, expected, enter, leave)}
        if np.isfinite(t["world"]).any():
            entry["3d"] = _pinch_one(pinch_aperture_3d(t["world"]), sub.fps, expected, enter, leave)
        out["tracks"].append(entry)
    for dim in ("2d", "3d"):
        ev = [e[dim]["events_at_default_thresholds"] for e in out["tracks"] if e.get(dim, {}).get("usable")]
        if ev:
            out[f"events_{dim}"] = int(sum(ev))
    if expected is not None:
        # With two hands the prompt's count is per hand; a hand split over several track fragments
        # cannot be matched to the script per fragment, so only the total is compared.
        out["expected_total"] = expected * (2 if label == "two_pinch" else 1)
    return out


def segment_metrics(res: SequenceResult, win: dict) -> dict:
    mask = _in_window(res, win)
    sub = subset(res, mask)
    label = win["label"]
    out = {"label": label, "window_s": [win["t0"], win["t1"]], "frames": int(mask.sum())}
    if not mask.any():
        return out
    counted = subset(res, (res.t_capture_s >= win.get("t_count0", win["t0"])) & (res.t_capture_s < win["t1"]))
    out["count_window_s"] = [win.get("t_count0", win["t0"]), win["t1"]]
    out["presence"] = _presence(counted if label == "exit_reenter" else sub, win["asked_hands"],
                                min_gap_s=0.10 if label == "exit_reenter" else 0.0)
    out["identity"] = _identity(sub)
    out["motion"] = _motion(sub)
    out["noise"] = _noise(sub)
    pin = _pinch(counted if label in PINCH else sub, label, win["expected_count"] if label in PINCH else None)
    if label in PINCH:
        out["pinch"] = pin
    elif label in OPEN_HAND:
        out["false_pinch_events_vs_script"] = {"2d": pin.get("events_2d", 0), "3d": pin.get("events_3d"),
                                               "thresholds": pin["thresholds"]}
    if label == "exit_reenter":
        p = out["presence"]
        out["exits"] = {"expected": win["expected_count"], "absences_of_100ms_or_more": p["gaps"],
                        "absence_ms": p["gap_ms"],
                        "note": "whether the hand had really left the image is not known without labels"}
    return out


def reentry_lag(results: dict[str, SequenceResult], win: dict, min_gap_s: float = 0.10, match_s: float = 0.6) -> dict:
    """When each tracker first reports a hand again after an absence, relative to the earliest
    tracker for the same re-entry. A lower bound on reacquisition delay (the earliest tracker is
    itself late by an unknown amount), and only meaningful when every tracker saw every frame."""
    times = {}
    for name, res in results.items():
        sub = subset(res, _in_window(res, win))
        dt = _dt(sub)
        ends = [b for a, b in _runs(sub.n_hands == 0) if (b - a) * dt >= min_gap_s and b < sub.frame_idx.size]
        times[name] = sub.t_capture_s[ends] if ends else np.array([])
    allt = np.sort(np.concatenate(list(times.values()))) if times else np.array([])
    if allt.size == 0:
        return {}
    groups, start = [], allt[0]
    for t in allt:
        if t - start > match_s:
            groups.append(start)
            start = t
    groups.append(start)
    out = {"re_entries_seen_by_any_tracker": len(groups), "lag_ms_vs_earliest": {}}
    for name, ts in times.items():
        lags = [float((ts[(ts >= g) & (ts <= g + match_s)].min() - g) * 1e3)
                for g in groups if ((ts >= g) & (ts <= g + match_s)).any()]
        out["lag_ms_vs_earliest"][name] = {"matched": len(lags), "p50": float(np.median(lags)) if lags else None,
                                           "max": float(max(lags)) if lags else None}
    return out


def evaluate(results: dict[str, SequenceResult], annotations: dict, reference: str | None = None) -> dict:
    """All trackers on all segments of one recording. ``reference`` adds per-segment disagreement
    with that tracker (a comparison, not accuracy)."""
    wins = windows(annotations)
    out = {"segments": [w | {"trackers": {}} for w in wins]}
    for seg in out["segments"]:
        for name, res in results.items():
            m = segment_metrics(res, seg)
            if reference and reference in results and name != reference:
                ref = results[reference]
                d = disagreement(subset(res, _in_window(res, seg)), subset(ref, _in_window(ref, seg)))
                m["vs_reference"] = {"reference": reference, "matched_hands": d.get("n_matched_hands", 0),
                                     "hand_count_mismatch_fraction": d.get("hand_count_mismatch_fraction"),
                                     "tips_pct_of_palm": d.get("thumb_index_tips_pct_of_palm"),
                                     "pinch_aperture_abs_diff": d.get("pinch_aperture_abs_diff")}
            seg["trackers"][name] = m
        if seg["label"] == "exit_reenter":
            seg["reentry"] = reentry_lag(results, seg)
    return out
