"""Draw tracker output on frames: contact sheets for quick inspection without a viewer."""

from __future__ import annotations

from pathlib import Path

import cv2
import numpy as np

from ..bench.runner import SequenceResult
from ..recording.recording import Recording
from ..types import HAND_CONNECTIONS

# BGR, colour-blind-safe, one per tracker in the order given
PALETTE = [(0, 200, 255), (255, 140, 0), (120, 220, 60), (200, 80, 220), (60, 60, 255), (255, 255, 0)]


def draw_hands(bgr: np.ndarray, res: SequenceResult, row: int, color, label: bool = True) -> None:
    for s in np.nonzero(res.valid[row])[0]:
        lm = res.landmarks_px[row, s]
        # A joint the tracker did not report is NaN and is simply not drawn.
        pts = [(int(round(x)), int(round(y))) if np.isfinite(x) and np.isfinite(y) else None for x, y in lm]
        for a, b in HAND_CONNECTIONS:
            if pts[a] is not None and pts[b] is not None:
                cv2.line(bgr, pts[a], pts[b], color, 2, cv2.LINE_AA)
        conf = res.landmark_conf[row, s]
        for k, p in enumerate(pts):
            if p is None:
                continue
            low = np.isfinite(conf[k]) and conf[k] < 0.3
            cv2.circle(bgr, p, 4 if k in (4, 8) else 3, (0, 0, 255) if low else color, -1, cv2.LINE_AA)
        anchor = next((p for p in pts if p is not None), None)
        if label and anchor is not None:
            h = {1: "R", -1: "L", 0: "?"}[int(res.handedness[row, s])]
            cv2.putText(bgr, f"{h}#{int(res.track_id[row, s])}", (anchor[0] + 6, anchor[1] + 18),
                        cv2.FONT_HERSHEY_SIMPLEX, 0.6, color, 2, cv2.LINE_AA)


def contact_sheet(rec: Recording, results: list[SequenceResult], frames: list[int], out_path: str | Path,
                  max_side: int | None = None, tile_w: int = 640, cols: int = 3) -> Path:
    """One tile per requested frame, with every tracker's skeleton overlaid in its own colour."""
    wanted = set(frames)
    tiles = []
    for i, _, rgb in rec.frames(max_side=max_side, stop=max(frames) + 1):
        if i not in wanted:
            continue
        bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
        for k, res in enumerate(results):
            rows = np.nonzero(res.frame_idx == i)[0]
            if rows.size:
                draw_hands(bgr, res, int(rows[0]), PALETTE[k % len(PALETTE)])
        y = 28
        for k, res in enumerate(results):
            cv2.putText(bgr, res.tracker.name, (10, y), cv2.FONT_HERSHEY_SIMPLEX, 0.8, PALETTE[k % len(PALETTE)], 2, cv2.LINE_AA)
            y += 30
        cv2.putText(bgr, f"frame {i}", (10, bgr.shape[0] - 12), cv2.FONT_HERSHEY_SIMPLEX, 0.8, (255, 255, 255), 2, cv2.LINE_AA)
        s = tile_w / bgr.shape[1]
        tiles.append(cv2.resize(bgr, (tile_w, round(bgr.shape[0] * s)), interpolation=cv2.INTER_AREA))
    if not tiles:
        raise ValueError("none of the requested frames were found")
    th = max(t.shape[0] for t in tiles)
    tiles = [cv2.copyMakeBorder(t, 0, th - t.shape[0], 0, 0, cv2.BORDER_CONSTANT) for t in tiles]
    while len(tiles) % cols:
        tiles.append(np.zeros_like(tiles[0]))
    sheet = np.vstack([np.hstack(tiles[r:r + cols]) for r in range(0, len(tiles), cols)])
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    cv2.imwrite(str(out_path), sheet, [cv2.IMWRITE_JPEG_QUALITY, 85])
    return out_path
