#!/usr/bin/env python
"""Render a recording with tracker skeletons drawn on top, for looking at what the trackers did.

    uv run python scripts/render_overlay.py G0-target-geometry selftest --trackers mp-coreml-ane,apple-vision

Writes bench/results/<run_id>/<recording>/overlay.mp4. `--every 2 --fps 60` on a 240 fps clip plays
at half speed. The spoken segment (from annotations.json) is shown when the recording has one.
"""

from __future__ import annotations

import argparse
from pathlib import Path

import cv2
import numpy as np

from aircontrol.bench.runner import SequenceResult
from aircontrol.recording.recording import Recording
from aircontrol.viz.overlay import draw_hands

REPO = Path(__file__).resolve().parents[2]
COLORS = [(0, 200, 255), (80, 220, 80), (255, 140, 0), (255, 80, 200)]  # BGR


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("run_id")
    ap.add_argument("recording")
    ap.add_argument("--trackers", default=None)
    ap.add_argument("--mode", default="every_frame")
    ap.add_argument("--every", type=int, default=2, help="use every Nth frame")
    ap.add_argument("--fps", type=float, default=60.0, help="playback rate of the output")
    ap.add_argument("--width", type=int, default=1280)
    ap.add_argument("--out", type=Path, default=None)
    args = ap.parse_args()
    root = REPO / "bench" / "results" / args.run_id / args.recording
    names = args.trackers.split(",") if args.trackers else sorted(p.name for p in root.iterdir() if p.is_dir())
    results = [SequenceResult.load(root / n / args.mode) for n in names]
    max_side = results[0].extra.get("max_side")
    rec = None
    for base in ("data/captures", "data/public"):
        if (REPO / base / args.recording / "video.mp4").exists():
            rec = Recording.load(REPO / base / args.recording)
    if rec is None:
        raise SystemExit(f"recording {args.recording} not found under data/")
    rows = [{int(f): i for i, f in enumerate(r.frame_idx)} for r in results]
    segments = rec.annotations.get("segments", [])
    fw, fh = rec.frame_size(max_side)
    scale = args.width / fw
    size = (args.width, int(round(fh * scale / 2)) * 2)
    out = args.out or root / "overlay.mp4"
    writer = cv2.VideoWriter(str(out), cv2.VideoWriter_fourcc(*"avc1"), args.fps, size)
    if not writer.isOpened():
        writer = cv2.VideoWriter(str(out), cv2.VideoWriter_fourcc(*"mp4v"), args.fps, size)
    n = 0
    for i, t, rgb in rec.frames(max_side=max_side):
        if i % args.every:
            continue
        bgr = cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR)
        for k, (res, row) in enumerate(zip(results, rows)):
            if i in row:
                draw_hands(bgr, res, row[i], COLORS[k % len(COLORS)])
        bgr = cv2.resize(bgr, size, interpolation=cv2.INTER_AREA)
        for k, name in enumerate(names):
            cv2.putText(bgr, name, (12, 28 + 26 * k), cv2.FONT_HERSHEY_SIMPLEX, 0.7, COLORS[k % len(COLORS)], 2, cv2.LINE_AA)
        seg = next((s["label"] for s in segments if s["t_start_s"] <= t < s["t_end_s"]), "")
        cv2.putText(bgr, f"t={t:6.2f}s  frame {i}  {seg}", (12, size[1] - 14), cv2.FONT_HERSHEY_SIMPLEX, 0.7,
                    (255, 255, 255), 2, cv2.LINE_AA)
        writer.write(bgr)
        n += 1
    writer.release()
    print(f"wrote {out} ({n} frames at {args.fps:g} fps, 1/{rec.fps / (args.fps * args.every):.1f} speed)")


if __name__ == "__main__":
    main()
