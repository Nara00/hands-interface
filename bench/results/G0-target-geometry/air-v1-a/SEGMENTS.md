# Per-segment results — air-v1-a (G0-target-geometry)

Capture: `type=ultrawide,w=1920,h=1080,fps=240,binned=1,script=air2,record=1,imu=1,name=air-v1-a`; exposure 3.96 ms, ISO 746, optical axis 90 deg above horizontal, torch off.

All numbers are **vs script** (what the spoken prompt asked for) or ground-truth-free proxies. None is landmark accuracy. Fractions carry their numerator and denominator.

## mp-coreml-ane

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.8–13.8 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.50 | 276–297 | 0.17 | 6.37 | – | – | 0/0 |
| hover_braced | 16.6–21.6 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.41 | 285–300 | 0.20 | 2.01 | – | – | 0/0 |
| slow_move | 24.1–30.1 | 1 | 0/1438 (0.00%) | 0 (0) | 0/1438 (0, 0) | 1 | 0 | 3.66 | 280–321 | 0.27 | 43.15 | – | – | 1/1 |
| fast_move | 32.2–37.3 | 1 | 0/1199 (0.00%) | 0 (0) | 1/1199 (1, 4) | 2 | 0 | 10.33 | 299–337 | 0.40 | 56.48 | – | – | 0/0 |
| height | 41.9–48.9 | 1 | 161/1679 (9.59%) | 3 (267) | 0/1679 (0, 0) | 1 | 6 | 2.80 | 134–551 | 0.30 | 52.97 | – | – | 0/0 |
| pinch_slow | 55.0–72.7 | 1 | 0/4231 (0.00%) | 0 (0) | 0/4231 (0, 0) | 1 | 0 | 0.47 | 280–317 | 0.20 | 22.25 | 2/8; 21/264 threshold pairs match (enter 0.14–0.34, leave 0.18–0.38) | 1/8; 4/264 threshold pairs match (enter 0.38–0.54, leave 0.46–0.58) | – |
| pinch_fast | 77.2–85.8 | 1 | 0/2073 (0.00%) | 0 (0) | 0/2073 (0, 0) | 1 | 0 | 0.55 | 281–311 | 0.24 | 19.55 | 1/10; 15/264 threshold pairs match (enter 0.22–0.38, leave 0.26–0.42) | 1/10; 3/264 threshold pairs match (enter 0.38–0.42, leave 0.42–0.46) | – |
| pinch_drag | 92.2–105.8 | 1 | 0/3265 (0.00%) | 0 (0) | 0/3265 (0, 0) | 1 | 0 | 5.01 | 281–383 | 0.29 | 66.98 | 6/4; 129/264 threshold pairs match (enter 0.10–0.70, leave 0.42–1.06) | 4/4; 53/264 threshold pairs match (enter 0.26–0.70, leave 0.34–0.90) | – |
| fist | 111.6–121.2 | 1 | 0/2306 (0.00%) | 0 (0) | 10/2306 (7, 13) | 4 | 3 | 1.43 | 354–393 | 0.47 | 26.02 | – | – | – |
| pinch_curled | 128.2–141.9 | 1 | 0/3274 (0.00%) | 0 (0) | 1/3274 (1, 4) | 2 | 0 | 0.89 | 309–379 | 0.32 | 13.54 | 1/6; 15/264 threshold pairs match (enter 0.26–0.46, leave 0.30–0.50) | 1/6; 9/264 threshold pairs match (enter 0.34–0.50, leave 0.42–0.54) | – |
| half_pinch | 148.7–160.3 | 1 | 0/2785 (0.00%) | 0 (0) | 0/2785 (0, 0) | 1 | 0 | 0.75 | 324–379 | 0.50 | 21.42 | – | – | – |
| rotate_palm | 164.8–172.8 | 1 | 0/1920 (0.00%) | 0 (0) | 55/1920 (55, 4) | 4 | 8 | 1.63 | 289–368 | 0.72 | 18.53 | – | – | – |
| exit_reenter | 179.0–189.6 | any | 581/4032 (14.41%) | 3 (900) | – | 7 | 5 | 5.12 | 345–395 | 0.26 | 20.01 | – | – | – |
| two_hands | 193.4–199.4 | 2 | 0/1440 (0.00%) | 0 (0) | 0/1440 (0, 0) | 2 | 0 | 4.87 | 237–326 | 0.34 | 43.99 | – | – | 0/0 |
| two_pinch | 204.9–216.6 | 2 | 0/2793 (0.00%) | 0 (0) | 0/2793 (0, 0) | 2 | 0 | 0.72 | 279–335 | 0.20 | 14.42 | 9/10 | 3/10 | – |
| cross | 219.1–225.1 | 2 | 257/1439 (17.86%) | 1 (1071) | 0/1439 (0, 0) | 3 | 5 | 1.66 | 267–345 | 0.29 | 28.59 | – | – | – |
| natural | 230.3–240.3 | any | 0/2399 (0.00%) | 0 (0) | – | 3 | 8 | 4.61 | 261–380 | 0.36 | 38.40 | – | – | – |

## Re-entry (exit_reenter)

Re-entries seen by any tracker: 3 (asked: 3). Lag is relative to the earliest tracker for the same re-entry: a lower bound on reacquisition delay.

| Tracker | Matched | Lag p50 ms | Lag max ms |
|---|---|---|---|
| mp-coreml-ane | 3 | 0 | 0 |

## Reading the columns

* **Frames short of that** — frames where the tracker reported fewer hands than the prompt asked for (no hand at all where the prompt does not fix a number).
* **Frames with extra hands** — frames where the tracker reported more hands than the prompt asked for: a phantom detection (for example the hand's shadow) or a hand the prompt did not ask for.
* **Index-tip noise** — sigma of high-frequency noise (second differences), an upper bound on tracker jitter. **Spread** — standard deviation about the window mean: jitter plus the real hand's tremor and drift.
* **Pinches got/asked** — events from a hysteresis trigger at uncalibrated thresholds, against the count in the prompt; `thresholds a–b` is the range of enter thresholds that reproduces the asked count exactly (wider is better).
* **False pinches** — pinch events while the prompt asked for an open hand.
