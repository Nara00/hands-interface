# Per-segment results — air-room (G0-target-geometry)

Capture: `type=ultrawide,w=1920,h=1080,fps=240,binned=1,script=air,record=1,imu=1,name=air-room`; exposure 3.96 ms, ISO 746, optical axis 81 deg above horizontal, torch off.

All numbers are **vs script** (what the spoken prompt asked for) or ground-truth-free proxies. None is landmark accuracy. Fractions carry their numerator and denominator.

## apple-vision

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.5–13.5 | 1 | 0/1200 (0.00%) | 0 (0) | 0/1200 (0, 0) | 1 | 0 | 1.08 | 270–285 | 0.41 | 4.53 | – | – | 0/– |
| hover_braced | 16.3–21.3 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 1.11 | 262–273 | 0.38 | 4.64 | – | – | 0/– |
| slow_move | 23.5–29.5 | 1 | 43/1439 (2.99%) | 9 (92) | 0/1439 (0, 0) | 1 | 2 | 5.30 | 233–300 | 0.52 | 65.86 | – | – | 0/– |
| fast_move | 31.6–36.6 | 1 | 41/1200 (3.42%) | 19 (25) | 0/1200 (0, 0) | 1 | 10 | 11.18 | 262–319 | 0.67 | 59.79 | – | – | 0/– |
| height | 41.1–48.1 | 1 | 13/1679 (0.77%) | 3 (33) | 0/1679 (0, 0) | 1 | 2 | 2.14 | 139–365 | 0.53 | 27.16 | – | – | 0/– |
| pinch_slow | 51.6–67.6 | 1 | 0/3839 (0.00%) | 0 (0) | 0/3839 (0, 0) | 1 | 0 | 1.44 | 284–353 | 0.39 | 19.34 | 8/8; 264/264 threshold pairs match (enter 0.10–0.70, leave 0.14–1.06) | – | – |
| pinch_fast | 69.8–76.8 | 1 | 0/1679 (0.00%) | 0 (0) | 0/1679 (0, 0) | 1 | 0 | 1.83 | 275–325 | 0.46 | 19.78 | 10/10; 264/264 threshold pairs match (enter 0.10–0.70, leave 0.14–1.06) | – | – |
| pinch_drag | 80.9–92.9 | 1 | 1/2879 (0.03%) | 1 (4) | 0/2879 (0, 0) | 1 | 30 | 4.55 | 257–343 | 0.48 | 76.20 | 4/4; 258/264 threshold pairs match (enter 0.10–0.70, leave 0.26–1.06) | – | – |
| fist | 96.3–104.3 | 1 | 0/1919 (0.00%) | 0 (0) | 0/1919 (0, 0) | 1 | 0 | 2.00 | 262–342 | 0.43 | 36.28 | – | – | – |
| rotate_palm | 108.9–116.9 | 1 | 444/1918 (23.15%) | 27 (667) | 0/1918 (0, 0) | 2 | 4 | 2.19 | 234–338 | 0.51 | 35.03 | – | – | – |
| exit_reenter | 120.5–129.5 | any | 1044/3021 (34.56%) | 3 (1667) | – | 3 | 0 | 4.52 | 326–418 | 0.31 | 17.92 | – | – | – |
| two_hands | 133.3–139.3 | 2 | 533/1439 (37.04%) | 72 (417) | 0/1439 (0, 0) | 2 | 153 | 5.69 | 200–348 | 0.55 | 40.18 | – | – | 2/– |
| two_pinch | 142.4–152.4 | 2 | 11/2399 (0.46%) | 5 (17) | 0/2399 (0, 0) | 2 | 252 | 1.63 | 281–342 | 0.43 | 20.20 | 13/10 | – | – |
| cross | 155.0–161.0 | 2 | 647/1439 (44.96%) | 14 (1355) | 0/1439 (0, 0) | 4 | 105 | 3.06 | 256–360 | 0.49 | 37.56 | – | – | – |
| natural | 166.0–176.0 | any | 0/2398 (0.00%) | 0 (0) | – | 2 | 16 | 4.89 | 278–368 | 0.51 | 26.06 | – | – | – |

