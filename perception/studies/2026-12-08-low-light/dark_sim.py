"""How dark can the picture get before the tracker loses the hand? A SIMULATION on a recorded take.

Every take was recorded with the camera at the ceiling of its 240 fps format (ISO 746 of 750, 3.955 ms), so
the picture is as bright as the room was. Here the frames of one take are darkened by a gain on the decoded
8-bit values and given to the Swift tracker the phone runs (same models, Neural Engine), one tracker per gain,
all fed the same frames in one pass.

What this is not: less light on a real sensor. The noise is scaled down with the signal (a real sensor's is
not), the lens flare and the white balance stay as recorded, and a gain g on gamma-encoded values stands for
roughly g ** 2.2 of the light. So the gains at which the tracker fails here are an optimistic bound.

    cd perception && uv run python studies/2026-12-08-low-light/dark_sim.py [take] [gain ...]
"""
from __future__ import annotations

import json
import sys
from pathlib import Path

import numpy as np

from aircontrol.recording.recording import Recording
from aircontrol.trackers.swift_replay import SwiftReplayTracker

REPO = Path(__file__).resolve().parents[3]
MODELS = REPO / "models" / "coreml"
WINDOWS = ["slow_move", "fast_move", "pinch_fast", "exit_reenter", "two_hands"]


def main() -> None:
    take = sys.argv[1] if len(sys.argv) > 1 else "air-room"
    gains = [float(a) for a in sys.argv[2:]] or [1.0, 0.6, 0.4, 0.25, 0.15]
    rec = Recording.load(REPO / "data" / "captures" / take)
    ts = rec.timestamps_s
    spans = []
    for s in rec.annotations["segments"]:
        if s["label"] in WINDOWS:
            spans.append((s["label"], int(np.searchsorted(ts, s["t_start_s"])), int(np.searchsorted(ts, s["t_end_s"]))))
    trackers = {g: SwiftReplayTracker(name="swift-ane", compute_units="CPU_AND_NE", num_hands=2, build=False,
                                      detector_path=str(MODELS / "det_fp16_b1.mlpackage"),
                                      landmark_path=str(MODELS / "lm_fp16_b1.mlpackage"),
                                      landmark_b2_path=str(MODELS / "lm_fp16_b2.mlpackage")) for g in gains}
    out: dict = {"take": take, "gains": gains, "windows": {}}
    stats = {(g, name): {"frames": 0, "with_hand": 0, "with_two": 0, "losses": 0, "luma": 0.0, "detector": 0}
             for g in gains for name, _, _ in spans}
    had = {g: False for g in gains}
    lut = {g: np.clip(np.arange(256, dtype=np.float32) * g, 0, 255).astype(np.uint8) for g in gains}
    it = rec.frames(start=spans[0][1], stop=spans[-1][2])
    k = 0
    for name, a, b in spans:
        for g in gains:
            if trackers[g].proc is not None:
                trackers[g].reset()
            had[g] = False
        for i, t, rgb in it:
            if i < a:
                continue
            for g in gains:
                f = rgb if g == 1.0 else lut[g][rgb]
                o = trackers[g].process(f, t)
                s = stats[(g, name)]
                n = len(o.hands)
                s["frames"] += 1
                s["with_hand"] += n >= 1
                s["with_two"] += n >= 2
                s["detector"] += bool(o.ran_detector)
                if had[g] and n == 0:
                    s["losses"] += 1
                had[g] = n >= 1
                if k % 24 == 0:
                    s["luma"] += float(f[::8, ::8].mean())
            k += 1
            if i >= b - 1:
                break
    for (g, name), s in stats.items():
        n = max(s["frames"], 1)
        out["windows"].setdefault(name, {})[str(g)] = {
            "frames": s["frames"], "with_hand_pct": round(100 * s["with_hand"] / n, 1),
            "with_two_pct": round(100 * s["with_two"] / n, 1), "losses": s["losses"],
            "mean_rgb": round(s["luma"] / max(n / 24, 1), 1), "detector_pct": round(100 * s["detector"] / n, 1)}
    for tr in trackers.values():
        tr.close()
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
