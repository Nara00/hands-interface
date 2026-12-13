"""Turn an ACProbe `formats` dump into a Markdown summary of the modes that matter for tracking.

Usage: summarize_formats.py docs/hardware/<device>/formats-<os>.json > docs/hardware/<device>/formats.md
"""

from __future__ import annotations

import json
import sys
from collections import defaultdict

SHORT = {"AVCaptureDeviceTypeBuiltInWideAngleCamera": "Wide", "AVCaptureDeviceTypeBuiltInUltraWideCamera": "Ultra Wide",
         "AVCaptureDeviceTypeBuiltInTelephotoCamera": "Telephoto", "AVCaptureDeviceTypeBuiltInTrueDepthCamera": "TrueDepth",
         "AVCaptureDeviceTypeBuiltInLiDARDepthCamera": "LiDAR Depth", "AVCaptureDeviceTypeBuiltInDualCamera": "Dual (virtual)",
         "AVCaptureDeviceTypeBuiltInDualWideCamera": "Dual Wide (virtual)",
         "AVCaptureDeviceTypeBuiltInTripleCamera": "Triple (virtual)"}


def aspect(w: int, h: int) -> str:
    r = w / h
    for name, v in (("16:9", 16 / 9), ("4:3", 4 / 3), ("1:1", 1.0), ("3:2", 1.5)):
        if abs(r - v) < 0.03:
            return name
    return f"{r:.2f}:1"


def main(path: str) -> None:
    d = json.load(open(path))
    print(f"# Camera formats: {d['device_model']}, {d['os']}\n")
    print(f"Source: `{path.split('/')[-1]}` (ACProbe `formats`, {d['date']}). Camera authorization status at the time: "
          f"{d['camera_authorization']} (0 = not determined; enumeration does not need permission). "
          "This is what AVFoundation *advertises*; sustained delivery is measured separately by the capture probe.\n")
    print("| Device | Position | Min focus | Lens lock | Custom exposure | Formats | Max fps (any) | Max fps un-binned |")
    print("|---|---|---|---|---|---|---|---|")
    for dev in d["devices"]:
        mx = max(max(r[1] for r in f["fps_ranges"]) for f in dev["formats"])
        ub = [max(r[1] for r in f["fps_ranges"]) for f in dev["formats"] if not f["binned"]]
        print(f"| {SHORT.get(dev['type'], dev['type'])} | {dev['position']} | {dev['min_focus_distance_mm']} mm | "
              f"{'yes' if dev['lock_lens_position_supported'] else 'no'} | {'yes' if dev['custom_exposure_supported'] else 'no'} | "
              f"{dev['n_formats']} | {mx:.0f} | {max(ub) if ub else 0:.0f} |")
    print("\n## Modes at or above 100 fps\n")
    print("Grouped by device, resolution and binning; pixel format variants collapsed. FOV is the horizontal field of "
          "view AVFoundation reports for the format (`videoFieldOfView`).\n")
    print("| Device | Resolution | Aspect | Max fps | Binned | H-FOV | Min exposure | Pixel formats | Multicam |")
    print("|---|---|---|---|---|---|---|---|---|")
    for dev in d["devices"]:
        groups: dict[tuple, list] = defaultdict(list)
        for f in dev["formats"]:
            mx = max(r[1] for r in f["fps_ranges"])
            if mx >= 100:
                groups[(f["width"], f["height"], f["binned"], mx, round(f["fov_deg"], 1))].append(f)
        for (w, h, binned, mx, fov), fs in sorted(groups.items(), key=lambda kv: (-kv[0][3], -kv[0][0])):
            print(f"| {SHORT.get(dev['type'], dev['type'])} ({dev['position']}) | {w}x{h} | {aspect(w, h)} | {mx:.0f} | "
                  f"{'yes' if binned else 'no'} | {fov:.1f} deg | {min(f['min_exposure_s'] for f in fs) * 1e6:.0f} us | "
                  f"{', '.join(sorted({f['fourcc'] for f in fs}))} | {'yes' if any(f['multicam'] for f in fs) else 'no'} |")
    print("\n## Fastest mode per aspect ratio (physical cameras)\n")
    print("| Device | Aspect | Best resolution at max fps | Max fps | H-FOV |")
    print("|---|---|---|---|---|")
    for dev in d["devices"]:
        if dev["is_virtual"]:
            continue
        best: dict[str, tuple] = {}
        for f in dev["formats"]:
            a = aspect(f["width"], f["height"])
            key = (max(r[1] for r in f["fps_ranges"]), f["width"] * f["height"])
            if a not in best or key > best[a][0]:
                best[a] = (key, f)
        for a, (key, f) in sorted(best.items()):
            print(f"| {SHORT.get(dev['type'], dev['type'])} ({dev['position']}) | {a} | {f['width']}x{f['height']} | "
                  f"{key[0]:.0f} | {f['fov_deg']:.1f} deg |")
    print(f"\nMulticam: supported = {d['multicam_supported']}, {len(d['multicam_device_sets'])} device sets; "
          f"formats >= 100 fps that are multicam-capable: "
          f"{sum(1 for dev in d['devices'] for f in dev['formats'] if f['multicam'] and max(r[1] for r in f['fps_ranges']) >= 100)}.")


if __name__ == "__main__":
    main(sys.argv[1])
