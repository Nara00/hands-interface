#!/usr/bin/env python
"""Run every configured tracker over every configured recording and write comparable results.

    uv run python scripts/run_benchmark.py configs/baseline.yaml

Outputs (under ``<repo>/bench/results/<run_id>/``):
  env.json                               machine, OS, package versions, git commit, thermal state
  <recording>/<tracker>/<mode>/          frames.npz + header.json (raw per-frame data) + summary.json
  results.json                           every summary plus pairwise model disagreement
  REPORT.md                              human-readable tables
"""

from __future__ import annotations

import argparse
import fnmatch
import json
import platform
import subprocess
import sys
import time
from pathlib import Path

import psutil
import yaml

from aircontrol.bench.runner import SequenceResult, run_sequence
from aircontrol.metrics.core import disagreement, dropout_vs_reference, summarize
from aircontrol.recording.recording import Recording
from aircontrol.trackers.registry import build_tracker

REPO = Path(__file__).resolve().parents[2]


def sh(cmd: list[str]) -> str:
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=20).stdout.strip()
    except Exception as e:  # noqa: BLE001 - environment probing must never abort a run
        return f"<unavailable: {e}>"


def environment() -> dict:
    from importlib.metadata import version

    pk = {p: version(p) for p in ("numpy", "opencv-contrib-python", "coremltools", "mediapipe", "fasthands",
                                  "rerun-sdk", "scipy")}
    return {
        "date": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
        "machine": sh(["sysctl", "-n", "hw.model"]), "chip": sh(["sysctl", "-n", "machdep.cpu.brand_string"]),
        "os": f"macOS {platform.mac_ver()[0]}", "python": sys.version.split()[0], "packages": pk,
        "git_commit": sh(["git", "-C", str(REPO), "rev-parse", "--short", "HEAD"]) or "<no commits yet>",
        "git_dirty": bool(sh(["git", "-C", str(REPO), "status", "--porcelain"])),
        "thermal": sh(["pmset", "-g", "therm"]),
        "power_source": sh(["pmset", "-g", "batt"]).splitlines()[0] if sh(["pmset", "-g", "batt"]) else "",
    }


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("config")
    ap.add_argument("--only-recording", default=None, help="glob to restrict recordings")
    ap.add_argument("--only-tracker", default=None, help="glob to restrict trackers")
    args = ap.parse_args()
    cfg_path = Path(args.config).resolve()
    cfg = yaml.safe_load(cfg_path.read_text())
    out_root = REPO / "bench" / "results" / cfg["run_id"]
    out_root.mkdir(parents=True, exist_ok=True)
    env = environment()
    (out_root / "env.json").write_text(json.dumps(env, indent=2))
    (out_root / "config.yaml").write_text(cfg_path.read_text())

    rec_root = (cfg_path.parent / cfg["recordings"]["root"]).resolve()
    slugs = sorted(p.name for p in rec_root.iterdir() if (p / "video.mp4").exists())
    slugs = [s for s in slugs if any(fnmatch.fnmatch(s, g) for g in cfg["recordings"].get("include", ["*"]))]
    if args.only_recording:
        slugs = [s for s in slugs if fnmatch.fnmatch(s, args.only_recording)]
    max_side = cfg["recordings"].get("max_side")
    max_frames = cfg["recordings"].get("max_frames")
    tracker_cfgs = [t for t in cfg["trackers"]
                    if not args.only_tracker or fnmatch.fnmatch(t["name"], args.only_tracker)]

    proc = psutil.Process()
    all_summaries: list[dict] = []
    pair_rows: list[dict] = []
    for slug in slugs:
        rec = Recording.load(rec_root / slug)
        print(f"== {slug}: {rec.width}x{rec.height} @ {rec.fps:.2f} fps, {rec.n_frames} frames", flush=True)
        results = {}
        # A restricted run (--only-tracker) still compares against what earlier runs left on disk.
        for tcfg in cfg["trackers"]:
            d = out_root / slug / tcfg["name"] / "every_frame"
            if tcfg not in tracker_cfgs and (d / "frames.npz").exists():
                results[(tcfg["name"], "every_frame")] = SequenceResult.load(d)
        for tcfg in tracker_cfgs:
            tracker = build_tracker(tcfg, base_dir=cfg_path.parent)
            for mode in cfg.get("modes", ["every_frame"]):
                cpu0, t0 = proc.cpu_times(), time.perf_counter()
                res = run_sequence(tracker, rec, mode=mode, max_side=max_side, stop=max_frames,
                                   live_fps=cfg.get("live_fps"))
                wall = time.perf_counter() - t0
                cpu1 = proc.cpu_times()
                summ = summarize(res)
                summ["resources"] = {
                    "wall_s": wall, "process_cpu_s": (cpu1.user - cpu0.user) + (cpu1.system - cpu0.system),
                    "rss_mb": proc.memory_info().rss / 2**20,
                    "note": "process CPU includes video decode; ANE/GPU work is not visible to the process and "
                            "needs powermetrics (root) to be measured"}
                d = out_root / slug / tracker.info.name / mode
                res.save(d)
                (d / "summary.json").write_text(json.dumps(summ, indent=2))
                all_summaries.append(summ)
                results[(tracker.info.name, mode)] = res
                lat = summ["latency_ms"]["stages"]["total"]
                print(f"   {tracker.info.name:26s} {mode:11s} total p50={lat['p50']:6.2f} p95={lat['p95']:6.2f} "
                      f"p99={lat['p99']:6.2f} ms | hand-frames {100*summ['tracking']['frames_with_hand_fraction']:5.1f}%"
                      + (f" | live {summ['live']['sustained_hz']:.1f} Hz, drop {100*summ['live']['dropped_frame_fraction']:.1f}%"
                         if mode == "live" else ""), flush=True)
            tracker.close()
        names = [n for (n, m) in results if m == "every_frame"]
        ref_name = cfg.get("reference_tracker")
        for i, a in enumerate(names):
            for b in names[i + 1:]:
                row = {"recording": slug, "a": a, "b": b,
                       **disagreement(results[(a, "every_frame")], results[(b, "every_frame")])}
                pair_rows.append(row)
            if ref_name and ref_name in names and a != ref_name:
                ref = results[(ref_name, "every_frame")]
                for s in all_summaries:
                    if s["tracker"] == a and s["recording"] == slug and s["mode"] == "every_frame":
                        s["dropout_vs_reference"] = {"reference": ref_name, "kind": "model consensus proxy, not ground truth",
                                                     **dropout_vs_reference(results[(a, "every_frame")], ref.n_hands, ref.frame_idx)}
    env["thermal_end"] = sh(["pmset", "-g", "therm"])
    (out_root / "env.json").write_text(json.dumps(env, indent=2))
    # Merge with what is already there, so running one recording or one tracker never drops the rest.
    out_file = out_root / "results.json"
    if out_file.exists():
        old = json.loads(out_file.read_text())
        new_s = {(x["recording"], x["tracker"], x["mode"]) for x in all_summaries}
        new_p = {(x["recording"], x["a"], x["b"]) for x in pair_rows}
        all_summaries = [x for x in old.get("summaries", []) if (x["recording"], x["tracker"], x["mode"]) not in new_s] + all_summaries
        pair_rows = [x for x in old.get("pairs", []) if (x["recording"], x["a"], x["b"]) not in new_p
                     and (x["recording"], x["b"], x["a"]) not in new_p] + pair_rows
    out_file.write_text(json.dumps({"env": env, "summaries": all_summaries, "pairs": pair_rows}, indent=2))
    print(f"wrote {out_root}")


if __name__ == "__main__":
    main()
