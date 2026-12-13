"""Pointer feel, measured offline: what a 120 Hz display would show against what the hand did.

    uv run python scripts/pointer_bench.py <take> [<take> ...] [--tracker swift-ane] [--arrivals file.csv]
                                           [--present-ms 12] [--json out.json]

The palm centre of the main hand (mean of wrist and the four finger knuckles, as in the interaction
engine) is the measurement: 240 Hz, real capture timestamps, dropped frames included. A simulated host
receives each sample `delay` after its capture (a model, or the per-packet transit of a measured
`acwire-recv` log), composes a frame every 1/120 s from what has arrived, and the frame is seen
`--present-ms` later. Each candidate estimator says where the pointer is drawn.

Reference ("what the hand did"): the same track through a zero-phase 12 Hz low-pass. It keeps voluntary
motion and tremor and drops the tracker's fast noise; the tracker's own slow error is NOT removed, so
errors below are against the tracker, not against the hand. No ground truth is involved.

Reported per estimator, in pixels of a 1080-line image:
  rest  (hover_still, hover_braced, pinch_hold_still)
      step   RMS displacement between consecutive display frames: the tremor the eye sees
      wander RMS distance from the pointer's own 0.25 s moving average
  move  (slow_move, fast_move, pinch_drag, pinch_drag_slow)
      err    RMS distance between what is drawn and the reference at the moment it is seen
      lag    delay in ms that best aligns the drawn velocity with the reference velocity
      judder RMS difference between the drawn step and the reference step, per display frame:
             uneven motion, what reads as dropped frames

Stale samples (captured before one already used) are dropped, as a latest-wins receiver would.
"""

from __future__ import annotations

import argparse
import csv
import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from scipy import signal

REPO = Path(__file__).resolve().parents[2]
PALM = [0, 5, 9, 13, 17]
REST = ("hover_still", "hover_braced", "pinch_hold_still")
MOVE = ("slow_move", "fast_move", "pinch_drag", "pinch_drag_slow")
DISPLAY_HZ = 120.0


# --- data -------------------------------------------------------------------------------------------

def series(take: str, label: str, tracker: str):
    """Capture times (s) and palm centre (px) of the main hand during the action window of a segment."""
    root = REPO / "data" / "captures" / take
    z = np.load(REPO / "bench" / "results" / "G0-target-geometry" / take / tracker / "every_frame" / "frames.npz")
    segs = json.loads((root / "annotations.json").read_text())["segments"]
    seg = next((s for s in segs if s["label"] == label), None)
    if seg is None:
        return None
    t, lm, valid, tid = z["t_capture_s"], z["landmarks_px"], z["valid"], z["track_id"]
    m = (t >= seg.get("t_action_s", seg["t_start_s"])) & (t < seg["t_end_s"])
    if not valid[m].any():
        return None
    ids, counts = np.unique(tid[m][valid[m]], return_counts=True)
    main = ids[np.argmax(counts)]
    rows = np.where(m & ((tid == main) & valid).any(axis=1))[0]
    slot = np.argmax((tid[rows] == main) & valid[rows], axis=1)
    scale = 1080.0 / float(json.loads((root / "meta.json").read_text()).get("height", 1080)) if (root / "meta.json").exists() else 1.0
    pts = lm[rows, slot][:, PALM, :].mean(axis=1).astype(np.float64) * scale
    return t[rows].astype(np.float64), pts


def reference(t: np.ndarray, x: np.ndarray, cutoff_hz: float = 12.0):
    """Zero-phase low-pass on a uniform 240 Hz grid; returns a function of time."""
    grid = np.arange(t[0], t[-1], 1 / 240.0)
    xi = np.stack([np.interp(grid, t, x[:, j]) for j in range(2)], axis=1)
    b, a = signal.butter(2, cutoff_hz / 120.0)
    xs = signal.filtfilt(b, a, xi, axis=0)
    return lambda q: np.stack([np.interp(q, grid, xs[:, j]) for j in range(2)], axis=1)


# --- delay models -----------------------------------------------------------------------------------

def delays(kind: str, n: int, t: np.ndarray, rng: np.random.Generator, measured: np.ndarray | None) -> np.ndarray:
    """Seconds between capture and arrival at the host, per sample."""
    phone = 0.0123 + rng.gamma(2.0, 0.0008, n)          # capture to send on the phone: L-1 median 12.3 ms
    if kind == "cable":                                  # what a wired link would add: next to nothing
        return phone + 0.0003
    if kind == "wifi":
        return phone + 0.003 + rng.exponential(0.0012, n)
    if kind == "wifi-stalls":                            # the same, with a 70-100 ms silence every 2 s or so
        d = phone + 0.003 + rng.exponential(0.0012, n)
        s = t[0] + rng.uniform(0.5, 1.5)
        while s < t[-1]:
            length = rng.uniform(0.07, 0.10)
            hit = (t + d >= s) & (t + d < s + length)
            d[hit] = s + length - t[hit] + rng.uniform(0, 0.001, hit.sum())
            s += rng.uniform(1.5, 2.5)
        return d
    if kind == "measured":
        assert measured is not None
        start = rng.integers(0, max(len(measured) - n, 1))
        return phone + np.resize(measured[start:], n)
    raise ValueError(kind)


