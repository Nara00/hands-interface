"""Turn a recording pulled from the phone (`apps/ACProbe/probe.sh pull <name>`) into a benchmark recording.

    uv run python scripts/import_capture.py <name> [--rotate 0|90|180|270]

Reads  data/captures/<name>/{video.mp4, timestamps.json, capture.json, motion.json}
Writes data/captures/<name>/{timestamps.npy, meta.json, annotations.json, motion.npz}

`timestamps.npy` holds the sensor presentation timestamp of every frame that is actually in the
movie (host clock, seconds), so latency and event metrics use measured time, not index / fps.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import cv2
import numpy as np

ROOT = Path(__file__).resolve().parents[2]


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name")
    ap.add_argument("--rotate", type=int, default=0, choices=(0, 90, 180, 270),
                    help="clockwise rotation the benchmark should apply so the scene is upright")
    ap.add_argument("--root", type=Path, default=ROOT / "data" / "captures")
    args = ap.parse_args()
    d = args.root / args.name
    if (d / args.name).is_dir():  # devicectl copies the directory itself into the destination
        d = d / args.name
    ts = json.loads((d / "timestamps.json").read_text())
    cap = json.loads((d / "capture.json").read_text()) if (d / "capture.json").exists() else {}
    pts = np.asarray(ts["pts_s"], dtype=np.float64)
    written = np.asarray(ts.get("written_frames", np.arange(len(pts))), dtype=np.int64)
    v = cv2.VideoCapture(str(d / "video.mp4"))
    n_video = int(v.get(cv2.CAP_PROP_FRAME_COUNT))
    v.release()
    if n_video != len(written):
        print(f"WARNING: movie has {n_video} frames but {len(written)} were recorded as written; truncating to the shorter")
    n = min(n_video, len(written))
    frame_pts = pts[written[:n]]
    np.save(d / "timestamps.npy", frame_pts)

    t0 = float(frame_pts[0])
    segments = []
    for s in cap.get("segments", []):
        seg = {"label": s["label"], "t_start_s": s["t_start_host_s"] - t0,
               "t_end_s": s["t_start_host_s"] - t0 + s["duration_s"], "prompt": s["prompt"]}
        if "t_action_host_s" in s:           # newer captures: the prompt is spoken first, then the action window
            seg["t_action_s"] = s["t_action_host_s"] - t0
        if "expected_count" in s:
            seg["expected_count"] = s["expected_count"]
        for src, dst in (("t_go_host_s", "t_go_s"), ("t_stop_host_s", "t_stop_s")):     # cue-timed scripts
            if src in s:
                seg[dst] = s[src] - t0
        if "prompt_finished" in s:
            seg["prompt_finished"] = bool(s["prompt_finished"])
        segments.append(seg)
    timed = any("t_action_s" in s for s in segments)
    (d / "annotations.json").write_text(json.dumps(
        {"segments": segments,
         "note": ("the action window of a segment is t_action_s .. t_end_s (prompt already spoken); allow ~0.5 s of reaction time"
                  if timed else "prompts are spoken at t_start_s; skip ~2 s of reaction time per segment")}, indent=2))
    if "luma" in ts and len(ts["luma"]) == len(pts):
        np.save(d / "luma.npy", np.asarray(ts["luma"], dtype=np.float32)[written])

    meta = {k: cap.get(k) for k in ("spec", "camera", "camera_type", "format", "requested_fps", "delivered_fps",
                                    "interval_ms", "delivery_ms", "exposure_ms", "iso", "dropped", "device_pose",
                                    "device_model", "os", "date", "lens_position", "torch", "luma_mean_0_255", "thermal_timeline")}
    meta.update({"source": "ACProbe capture", "rotate_cw_deg": args.rotate, "t0_host_s": t0, "n_frames": int(n),
                 "frames_delivered": int(len(pts)), "frames_in_movie": int(n_video)})
    (d / "meta.json").write_text(json.dumps(meta, indent=2))

    if (d / "motion.json").exists():
        m = json.loads((d / "motion.json").read_text())
        rows = np.asarray(m["rows"], dtype=np.float64)
        rows[:, 0] -= t0
        np.savez_compressed(d / "motion.npz", columns=np.array(m["columns"]), rows=rows)
    iv = np.diff(frame_pts) * 1e3
    print(f"{args.name}: {n} frames, {1e3 / np.median(iv):.2f} fps median, interval p50 {np.median(iv):.3f} ms "
          f"p99 {np.percentile(iv, 99):.3f} ms max {iv.max():.3f} ms; {len(segments)} segments; "
          f"axis elevation {meta['device_pose']['optical_axis_elevation_deg']:.1f} deg" if meta.get("device_pose") else
          f"{args.name}: {n} frames, {1e3 / np.median(iv):.2f} fps median")


if __name__ == "__main__":
    main()
