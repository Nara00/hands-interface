# Independent review 01 — perception foundation, benchmark methodology, first on-device measurements

You are the independent technical reviewer for **Air Control**: a system-wide spatial input layer
for macOS that uses an iPhone Pro as a hand-tracking sensor (camera looking at the user's hands
from desk level), with tracking on the phone, a compact landmark stream to the Mac, and pointer /
pinch / scroll events injected on the Mac. The product bar is the responsiveness and stability of
an Apple Vision Pro, not a webcam gesture demo. Latency targets under investigation: about
25-30 ms median motion-to-visible-response, P99 under 60 ms, at up to 120 Hz.

This package is the complete state of the engineering work after the first working session. It was
produced by another AI engineer (Claude Fable 5.2) acting as principal engineer. **Your job is to
find what is wrong, weak, misleading or missing** — not to summarise and not to be agreeable. If a
conclusion does not follow from the evidence in the package, say so and say what evidence would be
needed.

You are in a read-only sandbox. Everything you need is in this directory; `MANIFEST.txt` lists the
files and what was left out (videos, weights, raw per-frame arrays). You cannot run the phone or
the benchmarks; you can read all code and all recorded outputs, and you may run read-only shell
commands (grep, cat, python for arithmetic on the JSON results).

## Read in this order

1. `docs/experiments/LEDGER.md` — every experiment, method, numbers, interpretation.
2. `docs/decisions/ADR-0001-perception-baseline.md` — the decisions being made on that evidence.
3. `bench/results/E0002-baseline-public/REPORT.md` and, where you want to check a number,
   `bench/results/E0002-baseline-public/results.json`; `docs/hardware/iphone18-2/raw/*.jsonl` and
   `bench/results/E0005-paced-mac/paced.json` for the on-device / paced timing data.
4. The code that produced them:
   * benchmark core: `perception/src/aircontrol/bench/runner.py`, `metrics/core.py`,
     `recording/recording.py`, `types.py`, `perception/scripts/run_benchmark.py`, `make_report.py`
   * tracker pipeline: `perception/src/aircontrol/trackers/mp_pipeline.py`, `coreml_mp.py`,
     `apple_vision.py`, `mediapipe_tasks.py`
   * model conversion: `perception/src/aircontrol/convert/*.py`, `perception/scripts/convert_mediapipe.py`
   * on-device probe: `apps/ACProbe/Sources/CoreMLBench.swift`, `CaptureProbe.swift`, `FormatProbe.swift`
   * tests: `perception/tests/*.py`
5. `docs/research/synthesis.md`, `docs/research/licensing.md`, `docs/research/egohand-feasibility.md`,
   `docs/open-questions.md`, `docs/protocols/capture-session-01.md`.
6. **Last, and only after you have formed your own view:** `docs/reviews/2026-12-04-review-01-known-issues.md`
   — the author's own list of weaknesses. Do not read it first; tell us which of your findings are
   not on it, and which items on it you think are wrong or overstated.

## What to review

**A. Benchmark methodology and metric validity.**
Are `every_frame` and `live` (virtual clock, latest-frame-only) implemented correctly? Look for
off-by-one and bookkeeping errors in `run_sequence` (pending-frame handling, age computation in
`live_summary`), for timing that includes or excludes the wrong work, for percentile pooling
mistakes in `make_report.py`, and for metrics whose name promises more than the computation
delivers (`hf_noise_sigma`, `jitter_summary`, `bone_consistency`, `disagreement`,
`dropout_vs_reference`, `tracking_summary`, `pinch_summary`). Is the second-difference noise
estimator sound for this use; what does it over- or under-state? Is "self-disagreement across
compute units" a defensible stability probe? What essential measurement is missing?

**B. The tracking pipeline port.**
`mp_pipeline.py` re-implements MediaPipe's detector decode, weighted NMS, ROI construction, crop,
landmark projection and tracking loop. Check it against what you know of MediaPipe's graph
(anchors, score clipping, ROI scale/shift/rotation, landmark-to-ROI for the next frame, presence
threshold, duplicate suppression). The `DetectorPolicy` is our addition — is it correct, and does
it have failure modes we have not listed? Anything that would behave differently on the phone?

**C. Model conversion.**
`convert/tflite_extract.py`, `tflite_torch.py`, `convert_mediapipe.py`. Is the TFLite -> PyTorch ->
Core ML path faithful (SAME padding, PReLU alpha layout, resize semantics, NHWC/NCHW remapping,
static batch)? Is the verification adequate (random-noise input, max-abs-diff)? What would you add?

**D. On-device timing (E-0004, E-0005, E-0006) and the conclusions drawn from it.**
Is the paced-vs-saturated measurement methodologically sound (see `CoreMLBench.swift`)? Are there
confounds (thread QoS, timer slop from `nanosleep`, `MLMultiArray` input conversion cost, the
float32 input being converted to FP16 on every call, output access, thermal state, low-power
cores, the phone being attached to a debugger / console)? Is the stated interpretation of the
~4x paced penalty justified by the data, and is the proposed optimisation order (structural
before arithmetic) right? What experiment would discriminate better between explanations? Are
there Core ML / Neural Engine facilities we should be using and are not (for example pixel-buffer
inputs, output backings, `MLState`, async prediction, compute plans, batch prediction)?

**E. Decisions in ADR-0001.**
For each of D1-D5: is it supported by the evidence, premature, or wrong? In particular:
the rejection of Apple Vision; treating EgoHand as a teacher candidate only; refusing to start
fine-tuning before target-geometry footage exists; and the claim that the remaining risk is
dominated by viewpoint, exposure and edge truncation rather than model capacity.

**F. The capture protocol and what comes next.**
`docs/protocols/capture-session-01.md` and the capture probe. Will this session actually answer
the open questions it claims to? What ground truth is still missing, and what is the cheapest way
to get it? Is the plan for separating placement, frame rate and exposure effects confounded?

## What we want back

A single Markdown document:

1. **Verdict** in five lines or fewer: is this a sound foundation; what is the single most
   important thing to fix.
2. **Findings**, most severe first. For each: a title; severity (blocker / major / minor); the
   evidence (`path:line` or the exact number and file); why it matters for the product; the
   concrete fix or the experiment that would settle it.
3. **Numbers you re-derived** from the raw JSON that do not match what the documents say (or
   "none found", with what you checked).
4. **Decisions you disagree with**, and what you would do instead.
5. **What you could not assess** from this package.
6. **Comparison with the author's known-issues list** (see reading order, item 6).

Be specific and technical. Do not pad. Do not restate the package back to us.
