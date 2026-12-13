"""Write a benchmark sequence to a Rerun recording (.rrd) for replay and inspection.

Rerun is a development/evaluation tool here, never a runtime dependency of the
product: nothing outside ``aircontrol.viz`` and the scripts imports it.

Entity layout
-------------
camera/image                           the frames every tracker saw (JPEG)
camera/image/<tracker>/hand<slot>      2D landmarks + skeleton
camera/image/<tracker>/roi<slot>       the crop the landmark model was given
world/<tracker>/hand<slot>             the model's own hand-centred 3D (if it has one)
plots/latency_ms/<tracker>             per-frame total compute
plots/hands/<tracker>                  hands reported per frame
plots/pinch_2d/<tracker>/t<track>      thumb-index aperture / hand size (image plane)
plots/pinch_3d/<tracker>/t<track>      same ratio in the model's 3D
plots/disagreement/<a>__<b>            median landmark distance between two trackers, % of hand size
"""

from __future__ import annotations

import math
from pathlib import Path

import cv2
import numpy as np
import rerun as rr
import rerun.blueprint as rrb

from ..bench.runner import SequenceResult
from ..metrics.core import palm_size, pinch_aperture_2d, pinch_aperture_3d
from ..recording.recording import Recording
from ..types import HAND_CONNECTIONS

# RGB, colour-blind-safe; index = tracker order
PALETTE = [(255, 200, 0), (0, 140, 255), (60, 220, 120), (220, 80, 200), (255, 60, 60), (0, 255, 255)]


def _roi_strip(roi) -> np.ndarray:
    cx, cy, w, h, rot = roi
    c, s = math.cos(rot), math.sin(rot)
    corners = np.array([[-w / 2, -h / 2], [w / 2, -h / 2], [w / 2, h / 2], [-w / 2, h / 2], [-w / 2, -h / 2]])
    return corners @ np.array([[c, s], [-s, c]]) + (cx, cy)


def log_sequence(rec: Recording, results: list[SequenceResult], out_path: str | Path, app_id: str = "aircontrol",
                 max_side: int | None = None, jpeg_quality: int = 70, rois: dict[str, np.ndarray] | None = None,
                 spawn: bool = False) -> Path:
    """``results`` must all be ``every_frame`` runs of ``rec`` at the same ``max_side``."""
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    rr.init(f"{app_id}-{rec.slug}", recording_id=f"{app_id}-{rec.slug}", spawn=spawn)
    if not spawn:
        rr.save(str(out_path))

    names = [r.tracker.name for r in results]
    colors = {n: PALETTE[i % len(PALETTE)] for i, n in enumerate(names)}
    for n in names:
        rr.log(f"plots/latency_ms/{n}", rr.SeriesLines(colors=[colors[n]], names=[n]), static=True)
        rr.log(f"plots/hands/{n}", rr.SeriesLines(colors=[colors[n]], names=[n]), static=True)
    rr.send_blueprint(rrb.Blueprint(
        rrb.Horizontal(
            rrb.Vertical(rrb.Spatial2DView(origin="camera/image", name="camera"),
                         rrb.Spatial3DView(origin="world", name="model 3D (hand-centred)"), row_shares=[3, 2]),
            rrb.Vertical(rrb.TimeSeriesView(origin="plots/latency_ms", name="compute latency (ms)"),
                         rrb.TimeSeriesView(origin="plots/pinch_2d", name="pinch aperture 2D / hand size"),
                         rrb.TimeSeriesView(origin="plots/pinch_3d", name="pinch aperture 3D / hand size"),
                         rrb.TimeSeriesView(origin="plots/disagreement", name="model disagreement (% of hand)"),
                         rrb.TimeSeriesView(origin="plots/hands", name="hands reported")),
            column_shares=[3, 2]),
        collapse_panels=True))

    row_of = [{int(f): j for j, f in enumerate(r.frame_idx)} for r in results]
    lines = np.array(HAND_CONNECTIONS)
    stop = int(max(r.frame_idx.max() for r in results)) + 1
    for i, t, rgb in rec.frames(max_side=max_side, stop=stop):
        rr.set_time("frame", sequence=i)
        rr.set_time("time", duration=t)
        ok, jpg = cv2.imencode(".jpg", cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR), [cv2.IMWRITE_JPEG_QUALITY, jpeg_quality])
        rr.log("camera/image", rr.EncodedImage(contents=jpg.tobytes(), media_type="image/jpeg"))
        per_tracker_lm = {}
        for res, rows in zip(results, row_of):
            n = res.tracker.name
            j = rows.get(i)
            if j is None:
                continue
            rr.log(f"plots/latency_ms/{n}", rr.Scalars(float(res.timings_ms["total"][j])))
            rr.log(f"plots/hands/{n}", rr.Scalars(float(res.n_hands[j])))
            for s in range(res.valid.shape[1]):
                base = f"camera/image/{n}/hand{s}"
                if not res.valid[j, s]:
                    rr.log(base, rr.Clear(recursive=True))
                    rr.log(f"world/{n}/hand{s}", rr.Clear(recursive=True))
                    continue
                lm = res.landmarks_px[j, s]
                tid = int(res.track_id[j, s])
                per_tracker_lm.setdefault(n, []).append(lm)
                rr.log(f"{base}/joints", rr.Points2D(lm, colors=[colors[n]], radii=3.0))
                rr.log(f"{base}/bones", rr.LineStrips2D(lm[lines], colors=[colors[n]], radii=1.2))
                rr.log(f"plots/pinch_2d/{n}/t{tid}", rr.Scalars(float(pinch_aperture_2d(lm))))
                w = res.world_m[j, s]
                if np.isfinite(w).all():
                    off = np.array([0.25 * s, 0.3 * names.index(n), 0.0])  # spread hands/trackers apart
                    rr.log(f"world/{n}/hand{s}/joints", rr.Points3D(w + off, colors=[colors[n]], radii=0.003))
                    rr.log(f"world/{n}/hand{s}/bones", rr.LineStrips3D((w + off)[lines], colors=[colors[n]], radii=0.0015))
                    rr.log(f"plots/pinch_3d/{n}/t{tid}", rr.Scalars(float(pinch_aperture_3d(w))))
            if rois and n in rois:  # optional (N, S, 5) array of crop rects in px
                for s in range(rois[n].shape[1]):
                    r = rois[n][j, s]
                    if np.isfinite(r).all():
                        rr.log(f"camera/image/{n}/roi{s}", rr.LineStrips2D([_roi_strip(r)], colors=[colors[n]], radii=0.8))
        for a in range(len(names)):
            for b in range(a + 1, len(names)):
                la, lb = per_tracker_lm.get(names[a]), per_tracker_lm.get(names[b])
                if not la or not lb:
                    continue
                d = []
                for x in la:
                    y = min(lb, key=lambda q: float(np.linalg.norm(q[[0, 5, 17]].mean(0) - x[[0, 5, 17]].mean(0))))
                    d.append(float(np.median(np.linalg.norm(x - y, axis=-1)) / (0.5 * (palm_size(x) + palm_size(y)))))
                rr.log(f"plots/disagreement/{names[a]}__{names[b]}", rr.Scalars(100.0 * float(np.mean(d))))
    return out_path
