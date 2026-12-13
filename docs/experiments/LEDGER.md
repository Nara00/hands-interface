# Experiment ledger

Every experiment that informed a decision, in order. One variable per experiment where possible.
Entries are never rewritten after the fact: a later experiment that contradicts an earlier one gets
its own entry and the earlier one is marked *superseded by*.

Labels used for every number in this repository:

* **MEASURED** — produced by code in this repository on the hardware named in the entry.
* **DERIVED** — arithmetic on measured numbers; the formula is stated.
* **ESTIMATE** — not measured by us; source stated.
* **HYPOTHESIS** — an explanation that fits the data and has not yet been tested directly.

Hardware referred to below:

* **Mac** — MacBook Pro Mac14,5, Apple M2 Max, 32 GB, macOS 27.0.1.
* **iPhone** — iPhone 17 Pro Max (`iPhone18,2`), iOS 27.0.1, connected to Xcode over the local network.

---

## E-0001 — Does MediaPipe's handedness label need mirroring?

* **Date** 2026-12-04 · **Status** MEASURED (small sample) · **Hardware** Mac
* **Question** MediaPipe's documentation says handedness labels assume a mirrored (selfie) image.
  Our input is an un-mirrored rear camera. Do we have to swap Left/Right?
* **Method** Ran the Core ML port, the official MediaPipe Tasks runtime and Apple Vision on
  un-mirrored test photographs (`data/testimages/`) where the true hand is known from the image.
* **Result** On an un-mirrored photo of a known left hand, palm to camera, the *raw* MediaPipe label
  was "Left" and agreed with Apple Vision's chirality. Apple Vision labelled both `left_hands.jpg`
  and `right_hands.jpg` as "Right", so its chirality is not reliable either.
* **Decision** No swap is applied (`swap_handedness=False` in both MediaPipe adapters). Handedness
  classifiers are treated as a weak hint only; hand identity in the product must come from spatial
  continuity and the known camera geometry.
* **Caveat** A handful of images. Re-test on target-geometry footage, where the camera sees palms
  from below and the prior the classifier learned may not hold.

## E-0002 — Baseline: three hand-tracking stacks on identical recorded input

* **Date** 2026-12-04 · **Status** MEASURED · **Hardware** Mac (AC power, no thermal warnings before or after)
* **Question** Before optimising anything: how do the stacks that run today compare in cost,
  continuity and consistency, and is the Core ML port a faithful copy of Google's model?
* **Method** `perception/configs/E0002-baseline-public.yaml` via `scripts/run_benchmark.py`.
  12 public clips (8408 frames, 24-60 fps, `data/public/manifest.json`), every frame downsized to a
  1280 px long side, byte-identical input for every tracker. Six tracker configurations:
  Hand Landmarker Full through Core ML on Neural Engine / GPU / CPU (Google weights, our instrumented
  pipeline), the same with a detector cadence limit (`fill8`), Google's MediaPipe Tasks 1.3.0 Python
  runtime (CPU), and Apple Vision `VNDetectHumanHandPoseRequest`. Two scheduling modes each.
  Full tables: `bench/results/E0002-baseline-public/REPORT.md` (regenerate with `scripts/make_report.py`).
* **Result** (per-frame processing time on the Mac, ms, P50 / P95 / P99, pooled over all frames)

| Tracker | All frames | 2 hands tracked | 1 hand | Detector ran on | Sustained on 60 fps clips |
|---|---|---|---|---|---|
| Core ML, Neural Engine | 2.50 / 3.93 / 5.01 | 2.24 / 2.81 / 4.00 | 3.67 / 4.19 / 5.15 | 36.7% of frames | 60.0 Hz, 0% dropped |
| Core ML, Neural Engine, detector at most every 8th frame | 2.05 / 2.87 / 3.87 | 2.12 / 2.77 / 3.14 | 1.33 / 3.71 / 3.98 | 13.4% | 60.0 Hz, 0% |
| Core ML, GPU | 7.08 / 8.01 / 10.68 | 7.10 / 7.84 / 10.42 | 7.15 / 10.20 / 10.95 | 36.5% | 60.0 Hz, 0% |
| Core ML, CPU | 7.80 / 9.30 / 12.23 | 7.75 / 8.34 / 12.06 | 8.14 / 11.90 / 12.38 | 37.2% | 60.0 Hz, 0% |
| MediaPipe Tasks, CPU | 22.65 / 26.75 / 35.77 | 22.49 / 23.97 / 35.31 | 24.53 / 35.26 / 36.47 | not observable | 43.8 Hz, 27% dropped |
| Apple Vision | 11.85 / 12.55 / 12.99 | 11.98 / 12.59 / 13.09 | 8.33 / 10.16 / 10.46 | stateless | 59.9 Hz, 0.2% |

* **Findings**
  1. **The Core ML port is the same model.** Against Google's own runtime, landmarks differ by
     0.44% of palm size at the median (median over clips; 0.16-0.84% on every clip but one), and the
     pinch aperture by 0.002-0.012. Converter-level check (E-0005 conversions): the PyTorch graph
     matches the original TFLite model to 1e-4 px.
  2. **Where the time goes** (two tracked hands, Neural Engine): crop + pre-process 0.41 ms, two
     landmark calls 1.60 ms, post-process 0.15 ms. The palm detector costs 2.24 ms of inference
     when it runs — more than tracking both hands.
  3. **One visible hand is the expensive case** with MediaPipe's stock behaviour: with
     `num_hands=2` and one hand in view the detector runs on every frame looking for the second
     (3.67 ms vs 2.24 ms). Limiting that search to every 8th frame brings the one-hand case to
     1.33 ms at the price of finding a second hand later (frames where the reference saw a hand and
     this configuration did not: 3.5% vs 1.5%).
  4. **Apple Vision is not competitive here**: 5x slower than the Core ML pipeline for two hands,
     stateless (131 track fragments where MediaPipe produced about 60; 36 fragments on a clip with
     one continuously visible hand), and its landmarks sit 8% of palm size away from MediaPipe's at
     the median (thumb and index tips 10%, P95 38%). Disagreement is not accuracy, but on the
     contact sheets Vision visibly misplaces fingers of the far or occluded hand. It was the more
     robust detector on the one clip where MediaPipe struggled (below).
  5. **Google's own Python runtime is unusable as a runtime on this Mac**: 22.7 ms per frame, 27%
     of frames dropped at 60 fps. Cause not investigated (open question Q7); it is kept purely as
     the reference implementation.
  6. **MediaPipe's "world" landmarks are not a rigid skeleton**: bone lengths vary by 18% (median
     over clips of the mean coefficient of variation; worst bone 32%) within a single track.
  7. **High-frequency noise proxy**: about 1.1% of palm size per axis over all landmarks and 1.3%
     at fingertips (roughly 1.2 mm for an assumed 90 mm palm — an ESTIMATE of scale). All stacks
     are within 1.05-1.19%; this content includes fast signing, so it is an upper bound on sensor
     noise, not a jitter figure for a resting hand.
* **Failure distribution on this corpus** (visual review of contact sheets)
  * *Backlit silhouettes* (`hands-silhouette-backlit`): every stack finds a hand in only 6-11% of
    frames. **This matters for the product**: a camera lying on the desk looking up sees the hand
    against ceiling lights. Exposure will have to be set for the hand, not the scene (Q12), and
    placement may need to avoid the lights (Q10).
  * *Coloured light in darkness* (`hand-colored-lights-dark`): 0%. Extreme and stylised; noted.
  * *Hands cut off at the frame edge* (`typing-dvorak-speed`: wrists and palms out of frame, only
    fingers visible): MediaPipe finds a hand in 84-90% of frames, fragments into 16-20 tracks, and
    is **numerically unstable** — the same model on Neural Engine vs GPU disagrees by 5.8% of palm
    at the median and 62% at P95, with 18-20% hand-count mismatch. Apple Vision reports a hand in
    100% of frames here (both hands in every sampled contact-sheet frame). Palm-based detection needs the palm in view; edge truncation will be
    common at desk level and must be measured on target footage.
  * *The typing clip* (`typing-hunt-and-peck`): 99.9% of frames, 2 tracks, self-disagreement
    0.35% / 1.4% (P50 / P95).
    **Correction (review 01):** this entry first called the clip "desk-level, low-oblique" and
    "the closest public footage to the target geometry". It is a high-oblique view of the *backs*
    of the hands; it says nothing about the from-below palm view. Real target-view footage now
    exists (G0-0, G0-1).
* **Method note worth keeping** Running the *same* model on two compute units (FP16 on the Neural
  Engine vs GPU or CPU) and measuring their disagreement is a ground-truth-free stability probe:
  where tiny numerical differences produce large output differences, the tracker is operating
  without margin. It separated the one unstable clip from the eleven stable ones cleanly.
* **Decision** Baseline tracker = MediaPipe Hand Landmarker Full, Google weights, Core ML FP16 on
  the Neural Engine, our pipeline (ADR-0001). Apple Vision and the MediaPipe Tasks runtime remain in
  the benchmark as references only.
* **Caveats** Public footage, none from the target viewpoint; no physical ground truth; Mac timings
  include Python overhead and do not transfer to the phone (E-0004 is the phone measurement); the
  `live` mode uses a virtual clock and therefore does not show idle-gap effects (E-0004, E-0005).

## E-0003 — What camera modes does the iPhone actually expose?

* **Date** 2026-12-04 · **Status** MEASURED (advertised formats; sustained delivery not yet measured) · **Hardware** iPhone
* **Question** The research reports disagreed on whether the rear Ultra Wide camera offers 120/240
  fps to third-party apps, and assumed a 4:3 high-frame-rate mode.
* **Method** `apps/ACProbe` `formats` probe: enumerates every `AVCaptureDevice` and every format
  through public AVFoundation API. Raw dump: `docs/hardware/iphone18-2/formats-ios27.0.1.json`;
  readable summary: `docs/hardware/iphone18-2/formats.md` (generated by
  `perception/scripts/summarize_formats.py`).
* **Result**
  * Rear Ultra Wide: 1920x1080 up to 120 fps un-binned and up to 240 fps binned; 1280x720 up to
    240 fps binned; horizontal FOV 106.2 deg; minimum focus distance 20 mm; lens-position lock and
    custom exposure supported; minimum exposure 14-23 us.
  * High frame rates are **16:9 only**. The 4:3 Ultra Wide modes stop at 60 fps (for example
    1920x1440, 103.6 deg).
  * Rear Wide (main): 1080p up to 240 fps binned / 120 fps un-binned, 74.6 deg, minimum focus 200 mm.
  * Telephoto: minimum focus 1160 mm — useless at desk distances.
  * Front cameras: at most 120 fps (binned), minimum focus 200 mm.
  * Virtual multi-lens devices and the LiDAR depth camera: at most 60 fps; virtual devices do not
    allow lens lock or custom exposure.
  * Multi-camera capture is supported, but no format at or above 100 fps is multicam-capable.
* **Decision** The rear Ultra Wide at 1080p is the leading capture candidate (widest FOV, 2 cm focus,
  manual exposure). Whether to use 120 fps un-binned or 240 fps binned is open until sustained
  delivery, exposure/noise and thermal behaviour are measured (capture probe, needs camera permission).
* **Caveat** A format being advertised says nothing about sustained frame delivery, ISP latency or
  heat. Enumeration ran with camera authorisation "not determined".

## E-0004 — Core ML inference time on the iPhone: back-to-back versus at camera cadence

* **Date** 2026-12-04 · **Status** MEASURED · **Hardware** iPhone (thermal state nominal at start, fair by the end)
* **Question** How long do the palm detector and the landmark network take on the phone, on each
  compute unit, and does the answer change when calls are spaced like camera frames?
* **Method** `apps/ACProbe` `coreml` probe (`Sources/CoreMLBench.swift` at the first commit).
  Models: the FP16 `.mlpackage` pair shipped in the `fasthands` 0.4.0 wheel (converted Google
  weights), compiled for iOS 17. Input: a float32 `MLMultiArray`. For each model and compute unit:
  2000 back-to-back predictions ("saturated"), then 5 s at 60, 120 and 240 Hz with one or two
  consecutive predictions at the start of each tick and `nanosleep` for the rest of the period
  ("paced"). One output value is read per call. Raw: `docs/hardware/iphone18-2/raw/coreml-E0004-run1.jsonl`.
* **Result** (ms, P50 / P95 / P99; the 120 Hz rows; all rates are in the raw file). The two
  landmark Neural Engine rows are in reverse chronological order: "(repeat)" ran first.

| Model | Units | Saturated | 1 call per 120 Hz tick | 2 calls per 120 Hz tick |
|---|---|---|---|---|
| palm detector 192 | Neural Engine | 0.85 / 1.21 / 1.55 | 3.64 / 4.26 / 4.92 | 6.93 / 8.37 / 9.74 |
| palm detector 192 | all | 0.88 / 0.93 / 0.96 | 3.55 / 3.67 / 4.06 | 6.90 / 7.30 / 8.39 |
| palm detector 192 | GPU | 1.33 / 1.39 / 1.42 | 5.91 / 6.16 / 6.93 | 7.79 / 8.36 / 10.59 |
| palm detector 192 | CPU | 2.25 / 2.48 / 2.52 | 3.94 / 4.49 / 4.83 | 4.47 / 4.86 / 5.87 |
| landmarks 224 | Neural Engine | 0.37 / 0.43 / 0.62 | 1.66 / 2.06 / 2.74 | 3.32 / 3.76 / 4.90 |
| landmarks 224 | Neural Engine (repeat) | 0.38 / 0.42 / 0.44 | 1.64 / 2.05 / 2.88 | 3.27 / 3.62 / 4.42 |
| landmarks 224 | all | 0.37 / 0.58 / 0.89 | 1.66 / 2.04 / 2.44 | 3.52 / 7.87 / 9.14 |
| landmarks 224 | GPU | 1.02 / 1.06 / 1.09 | 4.82 / 6.53 / 12.82 | 8.37 / 9.44 / 10.35 |
| landmarks 224 | CPU | 2.17 / 2.30 / 2.45 | 3.94 / 4.54 / 6.93 | 4.33 / 4.50 / 5.47 |

* **Findings**
  1. Back to back, the Neural Engine runs the landmark network in **0.37 ms** and the detector in
     0.85 ms. These are the kind of figures that get published.
  2. At camera cadence the same calls take **about 4.3x longer**: 1.65 ms per landmark call and
     3.6 ms per detector call on the Neural Engine, at 60, 120 and 240 Hz alike. Two landmark calls
     in one tick cost 3.3 ms, i.e. the second call is just as slow as the first — it is not a
     one-off wake-up cost per burst.
  3. On the CPU the penalty depends on duty cycle (landmarks: 10.1 ms at 60 Hz, 3.9 ms at 120 Hz,
     2.3 ms at 240 Hz, against 2.2 ms saturated), and two calls per tick at 60 Hz finish *sooner*
     than one (6.5 ms vs 10.1 ms). That is the signature of CPU frequency / core-class scaling.
  4. The GPU path is worse than the CPU path when paced (4.8 ms P50, 12.8 ms P99 for one landmark
     call at 120 Hz) and has a 1.9-3.5 s first-prediction stall.
  5. Loading the detector for the Neural Engine took about 1 s the first time (on-device
     specialisation), 39-454 ms for the landmark model.
* **Interpretation** (HYPOTHESIS) The arithmetic is not the bottleneck; the round trip through a
  mostly idle system is. With work spaced out, the scheduler keeps cores slow or asleep, and every
  hand-off in a prediction (caller -> Core ML -> Neural Engine driver -> completion -> caller) pays a
  wake-up. Finding 3 shows the mechanism directly on the CPU path. The benchmark thread asked for
  user-interactive QoS through `Thread.qualityOfService` *after* the thread had started, which may
  not take effect, so the actual scheduling class in this run is unknown — a confound E-0006 removes.
* **Consequences**
  * Budget for two tracked hands at 120 Hz on this phone, as measured: 3.3 ms P50 / 4.9 ms P99 of
    landmark inference per frame, not 0.74 ms. Still inside the 8.33 ms frame period, but it is the
    largest known item in the on-device budget and it is mostly overhead.
  * The promising optimisations are therefore structural, not arithmetic: one batched call for two
    hands, real-time thread scheduling, keeping the path warm, fewer and cheaper hand-offs. Smaller
    networks, pruning or quantisation would attack a term that is already small. Tested in E-0006.
  * The Neural Engine remains the right unit (lowest and tightest), with the CPU as a credible
    fallback at high duty cycles; the GPU is ruled out for this workload.
* **Operational note** The console stream from the phone dropped twice (local-network transport)
  while the probe kept running; results are now pulled from the app's Documents directory instead.

## E-0005 — Our own conversion from the official model file; back-to-back vs paced on the Mac

* **Date** 2026-12-04 · **Status** MEASURED · **Hardware** Mac
* **Question** (a) Can we produce the Core ML models ourselves from Google's `.task` file, with
  variants, and prove they are the same network? (b) Is the idle-gap penalty of E-0004 specific
  to the phone?
* **Method** (a) `perception/scripts/convert_mediapipe.py`: `.task` (zip) -> TFLite flatbuffer ->
  graph spec -> PyTorch module -> `torch.jit.trace` -> `coremltools` ML Program. Each output is
  checked against the PyTorch module on CPU and Neural Engine, and the PyTorch module against the
  original TFLite model run by the LiteRT interpreter (`ai-edge-litert` 2.4.1). Options and results
  are recorded in `models/coreml/manifest.json`. (b) `perception/scripts/paced_coreml.py`, 2000
  back-to-back predictions then 4 s per cell; raw: `bench/results/E0005-paced-mac/paced.json`.
* **Result (a)** Variants built: `det_fp16_b1`, `lm_fp16_b1`, `lm_fp16_b2` (two hands in one call),
  `lm_fp16_b2_xy` (same without the world-landmark head), `lm_fp16_b1_img` (pixel-buffer input,
  scaling inside the model), `lm_fp32_b1`.
  * PyTorch vs original TFLite, random input: max abs difference 1.1e-4 px (landmarks and detector
    box regressors), 3e-5 (detector scores). The graph is exact to float rounding.
  * Core ML FP16 vs PyTorch, random input: landmarks up to 0.89 px of the 224 px crop on CPU and
    0.18 px on the Neural Engine; detector box regressors up to 0.97 px. FP32 Core ML: 1e-4 px.
    Random noise is a worst case for FP16; on real footage the end-to-end difference is the 0.44%
    of palm size measured in E-0002.
  * An FP32 model requested on "CPU and Neural Engine" silently runs on the CPU (its outputs match
    CPU FP32 to 1e-4): FP16 is a precondition for the Neural Engine, not an optimisation.
* **Result (b)** (ms, P50 / P95 / P99, 120 Hz rows)

| Model | Units | Saturated | 1 call, sleep | 2 calls, sleep | 1 call, spin | 2 calls, spin |
|---|---|---|---|---|---|---|
| landmarks, batch 1 | Neural Engine | 0.40 / 0.82 / 0.84 | 1.46 / 1.72 / 3.91 | 2.75 / 3.11 / 3.60 | 1.07 / 1.15 / 1.19 | 1.94 / 2.24 / 4.40 |
| landmarks, batch 2 | Neural Engine | 0.57 / 0.64 / 0.70 | 1.69 / 2.22 / 2.56 | - | 1.61 / 1.69 / 1.77 | - |
| palm detector | Neural Engine | 0.84 / 1.34 / 1.44 | 2.43 / 2.85 / 3.15 | - | 1.42 / 2.41 / 2.47 | - |
| landmarks, batch 1 | CPU | 3.38 / 3.59 / 3.75 | 3.50 / 4.29 / 4.81 | 6.79 / 7.20 / 8.12 | 3.42 / 3.69 / 3.87 | 6.74 / 7.09 / 7.36 |

* **Findings**
  1. The penalty is not an iPhone quirk: on the Mac a Neural Engine call costs 3-3.6x more when
     paced than back to back.
  2. On the Mac, keeping the calling core hot recovers only part of it (1.46 -> 1.07 ms for one
     call, 1.69 -> 1.61 ms for the batched call; 0.40 / 0.57 ms saturated), and the CPU-only path
     shows no paced penalty at the median. So here most of the cost sits in the Neural Engine round
     trip itself after an idle gap, not in CPU frequency scaling.
  3. Two hands in one batched call: 1.69 ms against 2.75 ms for two calls.
* **Result (c): our models and the batched call inside the full pipeline**
  (`configs/E0005b-own-models.yaml`, five clips, 5038 frames, `every_frame`, Neural Engine;
  `bench/results/E0005b-own-models/`)
  * Our converted detector + landmark models produce **bit-identical** tracking output to the
    models shipped in the `fasthands` wheel on all five clips (every landmark, world landmark and
    presence value equal; checked on the raw arrays, not only through the disagreement metric).
  * Routing two hands through one batch-2 call is also **bit-identical** to two batch-1 calls.
    Batching changes cost, not results.
  * Cost on the Mac for two tracked hands (landmark inference, P50): two calls 1.37-1.40 ms on every
    clip; one batched call 1.05-1.17 ms on four clips and **1.66 ms on `rubik-two-hands`**,
    reproduced in two re-runs. Per-frame data show the batched call is bimodal — about 1.05 ms or
    about 1.65 ms — and stays in one mode for hundreds of frames; the two-call path does not show
    this. Per-frame decode time (the gap between calls) is the same across clips (2.5-2.7 ms), so
    gap length alone does not explain it. **Unexplained.** The 0.6 ms step is the same size as the
    per-burst cost seen on the phone in E-0006, which suggests a Neural Engine power state, but
    that is a HYPOTHESIS. On the phone the batched call was faster in every measured regime.
  * One-hand frames get slower when a third model is in rotation (3.8 ms vs 2.5 ms on `rubik`):
    a model that has not run recently is slower on its next call.
* **Caveat** Python (`coremltools.predict`) adds per-call overhead; use the ratios, not the
  absolute values. The phone measurement is E-0006. Conclusions about batching must be confirmed
  inside the real capture loop on the phone (Q3) before the design is fixed.

## E-0006 — iPhone: what causes the paced penalty, and what recovers it

* **Date** 2026-12-04 · **Status** MEASURED · **Hardware** iPhone (thermal state fair throughout)
* **Question** E-0004 left three explanations open: the benchmark thread's scheduling class, CPU
  cores going cold between ticks, or the Neural Engine path itself going idle. Which is it, and
  does batching two hands help?
* **Method** `apps/ACProbe` `coreml:` probe with explicit matrix options (`Sources/CoreMLBench.swift`).
  Our own converted models (E-0005). Each measurement runs on a fresh pthread whose class is set
  with `pthread_set_qos_class_self_np` (utility / default / user-interactive) or Mach
  time-constraint ("real-time") policy; the class actually obtained is recorded
  (`qos_class_self`, `rt_policy_set`). The gap between ticks is spent either in `nanosleep` or
  busy-waiting ("spin"). 4 s per cell at 120 Hz unless stated. One variable changes per row.
  Raw: `docs/hardware/iphone18-2/raw/coreml-E0006-run-20261204T151229.jsonl`.
* **Result** (Neural Engine unless stated; ms, P50 / P95 / P99)

| Variable | Setting | Saturated | 1 call per tick | 2 calls per tick |
|---|---|---|---|---|
| Thread class (gap = sleep) | utility | 0.54 / 0.98 / 1.67 | 1.65 / 1.99 / 3.58 | 3.22 / 3.73 / 5.11 |
| | default | 0.37 / 0.41 / 0.43 | 1.57 / 1.69 / 2.00 | 3.12 / 3.31 / 3.90 |
| | user-interactive | 0.36 / 0.40 / 0.43 | 1.59 / 1.69 / 1.73 | 3.12 / 3.27 / 3.33 |
| | real-time | 0.36 / 0.39 / 0.41 | 1.49 / 1.58 / 1.62 | 2.99 / 3.14 / 3.20 |
| Gap (user-interactive) | sleep | | 1.59 / 1.69 / 1.73 | 3.12 / 3.27 / 3.33 |
| | spin | | 0.95 / 1.03 / 1.15 | 1.40 / 1.61 / 1.81 |
| Two hands (user-interactive, sleep) | 2 calls, batch 1 | 2 x 0.36 | | 3.12 / 3.27 / 3.33 |
| | 1 call, batch 2 | 0.55 / 0.59 / 0.62 | 2.15 / 2.22 / 2.24 | |
| Two hands (user-interactive, spin) | 1 call, batch 2 | | 0.98 / 1.05 / 1.09 | |
| Input type (user-interactive, sleep) | float32 array | 0.36 / 0.40 / 0.43 | 1.59 / 1.69 / 1.73 | 3.12 / 3.27 / 3.33 |
| | pixel buffer | 0.43 / 0.45 / 0.47 | 1.63 / 1.72 / 1.81 | 3.27 / 3.40 / 3.47 |
| Palm detector | sleep | 0.85 / 0.94 / 1.35 | 3.42 / 3.49 / 3.53 | |
| | spin | | 1.13 / 1.95 / 3.28 | |
| CPU only, landmarks | sleep | 2.28 / 2.48 / 2.59 | 3.51 / 4.43 / 4.51 | 4.29 / 4.45 / 5.75 |
| | spin | | 2.12 / 2.15 / 2.17 | 4.29 / 4.45 / 4.73 |

  Batch-2 at 60 / 120 / 240 Hz with sleep: 2.16 / 2.15 / 2.13 ms P50 — independent of cadence.
* **Findings**
  1. **Thread class is not the cause.** Default, user-interactive and real-time all sit at
     1.5-1.6 ms per call; real-time gains 6% and a slightly tighter tail. Only utility is worse
     (and misses ticks). The confound flagged in E-0004 is closed.
  2. **Two separate costs, both real.** With the calling core kept hot, the first call of a tick
     drops from 1.59 to 0.95 ms and the second costs about 0.5 ms, close to the 0.36 ms saturated
     figure. (**Correction, review 01:** this first read "0.45 ms (1.40 - 0.95)", which subtracts
     medians of two different cells; the mean second call in the two-call cell is about 0.52 ms.
     The decomposition below was then tested directly: E-0007 refuted the "cold calling core"
     part and E-0009 located the lever in the performance controller.) So: (i) about 0.6 ms per *burst* that survives a hot CPU — the
     Neural Engine path waking after an idle gap (HYPOTHESIS for the mechanism; the number is
     measured); (ii) about 0.6-1.1 ms per *call* that disappears when the CPU is hot — the CPU
     side of each call running on cold cores.
  3. **Batching two hands works**: one batch-2 call takes 2.15 ms where two calls take 3.12 ms
     (-31%) with a very tight tail (P99 2.24 ms). With a hot core it is 0.98 ms. (**Correction,
     review 01:** this read "at any cadence"; the two-call comparison was measured at 120 Hz only.)
  4. **Pixel-buffer input is not faster** than a float array (1.63 vs 1.59 ms): input conversion
     is not where the time goes.
  5. **The palm detector suffers most**: 0.85 ms saturated, 3.42 ms paced (4x); 1.13 ms with a hot
     core but with a long tail (P99 3.28 ms).
  6. **CPU-only inference follows the CPU**: 2.1 ms hot, 3.5 ms cold for one call.
* **Budget implied for two tracked hands at 120 Hz on this phone, inference only** (MEASURED cells):
  3.12 ms as two calls; **2.15 ms as one batched call**; 0.98 ms if the CPU side were hot. The
  frame period is 8.33 ms.
* **What this does not tell us** Whether the cores are in fact cold inside a live capture
  pipeline, where the camera stack and our own pre-processing keep the system busy. That is open
  question Q3 and needs camera permission. If they are warm there, the budget is nearer the "spin"
  rows without burning power; if not, the options are a short pre-frame spin, moving
  pre-processing onto the inference thread immediately before the call, or accepting 2.15 ms.
* **Decision** The on-device pipeline will use one batched landmark call for two hands (and the
  batch-1 model when only one hand is tracked). Real-time thread policy is kept for the tail, not
  the median. No arithmetic-level optimisation (INT8, pruning, smaller input) is pursued: the
  network's own cost is at most 0.36-0.55 ms of a 2.15 ms call.

## E-0007 — iPhone: does CPU work before the call, or a busy system, recover the paced penalty?

* **Date** 2026-12-04 · **Status** MEASURED · **Hardware** iPhone (thermal state nominal)
* **Question** E-0006 showed that busy-waiting through the whole gap halves the per-call cost. A
  real pipeline is not idle: it wakes on a frame, crops and converts, then predicts, while capture
  threads run. Is that enough to get the "hot" numbers without spinning?
