# Per-segment results — selftest (G0-target-geometry)

Capture: `type=ultrawide,w=1920,h=1080,binned=1,fps=240,max_exposure_ms=4,script=short,record=1,imu=1,snapshot=1,name=selftest`; exposure 3.96 ms, ISO 746, optical axis 90 deg above horizontal, torch off.

All numbers are **vs script** (what the spoken prompt asked for) or ground-truth-free proxies. None is landmark accuracy. Fractions carry their numerator and denominator.

## apple-vision

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.1–13.1 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.83 | 309–360 | 0.27 | 17.30 | – | – | 0/– |
| slow_move | 15.1–21.1 | 1 | 0/1438 (0.00%) | 0 (0) | 0/1438 (0, 0) | 1 | 0 | 2.97 | 240–340 | 0.41 | 57.30 | – | – | 0/– |
| fast_move | 23.1–28.1 | 1 | 0/1198 (0.00%) | 0 (0) | 0/1198 (0, 0) | 1 | 0 | 11.00 | 303–364 | 0.51 | 55.82 | – | – | 0/– |

## mediapipe-tasks-cpu

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.1–13.1 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.53 | 302–351 | 0.20 | 17.64 | – | – | 0/0 |
| slow_move | 15.1–21.1 | 1 | 0/1438 (0.00%) | 0 (0) | 0/1438 (0, 0) | 1 | 13 | 2.62 | 253–320 | 0.31 | 55.68 | – | – | 0/0 |
| fast_move | 23.1–28.1 | 1 | 0/1198 (0.00%) | 0 (0) | 0/1198 (0, 0) | 1 | 18 | 10.75 | 312–360 | 0.47 | 56.71 | – | – | 0/0 |

## mp-coreml-ane

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.1–13.1 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.53 | 302–351 | 0.22 | 17.64 | – | – | 0/0 |
| slow_move | 15.1–21.1 | 1 | 0/1438 (0.00%) | 0 (0) | 0/1438 (0, 0) | 1 | 19 | 2.57 | 253–320 | 0.32 | 55.68 | – | – | 0/0 |
| fast_move | 23.1–28.1 | 1 | 0/1198 (0.00%) | 0 (0) | 0/1198 (0, 0) | 1 | 20 | 10.78 | 313–360 | 0.47 | 56.67 | – | – | 0/0 |

## mp-coreml-cpu

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.1–13.1 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.55 | 301–350 | 0.24 | 17.66 | – | – | 0/0 |
| slow_move | 15.1–21.1 | 1 | 0/1438 (0.00%) | 0 (0) | 0/1438 (0, 0) | 1 | 17 | 2.64 | 250–319 | 0.35 | 55.85 | – | – | 0/0 |
| fast_move | 23.1–28.1 | 1 | 0/1198 (0.00%) | 0 (0) | 0/1198 (0, 0) | 1 | 22 | 10.76 | 312–359 | 0.50 | 56.84 | – | – | 0/0 |

## Disagreement with `mediapipe-tasks-cpu` (a comparison, not accuracy)

| Segment | Tracker | Matched hands | Hand-count mismatch | Thumb+index tips p50 / p95 % palm | Pinch aperture abs diff p50 / p95 |
|---|---|---|---|---|---|
| hover_still | apple-vision | 1199 | 0.000 | 9.81 / 13.18 | 0.027 / 0.051 |
| hover_still | mp-coreml-ane | 1199 | 0.000 | 0.18 / 0.47 | 0.001 / 0.005 |
| hover_still | mp-coreml-cpu | 1199 | 0.000 | 0.30 / 0.73 | 0.004 / 0.011 |
| slow_move | apple-vision | 1438 | 0.000 | 10.54 / 15.59 | 0.082 / 0.230 |
| slow_move | mp-coreml-ane | 1438 | 0.000 | 0.22 / 0.87 | 0.002 / 0.016 |
| slow_move | mp-coreml-cpu | 1438 | 0.000 | 0.38 / 1.15 | 0.005 / 0.022 |
| fast_move | apple-vision | 1198 | 0.000 | 9.42 / 14.78 | 0.068 / 0.143 |
| fast_move | mp-coreml-ane | 1198 | 0.000 | 0.22 / 0.70 | 0.002 / 0.009 |
| fast_move | mp-coreml-cpu | 1198 | 0.000 | 0.35 / 0.98 | 0.005 / 0.014 |

## Reading the columns

* **Frames short of that** — frames where the tracker reported fewer hands than the prompt asked for (no hand at all where the prompt does not fix a number).
* **Frames with extra hands** — frames where the tracker reported more hands than the prompt asked for: a phantom detection (for example the hand's shadow) or a hand the prompt did not ask for.
* **Index-tip noise** — sigma of high-frequency noise (second differences), an upper bound on tracker jitter. **Spread** — standard deviation about the window mean: jitter plus the real hand's tremor and drift.
* **Pinches got/asked** — events from a hysteresis trigger at uncalibrated thresholds, against the count in the prompt; `thresholds a–b` is the range of enter thresholds that reproduces the asked count exactly (wider is better).
* **False pinches** — pinch events while the prompt asked for an open hand.