# --- estimators -------------------------------------------------------------------------------------

class Estimator:
    name = "?"

    def update(self, t: float, x: np.ndarray) -> None: ...
    def at(self, t_seen: float) -> np.ndarray: ...


class OneEuroHold(Estimator):
    """The engine today: One Euro on each sample, the display takes the newest output."""

    def __init__(self, min_cutoff=1.0, beta=20.0, d_cutoff=1.0, predict=False):
        self.mc, self.beta, self.dc, self.predict = min_cutoff, beta / 1080.0, d_cutoff, predict   # beta is per image height
        self.name = f"one-euro {min_cutoff:g}/{beta:g}" + (" +predict" if predict else "")
        self.x = None
        self.dx = np.zeros(2)
        self.t = 0.0

    def update(self, t, x):
        if self.x is None:
            self.x, self.t = x.copy(), t
            return
        dt = max(t - self.t, 1e-6)
        raw = (x - self.x) / dt
        ad = 1 / (1 + (1 / (2 * np.pi * self.dc)) / dt)
        self.dx = self.dx + ad * (raw - self.dx)
        cutoff = self.mc + self.beta * np.abs(self.dx)
        a = 1 / (1 + (1 / (2 * np.pi * cutoff)) / dt)
        self.x = self.x + a * (x - self.x)
        self.t = t

    def at(self, t_seen):
        if self.predict:
            return self.x + self.dx * min(max(t_seen - self.t, 0.0), 0.04)
        return self.x


class Kalman(Estimator):
    """Constant-velocity Kalman filter per axis (white-acceleration model), optionally read ahead of its
    newest sample. `q` is the acceleration the model expects (px/s^2), `r` the measurement noise (px).
    `adapt` raises q while the innovations say the hand is accelerating more than q allows.
    `horizon` caps how far ahead the state is extrapolated; `fade` shrinks the velocity used for the
    extrapolation when the speed is within the noise (so a still hand is not pushed around)."""

    def __init__(self, q=4000.0, r=0.6, predict=True, horizon=0.04, adapt=0.0, fade=0.0, sched=0.0, slack=0.0,
                 still=0.0, moving=0.0, recover=0.2, label=None):
        # `still` / `moving` (px/s): precision gain. Below `still` the drawn pointer does not follow the
        # estimate at all, above `moving` it follows one to one, in between partly; the offset this leaves
        # is taken up again while the hand moves (time constant `recover`). The hand's own sway at rest
        # is slower than any deliberate motion on the takes, so it can be gained away instead of filtered.
        self.still, self.moving, self.recover = still, moving, recover
        self.shaped = None
        self.speed = 0.0
        self.gain = 1.0
        self.last_p = None
        self.q0, self.r, self.predict, self.horizon, self.adapt, self.fade, self.sched = q, r, predict, horizon, adapt, fade, sched
        # `slack`: the drawn pointer only moves when the estimate pulls it by more than this many pixels
        # (a backlash): a hand at rest is drawn perfectly still, at the price of trailing by `slack`.
        self.slack = slack
        self.out = None
        self.name = label or (f"kalman q{q:g} r{r:g}" + (f" adapt{adapt:g}" if adapt else "") + (f" sched{sched:g}" if sched else "")
                              + (f" fade{fade:g}" if fade else "") + (f" slack{slack:g}" if slack else "")
                              + (f" gain{still:g}-{moving:g}" if moving else "") + (" +predict" if predict else " hold"))
        self.p = None
        self.v = np.zeros(2)
        self.P = np.array([[1e4, 0.0], [0.0, 1e6]])
        self.t = 0.0
        self.boost = 1.0

    def update(self, t, x):
        if self.p is None:
            self.p, self.t = x.copy(), t
            return
        dt = min(max(t - self.t, 1e-6), 0.1)
        # `sched`: the expected acceleration grows with the speed (px/s^2 per px/s), so a slow hand is
        # smoothed hard and a fast one is followed closely: the One Euro idea in a second-order filter.
        q = self.q0 * self.boost + self.sched * float(np.hypot(*self.v))
        F = np.array([[1.0, dt], [0.0, 1.0]])
        Q = q * q * np.array([[dt**4 / 4, dt**3 / 2], [dt**3 / 2, dt * dt]])
        P = F @ self.P @ F.T + Q
        pred = self.p + self.v * dt
        s = P[0, 0] + self.r * self.r
        k0, k1 = P[0, 0] / s, P[1, 0] / s
        innov = x - pred
        self.p = pred + k0 * innov
        self.v = self.v + k1 * innov
        self.P = np.array([[(1 - k0) * P[0, 0], (1 - k0) * P[0, 1]], [P[1, 0] - k1 * P[0, 0], P[1, 1] - k1 * P[0, 1]]])
        if self.adapt:
            nis = float((innov * innov).sum() / (2 * s))            # about 1 when the model fits
            target = 1.0 + self.adapt * max(nis - 1.0, 0.0)
            self.boost += (min(target, 50.0) - self.boost) * (0.5 if target > self.boost else 0.05)
        self.t = t
        if self.moving:
            self.speed += (float(np.hypot(*self.v)) - self.speed) * (1 - np.exp(-dt / 0.06))
            u = min(max((self.speed - self.still) / (self.moving - self.still), 0.0), 1.0)
            self.gain = u * u * (3 - 2 * u)
            if self.shaped is None:
                self.shaped = self.p.copy()
            else:
                self.shaped = self.shaped + (self.p - self.last_p) * self.gain
                self.shaped = self.shaped + (self.p - self.shaped) * (self.gain * (1 - np.exp(-dt / self.recover)))
            self.last_p = self.p.copy()

    def at(self, t_seen):
        if not self.predict:
            return self.p
        h = min(max(t_seen - self.t, 0.0), self.horizon)
        v = self.v
        if self.fade:
            speed = float(np.hypot(*v))
            v = v * (speed * speed / (speed * speed + self.fade * self.fade))
        if self.moving:
            return self.shaped + v * (h * self.gain)
        x = self.p + v * h
        if not self.slack:
            return x
        if self.out is None:
            self.out = x.copy()
        d = x - self.out
        n = float(np.hypot(*d))
        if n > self.slack:
            self.out = x - d * (self.slack / n)
        return self.out


