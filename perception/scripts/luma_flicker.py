"""Is the light in a recording steady at the camera's frame rate?

    uv run python scripts/luma_flicker.py <recording> [--banding-frames 24]

Two things can go wrong with short exposures (4 ms at 240 fps):

* **frame-to-frame flicker** — mains-driven lamps (100/120 Hz) or a PWM-dimmed LED beat against the
  frame rate and the whole image pulses. Looked for as narrow peaks in the spectrum of the per-frame
  mean luma (``luma.npy`` from the phone; recomputed from the video when it is missing).
* **banding** — with a rolling shutter, a light that pulses faster than the frame rate paints
  horizontal stripes inside each frame. Looked for as periodic structure in the row means of a few
  frames after removing the slowly varying image content.

Hand motion also changes the mean luma, but slowly; only content above ``--min-hz`` is reported, and
the numbers are meant for comparing takes of the same scene with different lighting, not as absolutes.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

import cv2
import numpy as np

from aircontrol.recording.recording import Recording

REPO = Path(__file__).resolve().parents[2]


def find(name: str) -> Path:
    for p in (Path(name), REPO / "data" / "captures" / name, REPO / "data" / "public" / name):
        if (p / "video.mp4").exists():
            return p
    raise SystemExit(f"recording {name} not found")


def spectrum_peaks(luma: np.ndarray, fps: float, min_hz: float, n: int = 3) -> list[dict]:
    """Largest narrow-band components above ``min_hz``, as peak-to-peak % of the mean luma."""
    x = luma - np.mean(luma)
    w = np.hanning(x.size)
    amp = np.abs(np.fft.rfft(x * w)) * 2.0 / w.sum()          # amplitude of a sinusoid at each bin
    f = np.fft.rfftfreq(x.size, 1.0 / fps)
    amp[f < min_hz] = 0.0
    out = []
    for _ in range(n):
        k = int(np.argmax(amp))
        if amp[k] <= 0:
            break
        out.append({"hz": float(f[k]), "peak_to_peak_pct_of_mean": float(100 * 2 * amp[k] / max(np.mean(luma), 1e-9))})
        lo, hi = max(0, k - 8), min(amp.size, k + 9)
        amp[lo:hi] = 0.0
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("recording")
    ap.add_argument("--min-hz", type=float, default=15.0)
    ap.add_argument("--banding-frames", type=int, default=24)
    args = ap.parse_args()
    root = find(args.recording)
    rec = Recording.load(root)

    want = set(np.linspace(rec.n_frames * 0.1, rec.n_frames * 0.9, args.banding_frames).astype(int).tolist())
    have_luma = (root / "luma.npy").exists()
    luma = np.load(root / "luma.npy").astype(np.float64) if have_luma else np.zeros(rec.n_frames)
    band = []
    for i, _, rgb in rec.frames(stop=None if not have_luma else max(want) + 1):
        if not have_luma:
            luma[i] = float(cv2.cvtColor(rgb[16::32, 16::32], cv2.COLOR_RGB2GRAY).mean())
        if i in want:
            rows = cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY).astype(np.float64).mean(axis=1)     # one value per image row
            smooth = np.convolve(np.pad(rows, 40, mode="edge"), np.ones(81) / 81, mode="valid")
            resid = rows - smooth                                                            # stripes survive, shading does not
            spec = np.abs(np.fft.rfft(resid * np.hanning(resid.size))) * 2.0 / (resid.size / 2)
            k = int(np.argmax(spec[3:])) + 3
            band.append({"frame": i, "residual_rms_pct_of_mean": float(100 * resid.std() / max(rows.mean(), 1e-9)),
                         "strongest_period_rows": float(resid.size / k),
                         "strongest_peak_to_peak_pct_of_mean": float(100 * 2 * spec[k] / max(rows.mean(), 1e-9))})

    fps = rec.fps
    step = np.diff(luma)
    out = {
        "recording": root.name, "fps": fps, "frames": int(luma.size),
        "luma_source": "phone (per frame, sparse grid)" if have_luma else "recomputed from the video (after encoding)",
        "mean_luma_0_255": float(luma.mean()),
        "frame_to_frame_change_pct_of_mean": {"p50": float(100 * np.median(np.abs(step)) / luma.mean()),
                                              "p99": float(100 * np.percentile(np.abs(step), 99) / luma.mean())},
        "spectral_peaks_above_min_hz": spectrum_peaks(luma, fps, args.min_hz),
        "banding": {"frames": len(band),
                    "residual_rms_pct_of_mean_p50": float(np.median([b["residual_rms_pct_of_mean"] for b in band])) if band else None,
                    "strongest_peak_to_peak_pct_of_mean_p50": float(np.median([b["strongest_peak_to_peak_pct_of_mean"] for b in band])) if band else None,
                    "strongest_period_rows_p50": float(np.median([b["strongest_period_rows"] for b in band])) if band else None},
        "torch": rec.meta.get("torch"), "exposure_ms_p50": (rec.meta.get("exposure_ms") or {}).get("p50"),
        "note": "compare takes of the same scene under different light; image content contributes to every number",
    }
    (root / "flicker.json").write_text(json.dumps(out, indent=1))
    print(json.dumps(out, indent=1))


if __name__ == "__main__":
    main()
