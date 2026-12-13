# Per-segment results — air-flash (G0-target-geometry)

Capture: `type=ultrawide,w=1920,h=1080,fps=240,binned=1,script=air,record=1,imu=1,name=air-flash,torch=0.3`; exposure 3.96 ms, ISO 746, optical axis 80 deg above horizontal, torch {'active': False, 'active_at_end': True, 'capture_device_has_torch': True, 'device': 'Back Ultra Wide Camera', 'level_at_end': 0.30000001192092896, 'level_set': 0, 'requested_level': 0.30000001192092896}.

All numbers are **vs script** (what the spoken prompt asked for) or ground-truth-free proxies. None is landmark accuracy. Fractions carry their numerator and denominator.

## apple-vision

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.9–13.9 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.68 | 256–260 | 0.17 | 3.07 | – | – | 0/– |
| hover_braced | 16.6–21.6 | 1 | 0/1198 (0.00%) | 0 (0) | 0/1198 (0, 0) | 1 | 0 | 0.94 | 287–338 | 0.27 | 14.99 | – | – | 0/– |
| slow_move | 23.9–29.9 | 1 | 0/1440 (0.00%) | 0 (0) | 0/1440 (0, 0) | 1 | 0 | 2.64 | 296–354 | 0.33 | 47.87 | – | – | 0/– |
| fast_move | 31.8–36.8 | 1 | 0/1200 (0.00%) | 0 (0) | 0/1200 (0, 0) | 1 | 0 | 9.03 | 319–362 | 0.35 | 54.66 | – | – | 0/– |
| height | 41.3–48.3 | 1 | 11/1679 (0.66%) | 6 (17) | 11/1679 (6, 13) | 12 | 1 | 1.94 | 188–503 | 0.45 | 62.52 | – | – | 0/– |
| pinch_slow | 51.8–62.8 | 1 | 0/2629 (0.00%) | 0 (0) | 0/2629 (0, 0) | 1 | 0 | 0.66 | 309–448 | 0.25 | 16.76 | 8/8; 232/264 threshold pairs match (enter 0.10–0.70, leave 0.14–0.98) | – | – |
| pinch_fast | 65.0–70.0 | 1 | 0/1200 (0.00%) | 0 (0) | 0/1200 (0, 0) | 1 | 0 | 0.89 | 314–360 | 0.35 | 17.47 | 10/10; 216/264 threshold pairs match (enter 0.10–0.70, leave 0.14–0.94) | – | – |
| pinch_drag | 74.0–84.0 | 1 | 0/2399 (0.00%) | 0 (0) | 0/2399 (0, 0) | 1 | 0 | 4.82 | 271–376 | 0.38 | 80.05 | 4/4; 197/264 threshold pairs match (enter 0.10–0.70, leave 0.22–0.90) | – | – |
| fist | 87.5–93.5 | 1 | 0/1436 (0.00%) | 0 (0) | 0/1436 (0, 0) | 1 | 0 | 1.31 | 295–409 | 0.30 | 27.11 | – | – | – |
| rotate_palm | 98.0–106.0 | 1 | 6/1919 (0.31%) | 5 (8) | 0/1919 (0, 0) | 1 | 0 | 2.13 | 272–370 | 0.38 | 29.42 | – | – | – |
| exit_reenter | 109.6–118.6 | any | 1185/3023 (39.20%) | 3 (2268) | – | 3 | 0 | 5.98 | 240–423 | 0.28 | 36.65 | – | – | – |
| two_hands | 122.5–128.5 | 2 | 0/1439 (0.00%) | 0 (0) | 0/1439 (0, 0) | 2 | 35 | 5.43 | 267–400 | 0.30 | 41.90 | – | – | 0/– |
| two_pinch | 131.5–137.5 | 2 | 0/1438 (0.00%) | 0 (0) | 0/1438 (0, 0) | 2 | 10 | 0.94 | 350–415 | 0.27 | 23.73 | 10/10 | – | – |
| cross | 140.1–146.1 | 2 | 454/1440 (31.53%) | 2 (1888) | 0/1440 (0, 0) | 3 | 0 | 1.89 | 318–433 | 0.22 | 33.07 | – | – | – |
| natural | 151.2–161.2 | any | 0/2399 (0.00%) | 0 (0) | – | 2 | 0 | 2.82 | 369–447 | 0.26 | 18.36 | – | – | – |