* **Method** Same probe, real-time thread, 120 Hz, gap spent in `nanosleep`. Variable 1: busy CPU
  work of 0 / 0.25 / 0.5 / 1 / 2 ms on the inference thread immediately before the timed
  predictions (`prework`). Variable 2: one or two helper threads at default QoS, each busy 2 ms per
  8.33 ms period, out of phase (`load`). Raw:
  `docs/hardware/iphone18-2/raw/coreml-E0007-run-20261204T152628.jsonl`.
* **Result** (ms, P50 / P95 / P99)

| Model | Background load | Saturated | Paced, no pre-work | 0.5 ms pre-work | 1 ms | 2 ms |
|---|---|---|---|---|---|---|
| landmarks, batch 2 | none | 0.52 / 0.76 / 0.89 | 1.96 / 2.06 / 2.14 | 2.11 / 2.20 / 2.26 | 2.10 / 2.19 / 2.23 | 1.95 / 2.14 / 2.20 |
| landmarks, batch 1 | none | 0.37 / 0.39 / 0.40 | 1.32 / 1.40 / 1.42 | 1.31 / 1.36 / 1.39 | 1.34 / 1.39 / 1.43 | |
| landmarks, batch 1, two calls | none | | 2.52 / 2.68 / 3.00 | 2.57 / 2.98 / 3.17 | 2.55 / 2.68 / 2.72 | |
| palm detector | none | 0.89 / 0.92 / 1.31 | 3.20 / 3.27 / 3.33 | 3.23 / 3.37 / 3.47 | 3.25 / 3.44 / 3.49 | |
| landmarks, batch 2 | 1 helper thread | **1.87 / 2.05 / 2.20** | 1.90 / 2.06 / 2.21 | 1.92 / 2.10 / 2.32 | | |
| landmarks, batch 2 | 2 helper threads | **1.88 / 1.95 / 2.00** | 1.95 / 2.01 / 2.04 | 1.94 / 2.02 / 2.12 | | |
| palm detector | 2 helper threads | **2.02 / 2.13 / 2.32** | 3.27 / 3.32 / 3.35 | | | |

* **Findings**
  1. **Pre-work on the calling thread does nothing** (within 0.15 ms either way). The calling
     core's temperature is not the lever; E-0006's "hot core" gain came from the whole system being
     kept busy by a continuous spin.
  2. **With ordinary background activity, back-to-back prediction is as slow as paced prediction**
     (batch-2: 1.87 ms saturated vs 0.52 ms on an idle system). The sub-millisecond figures exist
     only when a tight loop is the sole activity on the device. They are a benchmark artefact, not
     a capability to design around.
  3. The paced numbers are stable under load: batch-2 stays at 1.90-1.95 ms P50 with P99 at most
     2.2 ms; the detector at 3.2-3.3 ms.
  4. At nominal thermal state the paced figures are slightly better than in E-0006 at "fair"
     (batch-2 1.96 vs 2.15 ms; batch-1 1.32 vs 1.49 ms): thermal state is worth about 10%.
* **Interpretation** (HYPOTHESIS) A prediction is a relay across several threads (caller, Core ML,
  the Neural Engine driver and back). Its latency is set by how quickly each of those wakes and on
  which class of core, not by the arithmetic and not by the caller alone. A tight loop on an idle
  phone keeps the whole relay on hot performance cores; anything else does not.