## mp-coreml-ane

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.5–13.5 | 1 | 0/1200 (0.00%) | 0 (0) | 0/1200 (0, 0) | 1 | 0 | 0.68 | 271–283 | 0.25 | 4.10 | – | – | 0/0 |
| hover_braced | 16.3–21.3 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.66 | 258–272 | 0.19 | 4.44 | – | – | 0/0 |
| slow_move | 23.5–29.5 | 1 | 0/1439 (0.00%) | 0 (0) | 0/1439 (0, 0) | 1 | 0 | 5.10 | 246–295 | 0.39 | 64.99 | – | – | 0/0 |
| fast_move | 31.6–36.6 | 1 | 0/1200 (0.00%) | 0 (0) | 0/1200 (0, 0) | 1 | 0 | 10.62 | 281–326 | 0.61 | 61.13 | – | – | 0/0 |
| height | 41.1–48.1 | 1 | 55/1679 (3.28%) | 1 (229) | 0/1679 (0, 0) | 1 | 8 | 1.55 | 134–373 | 0.22 | 20.68 | – | – | 0/0 |
| pinch_slow | 51.6–67.6 | 1 | 0/3839 (0.00%) | 0 (0) | 6/3839 (6, 4) | 3 | 0 | 0.75 | 287–353 | 0.22 | 16.59 | 8/8; 130/264 threshold pairs match (enter 0.18–0.70, leave 0.22–1.06) | 8/8; 134/264 threshold pairs match (enter 0.26–0.70, leave 0.54–1.06) | – |
| pinch_fast | 69.8–76.8 | 1 | 0/1679 (0.00%) | 0 (0) | 0/1679 (0, 0) | 1 | 0 | 0.92 | 280–326 | 0.32 | 16.13 | 10/10; 203/264 threshold pairs match (enter 0.18–0.70, leave 0.22–1.02) | 10/10; 132/264 threshold pairs match (enter 0.30–0.70, leave 0.34–0.98) | – |
| pinch_drag | 80.9–92.9 | 1 | 0/2879 (0.00%) | 0 (0) | 0/2879 (0, 0) | 1 | 0 | 4.50 | 258–352 | 0.34 | 75.44 | 4/4; 150/264 threshold pairs match (enter 0.10–0.70, leave 0.62–1.06) | 4/4; 129/264 threshold pairs match (enter 0.14–0.70, leave 0.30–1.06) | – |
| fist | 96.3–104.3 | 1 | 0/1919 (0.00%) | 0 (0) | 0/1919 (0, 0) | 1 | 0 | 1.22 | 279–335 | 0.27 | 33.06 | – | – | – |
| rotate_palm | 108.9–116.9 | 1 | 174/1918 (9.07%) | 1 (725) | 0/1918 (0, 0) | 2 | 57 | 1.55 | 248–341 | 0.45 | 30.99 | – | – | – |
| exit_reenter | 120.5–129.5 | any | 1037/3021 (34.33%) | 3 (1726) | – | 3 | 3 | 4.73 | 305–413 | 0.22 | 15.52 | – | – | – |
| two_hands | 133.3–139.3 | 2 | 349/1439 (24.25%) | 2 (955) | 0/1439 (0, 0) | 3 | 98 | 5.43 | 220–328 | 0.47 | 43.55 | – | – | 0/1 |
| two_pinch | 142.4–152.4 | 2 | 0/2399 (0.00%) | 0 (0) | 0/2399 (0, 0) | 2 | 114 | 1.22 | 287–315 | 0.28 | 16.58 | 17/10 | 12/10 | – |
| cross | 155.0–161.0 | 2 | 597/1439 (41.49%) | 2 (1271) | 0/1439 (0, 0) | 4 | 39 | 2.81 | 251–358 | 0.39 | 36.45 | – | – | – |
| natural | 166.0–176.0 | any | 0/2398 (0.00%) | 0 (0) | – | 2 | 14 | 4.73 | 281–369 | 0.45 | 26.94 | – | – | – |

## Re-entry (exit_reenter)

Re-entries seen by any tracker: 3 (asked: 3). Lag is relative to the earliest tracker for the same re-entry: a lower bound on reacquisition delay.

| Tracker | Matched | Lag p50 ms | Lag max ms |
|---|---|---|---|
| apple-vision | 3 | 0 | 0 |
| mp-coreml-ane | 3 | 54 | 92 |

## Disagreement with `apple-vision` (a comparison, not accuracy)

| Segment | Tracker | Matched hands | Hand-count mismatch | Thumb+index tips p50 / p95 % palm | Pinch aperture abs diff p50 / p95 |
|---|---|---|---|---|---|
| hover_still | mp-coreml-ane | 1200 | 0.000 | 13.20 / 18.08 | 0.141 / 0.179 |
| hover_braced | mp-coreml-ane | 1199 | 0.000 | 13.15 / 18.41 | 0.116 / 0.172 |
| slow_move | mp-coreml-ane | 1396 | 0.030 | 12.20 / 19.81 | 0.124 / 0.346 |
| fast_move | mp-coreml-ane | 1159 | 0.034 | 12.97 / 21.99 | 0.151 / 0.250 |
| height | mp-coreml-ane | 1611 | 0.041 | 12.20 / 17.61 | 0.090 / 0.225 |
| pinch_slow | mp-coreml-ane | 3839 | 0.002 | 13.08 / 18.02 | 0.095 / 0.176 |
| pinch_fast | mp-coreml-ane | 1679 | 0.000 | 11.83 / 19.62 | 0.108 / 0.252 |
| pinch_drag | mp-coreml-ane | 2878 | 0.000 | 12.95 / 41.61 | 0.097 / 0.443 |
| fist | mp-coreml-ane | 1919 | 0.000 | 8.86 / 16.39 | 0.106 / 0.181 |
| rotate_palm | mp-coreml-ane | 1381 | 0.238 | 6.54 / 35.43 | 0.103 / 0.265 |
| exit_reenter | mp-coreml-ane | 1304 | 0.029 | 10.10 / 12.80 | 0.043 / 0.092 |
| two_hands | mp-coreml-ane | 2088 | 0.409 | 11.11 / 85.60 | 0.091 / 0.344 |
| two_pinch | mp-coreml-ane | 4787 | 0.005 | 11.67 / 18.14 | 0.109 / 0.177 |
| cross | mp-coreml-ane | 2189 | 0.082 | 9.94 / 17.97 | 0.090 / 0.197 |
| natural | mp-coreml-ane | 4617 | 0.053 | 10.03 / 17.82 | 0.065 / 0.219 |

## Reading the columns

* **Frames short of that** — frames where the tracker reported fewer hands than the prompt asked for (no hand at all where the prompt does not fix a number).
* **Frames with extra hands** — frames where the tracker reported more hands than the prompt asked for: a phantom detection (for example the hand's shadow) or a hand the prompt did not ask for.
* **Index-tip noise** — sigma of high-frequency noise (second differences), an upper bound on tracker jitter. **Spread** — standard deviation about the window mean: jitter plus the real hand's tremor and drift.
* **Pinches got/asked** — events from a hysteresis trigger at uncalibrated thresholds, against the count in the prompt; `thresholds a–b` is the range of enter thresholds that reproduces the asked count exactly (wider is better).
* **False pinches** — pinch events while the prompt asked for an open hand.