## mp-coreml-ane

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.9–13.9 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.24 | 245–249 | 0.12 | 3.00 | – | – | 0/0 |
| hover_braced | 16.6–21.6 | 1 | 0/1198 (0.00%) | 0 (0) | 0/1198 (0, 0) | 1 | 0 | 0.88 | 272–330 | 0.16 | 16.02 | – | – | 0/0 |
| slow_move | 23.9–29.9 | 1 | 0/1440 (0.00%) | 0 (0) | 0/1440 (0, 0) | 1 | 18 | 2.64 | 287–339 | 0.19 | 49.91 | – | – | 0/0 |
| fast_move | 31.8–36.8 | 1 | 0/1200 (0.00%) | 0 (0) | 0/1200 (0, 0) | 1 | 0 | 9.14 | 307–344 | 0.27 | 56.24 | – | – | 0/0 |
| height | 41.3–48.3 | 1 | 58/1679 (3.45%) | 1 (242) | 421/1679 (16, 613) | 7 | 126 | 4.42 | 116–1063 | 0.42 | 53.60 | – | – | 0/0 |
| pinch_slow | 51.8–62.8 | 1 | 0/2629 (0.00%) | 0 (0) | 0/2629 (0, 0) | 1 | 0 | 0.52 | 304–435 | 0.19 | 14.78 | 8/8 | 8/8 | – |
| pinch_fast | 65.0–70.0 | 1 | 0/1200 (0.00%) | 0 (0) | 0/1200 (0, 0) | 1 | 0 | 0.80 | 318–344 | 0.33 | 15.71 | 10/10; 180/264 threshold pairs match (enter 0.14–0.70, leave 0.18–0.90) | 10/10; 161/264 threshold pairs match (enter 0.18–0.70, leave 0.22–0.90) | – |
| pinch_drag | 74.0–84.0 | 1 | 0/2399 (0.00%) | 0 (0) | 0/2399 (0, 0) | 1 | 0 | 5.20 | 253–358 | 0.26 | 82.70 | 4/4; 129/264 threshold pairs match (enter 0.14–0.70, leave 0.62–0.94) | 4/4; 49/264 threshold pairs match (enter 0.10–0.70, leave 0.62–0.78) | – |
| fist | 87.5–93.5 | 1 | 0/1436 (0.00%) | 0 (0) | 0/1436 (0, 0) | 1 | 0 | 1.13 | 267–377 | 0.21 | 26.79 | – | – | – |
| rotate_palm | 98.0–106.0 | 1 | 0/1919 (0.00%) | 0 (0) | 14/1919 (4, 42) | 2 | 4 | 1.39 | 274–350 | 0.30 | 28.65 | – | – | – |
| exit_reenter | 109.6–118.6 | any | 1273/3023 (42.11%) | 3 (2409) | – | 3 | 34 | 6.22 | 277–420 | 0.17 | 30.35 | – | – | – |
| two_hands | 122.5–128.5 | 2 | 0/1439 (0.00%) | 0 (0) | 0/1439 (0, 0) | 2 | 20 | 5.12 | 316–390 | 0.20 | 41.78 | – | – | 0/0 |
| two_pinch | 131.5–137.5 | 2 | 0/1438 (0.00%) | 0 (0) | 0/1438 (0, 0) | 2 | 0 | 0.88 | 331–401 | 0.19 | 19.34 | 10/10 | 10/10 | – |
| cross | 140.1–146.1 | 2 | 474/1440 (32.92%) | 1 (1976) | 0/1440 (0, 0) | 3 | 6 | 1.99 | 298–409 | 0.16 | 34.50 | – | – | – |
| natural | 151.2–161.2 | any | 0/2399 (0.00%) | 0 (0) | – | 2 | 0 | 2.77 | 364–433 | 0.23 | 17.24 | – | – | – |

## Re-entry (exit_reenter)

Re-entries seen by any tracker: 3 (asked: 3). Lag is relative to the earliest tracker for the same re-entry: a lower bound on reacquisition delay.

| Tracker | Matched | Lag p50 ms | Lag max ms |
|---|---|---|---|
| apple-vision | 3 | 0 | 0 |
| mp-coreml-ane | 3 | 125 | 133 |

## Disagreement with `apple-vision` (a comparison, not accuracy)

| Segment | Tracker | Matched hands | Hand-count mismatch | Thumb+index tips p50 / p95 % palm | Pinch aperture abs diff p50 / p95 |
|---|---|---|---|---|---|
| hover_still | mp-coreml-ane | 1199 | 0.000 | 8.16 / 11.58 | 0.007 / 0.017 |
| hover_braced | mp-coreml-ane | 1198 | 0.000 | 8.34 / 12.10 | 0.010 / 0.036 |
| slow_move | mp-coreml-ane | 1440 | 0.000 | 9.10 / 12.69 | 0.016 / 0.053 |
| fast_move | mp-coreml-ane | 1200 | 0.000 | 8.60 / 11.91 | 0.016 / 0.042 |
| height | mp-coreml-ane | 1254 | 0.273 | 9.41 / 12.31 | 0.022 / 0.323 |
| pinch_slow | mp-coreml-ane | 2629 | 0.000 | 10.62 / 13.97 | 0.036 / 0.130 |
| pinch_fast | mp-coreml-ane | 1200 | 0.000 | 10.33 / 13.17 | 0.041 / 0.090 |
| pinch_drag | mp-coreml-ane | 2399 | 0.000 | 11.31 / 27.85 | 0.028 / 0.354 |
| fist | mp-coreml-ane | 1436 | 0.000 | 11.44 / 16.49 | 0.015 / 0.198 |
| rotate_palm | mp-coreml-ane | 1913 | 0.010 | 5.63 / 16.27 | 0.035 / 0.154 |
| exit_reenter | mp-coreml-ane | 1019 | 0.040 | 9.65 / 13.77 | 0.064 / 0.202 |
| two_hands | mp-coreml-ane | 2823 | 0.000 | 7.57 / 40.02 | 0.026 / 0.272 |
| two_pinch | mp-coreml-ane | 2876 | 0.000 | 8.01 / 18.72 | 0.021 / 0.122 |
| cross | mp-coreml-ane | 2401 | 0.021 | 7.12 / 12.41 | 0.012 / 0.066 |
| natural | mp-coreml-ane | 4798 | 0.000 | 6.42 / 14.39 | 0.038 / 0.197 |

## Reading the columns

* **Frames short of that** — frames where the tracker reported fewer hands than the prompt asked for (no hand at all where the prompt does not fix a number).
* **Frames with extra hands** — frames where the tracker reported more hands than the prompt asked for: a phantom detection (for example the hand's shadow) or a hand the prompt did not ask for.
* **Index-tip noise** — sigma of high-frequency noise (second differences), an upper bound on tracker jitter. **Spread** — standard deviation about the window mean: jitter plus the real hand's tremor and drift.
* **Pinches got/asked** — events from a hysteresis trigger at uncalibrated thresholds, against the count in the prompt; `thresholds a–b` is the range of enter thresholds that reproduces the asked count exactly (wider is better).
* **False pinches** — pinch events while the prompt asked for an open hand.
