"""Would the read-ahead overshoot less at a stop if it were scaled by how much the hand has really moved lately?

Same input and the same definition of a stop as `stop_overshoot.py`, lead 25 ms. The variants scale the lead by
(movement of the unfiltered palm centre over the last n frames, along the filter's velocity) / (the filter's
speed), limited to 0...1. Beside the overshoot, what the read-ahead is for: how far the drawn pointer is from
where the filtered pointer is 25 ms later, while the hand moves faster than 300 px/s (with no read-ahead in
brackets). Run on a CSV exported BEFORE the engine had this (`Config.leadSlowdownSpan = 0`), the row "x slowdown
over 4 frames" is what the engine now does; on a CSV exported after, the first row already includes it.

    uv run python studies/2026-12-08-pinch-and-depth/stop_variants.py <csv> [<csv> ...]

Development observation: ten stops, one person, four takes."""
import sys, numpy as np
W, H = 1920.0, 1080.0
L = 0.025
def load(path):
    a = np.genfromtxt(path, delimiter=",", names=True)
    for hand in np.unique(a["id"]):
        m = a["id"] == hand
        t = a["t"][m]
        if len(t) < 480: continue
        yield (t, np.stack([a["cursor_x"][m]*W, a["cursor_y"][m]*H], 1), np.stack([a["raw_x"][m]*W, a["raw_y"][m]*H], 1),
               np.stack([a["velocity_x"][m]*W, a["velocity_y"][m]*H], 1), a["lead_confidence"][m])
def drawn(t, c, r, v, conf, n):
    """n = 0: plain read-ahead. n > 0: the lead is scaled down when the last n frames moved slower than the filter's velocity says."""
    if n == 0: return c + v * (L * conf)[:, None]
    dt = np.r_[np.full(n, np.nan), t[n:] - t[:-n]]
    recent = np.r_[np.zeros((n, 2)), r[n:] - r[:-n]] / dt[:, None]
    sp = np.linalg.norm(v, axis=1)
    along = np.einsum("ij,ij->i", recent, v) / np.maximum(sp, 1e-9)
    f = np.clip(along / np.maximum(sp, 1e-9), 0, 1)
    f[~np.isfinite(f) | (dt > 0.03)] = 0
    return c + v * (L * conf * f)[:, None]
def evaluate(paths, n):
    over, err_move, err_all = [], [], []
    for path in paths:
        for t, c, r, v, conf in load(path):
            d = drawn(t, c, r, v, conf, n)
            at = lambda x: np.searchsorted(t, x)
            k6 = 6; speed = np.full(len(t), np.nan); dt = t[2*k6:] - t[:-2*k6]; ok = dt < 0.08
            speed[k6:-k6][ok] = np.linalg.norm(r[2*k6:] - r[:-2*k6], axis=1)[ok] / dt[ok]
            # how well the drawn pointer says where the filtered pointer will be L later
            j = np.searchsorted(t, t + L)
            good = (j < len(t)); jj = np.minimum(j, len(t) - 1)
            good &= np.abs(t[jj] - (t + L)) < 0.006
            e = np.linalg.norm(d - c[jj], axis=1)
            base = np.linalg.norm(c - c[jj], axis=1)
            mv = good & (speed > 300)
            err_move.append((e[mv], base[mv]))
            last = -1.0
            for k in range(k6 + 80, len(t) - 70):
                if not (speed[k] < 100 <= speed[k-1]) or t[k] - last < 0.3: continue
                a0, b0, b1 = at(t[k]-0.30), at(t[k]+0.15), at(t[k]+0.25)
                if b1 >= len(t) or t[b1]-t[a0] > 0.60 or np.nanmax(speed[a0:k]) < 500 or not np.nanmax(speed[k:b1]) < 150: continue
                last = t[k]
                u = r[k] - r[at(t[k]-0.10)]; nn = np.linalg.norm(u)
                if nn < 20: continue
                u /= nn; w0 = at(t[k]-0.10)
                rest = np.median(d[b0:b1], axis=0)
                over.append(max(np.max((d[w0:b0]-rest) @ u), 0.0))
    e = np.concatenate([x[0] for x in err_move]); b = np.concatenate([x[1] for x in err_move])
    return np.percentile(over, [50, 90, 100]), len(over), np.sqrt(np.mean(e**2)), np.sqrt(np.mean(b**2)), len(e)
paths = sys.argv[1:]
print(f'{"lead velocity":44s}{"overshoot med/p90/worst px":>30s}{"  error while moving, RMS px (no read-ahead)":>46s}')
for n, name in ((0, "the filter's (shipped)"), (2, "x slowdown seen over the last 2 frames"), (3, "x slowdown over 3 frames"), (4, "x slowdown over 4 frames"), (6, "x slowdown over 6 frames")):
    o, k, e, b, m = evaluate(paths, n)
    print(f"{name:44s}{o[0]:8.1f}{o[1]:8.1f}{o[2]:8.1f}  ({k} stops){e:14.2f}  ({b:.2f}; {m} frames)")
