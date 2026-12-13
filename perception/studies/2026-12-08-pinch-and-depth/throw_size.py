"""Do the throws read better when distance comes from a hand size that ignores tilt (`depth_feat2.py`)?

The 19 scripted throws of take demo3d-a: release velocity from a straight line through positions in space over the
150 ms before the release the engine reported (as `SpatialEstimator` does), once with the engine's size (longest
side of the palm triangle) and once with the affine scale of a flat-palm template; error against the spoken
direction. The affine scale is rescaled so that both sizes agree on average while hovering flat.

    uv run python studies/2026-12-08-pinch-and-depth/throw_size.py

Development observation: one person, one take, the template taken from the same take."""
import json
import math
import subprocess
import sys

import numpy as np

sys.path.insert(0, "studies/2026-12-08-pinch-and-depth")
import depth_feat2 as D      # noqa: E402

W, H = 1920, 1080
F = 0.5 / math.tan(math.radians(106.2) / 2) * W
ASKED = {"throw_forward": (0, 0, -1), "throw_left": (-1, 0, 0), "throw_right": (1, 0, 0), "throw_up": (0, 1, 0), "throw_down": (0, -1, 0), "throw_back": (0, 0, 1)}

if __name__ == "__main__":
    take = "demo3d-a"
    t, L = D.main_hand(take)
    segs = json.load(open(f"../data/captures/{take}/annotations.json"))["segments"]
    cut = lambda s: (t >= s.get("t_go_s", s["t_start_s"]) + 0.5) & (t < s.get("t_stop_s", s["t_end_s"]) - 0.5)     # noqa: E731
    hover = cut(next(s for s in segs if s["label"] == "hover_still"))
    big, small = D.affine_scale(L, D.template(L, hover))
    side = D.longest_side(L)
    big = big * np.nanmedian(side[hover]) / np.nanmedian(big[hover])
    centre = L[:, D.PALM].mean(1)
    eng = json.loads(subprocess.run(["../swift/ACTrackingCore/.build/release/acrec-stats", f"../data/captures/{take}/track-swift-ane.acrec"],
                                    check=True, capture_output=True).stdout)

    def velocity(size, t1, window=0.15):
        m = (t <= t1 + 1e-6) & (t >= t1 - window) & np.isfinite(size) & np.isfinite(centre[:, 0])
        if m.sum() < 6:
            return None
        z = F * 0.10 / size[m]
        p = np.stack([(centre[m, 0] - W / 2) / F * z, (centre[m, 1] - H / 2) / F * z, z], 1)
        tt = t[m] - t[m].mean()
        v = (p - p.mean(0)).T @ tt / (tt @ tt)
        return np.array([-v[0], v[2], v[1]])           # user frame: right, up (away from the camera, which looks up), towards the user

    rows = {}
    print(f'{"throw":14s}{"longest side":>40s}{"affine scale":>40s}')
    for s in segs:
        want = ASKED.get(s["label"])
        if want is None:
            continue
        for p in eng["pinches"]:
            if not (s.get("t_go_s", s["t_start_s"]) <= p["t0"] < s.get("t_stop_s", s["t_end_s"])) or p.get("cancelled") == "fist":
                continue
            line = f'{s["label"]:14s}'
            for name, size in (("side", side), ("affine", big)):
                v = velocity(size, p["t1"])
                if v is None:
                    line += f'{"no velocity":>40s}'
                    continue
                speed = float(np.linalg.norm(v))
                ang = math.degrees(math.acos(max(-1, min(1, float(v @ np.array(want)) / speed))))
                rows.setdefault(name, {}).setdefault(s["label"], []).append(ang)
                line += f'   right {v[0]:+.2f} up {v[1]:+.2f} towards {v[2]:+.2f} {ang:5.1f} deg'
            print(line)
    for name, by in rows.items():
        every = [a for v in by.values() for a in v]
        print(f'{name:7s} mean {np.mean(every):5.1f}  median {np.median(every):5.1f}  worst {max(every):5.1f}   ' +
              "  ".join(f"{k[6:]} {np.mean(v):.1f}" for k, v in by.items()))
