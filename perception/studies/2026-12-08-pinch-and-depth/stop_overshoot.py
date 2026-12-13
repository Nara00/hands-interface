"""When the hand stops, how far past its resting place is the pointer drawn because it is read ahead?

Input: the engine's own pointer on every frame (`acrec-stats <take>/track-swift-ane.acrec --pointer-csv <csv>`):
filtered cursor, its velocity and the confidence the read-ahead is scaled by, exactly what
`HandState.advanced(by:)` uses. The drawn pointer for a lead L is cursor + velocity * L * confidence.

A stop: the hand's speed (unfiltered palm centre, over 50 ms) falls under 100 px/s having been over 500 px/s in
the 300 ms before, and stays under 150 px/s for the next 250 ms (a still hand reads 60 to 150 px/s by this
measure: the tracker's own tremble). The resting place is the median of the drawn
pointer 150 to 250 ms after the stop; the overshoot is how far beyond it, along the direction of arrival, the
drawn pointer went between 100 ms before and 150 ms after. Pixels of the 1920-wide camera image (the canvas
shows 0.70 of that width, so on a 1500-point canvas one image pixel is about 1.1 points).

    uv run python studies/2026-12-08-pinch-and-depth/stop_overshoot.py <csv> [<csv> ...]

Development observation: one person, four takes; a stop is defined by the tracker's own signal."""
import sys

import numpy as np

W, H = 1920.0, 1080.0
LEADS = (0.0, 0.015, 0.025, 0.035, 0.050)


def stops(path):
    a = np.genfromtxt(path, delimiter=",", names=True)
    out = []
    for hand in np.unique(a["id"]):
        m = a["id"] == hand
        t = a["t"][m]
        if len(t) < 480:
            continue
        c = np.stack([a["cursor_x"][m] * W, a["cursor_y"][m] * H], 1)
        r = np.stack([a["raw_x"][m] * W, a["raw_y"][m] * H], 1)
        v = np.stack([a["velocity_x"][m] * W, a["velocity_y"][m] * H], 1)
        conf = a["lead_confidence"][m]
        at = lambda x: np.searchsorted(t, x)      # noqa: E731
        k6 = 6                                   # 25 ms at 240 per second
        speed = np.full(len(t), np.nan)
        dt = t[2 * k6:] - t[:-2 * k6]
        ok = dt < 0.08                            # no gap inside the 50 ms
        speed[k6:-k6][ok] = np.linalg.norm(r[2 * k6:] - r[:-2 * k6], axis=1)[ok] / dt[ok]
        last = -1.0
        for k in range(k6 + 40, len(t) - 70):
            if not (speed[k] < 100 <= speed[k - 1]) or t[k] - last < 0.3:
                continue
            a0, b0, b1 = at(t[k] - 0.30), at(t[k] + 0.15), at(t[k] + 0.25)
            if b1 >= len(t) or t[b1] - t[a0] > 0.60 or np.nanmax(speed[a0:k]) < 500 or not np.nanmax(speed[k:b1]) < 150:
                continue
            last = t[k]
            u = r[k] - r[at(t[k] - 0.10)]
            n = np.linalg.norm(u)
            if n < 20:
                continue
            u = u / n
            row = {"peak": float(np.nanmax(speed[a0:k]))}
            w0 = at(t[k] - 0.10)
            for L in LEADS:
                d = c + v * (L * conf)[:, None]
                rest = np.median(d[b0:b1], axis=0)
                row[L] = float(max(np.max((d[w0:b0] - rest) @ u), 0.0))
            rest = np.median(r[b0:b1], axis=0)
            row["raw"] = float(max(np.max((r[w0:b0] - rest) @ u), 0.0))
            out.append(row)
    return out


if __name__ == "__main__":
    every = []
    for path in sys.argv[1:]:
        s = stops(path)
        every += s
        print(f"{path.split('/')[-1]}: {len(s)} stops")
    if every:
        q = lambda key: np.percentile([e[key] for e in every], [50, 90, 100])      # noqa: E731
        print(f"{len(every)} stops; speed before the stop: median {np.median([e['peak'] for e in every]):.0f} px/s, "
              f"fastest {max(e['peak'] for e in every):.0f} px/s")
        print(f'{"drawn pointer":28s}{"median":>8s}{"p90":>8s}{"worst":>8s}   overshoot past the resting place, image px')
        p = q("raw"); print(f'{"unfiltered palm centre":28s}{p[0]:8.1f}{p[1]:8.1f}{p[2]:8.1f}')
        for L in LEADS:
            p = q(L)
            print(f'{("filtered, no read-ahead" if L == 0 else f"read ahead {L * 1000:.0f} ms"):28s}{p[0]:8.1f}{p[1]:8.1f}{p[2]:8.1f}')
