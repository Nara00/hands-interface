"""Time a Core ML model back-to-back ("saturated") and at a fixed cadence with idle gaps ("paced").

Published per-inference figures are almost always saturated. A camera-driven tracker is paced: it
runs a few predictions, then waits for the next frame. This script measures both on this Mac so the
two are never confused, and separates the cause of any difference by how the gap is spent:

  wait=sleep   the thread sleeps until the next tick (what a real pipeline does)
  wait=spin    the thread busy-waits (keeps its core hot; diagnostic, not a design)

    uv run python scripts/paced_coreml.py --name E0005-paced-mac \
        --model lm=<path.mlpackage> --model det=<path.mlpackage> --units CPU_AND_NE CPU_ONLY

The same matrix is measured on the phone by ACProbe (`coreml:` probe). Python adds its own per-call
overhead (dict marshalling in coremltools), so compare ratios here, absolute numbers on device.
"""

from __future__ import annotations

import argparse
import json
import platform
import subprocess
import time
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]


def stats(xs: list[float]) -> dict:
    a = np.asarray(xs, dtype=np.float64)
    if a.size == 0:
        return {"n": 0}
    q = np.percentile(a, [50, 90, 95, 99])
    return {"n": int(a.size), "mean": float(a.mean()), "min": float(a.min()), "p50": float(q[0]), "p90": float(q[1]),
            "p95": float(q[2]), "p99": float(q[3]), "max": float(a.max())}


def bench(path: str, units: str, hz_list: list[float], calls_list: list[int], waits: list[str], seconds: float,
          saturated: int) -> dict:
    import coremltools as ct

    t0 = time.perf_counter()
    model = ct.models.MLModel(path, compute_units=ct.ComputeUnit[units])
    load_ms = (time.perf_counter() - t0) * 1e3
    spec = model.get_spec().description.input[0]
    shape = tuple(spec.type.multiArrayType.shape)
    feed = {spec.name: np.random.default_rng(0).random(shape, dtype=np.float32)}
    for _ in range(50):
        model.predict(feed)
    sat = []
    for _ in range(saturated):
        a = time.perf_counter()
        model.predict(feed)
        sat.append((time.perf_counter() - a) * 1e3)
    paced = []
    for wait in waits:
        for hz in hz_list:
            for calls in calls_list:
                period = 1.0 / hz
                per, first, late = [], [], 0
                nxt = time.perf_counter() + period
                for _ in range(int(seconds * hz)):
                    now = time.perf_counter()
                    if now < nxt:
                        if wait == "spin":
                            while time.perf_counter() < nxt:
                                pass
                        else:
                            time.sleep(nxt - now)
                    elif now > nxt + period:
                        late += 1
                        nxt = now
                    a = time.perf_counter()
                    model.predict(feed)
                    b = time.perf_counter()
                    for _ in range(calls - 1):
                        model.predict(feed)
                    per.append((time.perf_counter() - a) * 1e3)
                    first.append((b - a) * 1e3)
                    nxt += period
                paced.append({"hz": hz, "calls_per_tick": calls, "wait": wait, "tick_ms": stats(per),
                              "first_call_ms": stats(first), "late_ticks": late})
    return {"model": Path(path).name, "units": units, "input_shape": list(shape), "load_ms": load_ms,
            "saturated_ms": stats(sat), "paced": paced}


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--name", required=True, help="run id; results go to bench/results/<name>/paced.json")
    ap.add_argument("--model", action="append", required=True, help="label=path.mlpackage (repeatable)")
    ap.add_argument("--units", nargs="+", default=["CPU_AND_NE"])
    ap.add_argument("--hz", nargs="+", type=float, default=[60, 120, 240])
    ap.add_argument("--calls", nargs="+", type=int, default=[1, 2])
    ap.add_argument("--wait", nargs="+", default=["sleep", "spin"])
    ap.add_argument("--seconds", type=float, default=5.0)
    ap.add_argument("--saturated", type=int, default=2000)
    args = ap.parse_args()

    rows = []
    for item in args.model:
        label, path = item.split("=", 1)
        for units in args.units:
            r = bench(path, units, args.hz, args.calls, args.wait, args.seconds, args.saturated)
            r["label"] = label
            rows.append(r)
            s = r["saturated_ms"]
            print(f"{label:14s} {units:11s} saturated p50 {s['p50']:.2f} p95 {s['p95']:.2f} p99 {s['p99']:.2f} ms")
            for p in r["paced"]:
                t = p["tick_ms"]
                print(f"    {p['wait']:5s} {p['hz']:5.0f} Hz x{p['calls_per_tick']}: p50 {t['p50']:.2f} p95 {t['p95']:.2f} "
                      f"p99 {t['p99']:.2f} max {t['max']:.2f} ms  late {p['late_ticks']}")
    out = ROOT / "bench" / "results" / args.name
    out.mkdir(parents=True, exist_ok=True)
    env = {"machine": platform.machine(), "macos": platform.mac_ver()[0],
           "model": subprocess.run(["sysctl", "-n", "hw.model"], capture_output=True, text=True).stdout.strip(),
           "thermal": subprocess.run(["pmset", "-g", "therm"], capture_output=True, text=True).stdout.strip(),
           "python": platform.python_version(), "date": time.strftime("%Y-%m-%dT%H:%M:%S%z")}
    (out / "paced.json").write_text(json.dumps({"env": env, "args": vars(args), "results": rows}, indent=2))
    print(f"wrote {out / 'paced.json'}")


if __name__ == "__main__":
    main()
