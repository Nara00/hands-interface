# Independent review 02 — first target-view evidence, the per-segment evaluator, the Swift tracking core

You reviewed this project earlier today (review 01: `docs/reviews/2026-12-04-review-01-astra-response.md`,
the author's triage of it in `...-review-01-triage.md`). **Air Control** is a system-wide spatial input
layer for macOS that uses an iPhone lying on the desk, cameras up, as a hand-tracking sensor; the bar is
Apple Vision Pro responsiveness. The author is another AI engineer (Claude Fable 5.2) acting as principal
engineer. Since review 01 the project recorded its first footage from the real viewpoint, built the
per-segment evaluator you said was missing, froze click thresholds, and ported the tracking logic to Swift.

**Your job is again to find what is wrong, weak, misleading or missing.** The author's evaluator had
three window-definition errors in one day, each found by looking at the signal rather than by a test, and
one finding (a phantom hand) was spotted by the project owner on a video and not by the report. Assume
there are more of both kinds.

You are in a read-only sandbox. Everything is in this directory; `MANIFEST.txt` lists the files and what
was left out. The footage itself is private and is **not** in the package: you have per-frame *summaries*
(`segments.json`, `summary.json`, `results.json`), the capture logs (`docs/hardware/iphone18-2/raw/*.jsonl`)
and all code. You may run read-only shell commands and Python for arithmetic on the JSON.

## Read in this order

1. `docs/experiments/LEDGER.md` from "E-0012" to the end (E-0012, E-0013, H-1, G0-1, G0-2, G0-3), then
   skim the earlier entries only where you need context.
2. `docs/protocols/capture-session-01.md` (revision 2) and the spoken scripts in
   `apps/ACProbe/Sources/CaptureProbe.swift` (`enum CaptureScript`, the script loop in `run()`, the torch
   and luma code).
3. `bench/results/G0-target-geometry/{selftest,air-flash,air-room}/SEGMENTS.md` and `segments.json`.
4. `perception/src/aircontrol/metrics/segments.py`, `perception/scripts/eval_segments.py`,
   `perception/tests/test_segments.py`, `perception/scripts/import_capture.py`,
   `perception/scripts/luma_flicker.py`, `perception/src/aircontrol/labels.py`,
   `perception/scripts/label_tool.py`.
5. `swift/ACTrackingCore/` (sources, tests, `Tests/.../Fixtures/index.json`) against its specification
   `perception/src/aircontrol/trackers/mp_pipeline.py`, and `perception/scripts/export_swift_fixtures.py`.
6. `docs/decisions/ADR-0001-perception-baseline.md` ("Amendments") and `docs/open-questions.md` (Q23-Q27).
7. `docs/reviews/2026-12-04-review-01-triage.md` — which of your earlier findings are claimed fixed.

## What to review

**A. Do the conclusions in G0-2 and G0-3 follow from the evidence?** In particular: "fine-tuning is not
justified for one-hand pointing and clicking"; "the click thresholds held out of sample"; "the shadow
phantom is the LED's"; "edge-on palm is a model failure independent of light"; "light buys noise and the
second hand". n = 1 person, one take per condition, the second take is also the practised one, thresholds
were chosen on take 1. Say which statements you would strike, weaken or accept, and what the cheapest
additional evidence is for each. Re-derive any number you can from `segments.json`.

**B. The per-segment evaluator.** `windows()`, `subset()`, `_presence`, `_motion`, `_noise`,
`_pinch`/`_pinch_one`/`threshold_grid`, `reentry_lag`, `evaluate`. Look for: the count window starting at
the prompt (can it swallow the previous segment's last event? does `int(st[0])` double-count a pinch held
across the boundary?); the hysteresis event count on NaN gaps and on track fragments (a hand split over
two track ids inside one segment); `expected_total` for two hands; "frames short of asked hands" when the
tracker reports a phantom *instead of* the real hand; noise numbers computed across the whole window
including motion; anything a table cell promises that the computation does not deliver. Are the tests
testing behaviour or restating the implementation?

**C. The click detector as a product claim.** A two-threshold trigger on 2D thumb-tip/index-tip distance
over palm size. What breaks it that these two takes cannot show (foreshortening when the pinch axis
points at the camera, hand tilt, fist, thumb hidden behind the index from below, different hand shapes)?
The ledger notes a closing fist reads as a pinch. What would you measure next, and is 2D the right signal
at all given the 3D output exists?

**D. Capture protocol and probe.** The `air` script and its timing (prompt, then action window; counts
spoken in the prompt); torch control; per-frame luma; the take script (`apps/ACProbe/take.sh`) — its
retry/resume logic deletes a partial local copy before pulling again: can it lose data? Is revision 2 of
the protocol free of the confounds you found in revision 1? What is still uncontrolled?

**E. The Swift port.** Is `ACTrackingCore` a faithful port of `mp_pipeline.py`? The parity fixtures were
exported by the same author-side tooling from the Python pipeline on two public clips: is that an
adequate oracle, what does it not exercise (non-default `DetectorPolicy`, NaN handling in
`rect_from_landmarks`, the async detector path `markDetectorRun`/`mergeDetectorROIs`, image sizes other
than the fixtures')? The porting agent reported these suspected defects in the *specification*; judge
each: (1) weighted NMS drops every lower-scored detection when the top-scoring box has zero area;
(2) detector ROIs rotate toward "90 radians" while landmark ROIs rotate toward pi/2 (a 26.6 degree
difference after normalisation), documented as matching MediaPipe; (3) mixed float32/float64 in
duplicate suppression; (4) merge order compares a detector ROI against detector ROIs appended before it.
Is the state-machine API sound for an asynchronous detector, and is anything on the tracking-only path
going to allocate or lock at 240 Hz?

**F. Harness corrections (ledger H-1).** Sequential decoding instead of seeking; Apple Vision joints with
confidence 0 as NaN; merge semantics of restricted benchmark runs; corpus-level rates in `make_report.py`.
Are they correct and complete? Is any stored result still affected?

**G. What the author should do next**, in order, given that the next engineering step planned is the
image path of the on-device tracker (crop from the camera's NV12 pixel buffer, Core ML calls, dedicated
thread with a deadline) validated on the Mac by replaying the recorded takes.

## What we want back

One Markdown document: (1) verdict in five lines or fewer; (2) findings, most severe first, each with
severity (blocker / major / minor), evidence (`path:line` or the exact number and file), why it matters
for the product, and the concrete fix or experiment; (3) numbers you re-derived that do not match the
documents (or "none found", with what you checked); (4) conclusions of G0-2/G0-3 you would strike or
weaken; (5) what you could not assess from this package. Be specific. Do not pad or restate the package.
