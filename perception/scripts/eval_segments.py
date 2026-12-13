"""Per-segment results for a scripted capture.

    uv run python scripts/eval_segments.py <run_id> <recording> [--reference mediapipe-tasks-cpu]

Reads the every_frame results of every tracker in ``bench/results/<run_id>/<recording>/`` and the
recording's ``annotations.json``; writes ``segments.json`` and ``SEGMENTS.md`` next to them.
"Vs script" means compared with what the spoken prompt asked for, not with labelled ground truth.
"""

from __future__ import annotations

import argparse
import json
import math
from pathlib import Path

import yaml

from aircontrol.bench.runner import SequenceResult
from aircontrol.metrics.segments import PINCH, evaluate
from aircontrol.recording.recording import Recording

REPO = Path(__file__).resolve().parents[2]


def f(x, fmt="{:.2f}", dash="–"):
    return dash if x is None or (isinstance(x, float) and math.isnan(x)) else fmt.format(x)


def extra_cell(p: dict) -> str:
    e = p.get("extra_hands") or {}
    if e.get("frames") is None:
        return "–"
    return f"{e['frames']}/{p['frames']} ({e['episodes']}, {e['longest_ms']:.0f})"


def pinch_cell(m: dict, dim: str) -> str:
    p = m.get("pinch")
    if not p:
        return "–"
    trk = [t[dim] for t in p["tracks"] if t.get(dim, {}).get("usable")]
    if not trk:
        return "–"
    exp = p.get("expected_total")
    got = p.get(f"events_{dim}")
    rng = [t.get("threshold_range_matching_expected") for t in trk]
    one = rng[0] if len(trk) == 1 and rng[0] else None
    tail = ""
    if one is not None:
        tail = (f"; {one['pairs_matching']}/{one['pairs_tried']} threshold pairs match "
                f"(enter {one['enter_lo']:.2f}–{one['enter_hi']:.2f}, leave {one['leave_lo']:.2f}–{one['leave_hi']:.2f})"
                if one["exists"] else f"; 0/{one['pairs_tried']} threshold pairs match")
    return f"{got}/{exp if exp is not None else '?'}{tail}"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("run_id")
    ap.add_argument("recording")
    ap.add_argument("--mode", default="every_frame")
    ap.add_argument("--reference", default=None, help="tracker to report per-segment disagreement against")
    args = ap.parse_args()

    root = REPO / "bench" / "results" / args.run_id
    cfg = yaml.safe_load((root / "config.yaml").read_text())
    rec_root = (REPO / "perception" / "configs" / cfg["recordings"]["root"]).resolve() if "recordings" in cfg else None
    rec_dir = next((p for p in [rec_root / args.recording if rec_root else None, REPO / "data" / "captures" / args.recording,
                                REPO / "data" / "public" / args.recording] if p and p.exists()), None)
    if rec_dir is None:
        raise SystemExit(f"recording {args.recording} not found")
    rec = Recording.load(rec_dir)
    if not rec.annotations.get("segments"):
        raise SystemExit("this recording has no scripted segments")

    results = {}
    for d in sorted((root / args.recording).iterdir()):
        if (d / args.mode / "frames.npz").exists():
            results[d.name] = SequenceResult.load(d / args.mode)
    if not results:
        raise SystemExit("no tracker results; run scripts/run_benchmark.py first")
    partial = [n for n, r in results.items() if r.frame_idx.size != r.n_source_frames]

    ev = evaluate(results, rec.annotations, reference=args.reference)
    ev["run_id"], ev["recording"], ev["mode"] = args.run_id, args.recording, args.mode
    ev["capture"] = {k: rec.meta.get(k) for k in ("spec", "camera", "requested_fps", "torch", "luma_mean_0_255")}
    ev["capture"]["exposure_ms_p50"] = (rec.meta.get("exposure_ms") or {}).get("p50")
    ev["capture"]["iso_p50"] = (rec.meta.get("iso") or {}).get("p50")
    ev["capture"]["optical_axis_elevation_deg"] = (rec.meta.get("device_pose") or {}).get("optical_axis_elevation_deg")
    out_dir = root / args.recording
    (out_dir / "segments.json").write_text(json.dumps(ev, indent=1))

    c = ev["capture"]
    L = [f"# Per-segment results — {args.recording} ({args.run_id})", "",
         (f"Capture: `{c.get('spec')}`; exposure {f(c['exposure_ms_p50'])} ms, ISO {f(c['iso_p50'], '{:.0f}')}, "
         f"optical axis {f(c['optical_axis_elevation_deg'], '{:.0f}')} deg above horizontal, torch {c.get('torch') or 'off'}."), "",
         ("All numbers are **vs script** (what the spoken prompt asked for) or ground-truth-free proxies. "
         "None is landmark accuracy. Fractions carry their numerator and denominator."), ""]
    if partial:
        L += [f"Trackers that did not process every frame: {', '.join(partial)}.", ""]
    for name in results:
        L += [f"## {name}", "",
              ("| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | "
              "Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | "
              "Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |"),
              "|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
        for seg in ev["segments"]:
            m = seg["trackers"][name]
            if "presence" not in m:
                L.append(f"| {seg['label']} | {seg['t0']:.1f}–{seg['t1']:.1f} | no frames |" + " |" * 12)
                continue
            p, idn, mo, no = m["presence"], m["identity"], m.get("motion") or {}, m.get("noise") or {}
            short = p.get("frames_with_fewer_hands_than_asked", p.get("frames_with_no_hand"))
            fp = m.get("false_pinch_events_vs_script")
            L.append(
                f"| {seg['label']} | {seg['t0']:.1f}–{seg['t1']:.1f} | {p['asked_hands'] or 'any'} | "
                f"{short}/{p['frames']} ({100 * p['fraction']:.2f}%) | {p['gaps']} ({p['longest_gap_ms']:.0f}) | {extra_cell(p)} | "
                f"{idn['tracks']} | {idn['handedness_flips']} | "
                f"{f((mo.get('palm_speed_hand_sizes_per_s') or {}).get('p95'))} | "
                f"{f((mo.get('palm_px') or {}).get('p5'), '{:.0f}')}–{f((mo.get('palm_px') or {}).get('p95'), '{:.0f}')} | "
                f"{f(no.get('index_tip_hf_pct_of_palm'))} | {f(no.get('index_tip_spread_pct_of_palm'))} | "
                f"{pinch_cell(m, '2d') if seg['label'] in PINCH else '–'} | {pinch_cell(m, '3d') if seg['label'] in PINCH else '–'} | "
                f"{'–' if fp is None else str(fp['2d']) + '/' + f(fp['3d'], '{:d}')} |")
        L.append("")
    for seg in ev["segments"]:
        if seg.get("reentry"):
            r = seg["reentry"]
            L += ["## Re-entry (exit_reenter)", "",
                  (f"Re-entries seen by any tracker: {r['re_entries_seen_by_any_tracker']} (asked: {seg['expected_count']}). "
                  "Lag is relative to the earliest tracker for the same re-entry: a lower bound on reacquisition delay."), "",
                  "| Tracker | Matched | Lag p50 ms | Lag max ms |", "|---|---|---|---|"]
            L += [f"| {n} | {v['matched']} | {f(v['p50'], '{:.0f}')} | {f(v['max'], '{:.0f}')} |" for n, v in r["lag_ms_vs_earliest"].items()]
            L.append("")
    if args.reference:
        L += [f"## Disagreement with `{args.reference}` (a comparison, not accuracy)", "",
              "| Segment | Tracker | Matched hands | Hand-count mismatch | Thumb+index tips p50 / p95 % palm | Pinch aperture abs diff p50 / p95 |",
              "|---|---|---|---|---|---|"]
        for seg in ev["segments"]:
            for n, m in seg["trackers"].items():
                v = m.get("vs_reference")
                if v:
                    tips, apd = v.get("tips_pct_of_palm") or {}, v.get("pinch_aperture_abs_diff") or {}
                    L.append(f"| {seg['label']} | {n} | {v['matched_hands']} | {f(v['hand_count_mismatch_fraction'], '{:.3f}')} | "
                             f"{f(tips.get('p50'))} / {f(tips.get('p95'))} | {f(apd.get('p50'), '{:.3f}')} / {f(apd.get('p95'), '{:.3f}')} |")
        L.append("")
    L += ["## Reading the columns", "",
          ("* **Frames short of that** — frames where the tracker reported fewer hands than the prompt asked for "
          "(no hand at all where the prompt does not fix a number)."),
          ("* **Frames with extra hands** — frames where the tracker reported more hands than the prompt asked for: "
           "a phantom detection (for example the hand's shadow) or a hand the prompt did not ask for."),
          ("* **Index-tip noise** — sigma of high-frequency noise (second differences), an upper bound on tracker jitter. "
          "**Spread** — standard deviation about the window mean: jitter plus the real hand's tremor and drift."),
          ("* **Pinches got/asked** — events from a hysteresis trigger at uncalibrated thresholds, against the count in the prompt; "
          "`thresholds a–b` is the range of enter thresholds that reproduces the asked count exactly (wider is better)."),
          "* **False pinches** — pinch events while the prompt asked for an open hand.", ""]
    (out_dir / "SEGMENTS.md").write_text("\n".join(L))
    print("\n".join(L))


if __name__ == "__main__":
    main()
