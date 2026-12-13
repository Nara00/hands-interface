"""Export a tracker's stored result on a recording as a packet stream the Mac app can replay.

    uv run python scripts/export_tracks.py <recording> [--run G0-target-geometry] [--tracker mp-coreml-ane]

Writes ``<recording folder>/track.acrec`` next to ``video.mp4`` (both stay out of version control with
the rest of the capture). The file is "ACR1" followed by ``[u32 length][hand packet]`` records in the
wire format of ``swift/ACTrackingCore/Sources/ACWire/Packets.swift``; ``captureTimeNs`` is the frame's
presentation time from the start of the video, so the host can show the video and the track in sync.

Not stored in the benchmark results, hence approximated here: the raw left/right score (0.9 / 0.1 from
the label) and the sender-side timings (the tracker's measured inference time on this Mac is used).
"""

from __future__ import annotations

import argparse
import json
import struct
from pathlib import Path

import numpy as np

REPO = Path(__file__).resolve().parents[2]
HEADER = struct.Struct("<IHHIQQHHHHHHI")           # 44 bytes, see HandPacket.encode
MAGIC_HAND, MAGIC_REC, VERSION = 0x31484341, 0x31524341, 1


def find(name: str) -> Path:
    for p in (Path(name), REPO / "data" / "captures" / name, REPO / "data" / "public" / name):
        if (p / "video.mp4").exists():
            return p
    raise SystemExit(f"recording {name} not found")


def u16(x: float) -> int:
    return int(min(max(x, 0), 65535)) if np.isfinite(x) else 0


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("recording")
    ap.add_argument("--run", default="G0-target-geometry")
    ap.add_argument("--tracker", default="mp-coreml-ane")
    ap.add_argument("--max-hands", type=int, default=2)
    ap.add_argument("--out", default="track.acrec", help="file name inside the recording folder")
    args = ap.parse_args()
    root = find(args.recording)
    d = REPO / "bench" / "results" / args.run / root.name / args.tracker / "every_frame"
    head = json.loads((d / "header.json").read_text())
    z = np.load(d / "frames.npz")
    w, h = head["frame_w"], head["frame_h"]
    t, valid, lm, zrel = z["t_capture_s"], z["valid"], z["landmarks_px"], z["z_rel_px"]
    presence, handed, ran = z["presence"], z["handedness"], z["ran_detector"]
    infer_ms = z["timing__det_infer"] + z["timing__lm_infer"] if "timing__lm_infer" in z else np.zeros(t.size)
    crop_ms = z["timing__det_pre"] + z["timing__lm_pre"] if "timing__lm_pre" in z else np.zeros(t.size)
    total_ms = z["timing__total"] if "timing__total" in z else np.zeros(t.size)

    out = bytearray(struct.pack("<I", MAGIC_REC))
    n_hands_total = 0
    for i in range(t.size):
        slots = [s for s in range(valid.shape[1]) if valid[i, s] and np.isfinite(lm[i, s]).all()][: args.max_hands]
        t_ns = round(float(t[i]) * 1e9)
        pkt = bytearray(HEADER.pack(MAGIC_HAND, VERSION, len(slots) | (0x100 if ran[i] else 0), i, t_ns,
                                    t_ns + int(float(total_ms[i]) * 1e6), w, h, 0, u16(crop_ms[i] * 1000),
                                    u16(infer_ms[i] * 1000), u16(total_ms[i] * 1000), 0))
        for s in slots:
            xyz = np.empty((21, 3), dtype="<f4")
            xyz[:, 0] = lm[i, s, :, 0] / w
            xyz[:, 1] = lm[i, s, :, 1] / h
            xyz[:, 2] = np.nan_to_num(zrel[i, s] / w)
            raw = {1: 0.9, -1: 0.1}.get(int(handed[i, s]), 0.5)
            pkt += struct.pack("<ff", float(presence[i, s]), raw) + xyz.tobytes()
        n_hands_total += len(slots)
        out += struct.pack("<I", len(pkt)) + pkt
    dst = root / args.out
    dst.write_bytes(out)
    print(json.dumps({"written": str(dst.relative_to(REPO)), "packets": int(t.size), "hands": n_hands_total,
                      "seconds": float(t[-1] - t[0]), "bytes": len(out), "tracker": args.tracker, "run": args.run}))


if __name__ == "__main__":
    main()
