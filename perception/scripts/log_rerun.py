#!/usr/bin/env python
"""Turn a benchmark run into a Rerun recording.

    uv run python scripts/log_rerun.py <run_id> <recording> [--trackers a,b] [--spawn]

Writes bench/results/<run_id>/<recording>/<recording>.rrd (open with ``uv run rerun <file>``),
or streams straight into a freshly spawned viewer with ``--spawn``.
"""

from __future__ import annotations

import argparse
from pathlib import Path

import yaml

from aircontrol.bench.runner import SequenceResult
from aircontrol.recording.recording import Recording
from aircontrol.viz.rerun_log import log_sequence

REPO = Path(__file__).resolve().parents[2]

ap = argparse.ArgumentParser()
ap.add_argument("run_id")
ap.add_argument("recording")
ap.add_argument("--trackers", default=None)
ap.add_argument("--spawn", action="store_true")
args = ap.parse_args()

run = REPO / "bench" / "results" / args.run_id
cfg = yaml.safe_load((run / "config.yaml").read_text())
names = args.trackers.split(",") if args.trackers else sorted(p.name for p in (run / args.recording).iterdir() if p.is_dir())
results = [SequenceResult.load(run / args.recording / n / "every_frame") for n in names]
rec_root = (REPO / "perception" / "configs" / cfg["recordings"]["root"]).resolve()
rec = Recording.load(rec_root / args.recording)
out = run / args.recording / f"{args.recording}.rrd"
print(log_sequence(rec, results, out, app_id=f"aircontrol-{args.run_id}", max_side=cfg["recordings"].get("max_side"),
                   spawn=args.spawn))