* **Consequences**
  * **Planning figure for landmark inference with two hands on this phone: about 2.0 ms P50,
    2.2-2.3 ms P99** per frame, as one batched call. This supersedes every sub-millisecond figure.
  * **The palm detector (3.2-3.4 ms) must not sit on the per-frame path at high frame rates.** At
    240 fps the period is 4.17 ms; detector plus landmarks would overrun it. The detector should run
    asynchronously on its own queue at a low rate and hand new ROIs to the tracker when it
    finishes. (Design consequence; not yet implemented.)
  * Further micro-optimisation of the call itself has little left to recover unless a different
    invocation path exists (E-0008 tries Core ML's specialisation hint).

## E-0008 — iPhone: Core ML "fast prediction" specialisation hint

* **Date** 2026-12-04 · **Status** MEASURED · **Hardware** iPhone (nominal)
* **Variable** `MLModelConfiguration.optimizationHints.specializationStrategy = .fastPrediction`
  (iOS 18+) versus default. Real-time thread, 120 Hz, sleep. Raw:
  `docs/hardware/iphone18-2/raw/coreml-E0008-run-20261204T152916.jsonl`.
* **Result** No effect: batch-2 landmarks 2.18-2.20 ms (hint) vs 2.23 ms (default); detector
  3.41 vs 3.42 ms; under background load 2.16 vs 2.23 ms. Load times unchanged.
* **Observation** The very first paced cell after app launch ran bimodally (P50 0.91 ms, P95
  2.11 ms) and every later cell at about 2.2 ms. Something about the system's state right after
  launch makes the same call twice as fast — which pointed at the performance controller (E-0009).
* **Decision** Hint not used.

## E-0009 — iPhone: telling the performance controller about the deadline (work interval)

* **Date** 2026-12-04 · **Status** MEASURED (isolated loop) · **Hardware** iPhone (nominal)
* **Question** If the cost of a paced prediction is set by how fast a mostly idle system wakes its
  cores, does declaring a deadline — the public mechanism real-time audio threads use — recover it?
* **Method** The inference thread joins an `os_workgroup` interval created with the public
  `AudioWorkIntervalCreate` API and brackets each tick's predictions with
  `os_workgroup_interval_start(now, now + deadline)` / `_finish` (`Sources/WorkInterval.c`). The
  join succeeded (result 0) and no start call failed in any run. One variable: the declared
  deadline. 120 Hz unless stated, gap spent in `nanosleep`, 4 s per cell. Raw:
  `coreml-E0009-run-20261204T153259.jsonl`, `coreml-E0009b-run-*.jsonl`.
* **Result** (ms, P50 / P95 / P99)

| Model | No work interval | 0.1 ms | 0.25 ms | 0.5 ms | 0.75 ms | 1 ms | 1.5 ms | 2 ms | 3-4 ms |
|---|---|---|---|---|---|---|---|---|---|
| landmarks, batch 2 | 2.06 / 2.15 / 2.20 | 1.13 / 1.21 / 1.50 | 1.10 / 1.18 / 1.25 | **1.09 / 1.17 / 1.28** | 1.25 / 1.40 / 1.49 | 1.27 / 1.88 / 1.96 | 1.85 / 1.91 / 1.97 | 1.91 / 2.03 / 2.06 | 2.13 / 2.26 / 2.32 |
| palm detector | 3.33 / 3.42 / 3.47 | | **1.21 / 1.75 / 2.40** | 2.31 / 2.56 / 2.64 | | 2.24 / 3.34 / 3.42 | | 3.33 / 3.39 / 3.42 | 3.38 / 3.47 / 3.51 |
| landmarks, batch 1 | 1.53 / 1.65 / 1.75 | | | 1.00 / 1.06 / 1.40 | | | | | |
| landmarks, batch 1, two calls | 3.01 / 3.15 / 3.25 | | | 1.50 / 1.98 / 2.09 | | | | | |

  Other conditions with a 0.5 or 1 ms deadline, batch-2: user-interactive thread 1.10 ms, default
  thread 1.10 ms (so real-time policy is not required); with a background helper thread 1.37 ms
  (1 ms deadline); at 60 / 240 Hz 1.37 / 1.39 ms (1 ms deadline).
* **Findings**
  1. **A declared deadline shorter than the work halves the cost**: batch-2 landmarks 2.06 -> 1.09
     ms P50 and 2.20 -> 1.28 ms P99; the detector 3.33 -> 1.21 ms P50.
  2. **The deadline must be tight to matter.** At 1.5 ms and above nothing changes; the controller
     reacts to deadlines the work is missing, not to the declaration itself.
  3. It works at default and user-interactive QoS, at 60-240 Hz, and with background activity.
* **Caveats** Isolated loop with synthetic input; 4 s cells run once in a fixed order; power cost
  not measured (a controller that raises performance draws more — needs an energy and thermal run
  over minutes); behaviour inside a capture pipeline measured separately (E-0011). Deliberately
  declaring a deadline that will be missed is using the API against its grain; it is public API
  but its policy could change between iOS releases.
* **Decision** Candidate for the on-device pipeline, conditional on E-0011 and a sustained
  energy/thermal measurement.

## E-0010 — iPhone: first sustained camera measurements

* **Date** 2026-12-04 · **Status** MEASURED (12 s runs; no long-duration thermal run yet) · **Hardware** iPhone (nominal), indoor room light
* **Question** Do the advertised high-frame-rate modes deliver, how regular are they, and how old
  is a frame when the app receives it?
* **Method** `apps/ACProbe` capture probe: `AVCaptureVideoDataOutput`, late frames discarded,
  delegate on a user-interactive queue, no preview, no recording, no image stored. Per frame:
  presentation timestamp (converted to the host clock) and host time at the callback. "Delivery" is
  callback minus presentation timestamp. Optional fixed-input batch-2 landmark prediction inside
  the callback (a control — it does not process the frame). Raw:
  `docs/hardware/iphone18-2/raw/capture-E0010-run-20261204T154037.jsonl`.
* **Result**

| Camera, format | Delivered | Interval P50 / P99 / max | Dropped | Delivery ms P50 / P95 / P99 (min) | Exposure, ISO |
|---|---|---|---|---|---|
| Ultra Wide 1080p, un-binned, 120 fps | 119.95 fps | 8.34 / 8.34 / 8.34 | 0 of 1442 | **19.3 / 19.8 / 20.0** (13.7) | 8.1 ms, 1199 |
| Ultra Wide 1080p, binned, 120 fps | 119.94 fps | 8.34 / 8.34 / 8.34 | 0 of 962 | **12.3 / 14.8 / 17.6** (6.9) | 8.1 ms, 749 |
| Ultra Wide 1080p, binned, 240 fps | 239.88 fps | 4.17 / 4.17 / 4.17 | 0 of 2885 | **11.1 / 12.6 / 13.2** (6.8) | 4.0 ms, 746 |
| Wide 1080p, un-binned, 120 fps | 119.95 fps | 8.34 / 8.34 / 8.34 | 0 of 962 | 16.5 / 18.7 / 19.0 (11.7) | 8.2 ms, 3074 |

  With a batch-2 landmark prediction inside the callback (fixed input):

| Mode | In-callback prediction ms P50 / P95 / P99 / max | Frame age after prediction ms P50 / P95 / P99 | Dropped |
|---|---|---|---|
| Ultra Wide un-binned 120 fps | 2.34 / 4.98 / 5.71 / 8.80 | 21.8 / 22.6 / 24.3 | 0 |
| Ultra Wide binned 240 fps | 2.40 / 5.49 / 5.79 / 8.76 | **14.0 / 16.4 / 16.8** | 6 of 2877 late |

* **Findings**
  1. **The modes are real and clean.** 120 and 240 fps are delivered at exactly the nominal
     cadence with no drops over 12 s. Research question C1 is closed for this phone.
  2. **Camera delivery is the largest single latency term so far: 11-19 ms** before the app sees
     a frame — several times the inference cost.
  3. **The binned format is 7 ms faster to deliver than the un-binned one at the same 120 fps**
     (12.3 vs 19.3 ms). Format choice is a first-order latency decision, not an image-quality detail.
  4. **240 fps mainly buys a shorter exposure and a newer frame, not a shorter pipeline**: delivery
     is 11.1 ms against 12.3 ms for the same format at 120 fps.
  5. **The camera does not warm the inference path.** Inside the capture callback the batched call
     costs 2.3-2.4 ms at the median — the "cold" figure from E-0006/7 — and its tail is much worse
     than in the isolated loop (P95 5.0-5.5 ms vs 2.1 ms). Q3 is answered: the penalty is real in
     a live pipeline.
  6. In room light the auto-exposure runs the shutter to the frame period at 120 fps (8.1 ms) —
     motion blur will be significant unless exposure is capped (Q12).
* **Caveats** Whether the presentation timestamp marks the start, middle or end of exposure is
  undocumented, so "delivery" is not sensor-to-app delay to better than about one exposure. The
  first run was made with the phone in a different position (optical axis 6 deg) from the rest
  (90 deg, lying flat), so scene brightness differs between rows. The wide camera's higher ISO is
  therefore not comparable. Twelve seconds says nothing about heat.
* **Consequences**
  * Leading capture candidate is now the **binned Ultra Wide 1080p format**, at 240 fps if the
    tracker and heat allow, 120 fps otherwise. Un-binned 120 fps is at a 7 ms disadvantage and
    needs an image-quality argument to stay in.
  * On-phone budget so far, 240 fps binned, measured pieces only: frame delivery 11 ms + landmark
    inference 2.3 ms (1.1 ms if E-0009 holds in the pipeline) = **about 13-14 ms from presentation
    timestamp to landmarks**, before crop/pre-processing, transport, the Mac and the display.
  * Inference must move off the capture callback onto its own thread with a deadline (E-0011).

## E-0011 — iPhone: inference in the live capture pipeline, on its own thread with a deadline

* **Date** 2026-12-04 · **Status** MEASURED (10 s runs, fixed-input control) · **Hardware** iPhone (nominal)
* **Question** Does E-0009's deadline gain survive inside a real 240 fps capture pipeline?
* **Method** Capture probe, Ultra Wide 1080p binned. The batch-2 landmark model is run either
  inside the capture callback, or on a dedicated real-time thread fed by a newest-frame mailbox
  (`thread=1`), optionally inside a work interval (`wi=<ms>`). The model input is a fixed tensor,
  so this isolates scheduling; it is not tracking. Raw:
  `docs/hardware/iphone18-2/raw/capture-E0011-run-20261204T154501.jsonl`.
* **Result** (ms)

| fps | Where inference runs | Camera delivery P50 | Inference P50 / P95 / P99 | Frame age when landmarks would exist P50 / P95 / P99 | Late frames |
|---|---|---|---|---|---|
| 240 | capture callback | 10.8 | 2.24 / 5.50 / 5.85 | 13.2 / 15.9 / 16.6 | 13 |
| 240 | dedicated thread | 10.6 | 2.19 / 5.63 / 5.89 | 13.3 / 15.8 / 16.3 | 0 |
| 240 | dedicated thread + 0.5 ms deadline | **8.8** | **1.08 / 1.51 / 2.10** | **10.2 / 13.3 / 14.3** | 6 |
| 240 | dedicated thread + 0.25 ms deadline | 8.8 | 1.08 / 1.50 / 2.38 | 10.2 / 13.4 / 14.2 | 1 |
| 120 | dedicated thread | 11.9 | 2.22 / 5.48 / 5.75 | 14.4 / 19.2 / 20.0 | 0 |
| 120 | dedicated thread + 0.5 ms deadline | 11.2 | 1.12 / 4.18 / 4.61 | 12.5 / 17.7 / 18.3 | 0 |
| 240 | palm detector, dedicated thread + 0.25 ms deadline | 10.3 | 1.53 / 4.80 / 5.79 | 12.1 / 14.6 / 16.2 | 0 |

* **Findings**
  1. A dedicated thread alone changes nothing; **the deadline is what helps**: inference 2.2 ->
     1.08 ms P50 and its P95 from 5.6 to 1.5 ms at 240 fps.
  2. **The whole capture path gets faster with it**: camera delivery drops from 10.7 to 8.8 ms.
     Net, landmarks would exist **10.2 ms (P50) / 14.3 ms (P99)** after the frame's timestamp,
     3 ms sooner than without.
  3. At 120 fps the median gain holds but the tail does not (P95 4.2 ms): with 8 ms between frames
     the system relaxes again. 240 fps is the better operating point for latency *and* stability.
* **Caveats** Fixed-input control: real crop/pre-processing and decode add to this. Energy and heat
  are unmeasured — the planned 10-minute run (E-0012) was started and then pre-empted by a
  recording session, so **there is no sustained-load result yet**.

## G0-0 — First footage from the target viewpoint (one short clip)

* **Date** 2026-12-04 · **Status** MEASURED, n = 1 clip · **Hardware** iPhone capture, trackers on the Mac
* **What it is** `data/captures/selftest`: 28 s (6703 frames) at 240 fps from the binned Ultra Wide,
  phone lying on the desk with the lens up (measured optical-axis elevation 89.6 deg), the project
  owner's right hand held above it, palm to the camera, following the spoken prompts: hold still,
  slow circles, fast side to side. Dim room, exposure capped at 4 ms, a bright window blind at the
  edge of the frame. Recorded while self-testing the capture path; not the full protocol.
* **Result** (`perception/configs/G0-target-geometry.yaml`, native 1080p, `every_frame`;
  `bench/results/G0-target-geometry/`)

| Tracker | Frames with the hand | Tracks | Gaps | Fingertip HF-noise proxy |
|---|---|---|---|---|
| MediaPipe, Core ML, Neural Engine (our models, batched) | 6702 / 6703 | 1 | 0 | 0.30% of palm (about 1 px) |
| MediaPipe, Core ML, CPU | 6702 / 6703 | 1 | 0 | 0.33% |
| MediaPipe Tasks (Google runtime) | 6702 / 6703 | 1 | 0 | 0.30% |
| Apple Vision | 6702 / 6703 (a second "hand" in 423 frames) | 2 | 0 | 0.39% |

  Self-disagreement Neural Engine vs CPU: 0.34% / 0.95% of palm (P50 / P95) — the stable regime.
  MediaPipe vs Apple Vision: 5.5% / 12.0%. On the contact sheet and the overlay video both
  skeletons sit on the hand throughout, including the fast segment.
* **What this does and does not show** From below, palm-up, in poor light, the pretrained model
  finds and follows an open hand without interruption. It says nothing yet about pinch, two
  hands, crossing, re-entry, the hand near the frame edge, or accuracy. The opening frames are
  nearly black (exposure had not settled), and the snapshot taken one second in shows a second
  hand at the right edge that MediaPipe never reported — edge truncation is the first failure
  candidate to examine in the full session.

## E-0012 — iPhone: ten minutes of capture plus inference (heat, battery, drift) — NO RESULT YET

* **Date** 2026-12-04 · **Status** ATTEMPTED THREE TIMES, NO RESULT
* **Question** Is the candidate configuration (Ultra Wide 240 fps binned, batch-2 landmark call on a
  dedicated thread with a 0.5 ms work-interval deadline) sustainable: thermal state, battery drop,
  and drift of delivery and inference time over ten minutes? And what does the deadline cost in
  heat compared with no deadline?
* **Instrumentation added** (`CaptureProbe.swift`): battery level and state and low-power mode at
  every thermal sample; per-30-second windows of camera delivery, inference time and frame age
  (`timeline`), computed after the run from per-inference timestamps.
* **What happened** Attempt 1 was pre-empted by a recording self-test. Attempt 2
  (`run-20261204T183120`, launched right after an unattended 30 s script test) lost its connection
  to the Mac a few minutes in: the phone was carried away from the desk. Whatever the app wrote is
  still on the phone; a run during which the phone was moved, pocketed or locked is not a valid
  thermal measurement and will not be reported as one.
  Attempt 3 (`run-20261204T193739`, both variants queued with device motion and a start snapshot
  logged so a moved phone could be detected) never started: the phone was locked and refused the
  launch. Nothing was measured.
* **To do** Repeat with the phone left on the desk for the whole run, once with `wi=0.5` and once
  without, starting each from thermal state "nominal". `PROBE_WAIT_POLLS` must cover the run length
  (the console stream dropping makes the polling start early).

## E-0013 — iPhone: the LED next to the cameras as fill light at 240 fps

* **Date** 2026-12-04 · **Status** MEASURED (function only), n = 3 runs of 3 s · **Hardware** iPhone 17 Pro Max
* **Why** At 240 fps the exposure cannot exceed 4.2 ms and the binned Ultra Wide format's ISO tops
  out near 750, so the first target-view clip (G0-0) is under-exposed in a dim room. The project
  owner asked whether the phone's own flash would help.
* **Method** `capture:...,fps=240,binned=1,seconds=3` with `torch=0`, `0.3`, `1.0` (new option:
  `AVCaptureDevice.setTorchModeOn(level:)` on the capture device after the session starts). Mean
  luma of a sparse grid of the Y plane is now logged for every frame. The scene was whatever was
  above the phone at the time (not controlled, no hand asked for). Raw:
  `docs/hardware/iphone18-2/raw/torch-check-run-20261204T182745.jsonl`.
* **Result**

| Torch level | Torch active | Delivered fps | Mean luma (0-255) | Exposure ms / ISO |
|---|---|---|---|---|
| off | – | 76.1 overall: 243 frames in 3.18 s with one 2.17 s gap; median interval 4.169 ms (finding 3) | 18.5 | 3.96 / 746 |
| 0.3 | yes, on the Ultra Wide device itself | 239.6 | 38.2 | 3.96 / 746 |
| 1.0 | yes | 238.9 | 80.0 | 3.26 / 906 |

* **Findings**
  1. The Ultra Wide camera reports a torch and it can be driven while capturing at 240 fps; cadence
     is unaffected.
  2. The image gets brighter with level. The amount is **not** a measurement of anything useful:
     the scene was uncontrolled, and the exposure/ISO pairs differ between runs.
  3. In the first capture after launch there was **one 2.17 s gap between frames** (243 frames in
     3.2 s; every other interval nominal). Not seen in E-0010/E-0011 or in the two captures that
     followed. Unexplained; every recording is now checked for gaps on import.
  4. ISO reached 906 in the third run, so "ISO tops out at 746" (G0-0) is not a hard ceiling of the
     format; what limits it is not understood yet.
* **Not measured** Flicker of the LED at 4 ms exposures (PWM), its heat and battery cost, the level
  the system allows when the phone is warm, glare for the user, and whether tracking is better
  with it. Takes `air-flash` and `air-room` in `docs/protocols/capture-session-01.md` answer the
  tracking question; per-frame luma answers the flicker one.

## H-1 — Harness corrections (no experiment; recorded because they affect what earlier numbers mean)

* **Date** 2026-12-04
* **Seeking in a recording returned the wrong frame.** `Recording.frames(start=k)` used
  `CAP_PROP_POS_FRAMES`, which on variable-frame-rate H.264 (every phone capture) lands a few
  frames off: asking for frame 3100 of `selftest` returned a frame that matched none of 3098-3111.
  Found by the labelling-tool work (Opus subagent), reproduced by me, fixed by decoding
  sequentially and discarding. **No stored result is affected**: the benchmark, contact sheets,
  overlay and Rerun logging all decode from frame 0; nothing called `frames` with a start.
* **Apple Vision: unrecognised joints.** The adapter stored joints that Vision returned with
  confidence 0 at whatever location Vision supplied (the known-issues note said "(0,0)"; in fact
  the locations are arbitrary but not at the origin). They are now NaN, and track assignment,
  model-to-model disagreement and the overlay tolerate missing joints. Share of joints affected in
  stored results: 0.05% on `selftest`, 0.2-2.6% on most E-0002 clips, 15.9% on
  `ghanaian-sign-alphabet`. E-0002's Vision rows were produced before this and are not
  regenerated (medians barely move at 1-2%; that clip's Vision numbers should not be quoted).
* **Restricted benchmark runs** (`--only-recording`, `--only-tracker`) used to overwrite
  `results.json` with the subset; they now merge into it and compare against trackers already on
  disk.

## G0-1 — The first target-view clip, segment by segment

* **Date** 2026-12-04 · **Status** MEASURED, n = 1 clip (the same 28 s as G0-0) · **Hardware** trackers on the Mac
* **Why** Review 01's main finding: the capture script's segments were never used, so the Gate-0
  questions could not be answered per behaviour. `aircontrol.metrics.segments` +
  `scripts/eval_segments.py` now evaluate every tracker inside every spoken segment against what the
  prompt asked for ("vs script"): hands asked for, repetitions asked for, open hand asked for.
* **Method** Windows start 2 s after each prompt (this clip predates action-window timing). All four
  trackers were re-run after the harness corrections (H-1); MediaPipe numbers are unchanged from
  G0-0. Full tables: `bench/results/G0-target-geometry/selftest/SEGMENTS.md`.
* **Result** (MediaPipe, Core ML, Neural Engine; one right hand asked for in every segment)

| Segment | Frames short of one hand | Gaps | Left/right flips | Palm speed P95 (hand sizes/s) | Hand size px (P5-P95) | Index-tip HF noise, % of palm | False pinches 2D / 3D |
|---|---|---|---|---|---|---|---|
| hover_still | 0 / 1199 | 0 | 0 | 0.53 | 302-351 | 0.22 | 0 / 0 |
| slow_move | 0 / 1438 | 0 | 19 | 2.57 | 253-320 | 0.32 | 0 / 0 |
| fast_move | 0 / 1198 | 0 | 20 | 10.78 | 313-360 | 0.47 | 0 / 0 |

* **Findings**
  1. **No dropout in any segment**, including side-to-side motion at 10.8 hand sizes per second
     (roughly 1 m/s for a 9 cm palm; about 15 px per frame at 240 fps). No false pinch with the hand
     open, at uncalibrated thresholds.
  2. **The left/right label is not stable in motion.** For one right hand, MediaPipe (all three
     runtimes) labels 7-8% of the frames in the moving segments "left", in runs up to 0.5 s; none
     while the hand is still. Apple Vision's label does not flip in these segments (it does during
     the countdown). The regenerated E-0002 report shows the same weakness on public footage: about
     50 flips per corpus minute for every MediaPipe runtime. Consequence: handedness must be a
     per-track estimate (ADR-0001 amendments; Q23). Not a reason to retrain.
  3. **"Hold still" was not still**: the fingertip wandered by 17.6% of the hand's size during
     `hover_still` (speed P95 0.53 hand sizes/s), so this clip gives no still-hand jitter figure;
     the 0.22% is the second-difference noise proxy only. The new script adds a braced-elbow segment.
  4. The hand filled a third of the image height (palm 300-360 px): it was close to the lens. The
     working range of distances is unmeasured (`height` segment in the new script).
* **Not covered** Pinch, drag, fist, rotation, re-entry, two hands, crossing: the clip does not
  contain them. Accuracy: no human labels yet (`scripts/label_tool.py` exists; its browser UI has
  not been exercised by a person).

## G0-2 — First full scripted take from the target viewpoint (`air-flash`)

* **Date** 2026-12-04 · **Status** MEASURED, n = 1 person, 1 take · **Hardware** iPhone 17 Pro Max capture, tracker on the Mac
* **What it is** `data/captures/air-flash`: 162 s, 38 924 frames at 239.65 fps (39 late frames dropped,
  longest interval 25 ms), binned Ultra Wide 1080p, phone on the desk lens-up (optical-axis
  elevation 89.6 deg, flat; the 79.9 deg first written here was a calculation error, see R-2), the phone's LED on at level 0.3 for the whole take, evening room light. The
  spoken `air` script, 15 action segments, each window timed from the end of its prompt. Exposure
  stayed at 3.955 ms and ISO at 746 throughout: auto exposure meters the whole frame, most of which
  is a dark ceiling, so it never backed off although the hand was brightly lit. Thermal state
  nominal throughout; battery reading unchanged at 60%.
* **Method** `apps/ACProbe/take.sh air-flash torch=0.3` (the 1.2 GB transfer over Wi-Fi broke once
  and was repeated); MediaPipe Hand Landmarker Full, our Core ML models, Neural Engine, every frame
  at native resolution; `scripts/eval_segments.py`; `scripts/luma_flicker.py`. Only this tracker has
  been run on the take so far. Tables: `bench/results/G0-target-geometry/air-flash/SEGMENTS.md`.
* **Result** ("short" = frames with fewer hands than the prompt asked for)

| Segment | Asked | Short | Gaps (longest) | Tracks | L/R flips | Notes |
|---|---|---|---|---|---|---|
| hover_still | 1 hand | 0 / 1199 | 0 | 1 | 0 | index-tip HF noise 0.12% of palm (palm 247 px: about 0.3 px); spread 2.6% |
| hover_braced | 1 | 0 / 1198 | 0 | 1 | 0 | spread 14.8%: the hand was repositioned, not a still reference |
| slow_move | 1 | 0 / 1440 | 0 | 1 | 18 | |
| fast_move | 1 | 0 / 1200 | 0 | 1 | 0 | palm speed P95 9.3 hand sizes/s |
| height | 1 | 58 / 1679 (3.5%) | 1 (242 ms) | 7 | 126 | palm 115 to 1070 px; hand lost for 242 ms when the palm fills the frame; **a phantom second hand in 421 frames (25%)** |
| pinch_slow | 1, 8 pinches | 0 / 2629 | 0 | 1 | 0 | 7 events after the prompt + 1 during it = **8 / 8** (see G0-3) |
| pinch_fast | 1, 10 pinches | 0 / 1200 | 0 | 1 | 0 | **10 / 10**; 180 of 264 threshold pairs reproduce 10 |
| pinch_drag | 1, 4 drags | 0 / 2399 | 0 | 1 | 0 | **4 / 4**; 132 of 264 threshold pairs reproduce 4 |
| fist | 1 | 0 / 1436 | 0 | 1 | 0 | a closed fist stays tracked |
| rotate_palm | 1 | 0 / 1919 | 0 | 2 | 4 | a phantom second hand in 14 frames (4 episodes, longest 42 ms) |
| exit_reenter | 3 exits | – | 3 (1742 ms) | 3 | 34 | 3 absences, 3 re-entries |
| two_hands | 2 | 0 / 1439 | 0 | 2 | 20 | |
| two_pinch | 2, 5 pinches each | 0 / 1438 | 0 | 2 | 0 | 4 events on each hand after the prompt + 1 during it = **5 / 5 on each hand** (see G0-3) |
| cross | 2 | 474 / 1440 (33%) | 1 (1976 ms) | 3 | 6 | one hand reported while the other is hidden behind it |
| natural | any | 0 / 2399 with no hand | 0 | 2 | 0 | |

* **Findings**
  1. **Continuity is not the problem from below.** No frame short of the asked hand count in any
     one-hand segment except the extreme close-up, including a closed fist, palm rotation and
     9 hand-sizes-per-second motion; two hands are both tracked for all of `two_hands` and
     `two_pinch`.
  2. **The pinch signal separates cleanly.** Thumb-tip to index-tip distance over hand size (2D):
     closed 0.07-0.16, open about 1.1. A two-threshold trigger reproduces the fast count (10/10)
     and the drag count (4/4) over a wide range of thresholds (enter 0.16-0.68 with leave
     0.60-0.90 reproduces slow = 7, fast = 10 and drag = 4 together; 411 pairs on a 0.02 grid).
  3. **A pinch held while the hand moves is noisier**: during the four drags the aperture rises to
     0.65-0.69 while the fingers are (by script) closed, medians 0.15-0.33. With the initial
     thresholds (0.22 / 0.32) the four drags came out as 17 events. Whether this is landmark error
     under motion blur (exposure was 4 ms) or the fingers really loosening is not known; a take
     with a short fixed exposure separates the two.
  4. **Thresholds frozen**: enter 0.30, leave 0.70 (`aircontrol.metrics.segments.PINCH_ENTER/LEAVE`),
     chosen on this take before any other take was evaluated. They are in-sample here.
  5. (**Superseded by G0-3, finding 3: the explanation below is wrong; the missing repetitions
     happened while the prompt was still being spoken.**) Two count mismatches are probably the
     script's, not the tracker's: `pinch_slow` shows
     seven regular events where eight were asked, in a window too short for eight at that pace;
     `two_pinch` shows four on each hand where five were asked, in 6 s. Not verified against the
     video frame by frame. The windows were lengthened for later takes (16 s and 10 s).
  6. **Known weaknesses reproduced**: left/right label flips in motion (18-20 per segment; 126 in
     the close-up, which includes the phantom's own label); loss of the hidden hand while crossing
     (expected from one viewpoint — what matters is identity after they separate, not yet
     analysed); loss for 242 ms when the palm fills the frame.
  6b. **A phantom second hand under the LED — found by the project owner on the overlay video, not
     by the report.** The first version of this entry read the seven tracks of `height` as
     fragmentation of the real hand. Three of them (and one in `rotate_palm`, one of three frames
     at the start of the take) are a second "hand" reported at a fixed place right of and above the
     real one (centre near x 1160-1200, y 555-585 of 1920x1080), about a third of its size (palm
     112-193 px against 290-390), always labelled "left", with presence up to 0.96 (median
     0.85-0.96; real hand 0.99). Position and timing match the hand's shadow on the ceiling in the
     sampled frames: a point light next to the lens casts a hard, hand-shaped shadow. It appears in
     2 of the 10 one-hand segments: 421 / 1679 frames of `height` (16 episodes, longest 613 ms) and
     14 / 1919 of `rotate_palm`; none in the other eight. The presence threshold cannot remove it.
     The evaluator computed "more hands than asked" but the report table did not show it; it does
     now. Whether it is specific to the LED is what take `air-room` tests.
  7. **The LED is steady at 240 fps**: no spectral line above 15 Hz larger than 0.07% of mean luma
     peak to peak (dim-room reference `selftest`: 0.03%). It lights the hand very well but
     unevenly: the hand nearer the LED saturates when close (2.3% of the image in one sampled
     frame), the far hand is much dimmer. Motion blur is still visible in fast motion because
     exposure never shortened.
* **Evaluator errors found and fixed with this take** A 0.5 s "reaction" trim removed a real first
  pinch (the person starts 0.34-0.38 s after the prompt ends): trim now 0. The one-dimensional
  threshold sweep (leave = enter + 0.10) could not represent a usable trigger: replaced by a grid
  over both thresholds.
* **Not established** Landmark accuracy (no human labels yet); behaviour without the LED (take
  `air-room`); any second person, skin tone, sleeve, ring or lighting; reacquisition delay (needs a
  second tracker or labels); on-device behaviour (this is the Mac running the phone's models).

## G0-3 — Same script without the LED (`air-room`), and what the pair of takes says

* **Date** 2026-12-04 · **Status** MEASURED, n = 1 person, 1 take per condition · **Hardware** as G0-2
* **What it is** `data/captures/air-room`: 177 s, 42 506 frames at 239.76 fps (23 late frames, longest
  interval 46 ms), same phone position (optical-axis elevation 89.6 deg; the 80.8 deg first written here was a calculation error, see R-2), same person, a few minutes
  after `air-flash`, LED off, the room's own evening light. Mean luma 21 / 255 against 66 with the
  LED; exposure 3.955 ms and ISO 746 in both, i.e. the camera has nothing left to give at 240 fps.
  The script had longer windows for the counted segments (16 / 7 / 12 / 8 / 10 s), otherwise identical.
  One variable changed (light); the order of takes and the person's practice are not controlled.
* **Result** (MediaPipe, Core ML, Neural Engine; thresholds frozen in G0-2; repetitions counted from
  the start of the spoken prompt, see findings)

| Segment | LED on: short of asked hands | LED off | LED on: extra hands | LED off | Index-tip HF noise % of palm, on / off | Pinch events got / asked, on | off |
|---|---|---|---|---|---|---|---|
| hover_still | 0 / 1199 | 0 / 1200 | 0 | 0 | 0.12 / 0.25 | | |
| hover_braced | 0 / 1198 | 0 / 1199 | 0 | 0 | 0.16 / 0.19 | | |
| slow_move | 0 / 1440 | 0 / 1439 | 0 | 0 | 0.19 / 0.39 | | |
| fast_move | 0 / 1200 | 0 / 1200 | 0 | 0 | 0.27 / 0.61 | | |
| height | 58 / 1679 (gap 242 ms) | 55 / 1679 (gap 229 ms) | 421 | 0 | 0.42 / 0.22 | | |
| pinch_slow | 0 / 2629 | 0 / 3839 | 0 | 6 single frames | 0.19 / 0.22 | 8 / 8 | 8 / 8 |
| pinch_fast | 0 / 1200 | 0 / 1679 | 0 | 0 | 0.33 / 0.32 | 10 / 10 | 10 / 10 |
| pinch_drag | 0 / 2399 | 0 / 2879 | 0 | 0 | 0.26 / 0.34 | 4 / 4 | 4 / 4 |
| fist | 0 / 1436 | 0 / 1919 | 0 | 0 | 0.21 / 0.27 | | |
| rotate_palm | 0 / 1919 | 174 / 1918 (gap 725 ms) | 14 | 0 | 0.30 / 0.45 | | |
| two_hands | 0 / 1439 | 349 / 1439 (24%; gaps to 955 ms) | 0 | 0 | 0.20 / 0.47 | | |
| two_pinch | 0 / 1438 | 0 / 2399 | 0 | 0 | 0.19 / 0.28 | 10 / 10 | 17 / 10 (3D: 12 / 10) |
| cross | 474 / 1440 | 597 / 1439 | 0 | 0 | 0.16 / 0.39 | | |

* **Findings**
  1. **One hand: the pretrained model is sufficient in both lights on this evidence.** No frame
     without the hand in still, slow, fast, pinch or fist segments in either take.
  2. **The click thresholds held out of sample.** Enter 0.30 / leave 0.70, frozen on `air-flash`,
     give 8/8, 10/10 and 4/4 on `air-room`; 130-203 of 264 threshold pairs reproduce each count
     there. Two-hand pinching is exact with the LED (10/10) and wrong without it (17 events for 10).
  3. **People start before the voice finishes.** The first repetition began 0.7-1.2 s before the
     end of the prompt in `pinch_slow`, `pinch_drag` and `two_pinch` of both takes. Counting from
     the end of the prompt produced "7 of 8" and "4 of 5"; G0-2's finding 5 ("the script's windows
     were too short") was a wrong explanation of a real mismatch. Repetitions are now counted from
     the start of the prompt (`t_count0`). This was the third error of the evaluator's windows in
     one day; each was found by looking at the signal, none by the tests.
  4. **Light buys noise and the second hand.** Without the LED, index-tip HF noise is about double
     (0.25 vs 0.12% of palm still; 0.61 vs 0.27% fast), one of two open hands is missing in 24% of
     frames, and a rotating palm is lost for 725 ms. Left/right flips rise from 20 to 98-114 in the
     two-hand segments.
  5. **The shadow phantom is the LED's.** 421 frames with it, 0 without (six isolated single-frame
     extra detections in `pinch_slow` instead). With the LED on it is separable by brightness:
     mean luma inside the landmark hull over mean luma in a ring around it is 0.66-0.88 (P5-P95)
     for the three shadow tracks and 1.3-2.4 for the lit hands in the same windows — except the
     real hand's own P5 of 0.78 in the close-up, where it covers the LED. A photometric check is
     therefore a candidate filter, not a finished one. (Scratch analysis, 3 windows, not in the repo.)
  6. **Edge-on palm is a model failure, independent of light.** With the LED on, the 14 "extra
     hand" frames of `rotate_palm` are not the shadow: the hand is seen edge-on, the main skeleton
     is stretched along the forearm with the wrist far down it, and a second skeleton sits on the
     same hand (contact sheet of frames 24849-24867). Without the LED the hand is lost for 725 ms
     at the same point. This is the first concrete candidate for the fine-tuning gate of
     ADR-0001 D4 ("systematic landmark errors from the from-below view"); it needs more than one
     person and one take before it is a decision.
  7. **A closing fist can read as a pinch**: with the LED on, two of the three fist closures cross
     the pinch thresholds (none without it). The click detector needs more than thumb-index
     distance (the other fingers' curl), or the interaction design must tolerate it.
  8. The close-up limit is the same in both lights (hand lost for about 0.23 s when the palm
     fills the frame, palm above roughly 1000 px): a geometry limit, not a light one.
  9. No flicker in either light (largest spectral line 0.08% of mean luma).
* **Decision this supports (working, n = 1)** Fine-tuning is not justified for one-hand pointing
  and clicking. Lighting is a product variable: the LED removes most of the two-hand and noise
  problems and adds a shadow that must be filtered. Next takes, one variable each from
  `air-flash`: short fixed exposure (blur and drag stability), lower LED level (saturation, glare),
  a second person.
* **Not established** As G0-2, plus: whether the differences between the takes are light or order
  (the second take is also the practised one); anything about accuracy.

## R-2 — Corrections after independent review 02 (no experiment)

* **Date** 2026-12-04 · **Status** CORRECTIONS · Review and triage: `docs/reviews/2026-12-04-review-02-*.md`
* **Phone elevation was mis-computed.** G0-2 and G0-3 reported 79.9 and 80.8 deg. The probe took the
  mean of the gravity vector over the whole take, which includes the phone being turned over and put
  down at the start, and applied `asin` to the z of that mean (norm 0.985, not 1). Per sample, from
  the stored motion data, after the first 2 s: median 89.58 deg (`air-flash`) and 89.57 deg
  (`air-room`), range 89.54-89.74 in both. The phone lay flat and stayed where it was put. The probe
  now reports median, minimum and maximum of the per-sample elevation after 2 s.
* **Numbers in G0-2 that no longer match the stored results** (they were written before the windows
  were changed to count from the start of the prompt; values below are from the current
  `segments.json`): `hover_still` / `hover_braced` index-tip spread 3.0% / 16.0% of palm (was 2.6 /
  14.8); `fast_move` speed P95 9.1 hand sizes/s (was 9.3); `pinch_drag` threshold pairs reproducing
  the count 129 of 264 (was 132); `exit_reenter` longest absence 2,409 ms (1,742 ms was the median
  of the three). Left/right flips, flash to room, per segment: `two_hands` 20 to 98, `two_pinch`
  0 to 114, `cross` 6 to 39 (G0-3 wrote "20 to 98-114").
* **Conclusions of G0-2 / G0-3 as they now stand**
  1. Training stays deferred; **adequacy of the pretrained model is not claimed.** There is no
     labelled pointing error, no click error rate and no product threshold to compare with.
  2. "The thresholds held out of sample" only in this sense: at 0.30 / 0.70 the second take gave 8,
     10 and 4 events for 8, 10 and 4 asked. Same person; script timing changed between the takes; the
     counting rule (count from the start of the prompt) was changed after both takes had been seen.
  3. The shadow under the LED is a plausible explanation of the extra hand in flash `height`, seen by
     one observer on contact sheets; not established.
  4. Edge-on palm: an orientation-associated failure candidate. "Independent of light" is struck:
     the two takes show different outcomes at that pose (duplicate skeleton vs 725 ms loss).
  5. The noise and second-hand differences between the takes are measurements within each take. Pace
     (`slow_move` P95 5.1 vs 2.6 hand sizes/s), hand size, window lengths and order also differed,
     so they are not attributed to light alone.
  6. The "same close-up limit, about 1000 px" is struck: hand size is not known while the hand is
     lost (flash P95 1,063 px includes the extra hands; room P95 is 373 px). Flicker: no narrow
     spectral line above 0.08% of mean luma in the whole-frame average above 15 Hz; nothing is
     claimed about modulation at the hand or inside a frame.
* **Data-safety fix** `take.sh` could delete a local take on a retry if its `.pulled` marker was
  missing. Pulls now land in a staging folder, are checked and renamed; nothing in a take's folder
  is deleted.

## S-1 — The Swift tracker on real frames, under the same benchmark as the Python reference

* **Date** 2026-12-04 · **Status** MEASURED (Mac; the phone has not run this code) · **Hardware** the Mac
* **What it is** `swift/ACTrackingCore`: `ACTrackingCore` (logic), `ACTracking` (bilinear crops from
  RGB / BGRA / NV12, Core ML calls, the per-frame sequence), driven frame by frame by the benchmark
  through `actrack-replay` (`swift_replay` tracker type). Unlike the fixture tests, the Swift tracker
  is **self-fed**: its own crops, its own model outputs, its own regions of interest for the next
  frame. Trackers `swift-cpu` (CPU only, batch-1 landmarks) and `swift-ane` (CPU + Neural Engine,
  batch-2 landmarks when two hands are tracked), against `mp-coreml-cpu` / `mp-coreml-ane`.
* **Two defects found by running it, neither visible to the fixture tests**
  1. *Process died after a few thousand predictions* ("Failed to allocate memory IOSurface object"):
     Core ML returns autoreleased, IOSurface-backed arrays and a command-line or capture thread never
     drains a pool. Each prediction now runs in its own autorelease pool. The phone's inference
     thread needs the same.
  2. *No hand found on the Neural Engine (0 of 6,702 frames) while the CPU run matched the reference.*
     On the Neural Engine the output arrays are row-padded: measured strides `[64512, 32, 1]` for the
     detector's `[1, 2016, 18]` boxes and `[64, 1]` for the two-hand landmarks `[2, 63]`. They were
     read as dense. Outputs are now copied honouring `strides`. Python never showed this because
     coremltools converts to dense arrays itself. **This would have been the first failure on the
     phone.**
* **Result after the fixes** (disagreement = distance between matched landmarks, % of palm size)

  | Clip | Pair | Frames | Same hand count | P50 | P95 | P99 |
  |---|---|---|---|---|---|---|
  | `selftest` | Python CPU vs Swift CPU | 6,703 | 100% | 0.27 | 0.84 | 1.75 |
  | `selftest` | Python NE vs Swift NE | 6,703 | 100% | 0.16 | 0.69 | 1.64 |
  | `selftest` | Python NE vs Python CPU (same code, two runtimes) | 6,703 | 100% | 0.34 | 0.95 | 1.90 |
  | `air-flash` | Python NE vs Swift NE | 38,924 | 99.941% (23 frames differ) | 0.10 | 0.49 | 2.16 |
  | `air-room` | Python NE vs Swift NE | 42,506 | 99.534% (198 frames differ) | 0.19 | 0.81 | 1.95 |

  The Swift-vs-Python difference is no larger than the difference between two runtimes of the same
  Python code. On `air-flash` the 23 frames with a different hand count are 9 episodes of at most 5
  frames, all inside passages already known to be unstable (`height` 45-49 s, `rotate_palm` 103.8 s,
  the exit at 108.9 s). The interaction engine (I-1) gives the same pinch counts in every segment
  from either tracker's output, with event durations within one frame of each other.
  On `air-room` the 198 frames are 10 episodes, the longest 174 frames (0.73 s) at 138.7 s, in the
  two-hand passage where the second hand is marginal in the dark: there the two implementations
  pick it up at different moments. The one-hand segments give identical events from either output
  (8, 10, 4). **The two-hand segments do not**: from the Swift tracker's output the engine reports
  one 92 ms pinch in `two_hands` (none asked) and 11 for 10 in `two_pinch` (one 88 ms extra), where
  the Python tracker's output gave 0 and 10. Two equally valid runs of the same model disagree at
  the event level in dark two-hand use: the "exact" in-sample result of I-1 for that segment was
  within the noise of the tracker, not a property of the rules.
  Not bit-identical, by design: the Swift crop is a float bilinear sampler, the reference's is
  OpenCV's fixed-point one.
* **Timing on the Mac** (median per frame, `selftest`, one hand): Swift NE total 4.19 ms = detector
  2.43 + landmarks 0.91 + crops 0.84 + logic 0.01; Python NE 4.36 ms. The Swift crops (0.31 ms
  detector, 0.53 ms landmarks) are slower than OpenCV's (0.15 and 0.22 ms): plain scalar code, the
  first thing to optimise if the phone's budget needs it. Mac numbers say nothing about the phone.
* **Workload note** With one hand in view and two allowed, the detector runs on every frame looking
  for a second hand: 74% of `air-flash` frames and 78% of `air-room` frames. The phone's common
  per-frame cost is therefore detector + landmarks, not landmarks alone, unless the detector is run
  less often while one hand is tracked (`fillInterval`) or off the frame's critical path.
* **Not established** Anything on the phone; the NV12 crop path (tests being written).

## I-1 — The interaction engine (product code) on the two takes

* **Date** 2026-12-04 · **Status** MEASURED "vs script", **in-sample** (rules written after looking at these two takes), n = 1 person
* **What it is** `swift/ACTrackingCore/Sources/ACInteraction`: what the Mac does with the packet stream.
  Hand identity by nearest palm centre; pointer = palm centre through a One Euro filter; pinch =
  thumb-tip to index-tip distance over palm size with the frozen thresholds (enter 0.30, leave 0.70);
  left/right per identity from accumulated evidence; a two-hand gesture while both hands pinch. The
  trigger runs **continuously over the whole take** and emits timestamped start/end per identity
  (`acrec-stats`); `perception/scripts/eval_interaction.py` assigns each event to the spoken segment
  in which it starts. Input: the stored `mp-coreml-ane` result of each take exported as a packet
  stream (`export_tracks.py`).
* **Result: thresholds alone are not a usable click.** Events outside the asked counts:

  | Variant | `air-flash` | `air-room` |
  |---|---|---|
  | Thresholds only | `fist` 2 / 0, `exit_reenter` 1 / 0 | `pinch_slow` 10 / 8, `two_pinch` 17 / 10 |
  | All rules | none | none |
  | All rules, without the fist rule | `fist` 2 / 0 | none |
  | … without arming **and** duplicate suppression (either one alone is enough) | none | `pinch_slow` 10 / 8 |
  | … without the release hold | none | `two_pinch` 17 / 10 |
  | … without the in-view rule | `exit_reenter` 1 / 0 | none |

  With all rules both takes give exactly the asked count in the four pinch segments (8, 10, 4 and
  5 + 5) and no pinch in the ten segments where none was asked. `natural` gives 5 and 9 (nothing to
  compare with). **Caveat found the same day (S-1):** fed with the Swift tracker's output of the
  dark take instead of the Python tracker's, the same rules give one false pinch in `two_hands` and
  11 / 10 in `two_pinch`. Dark, two hands: the result depends on which run of the tracker is used.
* **The rules, each for a failure seen on the footage**
  1. *Fist*: no pinch starts while none of the middle, ring and little fingers is extended.
  2. *Arming*: a hand must have been seen open before its first pinch. *Duplicate*: two reported
     hands closer than half a hand size are one hand; the newcomer is dropped. Cause: in room light
     the tracker twice reported a second skeleton on the pinching hand for about 0.2 s.
  3. *Release hold*: the pinch ends at once above 0.95, otherwise after 35 ms above 0.70. Cause: in
     room light with two hands the thumb/index estimate is bistable while closing (0.28, 0.33, 0.45,
     … then a 67 ms plateau at 0.74-0.78 before settling at 0.12), which split one pinch in two or
     three. Cost: up to 35 ms on a slow, marginal release.
  4. *In view*: no pinch starts while the palm centre or a pinching fingertip is outside the image.
     Cause: a hand leaving through the bottom edge collapsed (palm estimate 292 to 175 px in 90 ms).
* **Pointer filter** (`tune_cursor_filter.py`, palm centre, image heights as the unit). The first
  setting written (1.2 Hz, beta 0.015) lagged 87-113 ms behind the unfiltered pointer. At 1.0 Hz /
  beta 20: free-hover tremble 0.21 px RMS with the LED (unfiltered 0.47) and 1.1 px in room light
  (1.6); distance to the unfiltered pointer 4.5 px RMS in the slow move and 13 px in the fast one.
  *(Corrected after review 03: this first went on "about 5 ms at those speeds". No delay was
  computed; the distances mix smoothing, turns and tracker noise, and the lag figures here come from
  correlating frame-to-frame differences, which can read zero while the pointer visibly trails a
  turn. The pointer's latency is unmeasured.)* The filter removes a third to a half of the pointer's path length
  over a whole take (0.67 flash, 0.50 room).
* **What the pointer should be, and where a click lands** On the in-place pinches (`pinch_slow`,
  `pinch_fast`, both takes, 36 pinches) the largest movement from 150 ms before the click to 100 ms
  after it was, at the median: palm centre 11-22 px of a 1080-line image (3.5-7% of a palm); index
  knuckle 13-35 px; thumb-index midpoint 42-60 px (13-19%); index tip 82-172 px (26-57%). The
  pointer is therefore the palm centre, never a fingertip. Even so the palm centre drifts 8-16 px
  while the fingers close (over about 250 ms in a slow pinch, 100 ms in a fast one), so the engine
  also reports a *press point*: the pointer on the latest frame, at most 0.35 s back, on which the
  hand was still within 5% of its widest aperture; a dragged object follows the press point plus the
  pointer's movement since the pinch began. No target was involved: whether clicks land better is
  for the pointing game to measure.
* **Left/right** per identity: 13 turns over all identities in flash and 5 in room, against 194
  label flips per 3.9 minutes for the raw label on the public corpus. The wrong label lasts 2
  frames at the median but 0.2-0.3 s in ordinary runs and 1 s once, so the estimate needs about a
  second of steady contradiction to turn. The exported stream carries 0.9 / 0.1 instead of the raw
  score (not stored), so the gain is not calibrated.
* **Frozen as of this entry** (interaction rule v1): thresholds 0.30 / 0.70, the four rules with the
  values above, event assigned to the segment in which it starts, windows from the start of the
  prompt. The next take is the first one these have not seen.
* **Not established** Any accuracy: no one has marked when the fingers touched. That the rules
  generalise to another person, pace or light. The cost of each rule in missed real clicks under
  conditions not in the script (for example a pinch made with the other fingers curled is refused
  by the fist rule). Pointer lag against a true hand position.

## M-1 — Survey of alternative hand models (desk research, nothing run)

* **Date** 2026-12-04 · **Status** DESK RESEARCH by a delegated agent; sources cited, **nothing downloaded, converted or measured**; not independently re-checked · `docs/research/model-survey-2026-12.md`
* **Question** Did the project lock onto the first model it found? (The baseline, MediaPipe Hand
  Landmarker Full, is the model all five of the owner's research reports discuss; EgoHand, the
  NVIDIA model, was assessed separately and is a 883M-parameter server model.)
* **Reported** No open model from 2023-2026 was found that has commercially usable weights *and*
  training data at anything near the baseline's size; the stronger open hand models are trained on
  non-commercial data, depend on MANO, or ship non-commercial weights. ARKit hand tracking is
  visionOS-only. Three things worth measuring here: Apple Vision hand pose **on the iPhone** under
  the current OS (Apple announced a smaller, faster replacement model in 2025; the 12 ms in ADR-0001
  is a Mac number); RTMPose-m Hand5 as an internal comparator only (7x the landmark network's
  parameters; its weights cannot ship) to learn whether capacity fixes edge-on palms; SAM 3D Body
  as a second offline teacher beside EgoHand.
* **Flagged for the documents, not yet acted on** EgoHand's data lineage may include non-commercial
  sets through its SAM 3D Body backbone (for counsel, with licensing questions 3/4); the handedness
  note in `synthesis.md` C7 is out of date with MediaPipe's own documentation; a 2026 paper's
  palm-edge cross-product as a cheap edge-on gate; a patent on velocity-gated pinch filtering to
  show counsel before the click logic is final. Open questions Q28-Q31.
* **Decision this supports** Keep the baseline; put effort into the tracking and interaction logic
  (I-1) and, if labelled evidence demands it, fine-tuning on from-below footage — not a model switch.

## G0-4 — Apple Vision hand pose on the two takes, beside the baseline

* **Date** 2026-12-04 · **Status** MEASURED on the Mac (Vision's model version on this OS not identified), "vs script" and tracker-vs-tracker, n = 1 person
* **What it is** `apple-vision` (stateless, every frame, two hands) on `air-flash` and `air-room`,
  same frames as `mp-coreml-ane`; per-segment tables in each take's `SEGMENTS.md`.
* **Where Vision did better**
  * *Hand coming back into view*: Vision reports the returning hand first in all six returns; the
    baseline follows 125 ms later at the median with the LED (max 133) and 54 ms later in room
    light (max 92). *(Narrowed after review 03.)* This is which tracker reports something first
    after an absence; when the hand was really visible, whether Vision's early reports are the
    right hand, and how much of the palm each needs are unlabelled.
  * *Close to the camera, LED on* (`height`): 11 frames without the hand and 11 with an extra one,
    against 58 and 421 for the baseline: almost no shadow phantom and a shorter loss.
* **Where Vision did worse**
  * *Noise*: index-tip HF noise is higher in every segment of both takes (still hand 0.17 vs 0.12%
    of palm with the LED, 0.41 vs 0.25 in room light).
  * *Room light*: more frames short of the hands asked for in `slow_move` (43 vs 0), `fast_move`
    (41 vs 0), `rotate_palm` (444 vs 174) and `two_hands` (533 vs 349 frames with one hand instead
    of two — not frames with no hand; Vision's longest such stretch there is 417 ms against the
    baseline's 955 ms, so "worse" depends on whether total or longest matters).
  * *Cost*: 9.5 / 9.7 ms per frame at the median on these two takes against 3.7 / 4.3 ms for the
    baseline, same frames, this Mac *(corrected after review 03: this line first quoted 12 ms
    against 2.2 ms, which is E-0002 on another corpus)*; nothing measured on the phone.
* **Neither** resolves crossing hands (about a third of `cross` frames short for both).
* The two trackers place the fingertips 8-13% of a palm apart at the median. Which is right, and
  whether the cause is a different joint definition, is not established without labels; that the
  thresholds transfer is untested (both give 8, 10, 4 on the one-hand pinch segments).
* **Reading** Not a replacement (noise, cost, stateless), but the two fail in different places.
  Vision as a re-acquisition aid beside the baseline, and its behaviour on the iPhone under the
  current OS, are worth one measurement each (open question Q28).
* **Not established** Which of the two is right where they disagree; anything on the phone.

## F-1 — Would 120 fps track as well as 240? Simulated from the two 240 fps takes

* **Date** 2026-12-04 · **Status** SIMULATION from recorded, compressed footage (not a 120 fps capture), n = 1 person · `perception/scripts/sim_frame_rate.py`, results `bench/results/S120-frame-rate-sim/`
* **Question** (the owner's) Why 240 fps and not 120, which gives the sensor twice the light per frame?
* **Method** The same tracker (`mp-coreml-ane`) on three half-rate views of each take: `drop` (every
  second frame: 120 fps, the same 4 ms exposure — isolates the rate), `mean` (pairs averaged: about
  8 ms of light at the same brightness, i.e. the gain halved — isolates the exposure), `sum` (pairs
  added and clipped: 8 ms at the same gain, twice as bright). Per-segment evaluation as G0-2.
* **Result**
  1. **Rate alone (240 vs `drop`) changed no one-hand count; it did change two-hand ones in room
     light.** No one-hand segment gained a dropout in either take; gaps have about the same length
     in milliseconds; one-hand pinch counts are identical (8, 10, 4 in both takes; two-hand 10 with
     the LED). In room light `two_hands` gained **2 unasked click events** under `drop` (0 at 240,
     0 under `mean`) and `two_pinch` gave 16 for 10 asked against 17 (15 under `mean`) — all with
     the older per-segment scorer. *(Corrected after review 03: this item first read "changed
     nothing that was counted".)* With one hand the tracker follows as well with half the frames,
     at the speeds in these takes (up to 9 hand sizes/s).
  2. **Twice the exposure at the same brightness (`drop` vs `mean`)**: with the LED, index-tip HF
     noise is 5-15% lower in every segment, including the fast ones; nothing else changes. In room
     light it is mixed: lower noise when still or slow (0.30 to 0.27, 0.41 to 0.36 in the pinches),
     the rotating palm is no longer lost (88 frames short to 0) and the second hand is found more
     often (179 to 115 short), but the fast move gets noisier (0.77 to 0.87) and crossing hands and
     free pointing get worse (297 to 444 short; a new 225 ms gap).
  3. **Twice as bright (`sum`)** cannot be judged from this footage. With the LED the hand clips to
     white and everything degrades (clicks 13 / 8, 16 / 10, 6 / 4): a reminder that with the LED on
     the exposure has to be *limited*, since auto exposure meters the dark ceiling. In room light
     the split two-hand pinches disappear (10 / 10) but the rotating palm is lost for 3.9 s; doubling
     a dark, compressed image also doubles its compression artefacts, so neither direction is trusted.
* **Not comparable across rates** The HF-noise figure (second differences between consecutive
  frames) is larger at 120 fps for the same track; it is only compared between `drop`, `mean` and
  `sum`.
* **Reading** *(rewritten after review 03)* On these two takes, one-hand tracking did not need 240
  fps; two hands in room light is not settled either way. What 240 buys in time is **small against
  the same binned format at 120**: a frame period of 4.2 ms instead of 8.3 (2.1 ms less sampling
  delay on average, 4.2 ms at worst) plus 1.2 ms of camera delivery (E-0010: 11.1 ms against
  12.3 ms, both binned) — about 3 ms at the median, under uniformly timed motion. The "7 ms" this
  entry first quoted is E-0010's difference between the un-binned and the binned format at the
  same 120 fps: a format effect, not a rate effect, and the entry was wrong to count it for 240.
  So the choice between binned 240 and binned 120 is about 3 ms of latency against twice the light
  per frame and half the frames to process, and this simulation cannot decide it. 240 fps binned
  stays the *working* mode, not a conclusion; the comparison that decides is a real take at binned
  120 and binned 240 under matched light and motion.
* **Limits** Frames were compressed (and gamma-encoded, denoised) before being combined; two 4 ms
  exposures 4.2 ms apart are not one 8 ms exposure; `drop` keeps one sampling phase only; the
  scorer's 30-observation minimum for a track is twice as long in time at half the rate. The
  phone's binned 120 fps format exists and its delivery was measured (E-0010); no tracking was run
  on it.

## N-1 — Camera-buffer (NV12) crops and the wire to the Mac, checked on the Mac

* **Date** 2026-12-04 · **Status** MEASURED on the Mac by a delegated agent, tests re-run by the owner of this ledger (all pass); **nothing here has run on a phone**
* **NV12 crop path** (`ACTracking.FrameCropper`, what the phone will feed from camera buffers).
  Tests build the four colour formats (BT.601 / BT.709, full / video range) with different row
  padding per plane and odd sizes, and compare against an independent double-precision model of
  the sampling: every format, 5 images, 14 crops, both border rules agree within 1/255.
  Two defects were found and fixed: with the constant-zero border a pixel straddling the image edge
  was taken as wholly inside or wholly outside (up to 108/255 too bright or tinted — this is the
  detector's letterbox crop); with the replicate border the last chroma sample was repeated beyond
  the right and bottom edges instead of the edge pixel's colour.
  Chroma is sampled bilinearly, centred on each 2x2 block (an assumption: the phone logs the
  siting its buffers declare but does not use it). The colour matrix is read from the **first**
  buffer of a run and kept; anything that is not BT.601 is treated as BT.709 *(corrected after
  review 03: this first said "read from each buffer")*. To be checked on first run.
* **Whole tracker, decoder buffers vs RGB, real frames of `air-flash`** (agent's figures; the test
  that asserts them passes here): identical hand counts on every frame; mean landmark distance
  0.62 px with one hand and 0.63 / 0.86 px with two.
* **Crop cost on the Mac, release build, from a 1920x1080 frame**: 0.81 ms for the landmark crop,
  0.58 ms for the detector crop. On the phone this plus two networks must fit in 4.17 ms; the
  crop is plain scalar code and is the first candidate for optimisation. Not measured on the phone.
* **Wire** (`ACWire`, `acwire-send --selfcheck`, loopback, run here): 360 of 360 hand packets
  received in order and intact at 237 packets/s, 90 of 90 time probes answered, clock offset
  0.35 microseconds at the smallest round trip (111 microseconds), previews intact. The sender's
  network code is the same file the phone app compiles.
* **Phone stream mode** (`apps/ACProbe/Sources/StreamProbe.swift`, `stream.sh`): on-device tracking
  of every frame on the deadline thread, hand packets and 15 previews/s to the Mac found by
  Bonjour, time-probe replies, per-second statistics. **It builds for the device and has never
  run on one.** First run needs the phone unlocked and the Local Network prompt accepted.
* **Not established** Everything on the phone: that the pipeline fits the frame period, heat,
  the clock mapping, Wi-Fi loss and delay, the colour format of the real buffers.

## D-1 — How often must the detector look for a second hand? (both takes)

* **Date** 2026-12-04 · **Status** MEASURED on the Mac while other jobs were running (timings indicative only), n = 1 person · open question Q32
* **Question** With one hand tracked and two allowed, the detector runs on every frame (S-1). What is
  lost if it looks for the second hand only every 4th or 8th frame (`fill_interval`)? Searching for
  the *first* hand stays every frame in all variants.
* **Result** (`mp-coreml-ane`, `-fill4`, `-fill8`; per-segment evaluation as G0-2)

  | | every frame | every 4th | every 8th |
  |---|---|---|---|
  | Detector ran on (flash / room) | 74% / 78% of frames | 24% / 25% | 16% / 15% |
  | Median tracker time per frame, Mac (flash / room) | 3.7 / 4.3 ms | 2.4 / 1.7 ms | 1.9 / 1.6 ms |
  | One-hand segments, both takes | — | identical: no frame short, same pinch counts | identical |
  | Flash `height`, frames with the shadow phantom | 421 | 395 | 359 |
  | Flash `rotate_palm`, frames with a duplicate skeleton | 14 | 12 | 0 |
  | Flash two-hand segments (`two_hands`, `two_pinch`, `cross`) | 0 / 0 / 474 short | 0 / 0 / 477 | 0 / 0 / 481 |
  | Room `two_hands`, frames short | 349 | 355 | 379 |
  | Room `cross`, frames short (longest gap) | 597 (1.27 s) | 896 (2.46 s) | 896 (2.46 s) |
  | Room `natural`, frames without a hand | 0 | 58 (242 ms) | 58 (242 ms) |

  A hand coming back into an empty view is found at the same moment in all three (the search for a
  first hand is unchanged).
* **Reading** With the LED on, looking for the second hand every 4th or 8th frame cost nothing that
  was counted, removed some phantom and duplicate detections (each is a detector pick-up), and cut
  the median per-frame work by a third to a half. In room light it slowed the recovery of the second
  hand after a crossing and opened one 242 ms gap in free pointing. The identical figures for 4 and 8
  in the dark say the cause is not simply "the detector ran late": not investigated.
* **Decision this supports (working)** `fill_interval` 4 is the first knob to turn if the phone does
  not fit detector + landmarks in a frame period; the default stays every frame until the phone's
  own timings are known. The P99 column is not reported: the Mac was busy with builds.
* **Not established** Phone timings; why the dark crossing gets worse; a second person.


## A-1 — The Mac lab app (`apps/AirControlLab`): what has run and what has not

* **Date** 2026-12-04 · **Status** BUILT and run on recorded tracks and over loopback only. **No live hand has driven it**: the phone was locked for the whole session, and the Mac-camera and system-pointer modes need permission prompts only the owner can answer
* **What it is** A SwiftUI app (macOS 14, ad-hoc signed, generated by `xcodegen`; `apps/AirControlLab/run.sh`) written by a delegated agent to a spec, then extended by the author. One pipeline (`HandPacket` → `InteractionEngine` → pointers with press / drag / release edges) feeds every screen from one of three sources: a recorded take (`track.acrec`, with the take's video underneath when it is on disk), the Mac's own camera through the Swift tracker, or the iPhone over the wire (UDP 47470, Bonjour `_aircontrol._udp`, clock probes). Screens: live view with skeleton and latency numbers, drag board, 3D object, physics, targets (a Fitts-style pointing test that logs JSON), air paint, particles. A mouse fallback drives the same demos without a hand. An opt-in **Mac pointer** mode posts real pointer events from one hand
* **Checked** (all on this Mac, by the author, on the current build)

  | Check | Result |
  |---|---|
  | Build from a clean derived-data folder | succeeds |
  | `--selftest` on `air-flash` (headless, deterministic over three runs) | 38,924 packets, 0 lost; 37 pinch starts and 37 ends; board 7 grabs, 7 drops, 2 throws; object 3,572° of rotation; paint 37 strokes |
  | `--selftest` on `air-room` | 42,506 packets, 0 lost; 42 pinch starts and 42 ends; board 10 grabs, 10 drops, 5 throws |
  | Live view on the replay: skeleton against the take's video | aligned by eye on three snapshots of `air-flash`, one with the hand in the left third of the image (where a mirrored overlay would land on the other side). An earlier snapshot looked mirrored and I recorded it here as a mirroring defect; **that was wrong**. The window was hidden behind others and not redrawing, so the skeleton was about 5 s older than the video under it. The live view draws picture and landmarks in the same image coordinates with no flip; what was fixed is the redraw (the canvases redraw every frame, the demo logic keeps its 60 Hz step when hidden, a snapshot brings the window forward first) |
  | iPhone-network mode fed by `acwire-send` (the phone's own sender code) over loopback, explicit address | 239.5 packets/s, 0 lost, clock offset −0.014 ms, round trip 0.19 ms, packet age P50 2.8 / P99 6.6 ms |
  | Same, discovered by Bonjour instead of an address | **does not connect**: macOS has not yet been allowed Local Network access for the app (the prompt is the owner's to answer), so the service is never registered. The app now says so in its status line; the registration callback it relies on was checked from a terminal process, where it fires |
* **Reading** The app's plumbing works end to end on recorded input, and the Mac side of the wire agrees with the phone-side sender code. The loopback ages are transport on one machine and say nothing about Wi-Fi. Every demo's *feel* — the reason the app exists — is unjudged: the targets screen scored 0 hits in 37 trials in the self-test, as expected of a take that was not recorded against those targets, and it is the screen that will give the first pointing numbers when a person uses it
* **Not established** Anything with a live hand: the phone stream on a phone, the Mac-camera mode (never run with a person; orientation and mapping defaults were taken from the two takes), the Mac-pointer mode (never posted an event: it needs Accessibility access; its stops — physical mouse movement, Escape, hand lost — are untested), Wi-Fi loss and latency, two senders at once, a long run. The default active area (x 0.15–0.85, y 0.42–0.90 of the image) comes from the same two takes as the click rules

## R-3 — Corrections and fixes after independent review 03 (no experiment)

* **Date** 2026-12-04 · Review: `docs/reviews/2026-12-04-review-03-astra-response.md` (GPT Astra 6.2, extra-high reasoning, read-only, sanitised package; the Mac app was not in it). Triage: `…-review-03-triage.md`
* **Wrong in this ledger, now corrected in place** (each verified against the stored results)
  1. F-1 said halving the rate "changed nothing that was counted". From `bench/results/S120-frame-rate-sim/segments.json`, room light: `two_hands` unasked 2D events 0 / 2 / 0 (240 / `drop` / `mean`); `two_pinch` 17 / 16 / 15 for 10 asked; longest shortage in `cross` 1,271 / 1,259 / 2,468 ms; `natural` longest absence 0 / 0 / 225 ms. The one-hand counts (8, 10, 4) do survive in both takes.
  2. F-1 credited 240 fps with "7 ms less camera delivery". E-0010 has the like-for-like rows: binned 120 fps 12.3 ms, binned 240 fps 11.1 ms — 1.2 ms. The 7 ms is un-binned against binned at 120. The latency case for binned 240 over binned 120 is about 3 ms, not about 9. F-1's limit "a binned 120 fps format was not examined" was also wrong.
  3. I-1 gave the pointer filter "about 5 ms" of lag. Nothing computed that; struck (ledger and the comment in `HandInteraction.swift`).
  4. N-1 said the colour matrix is read from each buffer; the phone reads the first and keeps it.
  5. ADR-0001 said both takes match the script exactly without saying on which tracker's output; it now says so.
  6. G0-4 quoted Vision's cost as 12 ms against 2.2 ms (another corpus); on these takes it is 9.5 / 9.7 ms against 3.7 / 4.3 ms. Its "frames without the hand" in `two_hands` were frames short of two hands, and its fingertip disagreement was attributed to joint definitions without evidence. Reworded.
* **Fixed in code since the review** (what each was, in one line)

  | Finding | Change | Checked by |
  |---|---|---|
  | 1 A model call that throws left the tracker unable to open the next frame (the process stops on a precondition) | `HandTrackingCore.abortFrame()`; `HandTracker.process` abandons the frame and rethrows; the phone keeps the first error text instead of swallowing it | unit test (throw after the first of two landmark calls, then a clean frame); not provoked on a device |
  | 2 A held pinch had no bounded end across a stalled stream; a hand appearing afterwards could inherit it | Identities expire by elapsed packet time (`maxMissedSeconds` 0.1 s, was 24 frames) **before** new hands are matched; time going backwards cancels everything; `cancelAll()` for the consumer's own timeout; an end without an observed release is marked `cancelled` | four unit tests; both takes re-scored on both tracker streams: every count, start time and identity unchanged; one pinch in room `natural` that ends by loss now ends one frame (4.2 ms) earlier |
  | 3 The guided capture script and the phone could still erase the only copy of a take | `session.sh` refuses an existing name and pulls into a staging folder; the phone moves a same-name recording aside instead of removing it | read; scripts parse; not exercised (phone locked) |
  | 5 Non-finite landmarks could hold a pinch open and poison a filter | A hand whose palm, pinch point or aperture is not finite (or whose palm has no size) is treated as unseen | unit test |
  | 7 The documented take command never ran the frozen rule | `take.sh` now tracks the take with the Swift tracker and the Python reference, exports both streams, runs the engine on each and writes the first result once with commit and input hashes (`eval_interaction.py --save`; never overwritten). Rows also show the count per hand and, for cued segments, between the cues; the scoring rule itself is unchanged | run on the existing takes; the whole pipeline has not run on a new take |
  | 8 The press point could come from before a gap; the release frame lost the drag position | History is cut to the lookback at selection; `.ended` carries `pressPoint` and `dragCursor` | two unit tests |
  | 11 Every bounded phone run reported `connected_at_end: false`; the probe comment had the offset's sign reversed | Link state is read before teardown; comment corrected | read; phone build |
  | 12 The edge-exit test passed with the rule switched off | Rewritten: one identity, fingertips cross the top edge in 3.6 px steps, 0 clicks with the rule and 1 without | the test |
  | 10 (part) Torch helper could leave the device locked on an exception | `defer` | read |
* **A sentence of I-1 that I cannot stand behind** The release hold was justified with "a 67 ms plateau at 0.74-0.78". A 35 ms hold would release in the middle of an unbroken 67 ms plateau, so either the plateau was interrupted or the example is mis-described; the trace was not kept. What is measured: on room `two_pinch` (Python stream) a hold of 0 gives 17 pinches for 10 asked (6 + 11 per hand), 35 ms gives 10 (5 + 5), 70 ms gives 10 (5 + 5). The trace around a split is owed.
* **Accepted, not done** (in the triage with what each needs): identity assignment for two close hands and what happens to a held drag when ownership is ambiguous (finding 4); wire validation beyond lengths — exact sizes, reserved bits, value ranges, probe matching, preview caps (5); pending-send bound, separate capture and packet sequence numbers, sender session (9); semaphore credits, interruption and background recovery, wrong-Mac selection by Bonjour (10); clock validity checks and a recent-window offset (11); per-hand interval labels in the labelling tool (12); a real latency measurement of the pointer (13); model schema validation at load, NV12 against an independent conversion on a phone buffer (14); recording provenance, corrupt-record handling (17); the survey's parameter count and licence statements (18).
* **Standing consequence** Until findings 4, 5 and 9 are closed, pinch-clicks stay inside the lab app. The Mac-pointer mode keeps its second switch for clicks off by default and says so.

## L-1 — First live run of the whole chain: the phone tracks and streams to the Mac app over Wi-Fi (60 s)

* **Date** 2026-12-08 · **Status** MEASURED once (one 60 s run; the hand activity was not scripted: the owner moved one hand, then two, above the phone) · **Hardware** iPhone (thermal state nominal at all seven samples, battery 0.90 at both ends), the Mac lab app, home Wi-Fi through the access point
* **Question** Does the stream mode run on the phone at all, and what does each stage cost when it tracks real hands instead of replaying or running a fixed input?
* **Method** `apps/ACProbe/stream.sh 60 host=<mac address>,preview=0` on the build of commit `8ff8b5f` (Ultra Wide, 1920x1080, 240 fps binned, Neural Engine, two hands allowed, MediaPipe detector policy, 0.5 ms work interval). Explicit address, so Bonjour discovery was not exercised; previews off, as review 03 asked for a first run. The Mac app ran with the iPhone source and wrote its statistics and one window snapshot 55 s after its own launch. Raw: `docs/hardware/iphone18-2/raw/stream-run-20261208T113408.jsonl` (LAN addresses replaced by a placeholder).
* **Result, phone**

  | Count | Value |
  |---|---|
  | Frames delivered by the camera | 14,389 (239.8 per second) |
  | Dropped by the camera as late | 7 |
  | Skipped in the newest-frame mailbox (the previous frame was still being processed) | 295 (2.05%) |
  | Processed by the tracker | 14,094 |
  | Tracker failures | 0 |
  | Processed frames with no / one / two hands | 1,034 / 4,738 / 8,322 |
  | Frames on which the detector ran | 5,773 (41%) |
  | Packets sent / send errors | 13,654 / 0; 440 frames were processed before the link connected (about 2 s: two "network is down" waits, then connected; cause not investigated) |

  | Stage, ms | P50 | P90 | P99 | max |
  |---|---|---|---|---|
  | Camera delivery (frame timestamp to callback) | 8.56 | 11.98 | 12.45 | 14.74 |
  | Wait for the inference thread | 0.03 | 2.00 | 3.71 | 6.92 |
  | Crops | 1.04 | 1.20 | 1.35 | 1.99 |
  | Inference (all model calls of the frame) | 1.16 | 2.44 | 5.61 | 8.49 |
  | Callback to packet handed to the network | 2.65 | 5.24 | 7.70 | 11.00 |
  | **Frame timestamp to packet handed to the network** | **12.31** | 14.81 | 18.25 | 21.36 |

  By what was in view (seconds in which more than 200 frames were in that state; mean of the per-second percentiles):

  | In view | Seconds | Callback to send P50 / P99 | Inference P50 / P99 | Skipped frames per second |
  |---|---|---|---|---|
  | No hand (detector every frame) | 4 | 2.06 / 6.94 | 1.48 / 5.46 | 0.2 |
  | One hand (detector every frame, one landmark call) | 15 | 4.09 / 8.73 | 2.13 / 5.82 | 6.4 |
  | Two hands (one batched landmark call, no detector) | 31 | 2.22 / 5.22 | 0.94 / 3.71 | 4.7 |

* **Result, Mac** At the snapshot: 10,450 packets received, none missing in the sequence, 238 packets per second, round trip of the latest clock probe 7.67 ms. Packet age on arrival (capture timestamp moved to the Mac's clock with the lowest-round-trip probe of the last 10 s), over the last 4 s: **P50 16.6 ms, P99 100.1 ms**. The window showed two skeletons with identities and pinch apertures; with previews off there was no picture to compare them with.
* **Findings**
  1. **The chain runs on the device.** Camera buffers through the NV12 crops, the Swift tracker, the wire and the Mac app, at the camera's rate with 2% of frames skipped and no model failure. This is the first time any of it ran on a phone (N-1, A-1 and review 03 all said so).
  2. **One hand is the expensive state**, as D-1 predicted from the policy: with one hand tracked and two allowed the detector is due on every frame, the median cost from callback to send is 4.1 ms against a 4.17 ms frame interval, and that is where frames are skipped most. Two hands cost about half.
  3. **The tail is fatter than the fixed-input control.** E-0011 measured inference P99 2.1 ms with the same deadline on a constant input; tracking real hands it is 3.7 ms with two hands and 5.6 ms overall. Skips happen in the two-hand state too (4.7 per second) although its median is 2.2 ms: they come from the tail, not the median.
  4. **Camera delivery is the largest single piece**: 8.6 of the 12.3 ms between the frame's timestamp and the packet leaving. It agrees with E-0011 (8.8 ms). Nothing in the tracker changes it.
  5. **Over Wi-Fi the median is fine and one window's tail is not.** 16.6 ms median age is the phone's 12.3 ms plus about 4 ms of network and clock error. The 100 ms P99 is one 4-second window ending at the moment the app also rendered its snapshot; whether it is the radio, the access point, or the Mac's own receive path at that moment cannot be told from one number.
* **Not established** The demos' feel; Bonjour discovery from the phone; what previews cost; anything beyond 60 s (heat, drift, battery); the reason for the 2 s before the link connected; whether the 100 ms tail repeats. Counts by state are from an unscripted minute and are not comparable with the scripted takes.
* **Next** A per-packet arrival log on the Mac (age, gaps, reordering over time) to explain finding 5 before any transport change; then the detector cadence of D-1 measured on the phone for finding 2.

## L-2 — The first live session: 700 s of streaming with previews, and the phone gets hot

* **Question** What does the chain of L-1 do over a real session (the user trying the demos), with camera previews on?
* **Setup** 2026-12-08, right after L-1. `stream.sh` with no time limit, previews on, Wi-Fi, the same explicit host. 700 s, most of it with one hand in view. Raw summary: `docs/hardware/iphone18-2/raw/stream-run-20261208T113601.jsonl`.
* **Result** 167,902 frames delivered, 23 late at the camera, 6,054 skipped in the mailbox (3.6%), 161,848 processed and sent, no tracker failure, no send error. Hands in view none / one / two: 40,419 / 91,835 / 29,594 frames; the detector ran on 132,254 frames (82%). Previews: 10,141 (14.5 per second, 7.6 kB each).

  | ms | P50 | P90 | P99 | max |
  |---|---|---|---|---|
  | Camera delivery | 8.80 | 12.03 | 13.48 | 17.28 |
  | Inference | 2.16 | 3.15 | 6.02 | 9.66 |
  | Callback to packet handed to the network | 3.94 | 7.03 | 9.25 | 15.21 |
  | **Frame timestamp to packet handed to the network** | **14.15** | 16.40 | 19.03 | 23.96 |

  | Seconds | Thermal state | Frames skipped per second | Packets per second | Callback to send, P50 |
  |---|---|---|---|---|
  | 0-100 | nominal | 5.1 | 234.7 | 3.8 ms |
  | 100-400 | fair | 5.3 | 234.6 | 3.7 ms |
  | 400-700 | **serious** | 13.2 | 226.7 | 4.5 ms |

  Battery 90% to 85%.
* **Findings**
  1. **The phone reaches the "serious" thermal state in under 7 minutes** of this workload, and from there it skips two and a half times as many frames. Nothing was throttled further in the 5 minutes that followed, but the run ended there. A session of normal length is not yet known to be sustainable.
  2. **The median is 1.8 ms worse than in L-1** (14.15 against 12.31 ms). The session differs from L-1 in two ways at once (previews on; one hand instead of two for most of it, which D-1 and L-1 already showed to be the expensive state), so the cost of each is not separated.
  3. The link itself was clean for 700 s: one connection, no send errors, every clock probe answered.
* **Not established** Which of previews, detector cadence or plain camera-plus-Neural-Engine load heats the phone; what happens after 12 minutes; the same without the previews.
* **Next** E-0012 as planned, now with a concrete question: previews off, and the detector cadence of D-1 on the phone, each against thermal state over 20 minutes. Needs the phone.

## G0-5 — Two more scripted takes (`demo3d-a`, `air-v1-a`) and rule 1 scored on them as it stood

* **Question** Does the pinch rule frozen on `air-flash` and `air-room` (I-1: enter 0.30, leave 0.70) hold on footage it was not chosen on, and what do the gestures the demos need (small releases, fists, palm turns, throws in six directions) look like to the tracker?
* **Setup** 2026-12-08, same phone position, room light. `demo3d-a`: new spoken script `demo3d` (22 segments: holds, slow drag, small releases, fist, fist-to-pinch, palm flips, height and reach steps, lift, throws forward / left / right / up / down / back, wrist roll), 85,747 frames, 357.6 s. `air-v1-a`: script `air2` (19 segments, adds pinches with curled fingers and near-touches), 57,953 frames, 241.7 s. Both tracker streams exported (`track.acrec` Python reference, `track-swift-ane.acrec` Swift). Rule 1 scored with `eval_interaction.py --save` BEFORE any change to the engine's pinch code; files `bench/results/G0-target-geometry/<take>/interaction/track*.json`, tables in `INTERACTION.txt`.
* **Result, rule 1, pinches counted / asked** (Swift stream; the Python stream differs by at most one)

  | Take | Segment | Counted / asked | Note |
  |---|---|---|---|
  | `air-v1-a` | pinch_slow | 2 / 8 | longest "pinch" 7.8 s |
  | `air-v1-a` | pinch_fast | 1 / 10 | one pinch 4.3 s long |
  | `air-v1-a` | pinch_curled | 0 / 6 | the fist rule refuses every one |
  | `air-v1-a` | half_pinch | 5 / 0 | fingertips about 1 cm apart |
  | `air-v1-a` | pinch_drag | 5 / 4 | |
  | `air-v1-a` | two_pinch | 9 / 10 | |
  | `air-v1-a` | exit_reenter | 2 / 0 | |
  | `demo3d-a` | release_small | 1 / 6 | the fingers opened to 0.38-0.60, under the leave threshold |
  | `demo3d-a` | fist_open_pinch | 6 / 4 | |
  | `demo3d-a` | throw_back | 4 / 3 | across several identities |

* **Findings**
  1. **Rule 1 does not hold out of sample.** Its leave threshold of 0.70 is not reached between quick pinches or after a small opening, so pinches run together. This is the behaviour reported from the first live session ("the fingers are apart and it still counts as a pinch").
  2. **Its fist rule is wrong in both directions for these gestures**: it refuses a pinch made with the other fingers curled, and a hand opening out of a fist still clicks.
  3. The asked counts are what the voice asked for, not ground truth: on video the user pinched during `slow_move` and `wrist_roll`, and before the cue in `pinch_hold_still` and `throw_forward`.
* **Tooling fault found** `apps/ACProbe/take.sh` passed `"$NAME:track-..."` to the evaluation; zsh reads `:t` as a path modifier, so the step failed after the tracks were exported and the flicker and overlay steps were skipped for both takes. Fixed (`${NAME}:`); the evaluation was run by hand.
* **Not established** Anyone else's hands. The flicker and overlay outputs for these two takes.

## P-1 — The pointer: where the lag and the tremble came from, and the filter that replaced One Euro

* **Question** The first live session reported lag and dropped frames while dragging slowly, and tremble visible in the animation. What causes each, and what removes them without costing the other?
* **Setup** `perception/scripts/pointer_bench.py`: the palm-centre track of takes `air-flash`, `air-room`, `demo3d-a` (Python tracker), replayed as a 120 Hz display would show it, with a link delay model (cable) and 12 ms assumed from frame preparation to light. Reference: the same track low-passed at 12 Hz in both directions. Units: pixels of a 1080-line image. Rest segments give step (frame-to-frame movement) and wander; movement segments give the distance to the reference and judder.
* **Result**

  | Estimator | Rest step | Rest wander | slow_move error | fast_move error | pinch_drag error | pinch_drag_slow error |
  |---|---|---|---|---|---|---|
  | newest sample, held | 0.996 | 1.33 | 20.23 | 57.19 | 14.55 | 20.10 |
  | One Euro 1.0 Hz / beta 20 (what the app had) | 0.445 | 1.02 | 25.23 | 68.36 | 17.61 | 24.88 |
  | Kalman (constant velocity, q 1500 px/s², r 0.6 px), read ahead to the display time | 0.687 | 1.50 | 6.05 | 29.99 | 4.58 | 5.21 |
  | the same plus precision gain (frozen under 60 px/s, one to one over 250 px/s) — chosen | 0.196 | 0.48 | 7.06 | 30.05 | 13.53 | 7.27 |

* **Findings**
  1. **The lag was the filter plus the absence of prediction.** One Euro at 1 Hz trails a slow drag by more than the unfiltered pointer does, and every variant that shows the newest sample is a full transport-plus-display delay behind. Reading a constant-velocity estimate ahead to the time the frame is seen cuts the error in a slow move to a quarter.
  2. **The tremble cannot be filtered out.** A still hand's noise is mostly 1 to 4 Hz sway (0.55 to 2.3 px), with only 0.3 to 0.9 px above 12 Hz. A low-pass that removed the sway would lag every slow movement. The precision gain removes it another way: below 60 px/s the pointer does not follow, and the offset is given back within 0.2 s once the hand moves.
  3. **The gain costs accuracy at the start of a movement** (pinch_drag 4.6 to 13.5 px): the pointer starts late and catches up. Tuning it is for a live session.
  4. Speed-scheduled and innovation-adaptive process noise made judder several times worse and were dropped.
  5. **The app had two unsynchronised loops** (a 60 Hz timer for the demos and SceneKit's own display loop), which by itself drops and doubles frames. The app now has one frame clock (`FrameClock`, a display link): hands are read for the time the frame will be seen, the demo steps, and SceneKit is rendered by hand in the same callback.
* **Addendum, same day: the gain was set too strong.** By hand-speed band on take `air-v1-a`, `pinch_drag`: with 60 / 250 the pointer was drawn at 0.16 of the hand's speed while the hand moved at 60 to 150 px/s (2 to 5 cm/s; a third of that drag) and at 0.67 between 150 and 400 px/s, then caught up. That is the slow, deliberate drag the complaint was about. All four takes, Kalman with read-ahead, by gain setting:

  | Not followed below / one to one above (px/s) | Rest step | Rest wander | slow_move error | pinch_drag error | pinch_drag_slow error |
  |---|---|---|---|---|---|
  | no gain | 0.657 | 1.42 | 6.04 | 4.85 | 5.20 |
  | 60 / 250 (first choice) | 0.171 | 0.40 | 7.74 | 17.10 | 7.27 |
  | 40 / 160 | 0.272 | 0.63 | 6.80 | 9.85 | 6.44 |
  | **30 / 120 (now the default)** | 0.341 | 0.77 | 6.54 | 6.99 | 6.15 |
  | 20 / 80 | 0.441 | 0.98 | 6.34 | 5.30 | 5.68 |

  30 / 120 keeps a still hand steadier than the old One Euro did (0.34 against 0.45 px per frame) at a quarter of its error in a drag. Which point on this curve feels right is a question for a live hand; the app's Feel panel switches the gain off for comparison.
* **Not established** Any of this with a live hand: the benchmark's delay model is the cable's, the 12 ms to light and the 8 ms `displayLatency` in the app are assumptions, and judder (about 2.3 / 5.3 / 1.5 / 1.9 px in the four movement segments) did not change between estimators.
* **Next** Measure display latency; measure Wi-Fi arrivals per packet with `acwire-recv` (built, checked on loopback only) and feed them to the bench (`--arrivals`).

## K-1 — Pinch rule 2

* **Question** Can the pinch let go at a small opening (G0-5) without cutting held pinches in pieces or clicking on a fist?
* **Setup** Aperture, index-finger reach, index-tip-to-middle-tip distance, the thumb's place in the palm's own frame and the palm's size, from the four takes and both tracker streams. Rules prototyped in Python on the main hand, every disputed event looked at on video, then ported to Swift (`PinchTrigger`) and scored with the engine on both hands (`eval_interaction.py`, results in `interaction/track*.rule-v2.json`).
* **What the footage showed**
  1. Small releases open to 0.38-0.60; quick pinches close to 0.15-0.20 and reopen to about 0.55. Thresholds near 0.25 / 0.32 separate them.
  2. With thresholds that tight, held pinches broke up, because of a **tracker fault**: when the thumb hides the index fingertip, the model draws the index finger straight, on top of the middle finger, for 25 ms to 0.8 s. The aperture jumps to 0.4-1.0 in one or two frames (27 to 133 per second; real openings 5 to 22). 26 such episodes on the four takes.
  3. A real fast release with the fingers together (most throws) produces the same jump and the same index-by-middle picture. A gate on those two alone held 7 real releases for 0.15 to 0.8 s (seen on video; 5 were throws). **What differs is the thumb**: in the fault it stays where it was in the palm's frame (moved at most 0.16 hand sizes), in a real release it opens (0.20 to 1.3 within 25 ms).
  4. A fist closing reaches 0.22-0.31 with the index folded (reach 0.79-1.20); a pinch with the other fingers curled reaches 0.17-0.23 with the index out (1.42-1.45).
  5. The false hands the tracker reports beside a fast-moving one (2 frames to 0.3 s, palm size jumping 85 to 159 px) can pinch; so can the skeleton of a hand leaving through the image edge.
* **Rule** Enter below 0.20 at once, or below 0.25 after 20 ms. Leave above 0.32 after 20 ms, dated at the first sample above. No new pinch for 100 ms after a release. Fist: no outer finger extended and index reach under 1.30; a pinch followed within 150 ms by that with reach under 1.15 is taken back. No pinch until the hand has been followed for 50 ms with its size varying by less than 15% in that time. Through a jump (over 25 per second) that leaves the index tip within 0.30 of the middle tip with the thumb moved less than 0.25, the pinch is held until the aperture returns, the thumb moves, the index tip is 0.38 away for 20 ms, or 1 s passes.
* **Result, segments that differ from the script** (rule 1 for comparison on the same takes: I-1 and G0-5)

  | Take | Swift stream | Python stream | What differs |
  |---|---|---|---|
  | `air-flash` | 1 of 14 | 0 of 14 | one drag cut in two (slow form of the fault, no jump) |
  | `air-room` | 0 of 14 | 0 of 14 | |
  | `demo3d-a` | 4 of 19 | 4 of 19 | flip_pinch 1 / 4; three segments whose extra pinches are real on video |
  | `air-v1-a` | 2 of 16 | 2 of 16 | half_pinch 4 / 0; slow_move 1 / 0 (a real pinch on video) |

  Pinches begun again within 150 ms of a release: 0 on all four takes (rule 1: 7 on the main hand). A release is reported 21 ms after the fingers open. When the gate doubted a real release the thumb test ended the doubt after 29, 50 and 96 ms (three cases); one real fault was let go only when the index finger showed up elsewhere, 0.63 s in.
* **Findings**
  1. On `air-v1-a` the counts are now 8 / 8 slow, 10 / 10 fast, 6 / 6 with curled fingers, 4 / 4 drags, 0 fists.
  2. **A near-touch cannot be told from a touch with these landmarks.** Fingertips about 1 cm apart read 0.17-0.21, a real quick pinch 0.15-0.20; relative depth and the model's metric landmarks do not separate them either. This needs the image (a contact classifier on the fingertip crop) or another sensor.
  3. **Palm-up pinches are mostly missed** (1 of 4): the fingertips are behind the hand. The palm-up menu therefore confirms by turning the hand back, not by pinching.
  4. Lowering the jump threshold to catch the slow form of the fault merged two quick pinches on `air-v1-a`; it stays at 25.
* **Not established** Everything was chosen and scored on the same four takes of one person; the Python prototype saw only the main hand. No live session yet. The thresholds are provisional.

## T-1 — Distance from one camera, and the direction of a throw

* **Question** With the camera alone, how well can the hand be placed along the camera's axis, and can a throw be read in the direction it was made, in all three axes?
* **Setup** Hand distance = focal length x 0.10 m / palm size in pixels (focal from the device's reported 106.2 degree horizontal field of view). Take `demo3d-a`, Swift stream: 18 throws in six spoken directions. Release time from rule 2 (K-1), dated at the opening of the fingers.
* **Result**
  1. **Palm size while the hand stays in place** (95th over 5th percentile): 7 to 12% hovering or pinching, 17 to 30% while the hand flips or rolls, about 22% through a fist. Variants that use the landmarks' relative depth are a little steadier in rotation (13 to 25%) and no better otherwise. So absolute height is good to a few centimetres only while the hand keeps its pose.
  2. **Velocity after the release is useless** (the hand has already stopped: 0.1 to 0.5 m/s in arbitrary directions). The velocity over the window that ENDS at the release is the throw.
  3. **Direction of the throw**, engine as shipped (a line fitted to the palm's positions in space over the 150 ms before the release, unfiltered samples), by `perception/scripts/eval_throws.py` (saved beside the interaction results as `throws-*.json`): 19 throws, within 20.3 degrees of the direction asked on average with the Swift stream (20.7 with the Python stream), 44.4 (47.3) at worst, all 19 on the asked side of their axis, including up and down. Speeds 0.4 to 1.8 m/s. The worst is the one throw in which the hand left the view while still pinching; its velocity is the one at the moment it was lost. A variant fitted to pixel position and log size separately gave 17 / 39 degrees but is biased when the distance changes a lot within the window (22% on a synthetic 1 m/s throw along the axis); the unbiased one is kept.
  4. Forward throws carry 0.2 to 0.6 m/s of upward velocity. Whether the hand really rises or the wrist flick shrinks the palm cannot be told from this footage.
* **Not established** Absolute distances (the 0.10 m is assumed, not measured per user). The spoken direction is not ground truth for the angle actually thrown. One person, one session.
* **Next** LiDAR or stereo depth alongside the 240 fps stream would replace finding 1; whether the phone can do both is unverified (research prompt 02).

## A-2 — The lab app after the first live feedback: what was built and what has been checked

* **Built** One frame clock and hand-driven SceneKit rendering (P-1). Pinch rule 2 and release velocity from the engine (K-1, T-1), carried through the app's pipeline even when a release falls between two display frames. A 3D room with pins and brick stacks, a gallery of seven objects, cards that lift, reset on every screen, a palm-up radial menu with detents and sounds, a GPU particle field that the fingers part (the last four by two delegated agents, integrated and built here).
* **Checked** Package tests (48 interaction tests). `--selftest` on both new takes exits 0; the scripted self-checks of menu, sound and particles pass inside it. Replay snapshots of take `demo3d-a`: forward throws knock pins (4 throws, 2 pins), left throws put the balls at the left of the room, the menu opens during the palm-up segment.
* **Not checked** Anything live: feel, latency, sound by ear, the menu under a real hand, the Mac pointer mode. The agents' code has not been read line by line; independent review 04 is requested on it.

## R-4 — Corrections and fixes after independent review 04 (no experiment)

* **Date** 2026-12-08 · Review: `docs/reviews/2026-12-08-review-04-astra-response.md` (GPT Astra 6.2, extra-high reasoning, read-only, sanitised package). Triage, finding by finding with what is still owed: `…-review-04-triage.md`
* **How to read K-1, T-1 and P-1 from now on** Their figures are **development observations**. The thresholds of pinch rule 2, the gate, the fist tests and the precision gain were chosen on the same four takes, of one person, that the figures are quoted from, and both tracker streams see the same movements. None of them is a validation; the rule has to be frozen and run on sessions and people it has never seen before any of these numbers can be called a result.
* **Wrong or wider than the evidence in this ledger** (each checked against the code or the stored results)
  1. K-1, the thumb test: "a real release moves the thumb at least 0.20 hand sizes" beside a threshold of 0.25 cannot both be the rule. What the takes showed: in the real releases seen through a doubt, the thumb passed 0.25 within 29 to 96 ms of the jump; in the faults it stayed under 0.16. One more real release (a backward throw) was resolved after 113 ms by the index finger showing up apart, not by the thumb. Eight events, one person.
  2. K-1, "releases reported 21 ms after they happen (median)": that is report time minus the rule's own crossing time, i.e. the rule's hold. Nothing here measures when the fingers physically opened.
  3. K-1 presented the hidden index finger as the cause of the jumps, a centimetre as the near-touch gap, and landmarks as unable to separate touch from near-touch. Supported: the jumps coincide with the index tip drawn beside the middle tip; the aperture ranges of the scripted near-touches and touches overlap on these takes; 1 of 4 asked palm-up pinches was counted. Not established: the cause, the gap in centimetres, that no landmark classifier could do it, or a palm-up failure rate in general.
  4. G0-5 / K-1 comparison with rule 1 on `demo3d-a`: the archived rule-1 table was scored before that script's labels were in the table of expected counts (those segments were compared with zero). Rescored with `eval_interaction.py --rescore` (files `*.rescored-v2.json` beside the originals, which are untouched): rule 1 differs from the script in 9 of 19 segments on the Python stream and 8 of 19 on the Swift stream, with 6 quick re-pinches each; rule 2, as rescored after the engine fixes below, differs in 4 of 19 on both.
  5. T-1: "19 throws" are 19 pinches that began between the cues; one of them ended with the hand lost while pinching (it is in the 19 and marked in the saved table). The angle is against the spoken direction, which is not where the hand went: see T-2.
  6. P-1 explained the live lag, the tremble and the dropped frames. Its bench compares filters on the tracker's own signal (interpolated across gaps, filtered with future samples as reference) through a modelled delay; it supports the modelled figures in its table (slow-move error 25.2 px to 6.1 px without the gain and 7.1 px with the setting chosen) and nothing about motion-to-photon lag or dropped frames on the device. The statements about bodily sway at 1 to 4 Hz, offset recovery being imperceptible and the adaptive variants costing several times more have no artifact in the repository: struck until they have one.
  7. L-1: the timestamp called "handed to the network" is taken before the packet is encoded and sent. The raw record supports 14,389 frames delivered, 14,094 processed (235 per second), 295 skipped in the mailbox, 7 dropped late by the camera; it cannot assign the skips to inference tails (skipped frames carry no hand count), and subtracting a phone-wide median from a four-second Mac median does not isolate "4 ms of network and clock", rate the experience, or locate the 100 ms tail. "First" means the first run of the integrated chain; on-phone inference had been reported before.
  8. A-2: "release velocity is carried through the app's pipeline even when a release falls between two display frames" was false in three ways (review finding 1 and 8; fixed below). And `--selftest` exiting 0 certified none of its checks.
* **Fixed in code** Engine (commit `9d4b426`, 68 interaction tests): gaps, repeated and late samples, frame-rate dependence of the gate, arming at the edge, dating of long doubts, joint identity matching with cancelled ownership when ambiguous, identities under 1000, rule change, history for late releases, coverage of the release window, filter guards. App: an ordered queue of the engine's pinch edges between pipeline and display, consumed once (`Core/Pipeline.swift`, `Core/Input.swift`); provisional and committed pinches (`Pointer.committed`), with the Mac pointer, the targets and the menu acting only on committed ones; one ticker; scenes rendered at the display's target time; cancellation on screen change and restart; a source token so a replaced source cannot feed the next; late packets counted, not used. Scripts: re-pinches found per hand across segments, `--rescore`, results created exclusively with scoring version and hashes; `acwire-recv` no longer writes NaN or negative loss.
* **Checked by** Package tests. `--selftest` on the four takes: every pinch edge the engine reports reaches the demos exactly once (46/46, 47/47, 52/52, 51/51 began and ended), nine scripted event cases (`InputSelfCheck`), fifteen of the Mac pointer driver, the stage, menu, sound, particle and off-axis checks; the exit status is now 3 when any of them fails.
* **Two regressions the takes caught while fixing** (both now tests): the first joint identity matching gave a pinching hand's identity to a small false hand beside it and cut a recorded throw in two; the first gap rule reported a recorded backward throw's release 133 ms late and 28 degrees off, because a hand thrown fast goes unseen for 79 ms as the fingers open. After the fixes the per-segment counts of the four takes are those of the saved rule-2 tables (one more left/right turn on one stream) and the 19 throws read 20.3 / 20.7 degrees mean, 44.4 / 47.3 worst, as before.
* **Accepted, not done** (in the triage): the display latency is still assumed (8 ms); the read-ahead at stops is unmeasured; particles can still block on the next drawable; `acwire-recv` mixes epochs across sender changes; the self-test's recording loop does not run Physics, the display link or presentation; evidence files do not carry the engine's full configuration; and the three device measurements the reviewer proposes (motion to photon, where the 100 ms tail occurs, accuracy on unseen sessions) all need the phone.
* **Standing consequence** Nothing in R-4 has been tried with live hands. The Mac-pointer mode keeps clicks behind its own switch.

## T-2 — Two ideas for better throws, tried on the 19 recorded ones: neither adopted

* **Date** 2026-12-08 · **Status** DEVELOPMENT OBSERVATION (take `demo3d-a`, one person, both tracker streams; the angle is against the spoken direction) · Scripts: `perception/studies/2026-12-08-pinch-and-depth/throw_window.py`, `depth_feat2.py`, `throw_size.py`
* **Question** (from the desk research on what makes throws feel right, `docs/research/results/`) (a) Should the window the release velocity is read from end before the fingers start to open? (b) Does a hand size that ignores the palm's tilt give a better distance, and with it better throws?
* **(a) Where the window ends and how long it is** `SpatialEstimator.Parameters.releaseLead` (new, default 0) and `releaseWindow`, through `acrec-stats --set`. Mean angle from the spoken direction, Swift stream / Python stream, and mean speed:

  | Window | Ends at the release | 20 ms before | 40 ms before | 60 ms before |
  |---|---|---|---|---|
  | 100 ms | 21.3 / 22.4, 0.81 m/s | 23.7 / 23.7, 0.89 | 21.9 / 22.0, 0.85 | 20.1 / 20.1, 0.73 |
  | 150 ms (shipped) | **20.3 / 20.7, 0.80** | 20.6 / 20.6, 0.78 | 19.0 / 19.1, 0.70 | 16.6 / 16.7, 0.59 |
  | 200 ms | 18.1 / 18.4, 0.71 | 17.5 / 17.5, 0.65 | 16.4 / 16.4, 0.57 | 16.1 / 16.0, 0.47 |

  Ending earlier or fitting longer lowers the angle only as it lowers the speed (the window slides back into the slower wind-up): 4 degrees for a quarter of the speed at 60 ms. The worst throw stays between 44 and 53 degrees in every cell. Nothing here says the window should end before the release. **Not adopted.**
* **(b) A size that ignores tilt** A flat rigid palm seen from far is its template under a 2x2 map whose larger singular value is the scale whatever the tilt. Template: the hand's own median palm shape (wrist and four knuckles) while hovering flat in the same take. Spread of the size while the hand stays in place (95th over 5th percentile), longest side of the palm triangle (shipped) against this scale:

  | Segment | Shipped | Affine scale |
  |---|---|---|
  | hover_still (two takes) | 11.8, 7.1 % | 10.6, 5.6 % |
  | pinch_hold_still / pinch_fast / pinch_curled | 9.1 / 10.3 / 20.2 % | 6.7 / 6.3 / 14.7 % |
  | fist_open_pinch / fist | 22.0 / 11.5 % | 13.5 / 9.6 % |
  | wrist_roll | 24.1 % | 16.7 % |
  | flip / flip_browse / rotate_palm (the palm passes edge-on) | 17.5 / 22.5 / 30.4 % | 17.3 / 23.7 / 28.2 % |
  | release_small | 7.4 % | 8.5 % |

  Steadier by a quarter to a third while pinching, closing a fist or rolling the wrist; no better when the palm flips through edge-on, where a flat template has nothing to hold on to. For the throws (same line fit, same release times, the scale matched to the shipped size while hovering): mean 20.8 to 20.2 degrees, forward 37.0 to 30.4, right 12.8 to 6.6, but left 15.3 to 19.0 and down 11.0 to 17.3, backward unchanged (36.3 to 37.8).
* **What it says about T-1** The upward velocity in forward throws shrinks by about a quarter with the tilt-free size (0.69 to 0.51, 0.42 to 0.30, 0.59 to 0.42, 0.34 to 0.24 m/s) and stays. So most of it is not the wrist flick shrinking the palm: either the hand does rise when it throws forward, or something this model does not capture. The 20 degrees of T-1 is an error against what was said, and an upper bound on the estimator's own error.
* **Decision** The shipped size stays for now. The tilt-free scale is worth having for the hand's HEIGHT while pinching (lifting an object, the instrument's pitch), not for throws; in the engine it needs a template learned per hand while the palm is flat, and a check that it does not disturb the pinch rule, which is normalised by the shipped size. Not built.
* **Not established** Anything about another hand or session; the template came from the take it was scored on.

## P-2 — The read-ahead when the hand stops (review 04, finding 10, the part that was owed)

* **Date** 2026-12-08 · **Status** DEVELOPMENT OBSERVATION (four takes, one person, Swift stream; ten stops) · Scripts: `perception/studies/2026-12-08-pinch-and-depth/stop_overshoot.py`, `stop_variants.py`; input from `acrec-stats --pointer-csv` (new: the engine's own pointer, velocity and read-ahead confidence on every frame)
* **Question** Live sources draw the pointer ahead of its newest sample by the latency being made up for. The filter's velocity lags a hand that is braking. How far past its resting place is the pointer drawn, and can that be reduced without giving up what the read-ahead is for?
* **Method** A stop: the hand's speed (unfiltered palm centre over 50 ms) falls under 100 px/s having been over 500 px/s in the 300 ms before, and stays under 150 px/s for 250 ms (a still hand reads 60 to 150 px/s by this measure). Overshoot: how far beyond its own resting place, along the direction of arrival, the drawn pointer went. Benefit: distance between the drawn pointer and where the filtered pointer is 25 ms later, over the 49,273 frames in which the hand moves faster than 300 px/s. Pixels of the 1920-wide image. The scripts did not ask for point-and-stop movements, so only 10 stops qualify (median 765 px/s before the stop, fastest 1,141).
* **Result**

  | Drawn pointer | Overshoot median / 90th / worst | Error while moving (RMS) |
  |---|---|---|
  | Unfiltered palm centre | 3.7 / 7.5 / 8.2 px | |
  | Filtered, no read-ahead | 2.9 / 9.9 / 11.7 px | 27.5 px |
  | Read ahead 15 ms | 3.4 / 15.7 / 20.1 px | |
  | Read ahead 25 ms, as it was | 4.6 / 21.0 / 26.2 px | 10.3 px |
  | Read ahead 35 ms / 50 ms | 6.3 / 26.3 / 33.0 and 9.3 / 34.3 / 43.5 px | |
  | **Read ahead 25 ms, scaled by the movement of the last 4 frames (now)** | **4.2 / 17.1 / 20.1 px** | **9.4 px** |

  So the reviewer was right that the read-ahead costs something at a stop (about 11 px more at the 90th percentile for 25 ms, and in proportion to the lead), and it buys much more than that while moving (27.5 to 10.3 px). Scaling the lead by (what the unfiltered hand moved over the last four frames, along the filter's velocity) / (the filter's speed), limited to 0...1, takes about a fifth off the overshoot and also lowers the error while moving. Windows of 2, 3 and 6 frames give 17.6 / 17.3 / 15.7 px at the 90th percentile and 9.8 / 9.5 / 9.5 px while moving; four is the flat part.
* **Change** `InteractionEngine.Config.leadSlowdownSpan` (4/240 s; 0 switches it off), folded into `HandState.leadConfidence`. Re-exported with the engine itself, the figures are the table's last row; the per-segment pinch counts of the four takes are unchanged. One test: a hand braking from 0.6 image widths per second in 100 ms is drawn 15 px past its rest without the scaling and 10 px with it, and the read-ahead is whole while the speed is kept.
* **Not established** Whether 17 px at a hard stop is seen by a person, and at which lead the trade is best for them: that is a live comparison (the Feel panel has the read-ahead switch). Ten stops.

## R-5 — Corrections and fixes after independent review 05 (no experiment)

* **Date** 2026-12-08 · Review: `docs/reviews/2026-12-08-review-05-astra-response.md` (GPT Astra 6.2, extra-high reasoning, read-only, sanitised package). Triage, finding by finding with what is still owed: `…-review-05-triage.md`
* **What the review found** Three blockers in the path from the engine to what acts on a pinch, all in things the app inferred instead of being told: a pinch that confirmed a menu item also pressed the Mac's button and could score a target; a packet delivered twice counted as the source being alive, so a held button could stay down for ever, and after a timeout the same physical pinch pressed again; after a queue overflow the end of a later pinch closed an earlier, retracted one as a committed click. Thirteen major findings around them (seeks replaying clicks, identities reused across restarts, event order across hands, commitment depending on when the display read, the desktop's ups and downs, the mouse stand-in, what the self-test can and cannot see).
* **Wrong or wider than the evidence in this ledger**
  1. R-4, "every pinch edge the engine reports reaches the demos exactly once (46/46, 47/47, 52/52, 51/51)": those four runs were on the Swift tracker's stream (`track-swift-ane.acrec`), which the entry did not say (the Python stream has 45, 47, 54, 51), and equal counts of begins and ends do not show that each reached the right hand in the right order. What is checked now is below.
  2. R-4, item 6: "7.1 px with the setting chosen" is the first gain (60 / 250, 7.06 px). The shipped gain (30 / 120) reads 6.54 px in P-1's four-take table.
  3. T-2, "an upper bound on the estimator's own error": the angle against the spoken direction bounds nothing. An estimate can agree with the cue while the hand went elsewhere. It says how well six spoken directions are told apart.
  4. T-1 / T-2 means are over 19 pinches of which 18 ended by the fingers opening; over those: 19.0 degrees mean / 43.2 worst (Swift stream) and 19.4 / 47.3 (Python). `eval_throws.py` prints both, with how many throws were asked, detected and given a velocity.
  5. The archived rule-1 table of `demo3d-a`: its own rows differ from zero expectations in 13 of 19 segments on each stream (the triage of review 04 said 0). The rescored figures in R-4 item 4 (9 and 8 of 19, six quick re-pinches each) are confirmed by the reviewer's own computation and by scoring version 3 (`*.rescored-v3.json`, both made by the same script this time).
  6. `PinchTrigger.swift` and `Filters.swift` still carried the statements R-4 had withdrawn (the thumb opening 0.20 to 1.3 within 25 ms, a centimetre, bodily sway, a recovery that cannot be seen). The comments now say what the takes showed and that the rest is not measured.
* **Fixed in code** Engine (commit `8d2a83b`, 78 interaction tests): a number for every pinch, the commit as an event, what was done with each packet, identities across restarts, fingers outside the image while a pinch is held, identity of a hand that stopped while unseen, the release velocity at 30 samples per second and across a hole. App: one ordered queue of numbered events; the pipeline alone decides that a source stopped; nothing is delivered in part after an overflow; a reader that makes up only cancellations and keeps the order a consumer reads in; one routing function (menu first, then demo and Mac pointer on what the menu leaves); desktop button bookkeeping; replay seeks that report nothing from before the destination; one network sender at a time. Scorer version 3 (unknown labels flagged, not scored). Details per finding in the triage.
* **Checked by** Package tests (78). `--selftest` on both tracker streams of the four takes: the pointers say, event by event and in order, what a second engine on the same packets reports (hand, begin / commit / end, how it ended, press point, release velocity): 130, 141, 157, 152 events on the Python stream and 133, 141, 155, 152 on the Swift one, no mismatch. Twenty scripted sequences through the real pipeline and reader (`InputSelfCheck`), twenty-one of the pointer driver, five through the real routing with a recording desktop (`RoutingSelfCheck`). Pinch by pinch, the engine after these changes reports the same pinches (start, end, cancellation) as the saved runs on all eight streams.
* **Engine changes adopted on reading, with no evidence either way from the takes** Fingers outside the image decide nothing while a pinch is held; the identity cost from the nearer of where a hand was and where it was heading; four samples for a release velocity. None changes a pinch or a throw on the eight streams, so the takes neither support nor contradict them; each has a unit test of the sequence the reviewer described.
* **Accepted, not done** (in the triage): no bound in time on a click delivered after a display stall; doubts that restart or time out as releases (finding 11); association without uncertainty, shape or handedness (9); a session id in the wire format (10); the release pose at the credited time and velocity availability for the demos (13); prediction of fingertips and depth (14); a queue of mouse edges (16); and everything that needs the phone.
* **Standing consequence** Nothing in R-5 has been tried with live hands. The reviewer's five most likely first-minute failures are the checklist for the first session (end of the triage).

## T-3 — The tilt-free hand size inside the engine: adopted for the height, with a switch

* **Date** 2026-12-08 · **Status** DEVELOPMENT OBSERVATION (takes `demo3d-a` and `air-v1-a`, one person, both tracker streams; nobody measured the real height) · Script: `perception/studies/2026-12-08-pinch-and-depth/tilt_free_engine.py`; code: `ACInteraction/PalmScale.swift`, `SpatialEstimator.Parameters.tiltFreeSize`, `acrec-stats --set tiltFree=0|1`
* **Question** T-2 measured the affine scale outside the engine with a template from the take it was scored on, and left it unbuilt. Built into the engine with one fixed template (the median flat-palm shape over the four takes), does the height the demos get hold still better while the hand stays in place, and what happens to the throws?
* **Method** For every scripted segment that keeps the hand in place, the spread (95th minus 5th percentile over the median) of the engine's distance from the camera for the hand seen most, from the go cue to the stop cue, with the size from the palm triangle and from `PalmScale`. Throws as in T-1 (`eval_throws.py`).
* **Result** Python stream (the Swift stream is within 0.2 points everywhere):

  | Segment | Palm triangle | Tilt-free |
  |---|---|---|
  | hover_still (demo3d-a / air-v1-a) | 10.9 / 6.6 % | 9.7 / 4.8 % |
  | hover_braced | 6.4 % | 6.9 % |
  | pinch_hold_still / pinch_slow / pinch_fast | 15.4 / 12.3 / 9.9 % | 10.5 / 10.7 / 7.4 % |
  | pinch_curled / half_pinch | 17.5 / 15.3 % | 12.5 / 8.4 % |
  | fist_open_pinch / fist | 22.8 / 9.1 % | 12.8 / 7.6 % |
  | wrist_roll / rotate_palm | 22.3 / 27.9 % | 15.0 / 24.7 % |
  | flip | 15.8 % | 14.9 % |
  | release_small | 8.4 % | 9.3 % |
  | fist_hold | 21.1 % | 26.5 % |
  | flip_browse / flip_pinch (palm up) | 19.1 / 20.5 % | 21.7 / 25.4 % |

  Smaller in 12 of 17 segments, larger in 5, on each stream. Throws, mean / worst angle from the spoken direction over all 19 and over the 18 that ended by opening: Python 20.7 / 47.3 to 18.3 / 36.5 (19.4 / 47.3 to 17.8 / 36.5); Swift 20.3 / 44.4 to 19.2 / 49.8 (19.0 / 43.2 to 18.7 / 49.8). The pinches themselves are untouched (the pinch rule is normalised by the palm triangle and does not see this size).
* **Decision** On by default (`tiltFreeSize = true`), because what the demos use the height for happens in the poses where it helps most: holding and lifting while pinched, the instrument's pitch over an open hand. It is worse where the height matters least (palm up for the menu, a held fist). The app's Feel panel has "Height ignores tilt" to compare with a live hand. Saved: `throws-*.rerun-20261208T174745Z.json` and the rule-2 reruns of the same minute.
* **Not established** That a person sees the difference; anything for a hand of other proportions (the template is this one person's, taken from the takes it was then tried on, as the reviewer of T-2 points out); the real height in any segment (a hand asked to stay in place still moves); the worst throw got worse on one stream and better on the other.

## R-6 — Corrections and fixes after independent review 06 (no experiment)

* **Date** 2026-12-08 · Review: `docs/reviews/2026-12-08-review-06-astra-response.md` (GPT Astra 6.2, extra-high reasoning, read-only, sanitised package). Triage, finding by finding, with the check that covers each and what is still open: `…-review-06-triage.md`
* **What the review found** Four blockers: the Mac's camera could stay on after the head-tracking switch went off; a mouse-up the system refused could be lost (a new press after it, Escape, the switch, quitting); fingers outside the camera's picture could hold the Mac's button indefinitely, or press it when the hand came back open; the palm-up menu still let a pinch through on the frame it closed. In the code no reviewer had read before: a crash (changing scale while strumming), sound that could sustain through a stalled display or burst when an output device returned, MIDI notes left on, a pitch marker that diverged at 60 Hz, a shader reading past its uploaded data, and unbounded or blocking work in several screens.
* **Wrong or wider than the evidence in this ledger**
  1. **T-3, the decision.** "On by default" is withdrawn. `SpatialEstimator.Parameters.tiltFreeSize` is `false` by default: the evidence is one person, a template fitted on the takes it was tried on, throws that improve on one stream and worsen on the other, and no measured height. The lab app's switch ("Height ignores tilt") starts on, because that app is used by the person whose hand the template was measured on and the poses where it is worse (palm up, a held fist) are ones in which no demo uses the height; that is a choice for a lab, not a result. The fitted size feeds the height, all three coordinates and the release velocity; the pinch rule and the matching of hands still use the palm triangle, so with the switch on the two can disagree during a wrist roll. When a fit is unavailable the last proportion is kept instead of stepping to the triangle's size.
  2. **T-3 and its script, "the spread is an upper bound on what the size adds".** It bounds nothing: the hand's own movement and the estimate's error can add or cancel. The table compares two spreads on the same samples and says no more. The "within 0.2 points on the Swift stream" has no stored rows behind it.
  3. **T-3 / T-1 throws with the default as it now is** (tilt-free off, engine `9e50f83`): 20.7 degrees mean / 47.3 worst on the Python stream and 20.3 / 44.4 on the Swift one over all 19; 19.4 / 47.3 and 19.0 / 43.2 over the 18 that ended by the fingers opening. These are T-1's figures again, as they should be. Angles are against a spoken direction, not against the hand's motion.
  4. **R-5, "the engine reports the same pinches as the saved runs".** The baseline is the runs saved after review 04 (`*.rule-v2.rerun-20261208T1719*.json`); the unsuffixed `air-v1-a` results are older and differ (the pinch beginning at 98.38 s ends at 98.89 s there and at 99.49 s later). The runs saved at 17:47 were made from an uncommitted build, with scoring version 2, and their config does not say whether the tilt-free size was on (it was).
  5. **R-5, "130, 141, 157, 152 and 133, 141, 155, 152 events, no mismatch".** True of the self-test's output at the time, which is not archived anywhere: the saved JSON files hold the engine's pinches, not the delivered events. The same counts were reproduced for commit `cc6f52f` (below), again not archived.
  6. **R-5, "nothing is delivered in part", "an up is owed until it can be posted", "replay seeks report nothing from before the destination".** Each had a counterexample in review 06 (findings 13, 2 and 16), fixed here as far as the triage says.
  7. **A-2 / commit `7cd77ea`.** The water screen was committed as a snapshot of another author's unfinished edit, and its own check failed on that commit (281 particles in one cell against its bound of 40). The self-test I reported as passing had been run on the working tree a little earlier. From `cc6f52f` on, a commit of app work is built and self-tested in a separate worktree from exactly what is staged.
* **Fixed in code** Engine `9e50f83` (81 interaction tests): a pinch is watched only on samples whose fingertips can be used; a blind hold ends cancelled after `maxBlind` = 0.3 s and the hand must be seen open again; a pinch too briefly watched to count, last seen closed and found open after a stretch unseen, is not a click; being found where an identity was last seen costs more than where it was heading; one hand that fits two identities, one of them pinching, ends what they held. App core `706e864`, `ffa4f78`: a release owed to the desktop survives everything and comes first; a pinch has one destination (menu, else desktop when clicking is on, else demo); sources hand over by token (replay), by connection (network) and on one queue (Mac camera). The delegated screens `cc6f52f`: see the triage, row by row.
* **Checked by** 81 engine tests; 46 Python tests (5 new, of the scorer's own rules). `--selftest` exit 0 on both tracker streams of the four takes for the tree of `cc6f52f` built alone: 14 checks, and the pointers say event by event what a second engine reports (130, 141, 157, 152 events on the Python stream; 133, 141, 155, 152 on the Swift one). Pinch by pinch, the engine after `9e50f83` reports the same pinches (start, end within 1 ms, cancellation) as the 17:47 runs on all eight streams, and every scripted segment scores the same; none ends "unseen". Saved from commit `d7f72df` with engine and scorer committed: `*.rule-v2.rerun-20261208T1852*.json` (scoring version 4) and `throws-*.rerun-20261208T185211Z.json`.
* **Engine changes adopted on reading, with no evidence either way from the takes** `maxBlind` (0.3 s), the watched-time rule, `stoppedPenalty` (0.5 hand sizes) and the one-observation ambiguity rule change no pinch on the eight streams: the takes neither support nor contradict them. Each has a unit test of the sequence the reviewer described; the three values are provisional and unmeasured.
* **Accepted, not done** (in the triage): SceneKit's drawable is still requested on the main thread; events are still delivered with the hover pose, one per hand per frame, with no bound on how late an end can arrive behind another hand's queue; a queue of mouse edges; an oracle for the self-test that is not the engine itself; doubts that end as ordinary releases; the pose at the credited release time; two network senders in a scripted check.
* **Standing consequence** Nothing in R-6 has been tried with live hands, a real camera, a real audio device, a DAW or the real desktop. The reviewer's eight most likely first-ten-minute failures, and the first measurement to make with the phone (committed actions on deliberate near-touches, labelled from footage before the event log is read), are at the end of the triage.

## R-7 — Corrections and fixes after independent review 07 (no experiment)

* **Date** 2026-12-08 · Review: `docs/reviews/2026-12-08-review-07-astra-response.md` (GPT Astra 6.2, extra-high reasoning, read-only, sanitised package). Triage, finding by finding, with the check that covers each and what is still open: `…-review-07-triage.md`
* **What the review found** Of review 06's four blockers, two were closed (the head camera's lifecycle, the menu's closing frame) and two were not: the rule for fingers nobody sees still let a pinch commit and then end as not seen, with a deadline that depended on which sample arrived; and the desktop button was safe only against the stand-in it had been tested on. A new blocker: with the desktop taking the pinches the demo was given the hands "open", and a pinch made with curled fingers cleared the Paint canvas. Thirteen majors, one of them a crash (a sender that restarts its packet numbering), most of the rest a fix narrower than its claim.
* **Wrong or wider than the evidence in this ledger**
  1. **R-6, "a blind hold ends cancelled after `maxBlind`" and "a pinch too briefly watched to count … ends the same way: it is not a click".** Both had counterexamples (review 07, findings 1 and 2): a pinch 145 ms old committed during the 20 ms its opening is debounced for and ended as not seen one sample later; a usable sample arriving after the deadline revived the pinch, and one closed-looking sample every 0.29 s held it for ever.
  2. **R-6, "Water and Particles never wait for a drawable".** Withdrawn: both asked for the drawable on the frame path. What they did not wait for was a command buffer.
  3. **R-6, "an up is owed until it can be posted" as closing the desktop blocker.** True of the stand-in desk only. On the real path a post succeeds when the event object can be made, and nothing asked the system whether the button moved.
  4. **R-6, "while the desktop has the pinches the demo sees open hands".** The hands kept `isFist`, the aperture and the pinch point.
  5. **R-6, the one-observation ambiguity rule and `stoppedPenalty`.** The rule ended the hand that was not observed, on one packet, with a throw velocity; the penalty also shortened the reach of the match gate from 1.5 to 1.0 hand sizes for a hand that braked.
  6. **R-6, the reason for the tilt-free size staying on in the lab app** ("what the demos use the height for happens in the poses where it helps"). Withdrawn: the instrument reads height in any pose and the board uses it while a card is held. What stands: the switch is the template owner's labelled A/B condition, off in the engine, on in the lab app, and now written into every `--stats` file and the debug log (`feel`).
  7. **Review 07's package** was built from the working tree while another author was mid-edit; its finding 10 (a Physics check contradicting the implementation) is true of that snapshot and of no commit. Packages are built from a commit from now on.
* **Fixed in code** Engine `374cd45` (92 interaction tests, 11 new): a provisional pinch found open after more than `maxGap` unseen never commits and ends as not seen unless seen closed again for `hold`; the blind deadline is tested on every sample and runs from the last usable sample that had another within `maxGap` before it; unusable samples break the count of time watched; every ending nobody saw disarms; the slowest stream the rule works on (20 per second) is stated, and below it nothing clicks. The matcher gives a doubtful hand to neither identity for up to `maxMissedSeconds`, ends in doubt carry no release velocity, and the stopping penalty no longer enters the gate. App core `7158c14`: the desktop asks the system whether the button is down and ends hand control when it is not; a commit older than 0.3 s presses nothing; the button comes up when the engine no longer holds the pinch it was pressed for; takeover is judged on a pointer that moved; the demo gets no hands while the desktop has the pinches; desktop clicks only under pinch rule 2; the SceneKit drawable is asked for off the main thread, a frame ahead; a replay load revokes the old take at once; a sender that reconnects takes over with its first packet; the numbering restart no longer traps; the mouse fence; one queue for both users of the Mac camera. In the same commit, by their authors: one queue and a decision at configure time for the two users of the Mac camera, Targets' presentation rule, Board's snapshots, Paint's rule. In `9fa8346`, by their authors: MIDI debts and leases, audio recovery and mute, the menu's trace, focus loss and settle clock, Particles' drawable. Water is not in these commits (below).
* **Checked by** 92 engine tests; 46 Python tests. The eight recorded streams give the same 393 pinches (start, end, how they ended) and the same scores as the results saved for R-6; saved again from the committed engine (`*.rule-v2.rerun-20261208T2003*.json`, `throws-*.rerun-20261208T200349Z.json`: provenance names `374cd45`, engine and scorer paths clean, and the throw reports now name their stream and annotations by hash). Throws unchanged: 20.7 degrees mean / 47.3 worst (Python stream) and 20.3 / 44.4 (Swift) over all 19; 19.4 / 47.3 and 19.0 / 43.2 over the 18 that ended by opening. `--selftest` for each of the three commits built alone in a worktree: exit 0 on the eight streams for `374cd45` and `7158c14`, and on seven of eight for `9fa8346` (the eighth is the Water check failing by chance, below), with 130, 141, 157, 152 (Python stream) and 133, 141, 155, 152 (Swift stream) events delivered, as before. The self-test output is not archived.
* **Engine changes adopted on reading, with no evidence either way from the takes** Every change of this entry to `PinchTrigger` and the matcher leaves the eight streams' pinches as they were: the takes neither support nor contradict them. Each has a unit test built from the reviewer's sequence.
* **Measured in the window** (12 s of `demo3d-a` from 228 s, `AIRCONTROL_DEBUG=1`, about 1,400 frames at 120 Hz, the machine busy with other builds) Physics and 3D object with the drawable asked for ahead of time: one frame without a drawable (the first), 4 and 5 late frames, all within the first eight frames or at the snapshot; with the old path (`AIRCONTROL_SCENE_SYNC=1`) 2 and 4 late frames, in the same places. So no difference in a window that is neither covered nor resized: what the change buys is that the main thread cannot wait there, which this measurement does not exercise.
* **Open: Water** Its frame budget (triage 06) and review 07's findings 6 (its half) and 17 were with its author when this entry was written. Its committed check is also not reproducible: `water.crossingHands` measured 125 particles in one cell against its bound of 120 in one of 32 self-test runs of the same committed code today (range 76 to 125), which is the "relaxed test" of finding 17 failing by chance. The run that failed was one of the eight made to verify the commit of sound, instrument, menu and particles, none of which it touches; that stream was run again three times on the same build and passed each time (92, 105, 103).
* **Declined, with the argument in the triage** A sender whose packets arrive late but in order keeps its place; a pinch that begins within the one display frame in which a routing switch is flipped is dropped with that frame.
* **Accepted, not done** Posted events are not tagged as this app's own; events are still delivered with the hover pose, one per hand per frame (the desktop no longer depends on it; the demos can still hear of an end a few frames late); no check exhausts a layer's drawables, covers or resizes a window; an oracle that is not the engine; the scorer still counts uncommitted attempts among `pinches`.
* **Standing consequence** Nothing in R-7 has been tried with live hands, a real camera, a real audio device, a DAW or the real desktop. The reviewer's answer on a first session stands: the demos, yes, supervised; the Mac pointer moving without clicks, after the takeover and Escape have been seen to work once; clicking, not until then, and first on a window that does not matter. One thing to watch for on the real desktop is new with this entry: if the system's button state does not settle within 0.1 s of a posted press, hand control will end itself on every click.

## R-8 — Corrections and fixes after independent review 08 (no experiment)

* **Date** 2026-12-08 · Review: `docs/reviews/2026-12-08-review-08-astra-response.md` (GPT Astra 6.2, extra-high reasoning, read-only, sanitised package built from a clean checkout of `1247335`). Triage, finding by finding, with the check that covers each and what is still open: `…-review-08-triage.md`
* **What the review found** Three blockers, seventeen majors, one minor. The blockers are review 07's again, one step further in: the desktop forgot a press the system had not applied yet; packets without the hand never reached the pinch rule, so a hand present on alternate packets was "continuously watched" and could commit; a pinch held while the hands changed owner arrived at the new owner as a fist and cleared Paint. The answer on a first session is unchanged: the demos, yes, supervised; the Mac pointer moving without clicks, conditionally; clicking, no
* **Wrong or wider than the evidence in this ledger**
  1. **R-7, "the blind deadline runs from the last watched moment" and "a pinch nobody saw open never commits".** True only of the samples the trigger was given, and it was given matched hands only. Counterexample (review 08, finding 2): a valid closed hand and an empty packet alternating at 120 per second committed after 150 ms. Fixed: every identity's trigger hears of every packet.
  2. **R-7, "the slowest stream the rule works on (20 per second) is stated".** Wrong in both directions. At exactly 20 per second nothing begins (two samples in the size history, three needed); and a stream that slows during an opening still releases across a 60 ms gap, which the test did not show because it started slow. What stands: 25 per second is the slowest stream tested, and the release grace across a short gap is a decision, described as one.
  3. **R-7's standing consequence, "if the system's button state does not settle within 0.1 s … hand control will end itself on every click", and the triage's "visible and safe".** Visible, not safe: ending hand control there also forgot the press. It now posts the release as every end does.
  4. **R-7, physical takeover.** Judged against the previous reading of the pointer, so a slow hand on the trackpad (three pixels per reading) was never noticed, nor a click that moves nothing. Now judged against what was sent, and by mouse events without this app's tag.
  5. **R-7, "the demo is given no hands while the desktop has the pinches".** True in steady state and false on the frames around a change of owner.
  6. **R-7 and triage 07, the tally of review 07.** Four blockers (findings 1–4), twelve majors (5–16), one minor (17); not "three blockers and fourteen other findings", and not "thirteen majors".
  7. **R-7, item 7, "true of that snapshot and of no commit".** Not something the package or this ledger can show. Withdrawn as stated; what is known is that the package was built from a tree with another author's unfinished edit in it.
  8. **R-7, "Open: Water … 125 against its bound of 120 in one of 32 runs".** The figure is right and the framing too kind: the check compared one extreme value with a bound inside its own run-to-run spread. It did it again while this entry's commits were being verified (122, once in the 8 + 3 runs of `1920332`).
  9. **R-7, "Checked by": the checks named for the delegated fixes.** Several could pass with the fix removed (review 08, table C). Reworked by their authors; for sound, instrument and MIDI each bug was put back and its check seen to fail.
* **Fixed in code** Engine `d2bd30d` (99 interaction tests, 7 new): packets without the hand reach every trigger as "not seen" and earn nothing; the blind deadline is kept on them; the matcher compares the best assignment with the best one that gives the same observation another existing identity, and the brake penalty only ranks; `HandState.isFist` needs the index curled too. App core, sources, head camera and 2D demos `1920332`: the button reconciliation forgets nothing; takeover by what was sent and by tagged events; a second numbered click survives the first one's release; a held pinch crossing a change of owner is quarantined in the reader; the change of owner is noticed before the read; `Pointer.sampleTime` per hand, `beganAge`, capture age in `commitAge`; the scene view's drawable has a lifecycle; the camera hook follows a real start; the replay transport waits for the take; a reconnecting sender is the sender at once; Targets by the time the fingers closed; Board and Paint rollbacks. Sound, instrument, menu, particles `75baeda`. Water `4836e9d`
* **Checked by** 99 engine tests; 46 Python tests. Each commit built in a clean worktree of its parent plus the staged change, with the app's self-test on the eight recorded streams: `d2bd30d` 8 of 8; `1920332` 7 of 8 (the Water bound of item 8; that stream three more times, passed); `75baeda` 8 of 8; `4836e9d` 8 of 8. Delivered events 130/141/157/152 (Python stream) and 133/141/155/152 (Swift), as in R-7. The eight self-test reports of `4836e9d` are saved (`bench/results/G0-target-geometry/<take>/selftest/<stream>.4836e9d.json`): the first app-level evidence in the repository. The eight streams give the same 393 pinch records and the same throw figures as R-7 (20.7 degrees mean / 47.3 worst, Python stream; 20.3 / 44.4, Swift); saved again from the committed engine (`*.rerun-20261208T2058*Z.json`, `throws-*.rerun-20261208T20590*Z.json`, provenance `d2bd30d`), each equal to its R-7 report apart from `provenance`. Two new checks were tried against the code without the fix and failed there (`input.heldPinchIsNothingToTheNextConsumer`: a fist on 120 of 120 frames; `input.heldPinchDoesNotClearPaintWhenTheHandsBecomeIts`: the canvas cleared)
* **Engine changes adopted on reading, with no evidence either way from the takes** All of them, again: the eight streams' pinches are as they were. Each has a unit test built from the reviewer's sequence. The takes contain no hand that disappears on alternate packets and no third identity
* **Measured in the window** (12 s of `demo3d-a` from 228 s, `AIRCONTROL_DEBUG=1`, about 1,400 frames at 120 Hz, built from `4836e9d`, no other build running, one run per screen) After the first second and before the closing snapshot: no late frame on 3D object, Physics, Drag board, Targets, Particles, Water; one on Air paint and one on Instrument, each 16.6 ms between two fires with the tick at 0.1 ms and the draw at 0.0 ms (the display's timer, not the app's work). Water's 12 late frames are all in its first half second, with ticks of 0.4 ms at most. Measured the same way on `1247335`, before these changes, Water had 14 late frames after the first second, the worst 75 ms (a figure not recorded in R-7); its author's own three runs after the change gave 0, 0 and 3. The scenes: one frame without a drawable (the first), GPU 0.8 and 1.3 ms a frame
* **Water** (its author's measurements, 25 self-test runs on three takes, and three windows) Free water at most 35 particles in a cell (measured 15–20); pressed water, 90th percentile of a phase's per-step peaks at most 80 (crossing hands 43–51) and no step over 400 (132–212; 1057 and growing before the relief rule); back under 35 within 2 s (under 0.02 s). In the eight verification runs: 43–49, 140–200, at most 20. Mean GPU frame 4.1–4.4 ms in a window; **worst 8.8–13.6 ms against a target of 7**: open. A governor limits a frame's substeps while the frame time is over 75 % of the display interval; holding it at 60 % was tried and abandoned (the GPU clocks down with less work, the same work then measures longer, and the governor cut again until the water ran at 45 % of real time)
* **Not exercised by anything** The real desktop (button state, event tags, a display edge, Escape); a camera; a live hand; a second sender; a real audio device going away; a MIDI receiver; a window hidden, resized or left without drawables (review 08, finding 10, has no check); the replay transport during a load and the network handover (finding 18, no check)
* **Accepted, not done** An up the system accepted is taken as delivered (there is nothing to wait for but a later reading); with no packets at all a hold is bounded by the pipeline's 0.5 s, not by `maxBlind`; fingertips flickering in and out of view at 60 per second or faster keep a provisional pinch alive without ever committing it; the mouse stand-in collapses several clicks between two reads; Targets cannot know when a target was presented; Particles cannot observe a presentation in its checks; the scene clock is one for all views
* **Standing consequence** Nothing in R-8 has been tried with live hands, a real camera, a real audio device, a DAW or the real desktop. The first session's order stands: demos first, supervised; then the pointer moving, after a slow takeover and Escape have been seen to stop it; clicking last, on a window that does not matter. The first ten minutes with the phone are the reviewer's three observations (review 08, section E): labelled near-touches against the log; a provisional pinch and a committed drag taken out of view and back, once with the whole hand missing on alternate packets; a slow physical takeover, a display edge and Escape in move-only mode.

## R-9 — Corrections and fixes after independent review 09 (no experiment)

* **Date** 2026-12-08 · Review: `docs/reviews/2026-12-08-review-09-astra-response.md` (GPT Astra 6.2, extra-high reasoning, read-only, sanitised package built from a clean checkout of `427a4ef`). Triage, finding by finding: `…-review-09-triage.md`
* **What the review found** Four blockers, fifteen majors, one minor. Three blockers are review 08's three places again (a release taken as delivered when the event could be made; time earned across a hole before a pinch begins; the fence around a change of owner applied on one of the reader's two paths and lifted too early). The fourth is a regression made in answer to review 08: the matcher preferred the assignment that continued the most identities, and a hand that had just appeared could take a held pinch. The answer on a first session is unchanged for the third review running: the demos, yes, supervised; the Mac pointer moving without clicks, conditionally; clicking, no
* **Wrong or wider than the evidence in this ledger**
  1. **R-8, "Fixed in code": the matcher "compares the best assignment with the best one that gives the same observation another existing identity".** It also chose the assignment with the most identities continued, which R-8 does not say and which was wrong: with A at 0 holding a pinch, B at 1.4 not in the packet and hands seen at 0 and at -1.3, the newcomer was made A (review 09, finding 4). Engine `d2bd30d` to `79135c7` has this defect. A new identity costs `matchRadius` again.
  2. **R-8, item 1's remedy, "every identity's trigger hears of every packet".** It did, and the pinch rule still let the dwell before a begin run through packets without the hand (finding 2).
  3. **R-8, "a held pinch crossing a change of owner is quarantined in the reader".** On one of two paths, and only until the engine saw the pinch end (finding 3).
  4. **R-8, "the button reconciliation forgets nothing".** Of the press. A release was still taken as delivered when the event could be made (finding 1).
  5. **R-8, "a reconnecting sender is the sender at once".** Withdrawn (finding 9): it gave the hands to a connection that might send none.
  6. **R-8, "The takes contain no hand that disappears on alternate packets and no third identity".** Withdrawn. Nothing was counted to support the first half, and the stored report contradicts the second: in `demo3d-a` (Python stream) identity 12 spans 190.3 to 316.0 s, identity 15 is seen at 237.718 s and identity 16 first appears 37.5 ms later, so three engine identities are alive together there. What they are physically is not known.
  7. **R-8, "Measured in the window".** (a) "the display's timer, not the app's work" for the two 16.6 ms gaps: a tick of 0.1 ms and a draw of 0.0 ms before a late fire do not show what the main thread did in between; the cause is not known. (b) "GPU 0.8 and 1.3 ms a frame" for 3D object and Physics: those frames were drawn at half the display's resolution (next item). At full resolution the same runs give 3.3 and 2.8 ms.
  8. **`1920332` to `427a4ef`: the 3D scenes were drawn at one pixel per point.** The frame clock was changed to call the scene view's own frame method instead of `MTKView.draw()` (review 08, finding 10), and with that nothing passed the view's drawable size to its layer: a 1210 x 796 point view drew 1210 x 796 pixels on a 2x display, stayed at its first size after a resize, and the adaptive render scale did nothing. Neither the self-test nor the snapshots I looked at showed it. Found by `sceneView.aChangeOfShapeIsMappedPerAxis`, written afterwards for that finding; fixed in `79135c7` (2420 x 1592 pixels for that view).
  9. **R-8, "Checked by".** The table of four verifications, the three retries and "tried against the code without the fix" are true and left no file: only the last commit's eight reports were stored. From `79135c7` on, the eight self-test reports of every verified commit are saved.
  10. **R-8, Water's bounds as bounds on the water.** They bound what the end of a submitted frame looks like in four scripted phases; penetration into the hands was reported and not judged (finding 14).
* **Fixed in code** Engine `8f5cbf2` (103 interaction tests, 4 new, each failing on the engine as reviewed): the cheapest complete assignment with a cost for every new identity; a hold that two hands in sight could each be continuing ends, cancelled; every identity within the margin is considered; the dwell and the clear stretch start again after a packet without usable fingers; the blind deadline is resolved before an identity is given up; `HandState.observedAt`. App core and sources `d4bd63a`: a release stays unconfirmed until the system is read back as up, and is posted again while it says down; no press over a button somebody holds; the fence on every outgoing pointer, for every hand with a pinch from before the change, until it has been seen open; the boundary of a change of owner is the moment of the change; a begin's age includes the engine's dwell; a hand that left says when the engine last saw it; the scene view's AppKit entry; the camera hook follows the format write; the hands go to whoever sends a hand packet first; a failed replay load keeps no seek. Head camera, Targets, Board, Paint, sound, instrument `626b57c`. Menu and particles `e9bcf66`. Water: findings 12 to 14 were with its author when this entry was written and are in none of these commits
* **Checked by** 103 engine tests; 46 Python tests. Each commit built in a clean worktree of its parent plus the staged change, with the app's self-test (15 checks since `79135c7`) on the eight recorded streams: `79135c7`, `8f5cbf2`, `d4bd63a`, `626b57c`, `e9bcf66`: 8 of 8 each, reports saved as `bench/results/G0-target-geometry/<take>/selftest/<stream>.<commit>.json`. Delivered events 130/141/157/152 (Python stream) and 133/141/155/152 (Swift), as in R-8. The eight streams give the same 393 pinch records and the same throw figures as R-8; saved again from the committed engine (`*.rerun-20261208T2207*Z.json`, provenance `8f5cbf2`, engine and scorer paths clean), each equal to its R-8 report apart from `provenance`. The mutation runs of this round are in the commit messages and still leave no file: for the engine, the four new tests were run against `79135c7`'s two engine sources and failed; the sound, instrument, head, Board, Paint, menu and particles authors each reverted their fixes in a scratch copy and report their checks failing
* **Engine changes adopted on reading, with no evidence either way from the takes** All of them, a fourth time: the eight streams' pinch records are as they were at `374cd45`. That is replay parity on four performances seen by two trackers, and nothing more: it does not show that the clicks were right, nor that the sequences these changes are about never occur in them
* **Accepted, not done** An OS-observed trace of downs and ups through delayed delivery, takeover, disable and quit (the reviewer's condition for clicking; it needs the real desktop); telling a physical press from a synthetic one where the tag does not survive; cancelling a drawable request already blocked in the layer; matcher decisions and missing-hand runs per packet in the stored reports; build and input hashes inside the self-test report; window traces. Declined: masking a fenced hand's position, height and landmarks (an empty hand that is there also moves water)
* **Standing consequence** Nothing in R-9 has been tried with live hands, a real camera, a real audio device, a DAW or the real desktop. Three reviews in a row have found a new way for each of the same three things to go wrong (who owns the desktop button, what counts as watching a pinch, what a hand carries across a change of owner), each found by reading and none by use. The order of a first session stands, and the desktop comes last in it.

## R-10 — Corrections and fixes after independent review 10 (no experiment)

* **Date** 2026-12-08 · Review: `docs/reviews/2026-12-08-review-10-astra-response.md` (GPT Astra 6.2, extra-high reasoning, read-only, sanitised package built from a clean checkout of `f5cba33`). Triage, finding by finding: `…-review-10-triage.md`
* **What the review found** Five blockers, fourteen majors, two minors, all five blockers in the three places of the three reviews before it (whose press the Mac's button is; what a pinch may do across a change of owner; which identity a hand continues). The answer on a first session is unchanged for the fourth review running: the demos, yes, supervised; the Mac pointer moving without clicks, conditionally; clicking, no
* **Wrong or wider than the evidence in this ledger**
  1. **R-9, "a release stays unconfirmed until the system is read back as up".** The first read that said "up" settled it, and a press still on its way also reads "up" (finding 1). Nothing stopped the pointer moving, or a second press, while a release was unsettled (finding 2).
  2. **R-9, "the boundary of a change of owner is the moment of the change".** What was compared with that moment was the arrival of the packet that announced a pinch, a dwell and a packet's age after the fingers closed (finding 3).
  3. **R-9, "the fence on every outgoing pointer … until it has been seen open".** It was forgotten whenever the reader showed no pointer for the hand; "open" was not asked of fingertips in view; a relaxed hand is never "open"; a fenced hand's palm still opened the menu (findings 4 and 7).
  4. **R-9, "a hold that two hands in sight could each be continuing ends, cancelled" and "every identity within the margin is considered".** With three identities the other hand kept another hold it could not be said to own; ties under the cost ceiling went to whichever identity was listed first; an exchange was declared from two assignments neither of which was the exchange (findings 5 and 6). Engine `8f5cbf2` to `207bc5e` has these.
  5. **R-9, "the blind deadline is resolved before an identity is given up".** It was asked first whenever both deadlines had passed, against the engine's own comment that the earlier one decides (finding 10).
  6. **R-9, "a hand that left says when the engine last saw it".** Under the pose the reader had last drawn, up to six packets older (finding 8).
  7. **R-9, "a begin's age includes the engine's dwell".** True of a begin. A quick click's release, which the engine backdates, was not counted in the age of the commit that comes with it (finding 11).
  8. **R-9, "the scene view's AppKit entry".** The frame clock's own entry did not ask the same question, and an attempt that drew nothing used the fire up (finding 14).
  9. **Two of R-9's checks passed for a reason that was not the rule.** `routing.anUpThatWentThroughIsNotRepeatedOverSomebodyElsesPress` compared a real uptime with a stand-in clock that starts at zero; `input.aPinchBegunAfterTheChangeIsTheNewConsumers` looked for hand A on the wrong side of a mirrored canvas and passed if A was not there.
  10. **`0e94be8`, this round's own first commit.** `sceneView.aViewWithoutSizeKeepsNothing` failed once in eight runs while another process loaded the GPU: the "no size" case came after the GPU admission and the view kept a drawable. Fixed in `2e4eea7`.
  11. **R-9, "Water: findings 12 to 14 were with its author".** Done in `cdf4f54`. The code R-8 and R-9 describe ran, on a 60 Hz stand-in, at 0.577 of real time while reporting full speed; left 2 frames on the GPU when a picture buffer could not be made; read a dropped ball reused ten times as a throw of 0.68.
* **Fixed in code** Engine, reader, Mac pointer, scene view, network owner, camera, packager `0e94be8` (110 interaction tests, 7 new), follow-up `2e4eea7`. Head camera, Board, Paint, sound, instrument `f0f16b2`. Menu and particles `ad9ceb2`. Reader check 29 as the reviewer's own sequence `9216012`. Water (review 09's findings) `cdf4f54`. What each does is in the triage and in the commit messages. New: `AIRCONTROL_POINTER_LOG=<file>` writes what the Mac-pointer class posts and sees, for the first session on the real desktop (`apps/AirControlLab/README.md`)
* **Checked by** 110 engine tests; 46 Python tests. Clean worktree of the parent plus the staged change, app self-test (15 checks) on the eight recorded streams: `0e94be8` 8 of 8; `2e4eea7` + `f0f16b2` + `ad9ceb2` verified as one tree, 8 of 8, after a first run of 7 of 8 (item 10); `9216012` + `cdf4f54` as one tree, 8 of 8. Reports saved as `bench/results/G0-target-geometry/<take>/selftest/<stream>.<commit>.json` for `207bc5e`, `0e94be8`, `ad9ceb2`, `cdf4f54`. Delivered events 130/141/157/152 (Python stream) and 133/141/155/152 (Swift), as in R-9. The same 393 pinch records and the same throw figures; saved again (`*.rerun-20261209T0012*Z.json`, provenance `ad9ceb2` with uncommitted changes outside the engine and scorer), each equal to its R-9 report apart from `provenance`. Against the code as reviewed: 6 of the 7 new engine tests fail on `207bc5e`'s engine on the assertion written for them and the 7th does not compile there; the six new or tightened reader checks fail on `207bc5e`'s reader (one of them only because a stubbed field is never set). The new Mac-pointer checks were **not** run against the class as reviewed: it does not compile against the stand-in desktop they use
* **Measured in the window** (replay of `demo3d-a` from 228 s, the Mac's own 120 Hz display; this session's terminal and agent were running throughout; what else the machine was drawing was not recorded) Counted: fires that came one refresh late (16.7 ms since the one before), after the first 120 fires; the tick before each took 0.4 ms or less. Build `cdf4f54`, 12 s runs: 3D object 0, Physics 0, Water 2, Particles 1, Instrument 2, Board 19, Paint 10, Targets 13. The same binary again, 90 s runs: Board 151, then 6; Targets 88; Paint 9; 3D object 10; and in each of those five runs one fire 31 to 40 ms late about 29.5 s in, cause not looked for. Interleaved 25 s runs of the build as reviewed (`207bc5e`) and this one: Board 2, 6, 12 against 1, 6, 10; Targets 48, 39, 38 against 8, 46, 33. The build before this round, measured at 19:48 the same way: 0 on Board, Paint and Targets. So: no difference between the two builds that these runs can show; a twenty-five-fold difference between two runs of one binary; and more skipped fires on the 2D screens in the evening than in the afternoon, with either build. **The cause is not known.** One hypothesis was not tested (the run was declined): the frame clock asks for "at least 60, preferably 120" frames a second, which permits the system to deliver a frame at 60
* **Engine changes adopted on reading, with no evidence either way from the takes** All of them, a fifth time
* **Accepted, not done** A.2, packets lost in transit before a pinch begins (needs labelled near-touches). A.4's case, kept on purpose (a cost for an identity being absent would be the principled change; not built). An age converted for a replay at another speed. A fence that survives the engine giving the identity up. Board's late release paired with the other hand's pose at the release. An instrument note in flight at a gap. Every scene-view case still runs on a view in no window. The quit handshake has never run
* **Not independently reviewed** No review 11 was asked for. The reviewer's own answer to "what evidence next" is that two of the three places need the Mac and the phone, not another reading; and four reviews of fixes to the same three places have each found the fixes wanting
* **Standing consequence** Nothing in R-10 has been tried with live hands, a real camera, a real audio device, a DAW, a second sender or the real desktop. The order of a first session stands, with the pointer's observation log on, and the desktop comes last in it.

## L-3 — A live session at night, after the trims: the phone's tracker kept losing the hand (204 s seen, cause not found)

* **Date** 2026-12-08, 22:51, artificial light · **Status** OBSERVED once, n = 1 person, not explained
* **Setup** Phone app unchanged since L-2. `stream.sh` with no time limit, `preview=0` (the first lever of research report 09 against heat), Wi-Fi, explicit host. Mac app at `a66ad7b` with the frame log on. The wireless console link dropped after 204 s; the phone went on streaming and the session went on for about nine minutes. The phone's own summary could not be pulled afterwards (device not reachable). With previews off there is **no picture** of what the camera saw. Raw, per second: `docs/hardware/iphone18-2/raw/stream-console-20261208T225101.jsonl`.
* **What the user said** The demos were much worse than in the morning: the hand not taken at times, pinches not taken, two hands not taken.
* **Result, phone (204 s)** 48,918 frames, 636 skipped in the mailbox (1.3%), 48,282 processed and sent. Frame timestamp to packet handed to the network: P50 13.43 ms (median of the seconds; L-2: 14.15). Thermal state nominal for 193 s, fair from 194 s (L-2, previews on, reached serious within seven minutes; what this one did after 204 s is not known).

  | | L-2 (11:36, daylight, 700 s) | L-3 (22:51, lamps, 204 s) |
  |---|---|---|
  | Seconds with a hand on every frame | 495 | 82 |
  | Seconds with a hand on some frames only | 80 | 60 |
  | … as a share of the seconds with any hand | 14% | 42% |
  | Frames without a hand in those seconds: median (min to max) | 159 (1 to 238) | 143 (28 to 237) |
  | Seconds with two hands on any frame | 396 | 15 |

  The losses are long, not flicker: none of the 60 seconds lost fewer than 28 frames, 34 lost 120 or more, and they come in runs (23 to 26 s into the stream: 47, 235, 200 and 152 frames without a hand, 188, 6, 37 and 88 with one). The detector ran on 95% of the processed frames, on every frame while one hand was in view (S-1); two hands were on a frame in 15 seconds only, and the user reports having held both in view.
* **Result, Mac (548 s of frame log)** 184 of 67,237 display-link fires late (0.27%), 29 of them by more than 20 ms, and one of 833 ms: the first frame of a 3D screen (A-3).
* **What is ruled out** The Mac side as the cause of the lost hand: it is lost in the phone's own counts, before anything is sent. A change in the phone app: there was none.
* **What is not known** Why. Every take, the noon ones included, was recorded at ISO 746 of the format's 750 and 3.955 ms of a 4.17 ms frame: the 240 fps ultra-wide format has no exposure left to give, so the picture is as bright as the room. But darkness alone is not shown to be enough: take `air-room` (19:22, room light, mean luma 21 of 255) had a hand on 95.6% of its frames; `air-flash` (torch at 0.3, luma 66) on 92.9%, `demo3d-a` (noon, luma 65) on 98.6%. Candidates not told apart: a darker room than `air-room`'s (22:51 against 19:22 in December), a ceiling lamp in the picture behind the hand (the exposure is automatic and meters the whole frame), where the hands were held. A run with the torch at 0.3 was started and its console dropped after 6 s with no hand in view.
* **What the Mac does that makes a lost hand cost more** An identity unseen for 0.1 s is forgotten and its hold cancelled; the hand that comes back is a new one and must be seen open (aperture above 0.70) before it can pinch. Not changed: there is no recording of such a session to try a change on.
* **Done about it** The Mac app now keeps every live stream on disk (`7e0ff7c`: packets, arrival times, two previews a second), so the next session of this kind can be replayed and its pictures looked at.
* **Next (needs the phone)** One session with `preview=2`, by cable if the wireless link is not stable, the same demos; then the same with `torch=0.3`. One variable at a time against this entry.

## A-3 — Lab app: the freeze on opening a 3D screen, and the display link's lowest rate

* **Date** 2026-12-08, night · **Status** MEASURED on this Mac (its own 120 Hz display), replay of `demo3d-a` from 228 s, this session's terminal and agents running
* **The freeze** In L-3 one frame took 820.8 ms to draw (the display link's next fire came 833.3 ms late): the first frame of the 3D object screen, opened about 100 s into the session. In earlier window runs the first frame of a 3D screen had cost 712 to 1,576 ms on some builds and nothing on others.
* **Cause** SceneKit builds a scene's shaders and pipelines the first time it is drawn, on the thread that draws; the system keeps them in a cache per bundle identifier. Warm cache: first frame 14 to 21 ms in the window. Cold cache (the app copied under a new bundle identifier, measured off screen at 2200x1374): 497 ms (object) and 672 ms (physics). The warm-up the screens had ran when the screen was opened (`prepare` plus four frames with everything drawn tiny), on that same first frame.
* **Change** (`8b85c20`) Both scenes are drawn twice at launch by a renderer and a queue of their own, into a 256x160 target of the view's formats, with everything that is hidden at start in view and tiny; the per-screen warm-up is gone.
* **Result, cold cache** Off screen: the view's first frame 20.7 and 20.2 ms; the warm-up itself 1,728 and 650 ms. In the window (Board, then Object at 3.5 s, Physics at 5 s): warm-up 1,977 + 747 ms in the background, worst gap between fires meanwhile 41.7 ms; opening Object 50.0 and 33.4 ms late fires, Physics 41.6 and 25.0 ms, no draw over 5 ms. A first version that put each scene back as soon as it had been drawn held the main thread for 641.6 ms (hiding one scene's things while another was being drawn); both are now put back after the last one.
* **Not measured** A 3D screen opened while the warm-up is still running. A live session.
* **The display link's lowest rate** Hypothesis from R-10's window counts (single fires one refresh late on the 2D screens): asking for 60 to 120 Hz lets the system give 60 Hz frames. Tried 60, 80 and 120 as the minimum, Targets, 12 s (about 1,410 fires), three runs each, interleaved; fires after the 120th that came late, the last one excluded (it is the snapshot being taken, 113 to 119 ms):

  | Minimum | run 1 | run 2 | run 3 |
  |---|---|---|---|
  | 60 Hz (as shipped) | 3 | 2 | 2 |
  | 80 Hz | 10 | 6 | 10 |
  | 120 Hz | 6 | 8 | 6 |

  **Refuted**: a higher minimum gave more late fires in every run, not fewer. Left at 60. The counts at 60 are also a tenth of R-10's for the same screen (13 at 12 s, 88 at 90 s); what changed in between was not isolated (the self-checks and demo code cut in `5e9d6e7`, the hour, the machine's load).

## L-4 — Low light, off line: what fails is finding the hand, brightening the picture in software does not help, the flash does

* **Date** 2026-12-08/09, night · **Status** MEASURED off line on two takes, one pass per condition, n = 1 person. Closed by the owner's decision below.
* **Question** After L-3: can a dim room make the phone's tracker lose the hand as it did, and would brightening the picture before the networks help?
* **Method** `perception/studies/2026-12-08-low-light/dark_sim.py`: the frames of a take, multiplied by a gain on their decoded 8-bit values, given to the Swift tracker the phone runs (same models, Neural Engine), one tracker per gain, all in one pass. The tracker is **reset at the start of each of five scripted segments**, so every segment begins by finding the hand again (the takes' own tracks never had to: they follow the hand from the start). Raw: `bench/results/low-light-sim/`.
* **Result** Share of each segment's frames with a hand (two hands, for `two_hands`):

  | Take, gain (mean value) | slow_move | fast_move | pinch_fast | two_hands: two hands |
  |---|---|---|---|---|
  | `air-flash` (torch 0.3), as recorded (61 to 75) | 100% | 100% | 100% | 79.7% |
  | `air-flash` × 0.3 (18 to 22) | 100% | 100% | 100% | 74.9% |
  | `air-flash` × 0.15 (9 to 11) | 100% | 100% | 100% | 68.2% |
  | `air-room` (room light), as recorded (19 to 21) | 84.3% | 98.3% | 100% | 46.3% |
  | `air-room` × 0.6 (11 to 12) | 97.7% | 95.3% | 100% | 7.3% |
  | `air-room` × 0.4 (7 to 8) | 93.4% | 89.8% | 100% | 0% |
  | `air-room` × 0.25 (about 5) | 0% | 0% | 0% | 0% |
  | `air-room` × 2 (39 to 43) | 72.6% | 98.2% | 70.3% | 48.9% |
  | `air-room` × 3 (58 to 64) | 72.8% | 97.0% | 70.1% | 0.1% |
  | `air-room` × 4 (78 to 85) | 73.8% | 97.0% | 71.2% | 31.0% |

* **Reading**
  1. Under the flash the hand is found at once after every reset, and two hands in four fifths of their segment. In room light the first hand took up to 16% of a segment (1.3 s) and the second hand more than half of its own (about 5 s). **Finding** a hand is what the dim room hurts; a hand already followed stays followed (L-3's note on `air-room`: 95.6% of its frames).
  2. It is not the numbers being small: the flash take darkened to the room take's own level, and to half of it, is tracked nearly as before (two hands: 79.7%, 74.9%, 68.2%). What the room take lacks is in the picture itself (the hand against the ceiling, the noise), not in its level.
  3. **Brightening in software does not help**: on the real dim footage a gain of 2, 3 or 4 before the networks found the hand no sooner (in `pinch_fast` it took 30% of the segment, against none as recorded), and reported a second hand in up to 3% of the frames of segments with one.
  4. Darker still, the room take finds nothing below a gain of about 0.25.
* **Limits** One pass per condition; the time to find a hand after a reset varies from run to run by seconds in the room take (compare `pinch_fast` across its rows), so these are not thresholds. Scaling 8-bit values is not less light on a sensor. L-3's own room was not recorded: this shows that a dim room can do what L-3 saw, not that it did.
* **Decision (owner, 2026-12-09)** If it is light, the flash solves it: no post-processing of the picture. Live sessions in a dim room run with `torch=0.3`. Its cost in heat is open question Q25.

## L-5 — The same night with the flash: the hand is held as in daylight (759 s); the phone still gets hot

* **Date** 2026-12-09, 00:13, the room of L-3 · **Status** OBSERVED once, n = 1 person; two things changed against L-3 (flash, link), so it is a session, not a comparison
* **Setup** `stream.sh 0 "preview=2,torch=0.3,host=…"`, phone on the cable, phone app unchanged. Mac app at `eec47b0` (launch warm-up of the 3D scenes, live recorder). Raw: `docs/hardware/iphone18-2/raw/stream-run-20261209T001321.jsonl` (the phone's summary, 751 s) and `stream-console-20261209T001321.jsonl` (its console, 759 s). The Mac's recording of the stream (177,176 packets, 1,173 previews) is local only.
* **What the user said** Much better than L-3, "spectacular"; the 3D screens and Air Paint worked well.
* **Result, phone** 179,812 frames, 66 late at the camera, 4,640 skipped in the mailbox (2.6%), 175,171 processed. Frame timestamp to packet handed to the network P50 13.60, P90 15.90, P99 18.75 ms (L-2: 14.15 / 16.40 / 19.03).

  | | L-2 (daylight) | L-3 (night, no flash) | L-5 (night, flash 0.3) |
  |---|---|---|---|
  | Seconds seen | 700 | 204 | 759 |
  | Hand on some frames only, share of the seconds with a hand | 14% | 42% | 16% |
  | Seconds with two hands on any frame | 396 | 15 | 211 |
  | Thermal: fair / serious from | (serious within 7 min) | 194 s / not seen | 70 s / 380 s |

* **The pictures** (previews kept by the Mac, looked at next to frames of the takes) The hands are lit from below against a dark ceiling: dimmer than in `air-flash`, nothing like the silhouettes of `air-room`. The phone's own note on the torch says "not active, level 0" as it did for `air-flash`: it is read the moment the torch is asked for and is not evidence either way. The mean of the whole picture (23 of 255, with or without hands) is not a measure of the light on the hand.
* **Result, Mac (663 s of frame log)** 371 late fires of about 79,000 (0.47%), 78 by more than 20 ms, the worst 62.3 ms. No frame of a 3D screen took more than 5 ms to draw (L-3: one of 820.8 ms). One tick of 20.6 ms. Packets: two gaps over 20 ms between arrivals in 759 s, one of them 1.2 s.
* **Reading** With the flash the tracker held the hands as in daylight, in the room where it had not an hour earlier. It does not separate the flash from the cable, and L-3's cause stays unproven; L-4 says the light is enough to explain it.
* **Open** Heat: serious after 6 min 20 s with two previews a second and the flash. An hour is not possible yet. The levers of research report 09 not yet tried on the phone: the detector every 4th frame while one hand is followed (D-1), a black screen, 30 fps while no hand is in view. What the flash itself costs (Q25) and what previews cost are not measured: no two sessions differ in one of them alone.

## A-4 — Lab app: the map preloaded (the view made at launch, the places fetched off screen)

(Filed as M-1 at first; the ledger already had an M-1, the model survey. Commit messages of 2026-12-09 that say "M-1" for the map mean this entry.)

* **Date** 2026-12-09 · **Status** MEASURED on recordings and with a probe; not yet tried with live hands
* **Why** The owner, before trying the new Map screen: it must not take time to load, "everything preloaded".
* **Before** (`--screen live --then map@3`, the take `air-room`, the map's start already on this Mac's disk) Opening the screen for the first time held the main thread **141.7 ms** (one fire of the display link; MapKit's view is made there), and the map said it was fully rendered 100 ms later.
* **Question 1: does a snapshot made off screen make the map view show a place sooner?** Probe `tools/map-preload-probe` (a window with an `MKMapView`; each place is shown either cold or after an `MKMapSnapshotter` snapshot with the same camera; timed until the view reports itself fully rendered). Places this Mac had never shown; numbers in `bench/results/map-preload/results.json`.

  | | cold | after a snapshot |
  |---|---|---|
  | Map (3 + 3 places) | 2.43, 1.64, 1.42 s | 0.35, 0.32, 0.32 s |
  | Satellite (2 + 2 places) | 2.34, 2.21 s | 0.15, 0.17 s |

  Yes: four to fourteen times sooner. The snapshots themselves took 1.7 to 3.2 s each.
* **What was built** (1) `MapDemo.preload`: the map view is made when the app starts and kept; while another screen is shown it sits in the window behind an opaque cover (`MapParking`), at the screens' size, showing the start, its scale already measured. The Map screen takes that view and gives it back. (2) Once the scale is measured, 48 snapshots are made one at a time at utility priority: the start and the three places the buttons fly to, at 0.5, 1, 4, 16 and 64 times the span a flight lands on, as map and as satellite, then each place tilted with 3D terrain in both. `AIRCONTROL_MAP=nowarm` turns that off.
* **After** Same run: the map reports itself loaded and fully rendered **0.3 s after launch**, while Live is shown. The switch to Map still costs late fires in its first second, as every screen's first showing does: 40.7 + 42.7, 68.2, 75.0, 39.2 + 60.8, 75.0, 66.7 + 20.1 ms in six runs, and 50.0 ms the second time in one run (Air paint 58.3 ms, Drag board 34.2 + 24.2 ms). Moving the view from its waiting place takes 1.2 to 2.5 ms; the rest is the screen being built and laid out, not looked into further. The 48 snapshots took **23.3 s** on a run where part of them was already on disk; a first launch on a Mac that has shown none of it was not measured (at 1.7 to 3.2 s each it would be about two minutes).
* **Does the fetching cost frames elsewhere?** Physics screen, 12 s of `demo3d-a`, late fires after the first half second: without it 0 and 6, with it 2 and 2 (none over 16.7 ms). No difference to see in four runs.
* **Limits** The probe is one run per place (a place is cold once per machine). What is preloaded is the start and the four places and the way between them, not wherever a hand drags the map: there MapKit fetches as it always did. How long MapKit keeps what it fetched is its own business (not measured). The late fires on the switch are counted on a replay, with no camera running.
* **Privacy** The map never asks where the user is (`showsUserLocation` off, no location manager); the places are a fixed list in the code. What goes to Apple's map service is which map tiles those places need.

## C-1 — The hand on the Mac: a touch grammar for the desktop, its distances chosen on the four takes

* **Date** 2026-12-09 · **Status** BUILT; checked on scripted hands, on the events as AppKit reads them, and on the four recorded takes read as a desktop would have received them. **Nothing was posted to a real desktop and no live hand has used it**
* **Why** The owner: this has to become a control layer for the Mac; what are the gestures, how does it fit into macOS, and do AirPods add anything. The decisions are in `docs/decisions/ADR-0002-mac-control-layer.md`. This entry is what was built and measured for it
* **What was built** (1) `DeskDriver` (pure, checked without a desktop): a quick pinch clicks, a pinch that moves scrolls on one axis and coasts when let go moving, a pinch held still takes the button and drags, a fist at rest pulls the desktop one of four ways when it opens. (2) `DeskEvents`: the scroll as a trackpad's (continuous, finger phase, momentum phase, points carried across events), and the desktop moves as the keys set on this Mac for them. (3) `SystemPointer` posts them; a new switch lets the mouse keep the pointer while the hand only gestures. (4) The clock goes on while the app is not shown. (5) `DeskHUD`, a mark beside the pointer that says what was understood (delegated; one display-sized click-through panel, 16 to 31 µs per frame at the median against 190 µs for a small window moved with the pointer). (6) An AirPods measurement tool (delegated; never run with AirPods)
* **Method for the distances** The self-test now feeds each take's hands to the real `SystemPointer` with a desktop that only keeps a list (`DeskRecord`), every switch on, and reports each gesture with its time (`desk` in the JSON); `AIRCONTROL_DESK_TRACE` writes every hand of every frame. Gestures are counted per scripted segment (`segments.json`), on a 1512 x 982 point screen
* **What the takes say about a pinch** (travel of the dragged point from where the fingers closed, points)

  | Segments | Pinches | Travel while pinched |
  |---|---|---|
  | meant as clicks: `pinch_slow`, `pinch_fast`, `release_small`, `pinch_curled`, `half_pinch` | 70 | 0 to 48 (all but three under 28) |
  | two hands clicking: `two_pinch` | 30 | 2 to 42, one of 73 |
  | meant to move: `pinch_drag`, the six throws, `pinch_lift`, `pinch_drag_slow` | 34 | 126 to 992 (a fifth pinch in `throw_forward`, where four throws were asked, travelled 32) |

  With the first value tried, 24 points, 5 of the 18 clicks of `air-room` became scrolls of a few points. **60 points** separates every click from every move in these takes. A hand asked to "pinch, then drag" passed 60 points 0.13 to 0.67 s after the fingers closed, and the slowest click lasted 0.55 s: the wait before a pinch takes the button is **0.7 s** (at a touch screen's 0.5 s, 2 of the 12 `pinch_drag` became drags). A held button does not move until the hand has gone 15 points (a pinch held still for 9 s wandered 9)
* **What the takes say about a fist** 16 fists of at least 0.2 s, none meant to pull anything. Closing the hand moved the palm up to 111 points; one fist held for 14.8 s wandered 596; a hand entering the view was called a fist for 0.27 s while it travelled 462. With the first rule (held 0.2 s, 150 points from where it closed) one of them would have opened Mission Control and one the app's windows. The rule now: the fist must first come to rest (within 40 points for 0.25 s), the pull is 180 points from there, and while no way is chosen the place it holds from follows the hand slowly (1.5 s), so drift does not add up
* **Result, constants frozen** (eight streams: four takes, the Python and the Swift tracker; the two streams agree to within one gesture)

  | Asked in the take | Count | The desktop would have received |
  |---|---|---|
  | quick clicks (`pinch_slow`, `pinch_fast`, `release_small`, `pinch_curled`) | 66 | 66 clicks |
  | two hands clicking (`two_pinch`) | 15 | 15 clicks |
  | pinch and move (`pinch_drag`) | 12 | 12 scrolls (the Swift stream: and 1 click) |
  | throws, six directions | 19 | 19 scrolls, coasting 0 to 3593 points after the release, and 1 drag |
  | pinch held still | 1 | 2 long clicks, nothing dragged |
  | fists | 13 | no pull (the 4 pinches asked after a fist: 3 clicks and a 9 point scroll) |
  | nothing (hover, moves, height, rotation, leaving, two hands, crossing) | 0 | 1 click (the engine's known false pinch in `air-v1-a`, `slow_move`) |

  **No pull of the desktop in 15.5 minutes of recordings; and no take contains a pull that was meant**, so that the fist is recognised when it is meant is shown only on scripted hands
* **The events** (`deskEvents`, nothing posted) AppKit reads the scroll events made here as a trackpad's: phases began / changed / ended, momentum began / changed / ended, precise deltas equal to the points asked, ten events of 0.4 points arriving as 4 points. The desktop keys on this Mac are the system's (nothing set): Control with an arrow
* **The clock while the app is not shown** (`AIRCONTROL_COVER_AT=3,7`, replay, the app hidden for 4 s) The window's display link fired 0 times while hidden. Before: the model was stepped 210 times in the 4 s by the stand-in timer (52 a second). Now, with the hand on the Mac: 434 times by the screen's display link (108 a second). Hidden, not covered by another app's window: that case was not produced
* **Checked by** 110 engine tests; a clean worktree of `3d1d1bb` plus this change, app self-test (23 checks: `macPointer` now 44 scripted cases of the grammar, `deskEvents`, `deskOnTake`, `deskHUD`, `headphones` new) on the eight streams: 6 of 8 at once, the other two failing the wall-clock water check only (known, README) and passing when run again alone
* **Not established** Everything a desktop and a hand would show: whether macOS and apps take the posted scroll as a trackpad's (rubber band, swipe back), the gain (2 points per point of pointer travel) and the coasting by feel, the Control-arrow keys posted from here, the mark over full-screen apps and menus and its click-through, the typing guard, the takeover with the new switches, the screen's display link under a covering window, a second display. The distances were chosen on the same takes they are reported on, from hands that were not scrolling anything; a hand that scrolls a page may behave otherwise. In "Hand points" mode the pointer follows the hand back after each stroke of a scroll (it is absolute): whether that is tolerable is for the first session. AirPods: nothing measured
||||||| parent of 3ddba67 (Every screen shown once at launch under the cover, and no cross-fade between screens)

## A-5 — Lab app: what a screen's first opening costs, every screen shown once at launch, and no cross-fade

* **Date** 2026-12-09 · **Status** MEASURED on this Mac (120 Hz display), replay of `air-flash` from 20 s, window runs; not tried with live hands
* **Question** A-4 found that the first opening of any screen costs late display frames of 20 to 75 ms (a healthy frame is 8.3 ms). Where does the time go, and can one mechanism remove it?
* **Method** Window runs `--screen home --then <screen>@5 --after 7 --quit` (`live` for Home), `AIRCONTROL_DEBUG=1`; the `screen:` line now carries the host time, and every `FRAME late` fire in the second after it is counted. Where the time went: Time Profiler (`xctrace`, attached to a running window run), main-thread samples of 1 ms around the switch, sorted by what each backtrace was doing.
* **Where the time goes** (Paint, first opening, about 60 ms of main thread on one frame) SwiftUI building the new screen's view graph and laying it out (about half), Core Animation's commit with the canvases' first display (`RBLayer display`), text measured and drawn for the first time, and SF Symbol images loaded from the asset catalogue (11 ms). No Metal pipeline, SceneKit shader or MapKit work worth naming: those were already paid at launch (A-3, A-4; the particles' and water's pipelines are built off the main thread at launch). **Most of it is paid on every opening, not only the first**: opened a second time in the same run, Paint cost 29 ms (first 50), Reader 25 (46), Water 17 (29), Map 50 (58), Drag board 25 (33), Live 28 (36), and going back to Home 30 to 50 ms each time (3 runs each). Then, for the quarter second of the cross-fade, both screens were drawn: a train of 20 to 30 ms fires after the first.
* **Change** (1) `ScreenWarmUp` (`ContentView.swift`): once the 3D scenes' own warm-up has finished (`Stage.warmUp`, now with a completion), every screen except the one on show is built and drawn for 0.1 s under the opaque cover, where the map view already waits (`MapParking`), one after another, and then removed. Nothing is stepped; the demos hold their Metal layers and the reader its surface weakly, so nothing stays. (2) The 0.25 s cross-fade between screens is gone: the new screen is there on the next frame. Rejected: keeping every screen alive and hidden (the switch would cost nothing, but every hidden screen's `TimelineView` canvases, the 3D views the frame clock draws, the instrument's audio attached on appear and the map's waiting place would each need their own handling: a per-screen change to what the demos do); compiling more pipelines at launch (none showed up on the switch).
* **Result** Late fires in the second after the first opening, 5 runs per screen per build, the two builds interleaved run by run: the worst fire of each run (median [range], ms) and the number of fires of 20 ms or more (median). In the second before the switch both builds had 0 to 2 late fires, almost all 12.5 to 16.7 ms.

  | Screen | before: worst | ≥ 20 ms | after: worst | ≥ 20 ms |
  |---|---|---|---|---|
  | Home (from Live) | 40.6 [25.2–46.2] | 3 | 29.1 [23.8–41.7] | 1 |
  | Live | 50.3 [43.1–75.8] | 2 | 50.0 [28.2–50.0] | 1 |
  | Drag board | 35.7 [33.4–46.8] | 2 | 16.7 [13.1–33.4] | 0 |
  | 3D object | 45.6 [31.5–71.1] | 3 | 21.3 [18.4–33.4] | 1 |
  | Physics | 54.2 [28.5–72.8] | 3 | 33.4 [21.3–41.7] | 1 |
  | Targets | 30.5 [16.9–46.6] | 2 | 19.7 [18.5–41.7] | 0 |
  | Air paint | 50.1 [30.5–75.0] | 5 | 25.8 [20.9–50.0] | 2 |
  | Particles | 33.3 [22.6–41.7] | 2 | 33.2 [12.9–41.7] | 1 |
  | Water | 41.1 [22.4–58.4] | 3 | 33.3 [25.0–34.7] | 1 |
  | Instrument | 38.1 [33.3–50.0] | 1 | 33.3 [16.8–33.4] | 1 |
  | Map | 58.4 [41.6–78.8] | 3 | 53.9 [50.0–66.3] | 1 |
  | Reader | 41.3 [35.8–93.9] | 3 | 26.4 [25.8–26.8] | 2 |
  | Controls | 64.2 [26.7–80.5] | 5 | 33.3 [17.6–39.7] | 1 |

  Separately (6 screens, 2 runs each, so only an indication): the warm-up alone lowered the worst fire on Paint, Reader and Home and did little for the rest; without the cross-fade the fires of 20 ms or more went from 4 or 5 to 1 or 2.
* **Launch** The window's first frame is as before (model made to first fire: median 592 ms against 586). The warm-up ends 1.85 s after the model is made (median; 3.7 s when SceneKit's shader cache is cold), and it costs late fires meanwhile: 16 of 20 ms or more in the first 4 s (median; before: 1), the worst 68 ms (median, up to 105). Nothing the hands do is lost: a screen opened meanwhile opens as before.
* **Memory** Nothing is kept: physical footprint on Home 9 s after launch 961 to 996 MB after, 964 to 1,024 MB before (3 runs each), no difference to see.
* **On integration** (the technical owner, on the tree with the control layer) One case found by reading: a hand that opened the Instrument while its warm-up copy was up would have lost the instrument's sound when the copy left (the view detaches the audio as it goes); the instrument now counts the views showing it. One control run (`home`, `instrument` during the warm-up, then `paint`, `controls`): the warm-up took 1.35 s with late fires up to 78.9 ms, and the first opening of Paint and of Controls cost one late fire of 33.3 ms each
* **Not established** A switch with no late fire: the remaining 17 to 54 ms is the screen being built again on every opening, which only keeping screens alive would remove (see Rejected). Map and Live improved least: the map's single fire of about 54 ms on every opening was not looked into. Live hands, a live source (camera or phone) instead of replay, and a screen opened while the warm-up is still running were not measured.

## C-2 — The hand on a real desktop for the first time; what the person asked to change; the scroll moved to the hand's height

* **Date** 2026-12-09, evening · **Status** OBSERVED once, n = 1 person, two live sessions; the scroll by height is CHECKED ON RECORDINGS ONLY (nobody has tried it)
* **Setup** `stream.sh 0 "preview=2,torch=0.3,host=…"`, phone on the cable, Mac app at `c3bf584` (session 1), then with the palm-up menu and the Controls captions of this entry (session 2). Raw: `docs/hardware/iphone18-2/raw/stream-run-20261209T192924.jsonl` and `…T200242.jsonl` (the phone's summaries); the Mac's recordings of both streams and its pointer log are in the git-ignored `data/captures/live-20261209-192928` and `…-200248`.
* **Session 1 (716 s)**. The phone reported "fair" at 95 s and "serious" at 485 s (L-2 and L-5 again). The hand never reached the desktop: macOS refused Accessibility to the build although System Settings listed the app as allowed. Cause: the app was signed ad hoc, so what macOS had remembered was the hash of an earlier build. Fixed by signing with the Mac's own development certificate (`apps/AirControlLab/sign.sh`: the app is then "this bundle identifier, signed by this developer", which a rebuild does not change) and one `tccutil reset Accessibility` asked for by the person. The person's words on the rest: "anda muy bien".
* **Session 2 (263 s of stream; why the phone stopped sending then is not known)**. The first events this project ever posted to a real desktop: 6,159 pointer moves, 2,112 scroll events and 3 desktop pulls (left, down, up), every one taken by the system (`ok: yes`; no pull refused). Hand control was ended twice by the trackpad rule (the pointer 7 and 19 px from anywhere the app had sent it). What the applications did with the events was seen by the person and not recorded. No click and no drag was tried.
* **What the person said, and what was done**
  1. *The switches of Controls do not say what they do.* Pointing at one, with a hand or the mouse, now shows its name and a sentence or two under the rows (`AppSwitch.detail`).
  2. *The palm-up menu is liked, but choosing from it is hard; it should stay when the hand turns back, be chosen from "normally", and close from its middle.* Done as asked (`HandMenu`): it stays; a choice is a pinch on its slice of the ring, carried out on the commit; the middle is Close; either hand chooses; a palm turned up again brings it to that hand; a pinch away from it is the screen's. The turn-back confirmation, its settle rule and the detents mode are gone with it (the file went from 1,005 to 771 lines). 11 scripted cases (`checks.menu`).
  3. *Scrolling, on the Mac and in the Reader, should be a movement up and down, not over the desk.* Of the 8 scrolls of session 2, two came out sideways (the pinched hand slid 748 and 634 points to the left) and six up-down by sliding the hand away from the body. Asked which movement was meant, the person chose "raising and lowering the hand". Done (`LiftScroll`, used by `DeskDriver` and the Reader): the page follows the logarithm of the hand's height above the phone; sliding over the desk scrolls nothing, and on the desktop a pinch that slid more than 60 points is no click and no drag either.
* **What the scroll's numbers come from** (the four takes, `track.acrec`, through the self-test with `AIRCONTROL_DESK_TRACE`, which now writes the height; nobody was scrolling in them):

  | Measured on the takes | Value |
  |---|---|
  | Height change of a pinch meant as a click, after its commit (88 pinches of 150 ms or longer: fast, slow, two-hand, half, curled, small release, after a fist) | at most 0.099 as a logarithm of the ratio (9.9 %); median 0.008; they slide 69 points at most |
  | Height change of a pinch asked to lift, or thrown up or down (9 pinches) | 0.29 to 0.94, median 0.53; they also slide 104 to 355 points |
  | Height change of a pinch dragged over the desk (13 pinches, 519 to 804 points of travel) | 0.06 to 0.29, median 0.15: 10 of the 13 rise or sink by more than 0.10 |
  | Height change of a pinch held still for 1.1 and for 8.9 s | 0.019 and 0.098 |
  | Height of a pinch held still, range inside any 0.3 s (the same two holds) | median 0.012, at most 0.035 |
  | Height change between the frame a pinch begins and its commit 150 ms later (169 pinches) | median 0.025, 90th percentile 0.077 |

  Hence: on the desktop a pinch scrolls once the hand has risen or sunk by 0.10 since the commit, unless it has slid 150 points first (a hand that travels also rises and sinks: without that rule 10 of the 13 drags over the desk would scroll); the page follows through a slack of 0.008 either way, so a still hand does not make it tremble; and nothing reads the height before the commit, because closing the fingers changes it. In the Reader, where a pinch that holds the page is nothing else, 0.03. The gain (1,800 points per unit: about 70 points per centimetre at 25 cm) is a first value.
* **Result on the takes with these numbers** (desk section of the self-test, `track.acrec`): clicks 22, 23, 35 and 16, as before; scrolls 1, 0, 0 and 13, the 13 where the script asked for a lift or a throw up or down (up to 741 points by hand and 2,219 coasting).
* **Not established** Anything about the scroll by height with a live hand: whether 2.5 cm before it starts is too much, whether the gain and the slack feel right, whether the pointer's drift as the hand rises ends scrolls early. The click and the drag on a real desktop. The palm-up menu and the Controls captions were tried by the person only as far as the second session went; nothing was said about them yet. The takes' heights were read without the tilt-free template that the lab app has switched on.

## S-1 — Surface Mode written in one evening with no phone: what exists, what its checks prove, what they do not

* **Date** 2026-12-09 (evening; the owner away, the phone locked). **Kind** construction, not measurement:
  there is no number in this entry that came from a sensor.
* **Why** The owner's brief of the day: the phone looks at the desk, and the desk becomes programmable
  (a trackpad on bare desk, knocks by place, things and paper buttons, drawing), for a demo in 4 to 7 days.
  Decision record: `docs/decisions/ADR-0003-surface-mode.md`.

**What was built** (commits `782eccd` to the one this entry is in):

| Piece | Where | Checked by |
|---|---|---|
| Contracts: touches, hands, things and sounds on the desk; regions, things, triggers, mappings, actions as a JSON file | `ACSurface/Surface.swift`, `Workspace.swift`, `Actions.swift` | 2 tests |
| Geometry from an oblique camera to desk metres; the frame that hangs from the phone | `ACSurface/Geometry.swift` | 3 tests on a synthetic camera (round trip to 1e-9 m at four angles; the parallax of a hover stated: 2.6 cm for 3 cm from 45°) |
| Contact: height with two thresholds, a flat-hand calibration, a sound that puts a finger down before its picture | `ACSurface/Contact.swift` | 5 tests on scripted heights and sounds |
| Trackpad on a region | `ACSurface/Trackpad.swift` | 10 tests on scripted fingers |
| Regions, things and knocks as events | `ACSurface/Interactor.swift` | 9 tests |
| Mapping engine | `ACSurface/MappingEngine.swift` | 3 tests |
| Wire: "ACS1" and the recording "ACSR" | `ACWire/SurfacePackets.swift` | 2 tests |
| The phone's probe (ARKit: plane, camera, depth per landmark) | `apps/ACProbe/Sources/SurfaceProbe.swift`, `surface.sh` | **compiles for iOS; never run** |
| The Mac's hub, trust kept on this Mac, the Desk screen | `apps/AirControlLab/Sources/Surface/SurfaceHub.swift`, `SurfaceModel.swift`, `SurfaceScreenView.swift` | self-test `surfaceHub`: 21 checks on packets and pictures made from a synthetic camera, effects recorded |
| The Mac side from the socket on, without a phone | `acwire-send <session.acsrec>`, `AIRCONTROL_PORT` for a copy of the app beside the one in use | one run on the loopback (a session made from a synthetic camera): the Desk screen read "Desk found · 50 cm up, looking 45° down · depth sensor · 60 pictures a second" and drew the hand. It found that nothing noticed a phone going quiet (a held button would have stayed down) and that a restarted phone app kept the old frame: both fixed, with checks. A second run with pictures in the session (a bare desk for three seconds, then a blue card drawn where a camera would see it): the Desk screen showed the desk from above and the card as an unknown thing, 17 cm to the left of the fingertip and 6 cm beyond it, as drawn. The pictures are flat colour: this says the listener, the picture decoder, the finder and the editor are joined up, and nothing about a real desk. A third run with two senders at once, as two phones would be: 121 packets a second taken for one phone's, taps counted up to "×56" from fingers that never moved, the card no longer found; with one phone's desk used at a time (the second ignored, and said so): 60 a second, the card found, no taps |
| The desk found again by two marks after the phone was moved | `ACSurface/Geometry.swift` (`DeskFrame.registered`), the hub | 1 test of the arithmetic; `twoMarksBringTheDeskBack` on a synthetic camera that is moved and turned |
| A recorded session worked through again off line | `Sources/acsurface-dump`, `ACSurface/FromTheWire.swift` (the packet read as the app reads it) | 1 test on a session made from a synthetic camera; **no real recording exists yet** |
| Things on the desk (delegated): the desk from above, what differs from the empty desk, stable numbers, known again | `ACSurfaceVision/` | 18 tests on painted desks; `aCardPutOnTheDeskIsFound` (a card drawn into a synthetic oblique picture is found where it was drawn); **no real picture has been through it** |
| Action dispatcher (delegated) | `Surface/ActionDispatcher.swift` | self-test `actionDispatcher`: 33 checks; **live effects compiled, never run** |
| Knock detector and microphone (delegated) | `ACSurface/KnockDetector.swift`, `Surface/DeskMicrophone.swift` | 12 tests on synthetic sounds; `deskMicrophone`: 6 checks of pure helpers; **the microphone was never started** |
| Gesture event builders and research note (delegated) | `Desk/DeskGestures.swift`, `docs/research/notes/macos-gesture-synthesis.md` | `deskGestures`: built and read back; **never posted** |
| Canvas (delegated) | `Surface/Canvas/` | `canvas`: 12 offscreen checks |
| Workspace editor (delegated) | `Surface/Editor/` | `surfaceEditor`: 19 checks of its pure parts; **the screen has not been seen by a person** |

**One external challenge** (review 11, GPT Astra 6.2 at extra-high effort, one pass, triaged once:
`docs/reviews/2026-12-09-review-11-triage.md`): nine findings. Done at once: unknown heights, frozen learning
of the resting height, sounds that belong to one finger, knocks placed where the hand was when they were
made, a staggered two-finger release that keeps its momentum, things before places, a dial that does not
jump when uncovered, and a workspace file that cannot authorise itself; later the same evening, the two
marks that bring the regions back after the phone was moved. Left for the first session: whether the depth
sensor can tell a touch from a hover at all.

**Not established: everything on hardware.** No phone has run the probe; no hand has been on a desk under
it; the hand tracker has never seen a hand from above; no latency was timed; no real knock was heard; the
gesture events were never posted; nobody has used the editor or the canvas. The object finder has seen
painted desks and no real one; the pictures it gets (480 pixels wide, four a second) are too coarse to read
handwriting. The two marks rest on a fingertip placed to a centimetre, unmeasured. A pencil's tip is not
sensed. The second phone's role (a side view of the gap under a finger) is a plan.

**Next** ADR-0003, D9: six steps with the phone, each deciding the next, starting with "does it run at
all" and "touch or hover, by depth", recorded so that the thresholds can be set from the recording.

## S-2 — Surface Mode's first session with a phone: it runs, the desk is found from the depth picture, and a touch reads apart from a lifted finger

* **Date** 2026-12-09, night. **Hardware** iPhone 17 Pro Max propped on top of the MacBook's screen (no mount,
  no angle asked for), looking at a dark wooden desk; the person sits facing it. **Kind** a first run, not a
  protocol: the person tried the app freely. Sessions kept by the Mac in `data/captures/surface-20261209-23*`
  (git-ignored). Numbers below are from `acsurface-dump` on those files.

**It runs.** The probe delivered 60 pictures a second with 3 to 6 ms of inference; a packet left the phone 39
to 56 ms after its picture was taken (the phone's own figure; the rest of the way to the pointer is not
timed); thermal state 1 throughout some ten minutes. The tracker, tuned on palms seen from below, saw the
hand from above in 70 %, 95 % and 88 % of the pictures of the three long sessions.

**The desk.** While the phone looked 19° down (the first 30 s, 571 packets) ARKit had no horizontal plane,
and the fallback written without a phone read the depth at the middle of the picture, which was the
person's chest ("camera 16 cm above the desk"). Once the phone was tilted to the desk ARKit did find a
plane: 82 % of that first session's 5,046 packets, the camera 32.9 cm above it. The fallback was replaced
during the session by the level surface the depth sensor sees most of, over the whole depth picture, and
that level is now taken first (it is there in the first second and is the same sensor the fingers'
heights come from), ARKit's plane second: the desk was then found in 98 to 100 % of the packets, the camera
30.8 to 32.1 cm above it, looking 51 to 56° down, with nobody giving an angle. The two agree to a
centimetre or two; which is nearer the truth was not measured. The phone knew its place (ARKit tracking
normal) in 79 to 98 % of the long sessions.

*Correction, the same night:* this entry, the message of commit `eb75e2f` and a comment in the probe first
said that ARKit found no plane on this desk in any of 16,000 packets. That was read off the later sessions,
in which the probe no longer reports ARKit's plane when the depth level exists, and off the first half
minute of the first. It is withdrawn: ARKit found the desk once it was looked at.

**Touch against lifted** (session `234237`, 110 s, 5,658 pictures with a hand; contact numbers of the day
before: rest 12 mm, down below 17, up above 25):

| Index fingertip's height above the desk | pictures |
|---|---|
| 3 to 9 mm | 683 |
| 9 to 18 mm | 678 |
| 18 to 39 mm | 586 |
| 39 to 75 mm | 2,721 |

Stretches of touching read 4 to 8 mm for seconds on end; lifted, 40 to 70 mm. 136 landings in 110 s. While
the index finger was counted as touching (1,539 pictures) it was the only finger down in 1,436 (93 %), and
the other fingers' heights were 39 to 70 mm (10th to 90th centile). No height at all (the depth gave none,
or put the finger in the desk): thumb 1 %, index 11 %, little 30 %, middle 33 %, ring 40 %.
Numbers now in use: rest 7 mm, down below 13, up above 20.

**The screen failed its first person.** They laid out a trackpad, a knock area and a canvas and nothing
happened; the pointer never moved; "no es intuitivo". The workspace was not saved, so the cause is not
established; the likeliest is that actions were only shown until a switch at the bottom of the screen was
found. Changed the same night: on by default with one switch at the top, the bare desk as a trackpad, the
drawing shown on the desk's map, the numbers hidden unless asked for (commit `ba476cc`).

**Not established.** Whether a hover of 5 to 10 mm reads apart from a touch (the gate of ADR-0003 D9: 19 of
20 clean cycles, no false down in a minute of near-hover; nobody hovered on purpose). Where a finger is
placed against a known mark. Latency to the pointer. Taps, clicks, scrolls, knocks, things, the marks.
Whether the seat is read right from the hand. The reworked screen with a person: the phone had locked
before it could be tried. One person, one desk, one evening.


## W-1 — The cable link, read from the Mac's recordings of three cable sessions (no Wi-Fi counterpart)

* **Date** 2026-12-12 · **Status** MEASURED from recordings; no new run. **Question** How steady was the trip
  from the phone to the Mac in the sessions run by cable, and can it be compared with Wi-Fi?
* **Method** `perception/scripts/link_spread.py` on `data/captures/live-20261209-001324` (L-5),
  `live-20261209-192928` and `live-20261209-200248` (C-2, sessions 1 and 2): for every packet, the Mac's arrival
  time (when the app read it) minus the phone's send time, minus the smallest such value in its 10-second block.
  The two clocks differ by an unknown offset, so this gives the spread of the trip, not its length.
* **Result**

  | Session | Packets, seconds | Spread above the best trip, P50 / P90 / P99 / max (ms) | Silences between arrivals > 50 ms | Lost (sequence) |
  |---|---|---|---|---|
  | L-5 | 177,176 in 759 s | 0.23 / 0.36 / 0.78 / 25 | 1 (1,222 ms) | 1 |
  | C-2 session 1 | 166,772 in 716 s | 0.23 / 0.37 / 0.63 / 37 | 24 (longest 114 ms) | 0 |
  | C-2 session 2 | 62,443 in 263 s | 1.30 / 41.21 / 86.53 / 844 | 517 (longest 850 ms) | 131 |

* **Reading** Two sessions were very steady; the third, the one in which the phone stopped sending for an unknown
  reason, was not. Which route the packets took (the USB link or Wi-Fi) was not recorded, and a busy Mac also
  delays the arrival time used here. **No Wi-Fi session has a recording**, so cable and Wi-Fi are not compared;
  the Wi-Fi figures remain L-1's (age P50 16.6 ms, one 4 s window with P99 100 ms).
* **Next** The same 60 s run with `acwire-recv` (kernel arrival stamps, clock-mapped transit) by cable and by
  Wi-Fi, one after the other. Needs the phone.

## S-3 — The first guided desk recording: sliding touches were being thrown away; quick taps are invisible to the depth

**When:** 2026-12-12, one person, phone on a stand across the desk (about 30 cm up, 51 degrees down, depth on),
Mac app with `--desk-off` (nothing posted). A spoken script (Mac `say`) asked for 14 steps (empty desk, flat hand,
slides, fast slides, hover about 1 cm, five slow taps, three double taps, tap-and-drag, lift and land, two-finger
scroll, the other hand resting, an object put down and taken away) and wrote each step's start and end. The
recording stays in `data/` (git-ignored). Steps were aligned to recording time by where hands are and are not
seen (empty-desk steps have no hand). Measured off line with `acsurface-dump`.

**Measured (index fingertip, height above the desk plane in mm, 5th/25th/50th/75th/95th centile):**

| Step | Heights with no cut | Before (thinnest 4 mm, rest 7, down +6, up +13) | After f26485d |
|---|---|---|---|
| flat hand | -3.2 / -2.6 / -2.4 / -2.2 / -2.0 | no height 100 % | down 100 % |
| slide left-right | -7.7 / -4.7 / -2.4 / 1.3 / 4.5 | no height 92 %, down 28 %, 6 index landings | down 90 %, 2 landings |
| slide toward the phone | -3.8 / -2.4 / -0.6 / 1.7 / 4.2 | no height 94 %, down 21 %, 5 landings | down 98 %, 1 landing |
| fast slides | -7.1 / -3.6 / -0.9 / 1.9 / 5.6 | down 43 %, 9 landings | down 92 %, 2 landings |
| hover about 1 cm | -5.7 / -0.4 / 4.2 / 13.7 / 25.3 | down 72 %, 19 landings | down 23 %, 15 landings, 1 click |
| five slow taps | -2.8 / -1.5 / -0.5 / 4.7 / 15.0 | 3 landings | 2 landings, 0 clicks |
| three double taps | -4.3 / -2.6 / -0.9 / 10.6 / 28.4 | 3 landings | 3 landings, 1 click |
| two-finger scroll | -4.8 / -1.7 / 2.2 / 6.0 / 14.6 | — | 226 scroll events |

**What it means.** A touching fingertip reads at or below the desk plane (the depth past the finger's edge and the
plane's own offset), and the 4 mm "no finger is thinner" cut discarded it: that alone broke every slide into
pieces. Reading those heights as "at the desk" and learning each finger's rest fixes sliding on this recording.
Quick taps do not show in the depth at all: through the "five taps" step the fingertip stays at about 0 mm for 4 s
(ARKit sceneDepth, 256 x 192), while deliberate lifts read 10 to 50 mm. Hover about 1 cm reads only a few mm above
touching. **So:** do not promise "tap to click" from depth alone; a click needs a visible lift, or another
signal (sound, the picture). One recording, one person, one desk; untried live after the change.