class RawHold(Estimator):
    name = "raw, newest sample"

    def __init__(self):
        self.x = None

    def update(self, t, x):
        self.x = x

    def at(self, t_seen):
        return self.x


def candidates() -> list[Estimator]:
    return [
        RawHold(),
        OneEuroHold(1.0, 20.0),
        Kalman(q=1500, r=0.6, fade=80),
        Kalman(q=1500, r=0.6, fade=80, slack=1.0),
        Kalman(q=1500, r=0.6, fade=80, still=20, moving=80),
        Kalman(q=1500, r=0.6, fade=80, still=30, moving=120),      # the engine's default (ledger P-1, addendum)
        Kalman(q=1500, r=0.6, fade=80, still=40, moving=160),
        Kalman(q=1500, r=0.6, fade=80, still=60, moving=250),
        Kalman(q=1500, r=0.6, fade=80, still=80, moving=300),
        Kalman(q=1500, r=0.6, fade=80, still=100, moving=400),
        Kalman(q=1500, r=0.6, fade=80, still=60, moving=250, recover=0.1),
        Kalman(q=1500, r=0.6, fade=80, still=60, moving=250, recover=0.4),
        Kalman(q=2500, r=0.6, fade=80, still=60, moving=250),
        Kalman(q=4000, r=0.6, fade=80, still=60, moving=250),
    ]


# --- display simulation -----------------------------------------------------------------------------

def show(est: Estimator, t: np.ndarray, x: np.ndarray, arrive: np.ndarray, present: float, phase: float):
    """Times at which frames are seen, and what the estimator drew for each."""
    order = np.argsort(arrive, kind="stable")
    frames = np.arange(t[0] + 0.25 + phase, t[-1] - 0.05, 1 / DISPLAY_HZ)
    out = np.empty((len(frames), 2))
    k, newest = 0, -np.inf
    for i, T in enumerate(frames):
        while k < len(order) and arrive[order[k]] <= T:
            j = order[k]
            if t[j] > newest:
                est.update(float(t[j]), x[j])
                newest = t[j]
            k += 1
        out[i] = est.at(T + present)
    return frames + present, out


def lag_ms(ref_v: np.ndarray, drawn_v: np.ndarray) -> float:
    """Delay of the drawn velocity behind the reference velocity (negative: ahead), by cross-correlation."""
    best, shifts = [], range(-6, 13)
    for k in shifts:
        a = ref_v[max(0, -k): len(ref_v) - max(k, 0)]
        b = drawn_v[max(k, 0): len(drawn_v) - max(0, -k)]
        best.append(float((a * b).sum() / (np.linalg.norm(a) * np.linalg.norm(b) + 1e-12)))
    i = int(np.argmax(best))
    k = float(list(shifts)[i])
    if 0 < i < len(best) - 1:
        y0, y1, y2 = best[i - 1], best[i], best[i + 1]
        k += 0.5 * (y0 - y2) / (y0 - 2 * y1 + y2 - 1e-12)
    return 1000 * k / DISPLAY_HZ


