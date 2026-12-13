# Per-segment results — demo3d-a (G0-target-geometry)

Capture: `type=ultrawide,w=1920,h=1080,fps=240,binned=1,script=demo3d,record=1,imu=1,name=demo3d-a`; exposure 3.96 ms, ISO 746, optical axis 90 deg above horizontal, torch off.

All numbers are **vs script** (what the spoken prompt asked for) or ground-truth-free proxies. None is landmark accuracy. Fractions carry their numerator and denominator.

## mp-coreml-ane

| Segment | Window s | Hands asked | Frames short of that | Gaps (longest ms) | Frames with extra hands (episodes, longest ms) | Tracks | L/R flips | Speed p95 (hand sizes/s) | Hand size px p5–p95 | Index-tip noise % palm | Index-tip spread % palm | Pinches 2D got/asked | Pinches 3D got/asked | False pinches 2D/3D |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| hover_still | 8.9–13.9 | 1 | 0/1199 (0.00%) | 0 (0) | 0/1199 (0, 0) | 1 | 0 | 0.40 | 288–321 | 0.21 | 5.77 | – | – | 0/0 |
| pinch_hold_still | 20.6–30.0 | any | 0/2268 (0.00%) | 0 (0) | – | 1 | 0 | 0.46 | 257–282 | 0.36 | 10.46 | – | – | – |
| pinch_drag_slow | 37.6–51.1 | any | 0/3229 (0.00%) | 0 (0) | – | 3 | 1 | 3.71 | 243–317 | 0.60 | 63.78 | – | – | – |
| release_small | 57.4–71.8 | any | 0/3469 (0.00%) | 0 (0) | – | 1 | 0 | 0.38 | 263–282 | 0.17 | 14.25 | – | – | – |
| fist_hold | 74.9–81.9 | any | 0/1679 (0.00%) | 0 (0) | – | 1 | 0 | 4.17 | 256–333 | 0.43 | 55.97 | – | – | – |
| fist_open_pinch | 88.9–104.4 | any | 0/3708 (0.00%) | 0 (0) | – | 4 | 0 | 1.17 | 260–317 | 0.21 | 32.27 | – | – | – |
| flip | 112.6–129.0 | any | 0/3948 (0.00%) | 0 (0) | – | 10 | 22 | 2.36 | 260–306 | 0.34 | 24.98 | – | – | – |
| flip_browse | 132.7–142.7 | any | 0/2399 (0.00%) | 0 (0) | – | 10 | 17 | 5.75 | 257–321 | 0.49 | 50.75 | – | – | – |
| flip_pinch | 148.3–160.8 | any | 0/2988 (0.00%) | 0 (0) | – | 3 | 86 | 1.12 | 256–341 | 0.31 | 28.38 | – | – | – |
| height_steps | 168.6–182.0 | any | 212/3223 (6.58%) | 24 (300) | – | 3 | 18 | 2.16 | 111–632 | 0.24 | 62.54 | – | – | – |
| reach_steps | 188.9–202.4 | any | 60/3226 (1.86%) | 1 (250) | – | 1 | 16 | 6.08 | 222–315 | 0.25 | 48.16 | – | – | – |
| pinch_lift | 209.6–224.1 | any | 0/3469 (0.00%) | 0 (0) | – | 1 | 0 | 1.64 | 126–310 | 0.26 | 14.47 | – | – | – |
| throw_forward | 232.3–246.7 | any | 0/3467 (0.00%) | 0 (0) | – | 5 | 26 | 6.08 | 248–361 | 0.58 | 33.66 | – | – | – |
| throw_left | 251.8–263.2 | any | 0/2748 (0.00%) | 0 (0) | – | 2 | 0 | 3.32 | 296–351 | 0.27 | 26.73 | – | – | – |
| throw_right | 267.7–279.2 | any | 0/2747 (0.00%) | 0 (0) | – | 1 | 0 | 4.47 | 258–320 | 0.31 | 46.96 | – | – | – |
| throw_up | 283.4–294.9 | any | 0/2749 (0.00%) | 0 (0) | – | 3 | 4 | 1.73 | 190–372 | 0.30 | 15.89 | – | – | – |
| throw_down | 299.8–311.3 | any | 0/2744 (0.00%) | 0 (0) | – | 1 | 0 | 2.00 | 196–318 | 0.23 | 19.24 | – | – | – |
| throw_back | 315.5–326.9 | any | 150/2744 (5.47%) | 4 (346) | – | 4 | 12 | 4.08 | 208–303 | 0.27 | 22.92 | – | – | – |
| wrist_roll | 332.0–341.0 | any | 0/2159 (0.00%) | 0 (0) | – | 3 | 0 | 1.16 | 252–307 | 0.28 | 23.31 | – | – | – |
| natural | 344.4–356.4 | any | 0/2878 (0.00%) | 0 (0) | – | 7 | 6 | 6.29 | 187–374 | 0.59 | 43.18 | – | – | – |

## Reading the columns

* **Frames short of that** — frames where the tracker reported fewer hands than the prompt asked for (no hand at all where the prompt does not fix a number).
* **Frames with extra hands** — frames where the tracker reported more hands than the prompt asked for: a phantom detection (for example the hand's shadow) or a hand the prompt did not ask for.
* **Index-tip noise** — sigma of high-frequency noise (second differences), an upper bound on tracker jitter. **Spread** — standard deviation about the window mean: jitter plus the real hand's tremor and drift.
* **Pinches got/asked** — events from a hysteresis trigger at uncalibrated thresholds, against the count in the prompt; `thresholds a–b` is the range of enter thresholds that reproduces the asked count exactly (wider is better).
* **False pinches** — pinch events while the prompt asked for an open hand.
