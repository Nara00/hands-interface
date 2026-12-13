"""A hand-size measure that does not change when the palm tilts: the scale of the affine map from a flat-palm
template to the five palm points seen in the image.

A flat rigid shape seen from far enough is its template under a 2x2 map A = s * (the upper-left block of a
rotation). That block's singular values are 1 and |cos(tilt)|, so the LARGER singular value of A is the scale s
whatever the tilt, and the ratio of the two is the cosine of the tilt. Compared here with what the engine uses
(the longest side of the wrist / index-knuckle / little-finger-knuckle triangle) on the segments where the hand
stays where it is. The template is the hand's own median shape while hovering flat in the same take.

    uv run python studies/2026-12-08-pinch-and-depth/depth_feat2.py [swift-ane | mp-coreml-ane]

Development observation: one person, two takes; the template is taken from the take it is scored on."""
import json
import sys

import numpy as np

tracker = sys.argv[1] if len(sys.argv) > 1 else "swift-ane"
PALM = [0, 5, 9, 13, 17]


def main_hand(take):
    z = np.load(f"../bench/results/G0-target-geometry/{take}/{tracker}/every_frame/frames.npz")
    t = z["t_capture_s"]; lm = z["landmarks_px"].astype(float); valid = z["valid"]
    n = len(t); L = np.full((n, 21, 2), np.nan); prev = None
    for i in range(n):
        v = np.where(valid[i])[0]
        if len(v) == 0:
            continue
        k = v[0] if prev is None else v[np.argmin([np.linalg.norm(lm[i, j, PALM].mean(0) - prev) for j in v])]
        L[i] = lm[i, k]; prev = lm[i, k][PALM].mean(0)
    return t, L


def longest_side(L):
    d = lambda a, b: np.linalg.norm(L[:, a] - L[:, b], axis=1)      # noqa: E731
    return np.maximum.reduce([d(0, 5), d(5, 17), d(17, 0)])


def template(L, mask):
    """Median palm shape over the masked frames: centred, wrist-to-middle-knuckle pointing along +y, unit longest side."""
    P = L[mask][:, PALM]
    P = P[np.isfinite(P).all((1, 2))]
    P = P - P.mean(1, keepdims=True)
    axis = P[:, 2] - P[:, 0]
    ang = np.arctan2(axis[:, 0], axis[:, 1])
    c, s = np.cos(ang), np.sin(ang)
    R = np.stack([np.stack([c, -s], 1), np.stack([s, c], 1)], 1)
    Q = np.einsum("nij,nkj->nki", R, P)
    size = np.maximum.reduce([np.linalg.norm(Q[:, a] - Q[:, b], axis=1) for a, b in ((0, 1), (1, 4), (4, 0))])
    return np.median(Q / size[:, None, None], axis=0)


def affine_scale(L, T):
    """Larger and smaller singular value of the least-squares map from the template to each frame's palm points."""
    P = L[:, PALM]
    P = P - P.mean(1, keepdims=True)
    G = np.linalg.inv(T.T @ T)
    A = np.einsum("nki,kj->nij", P, T) @ G            # P ~ T A^T
    ok = np.isfinite(A).all((1, 2))
    s = np.full((len(L), 2), np.nan)
    s[ok] = np.linalg.svd(A[ok], compute_uv=False)
    return s[:, 0], s[:, 1]


def spread(x):
    x = np.log(x[np.isfinite(x) & (x > 0)])
    if len(x) < 50:
        return float("nan")
    p = np.percentile(x, [5, 95])
    return 100 * (np.exp(p[1] - p[0]) - 1)


if __name__ == "__main__":
    print("spread of the hand size while the hand stays where it is (95th over 5th percentile, %; smaller is better)")
    print(f'{"segment":28s}{"longest side (now)":>20s}{"affine scale":>14s}{"median tilt deg":>17s}{"p95 tilt":>10s}')
    for take, labs in (("demo3d-a", ["hover_still", "flip", "flip_browse", "wrist_roll", "pinch_hold_still", "release_small", "fist_open_pinch"]),
                       ("air-v1-a", ["hover_still", "rotate_palm", "pinch_fast", "fist", "pinch_curled"])):
        t, L = main_hand(take)
        segs = json.load(open(f"../data/captures/{take}/annotations.json"))["segments"]
        cut = lambda s: (t >= s.get("t_go_s", s["t_start_s"]) + 0.5) & (t < s.get("t_stop_s", s["t_end_s"]) - 0.5)     # noqa: E731
        hover = next(s for s in segs if s["label"] == "hover_still")
        T = template(L, cut(hover))
        big, small = affine_scale(L, T)
        now = longest_side(L)
        for s in segs:
            if s["label"] not in labs:
                continue
            m = cut(s)
            tilt = np.degrees(np.arccos(np.clip(small[m] / big[m], 0, 1)))
            tilt = tilt[np.isfinite(tilt)]
            print(f'{take[:6] + "/" + s["label"]:28s}{spread(now[m]):20.1f}{spread(big[m]):14.1f}{np.median(tilt):17.1f}{np.percentile(tilt, 95):10.1f}')