@dataclass
class Row:
    step: list
    wander: list
    err: dict
    lag: dict
    judder: dict


def evaluate(make, takes, tracker, kind, present, measured, seeds=(0, 1, 2)):
    row = Row([], [], {}, {}, {})
    for take in takes:
        for label in REST + MOVE:
            s = series(take, label, tracker)
            if s is None or len(s[0]) < 240:
                continue
            t, x = s
            ref = reference(t, x)
            for seed in seeds:
                rng = np.random.default_rng(seed)
                arrive = t + delays(kind, len(t), t, rng, measured)
                seen, drawn = show(make(), t, x, arrive, present, phase=rng.uniform(0, 1 / DISPLAY_HZ))
                step = np.diff(drawn, axis=0)
                if label in REST:
                    row.step.append(float(np.sqrt((step**2).sum(axis=1).mean())))
                    k = 31
                    sm = np.stack([np.convolve(drawn[:, j], np.ones(k) / k, mode="valid") for j in range(2)], axis=1)
                    row.wander.append(float(np.sqrt(((drawn[k // 2: k // 2 + len(sm)] - sm) ** 2).sum(axis=1).mean())))
                else:
                    r = ref(seen)
                    row.err.setdefault(label, []).append(float(np.sqrt(((drawn - r) ** 2).sum(axis=1).mean())))
                    rstep = np.diff(r, axis=0)
                    row.lag.setdefault(label, []).append(lag_ms(rstep, step))
                    row.judder.setdefault(label, []).append(float(np.sqrt(((step - rstep) ** 2).sum(axis=1).mean())))
    return row


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("takes", nargs="+")
    ap.add_argument("--tracker", default="swift-ane")
    ap.add_argument("--arrivals", help="CSV written by acwire-recv --out: use its transit times as the network delay")
    ap.add_argument("--present-ms", type=float, default=12.0, help="time from composing a frame to seeing it")
    ap.add_argument("--links", default="cable,wifi,wifi-stalls")
    ap.add_argument("--json")
    a = ap.parse_args()
    measured = None
    links = a.links.split(",")
    if a.arrivals:
        with open(a.arrivals) as f:
            tr = [float(r["transit_ms"]) for r in csv.DictReader(f) if r["kind"] == "hand" and r["transit_ms"] not in ("", "nan")]
        measured = np.clip(np.array(tr), 0, None) / 1000
        links = ["measured"]
    report = {}
    for kind in links:
        print(f"\nlink: {kind}   takes: {', '.join(a.takes)}   tracker: {a.tracker}   seen {a.present_ms:g} ms after composing")
        print(f"  {'estimator':38s} | rest step  wander | " + " | ".join(f"{m:>15s}: err   lag  judder" for m in MOVE))
        for proto in candidates():
            make = lambda p=proto: type(p)(**{k: v for k, v in _args(p).items()})   # noqa: E731
            r = evaluate(make, a.takes, a.tracker, kind, a.present_ms / 1000, measured)
            cells = []
            for m in MOVE:
                if m in r.err:
                    cells.append(f"{'':>15s}  {np.mean(r.err[m]):5.2f} {np.mean(r.lag[m]):5.1f}  {np.mean(r.judder[m]):5.2f}")
                else:
                    cells.append(f"{'':>15s}  {'-':>5s} {'-':>5s}  {'-':>5s}")
            print(f"  {proto.name:38s} |    {np.mean(r.step):5.3f}  {np.mean(r.wander):5.2f} | " + " | ".join(cells))
            report.setdefault(kind, {})[proto.name] = {
                "rest_step_px": float(np.mean(r.step)), "rest_wander_px": float(np.mean(r.wander)),
                **{f"{m}_err_px": float(np.mean(v)) for m, v in r.err.items()},
                **{f"{m}_lag_ms": float(np.mean(v)) for m, v in r.lag.items()},
                **{f"{m}_judder_px": float(np.mean(v)) for m, v in r.judder.items()},
            }
    if a.json:
        Path(a.json).write_text(json.dumps({"takes": a.takes, "tracker": a.tracker, "present_ms": a.present_ms, "links": report}, indent=1))


def _args(p: Estimator) -> dict:
    if isinstance(p, OneEuroHold):
        return {"min_cutoff": p.mc, "beta": p.beta * 1080.0, "d_cutoff": p.dc, "predict": p.predict}
    if isinstance(p, Kalman):
        return {"q": p.q0, "r": p.r, "predict": p.predict, "horizon": p.horizon, "adapt": p.adapt, "fade": p.fade, "sched": p.sched, "slack": p.slack,
                "still": p.still, "moving": p.moving, "recover": p.recover}
    return {}


if __name__ == "__main__":
    main()
