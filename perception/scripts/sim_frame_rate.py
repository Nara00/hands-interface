"""What would the tracker do at 120 fps? Simulated from a 240 fps take, one variable at a time.

    uv run python scripts/sim_frame_rate.py <recording> --how drop|mean|sum [--tracker mp-coreml-ane]
    uv run python scripts/sim_frame_rate.py --table <recording> [<recording> ...]

Three views of the same take, tracked with the same tracker:

* ``240``  — the stored result of the real take (240 fps, exposure about 4 ms).
* ``drop`` — every second frame only: 120 fps, the SAME 4 ms exposure. Against ``240`` this isolates
  the frame rate (the tracker's region of interest has to follow twice the motion per frame).
* ``mean`` — each pair of frames averaged: 120 fps, about 8 ms of light, same brightness. This is what
  a 120 fps camera would deliver with the gain halved: less noise, twice the motion blur. Against
  ``drop`` this isolates the exposure.
* ``sum``  — each pair added (clipped at white): 120 fps, 8 ms, the same gain, twice as bright. What a
  120 fps camera would deliver when the gain is already at its limit, as in the room-light take.

Limits, stated once: the frames were compressed (H.264) before they were combined, so sensor noise was
already partly smoothed and the gain in noise is understated; two 4 ms exposures 4.2 ms apart are not
exactly one 8 ms exposure; the un-binned 120 fps format has a different readout and 7 ms more delivery
delay (ledger E-0010), which no simulation shows. This says how TRACKING reacts to rate and blur, not
what the real format would measure.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import numpy as np
import yaml

from aircontrol.bench.runner import SequenceResult, run_sequence
from aircontrol.metrics.segments import evaluate
from aircontrol.recording.recording import Recording
from aircontrol.trackers.registry import build_tracker

REPO = Path(__file__).resolve().parents[2]
RUN = "S120-frame-rate-sim"
CONFIG = REPO / "perception" / "configs" / "G0-target-geometry.yaml"


class HalfRate:
    """A recording seen at half its frame rate. Frame k is built from source frames 2k and 2k+1 and
    carries the timestamp of 2k+1 (the end of the combined exposure)."""

    def __init__(self, rec: Recording, how: str):
        self.rec, self.how = rec, how
        self.slug = rec.slug
        self.n_frames = rec.n_frames // 2
        self.timestamps_s = rec.timestamps_s[1::2][: self.n_frames]
        self.fps = float(1.0 / np.median(np.diff(self.timestamps_s)))
        self.timestamps_synthetic = rec.timestamps_synthetic
        self.meta, self.annotations = rec.meta, rec.annotations
        self.width, self.height = rec.width, rec.height

    def frame_size(self, max_side=None):
        return self.rec.frame_size(max_side)

    def frames(self, max_side=None, start=0, stop=None):
        prev = None
        for i, _, rgb in self.rec.frames(max_side=max_side):
            if i % 2 == 0:
                prev = rgb
                continue
            k = i // 2
            if k >= self.n_frames:
                return
            if self.how == "drop":
                out = rgb
            elif self.how == "mean":
                out = ((prev.astype(np.uint16) + rgb + 1) >> 1).astype(np.uint8)
            else:
                out = np.minimum(prev.astype(np.uint16) + rgb, 255).astype(np.uint8)
            yield k, float(self.timestamps_s[k]), out


def out_dir(take: str, how: str, tracker: str) -> Path:
    return REPO / "bench" / "results" / RUN / take / f"{tracker}-120{how}" / "every_frame"


def simulate(take: str, how: str, tracker_name: str) -> None:
    cfg = yaml.safe_load(CONFIG.read_text())
    tcfg = next(t for t in cfg["trackers"] if t["name"] == tracker_name)
    tracker = build_tracker({k: v for k, v in tcfg.items() if k != "name"}, CONFIG.parent)
    rec = Recording.load(REPO / "data" / "captures" / take)
    res = run_sequence(tracker, HalfRate(rec, how), mode="every_frame")
    res.save(out_dir(take, how, tracker_name))
    print(f"{take} {how}: {res.frame_idx.size} frames at {res.fps:.1f} fps, hands in {(res.n_hands > 0).mean():.4f} of frames")


def cell(m: dict) -> str:
    p = m["presence"]
    short = p.get("frames_with_fewer_hands_than_asked", p.get("frames_with_no_hand"))
    extra = (p.get("extra_hands") or {}).get("frames")
    noise = (m.get("noise") or {}).get("index_tip_hf_pct_of_palm")
    pin = m.get("pinch")
    s = f'{short:5d} short, gap {p["longest_gap_ms"]:5.0f} ms, extra {extra if extra is not None else "-":>4}'
    s += f", noise {noise:.2f}" if noise is not None else ""
    s += f', pinches {pin["events_2d"]}/{pin["expected_total"]}' if pin else ""
    return s


def table(takes: list[str], tracker_name: str) -> None:
    summary = {}
    for take in takes:
        rec = Recording.load(REPO / "data" / "captures" / take)
        results = {"240": SequenceResult.load(REPO / "bench" / "results" / "G0-target-geometry" / take / tracker_name / "every_frame")}
        for how in ("drop", "mean", "sum"):
            d = out_dir(take, how, tracker_name)
            if (d / "frames.npz").exists():
                results[how] = SequenceResult.load(d)
        ev = evaluate(results, rec.annotations)
        summary[take] = ev
        print(f"\n## {take}  (frames short of the hands asked / longest gap / frames with extra hands / index-tip HF noise % of palm / pinches vs asked)")
        for seg in ev["segments"]:
            print(f'{seg["label"]}')
            for name in results:
                m = seg["trackers"][name]
                n = m["presence"].get("frames", "")
                print(f"    {name:5s} {n!s:>6} fr  {cell(m)}")
    dst = REPO / "bench" / "results" / RUN / "segments.json"
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_text(json.dumps(summary, indent=1, default=float))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("recordings", nargs="+")
    ap.add_argument("--how", choices=["drop", "mean", "sum"])
    ap.add_argument("--tracker", default="mp-coreml-ane")
    ap.add_argument("--table", action="store_true")
    args = ap.parse_args()
    if args.table:
        table(args.recordings, args.tracker)
    else:
        for take in args.recordings:
            simulate(take, args.how, args.tracker)


if __name__ == "__main__":
    main()
