"""How much does the pointer filter smooth, and how much does it lag? Measured on recorded takes.

    uv run python scripts/tune_cursor_filter.py <recording> [<recording> ...]

The pointer is the palm centre (mean of wrist and the four finger knuckles) through a One Euro filter
(the Python below mirrors ``swift/ACTrackingCore/Sources/ACInteraction/Filters.swift``). For each
candidate (min cutoff Hz, beta) it reports, per take:

* **rest jitter** — on ``hover_braced`` (elbow on the desk): RMS of the pointer around its own
  0.25 s moving average, in image pixels. What the user sees as a trembling cursor.
* **lag** — on ``fast_move`` and ``slow_move``: the delay, in milliseconds, that best aligns the
  filtered pointer with the unfiltered one (peak of the cross-correlation of their velocities,
  sub-sample by parabola), and the RMS distance between them in pixels.

No ground truth is involved: the unfiltered tracker output is the reference for lag, and its own noise
is part of the rest jitter. Coordinates are normalised to the image height so that beta has the same
meaning for any frame size.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

REPO = Path(__file__).resolve().parents[2]
PALM = [0, 5, 9, 13, 17]


def one_euro(x: np.ndarray, t: np.ndarray, min_cutoff: float, beta: float, d_cutoff: float = 1.0) -> np.ndarray:
    out = np.empty_like(x)
    out[0] = x[0]
    dx = np.zeros(x.shape[1])
    for i in range(1, len(x)):
        dt = max(t[i] - t[i - 1], 1e-6)
        raw_d = (x[i] - out[i - 1]) / dt
        a_d = 1.0 / (1.0 + (1.0 / (2 * np.pi * d_cutoff)) / dt)
        dx = dx + a_d * (raw_d - dx)
        cutoff = min_cutoff + beta * np.abs(dx)
        a = 1.0 / (1.0 + (1.0 / (2 * np.pi * cutoff)) / dt)
        out[i] = out[i - 1] + a * (x[i] - out[i - 1])
    return out


def lag_ms(raw: np.ndarray, filt: np.ndarray, t: np.ndarray, max_lag: int = 60) -> float:
    dt = float(np.median(np.diff(t)))
    vr, vf = np.diff(raw, axis=0), np.diff(filt, axis=0)
    best = []
    for k in range(max_lag):
        a, b = vr[: len(vr) - k], vf[k:]
        best.append(float((a * b).sum() / (np.linalg.norm(a) * np.linalg.norm(b) + 1e-12)))
    k = int(np.argmax(best))
    if 0 < k < max_lag - 1:
        y0, y1, y2 = best[k - 1], best[k], best[k + 1]
        k = k + 0.5 * (y0 - y2) / (y0 - 2 * y1 + y2 + 1e-12)
    return 1000 * k * dt


def rest_jitter_px(v: np.ndarray, t: np.ndarray) -> float:
    """RMS distance of the pointer from its own 0.25 s moving average, in pixels of a 1080-line image."""
    k = max(int(0.25 / np.median(np.diff(t))) | 1, 3)
    ker = np.ones(k) / k
    sm = np.stack([np.convolve(v[:, j], ker, mode="valid") for j in range(2)], axis=1)
    return float(np.sqrt(((v[k // 2: k // 2 + len(sm)] - sm) ** 2).sum(axis=1).mean()) * 1080)


def series(take: str, label: str):
    root = REPO / "data" / "captures" / take
    z = np.load(REPO / "bench" / "results" / "G0-target-geometry" / take / "mp-coreml-ane" / "every_frame" / "frames.npz")
    seg = next(s for s in json.loads((root / "annotations.json").read_text())["segments"] if s["label"] == label)
    t, lm, valid, tid = z["t_capture_s"], z["landmarks_px"], z["valid"], z["track_id"]
    m = (t >= seg.get("t_action_s", seg["t_start_s"])) & (t < seg["t_end_s"])
    ids, counts = np.unique(tid[m][valid[m]], return_counts=True)
    main = ids[np.argmax(counts)]
    rows = np.where(m & ((tid == main) & valid).any(axis=1))[0]
    slot = np.argmax((tid[rows] == main) & valid[rows], axis=1)
    pts = lm[rows, slot][:, PALM, :].mean(axis=1).astype(np.float64)
    return t[rows], pts / 1080.0


def main() -> None:
    takes = sys.argv[1:]
    grid = [(1.2, 0.015), (1.0, 5.0), (1.0, 10.0), (1.0, 20.0), (1.5, 10.0), (1.5, 20.0), (2.0, 20.0), (1.5, 40.0), (3.0, 40.0)]
    for take in takes:
        data = {lab: series(take, lab) for lab in ("hover_braced", "hover_still", "slow_move", "fast_move")}
        print(f"\n{take}   (pixels of a 1080-line image; lag vs the unfiltered pointer)")
        print("  min cutoff  beta | rest jitter px: braced  free (raw braced/free) | slow: lag ms  rms px | fast: lag ms  rms px")
        for mc, beta in grid:
            row = []
            raw_j = []
            for lab in ("hover_braced", "hover_still"):
                t, x = data[lab]
                f = one_euro(x, t, mc, beta)
                row.append(rest_jitter_px(f, t))
                raw_j.append(rest_jitter_px(x, t))
            for lab in ("slow_move", "fast_move"):
                t, x = data[lab]
                f = one_euro(x, t, mc, beta)
                row += [lag_ms(x, f, t), float(np.sqrt(((x - f) ** 2).sum(axis=1).mean()) * 1080)]
            print(f"     {mc:4.1f}  {beta:6.3f} |              {row[0]:6.2f} {row[1]:6.2f}   ({raw_j[0]:.2f} / {raw_j[1]:.2f})      |    {row[2]:6.1f}  {row[3]:6.1f} |    {row[4]:6.1f}  {row[5]:6.1f}")


if __name__ == "__main__":
    main()
