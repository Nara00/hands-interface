#!/usr/bin/env python
"""Render overlay tiles for a benchmark run.

    uv run python scripts/contact_sheet.py <run_id> <recording> [--frames 0,50,100] [--trackers a,b] [--n 6]
"""

from __future__ import annotations

import argparse
from pathlib import Path

import numpy as np
import yaml

from aircontrol.bench.runner import SequenceResult
from aircontrol.recording.recording import Recording
from aircontrol.viz.overlay import contact_sheet

REPO = Path(__file__).resolve().parents[2]

ap = argparse.ArgumentParser()
ap.add_argument("run_id")
ap.add_argument("recording")
ap.add_argument("--frames", default=None)
ap.add_argument("--trackers", default=None)
ap.add_argument("--n", type=int, default=6)
ap.add_argument("--cols", type=int, default=3)
ap.add_argument("--out", default=None)
args = ap.parse_args()

run = REPO / "bench" / "results" / args.run_id
cfg = yaml.safe_load((run / "config.yaml").read_text())
names = args.trackers.split(",") if args.trackers else sorted(p.name for p in (run / args.recording).iterdir() if p.is_dir())
results = [SequenceResult.load(run / args.recording / n / "every_frame") for n in names]
rec_root = (REPO / "perception" / "configs" / cfg["recordings"]["root"]).resolve()
rec = Recording.load(rec_root / args.recording)
if args.frames:
    frames = [int(f) for f in args.frames.split(",")]
else:
    idx = results[0].frame_idx
    frames = [int(idx[i]) for i in np.linspace(0, len(idx) - 1, args.n).round().astype(int)]
out = args.out or str(run / args.recording / "contact_sheet.jpg")
print(contact_sheet(rec, results, frames, out, max_side=cfg["recordings"].get("max_side"), cols=args.cols))
