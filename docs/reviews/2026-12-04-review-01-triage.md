# Review 01 — author's triage of the reviewer's findings

Reviewer: GPT Astra 6.2 (extra-high reasoning), response in `2026-12-04-review-01-astra-response.md`.
Each finding was checked against the code before being accepted. Status as of the evening of
2026-12-04 (updated after the per-segment evaluator, the protocol revision and the harness fixes).

| # | Finding | Verdict | Status |
|---|---|---|---|
| 1 | Gate 0 cannot produce per-segment results: config missing, annotations not consumed, no labelled ground truth | Correct | **Mostly fixed.** `configs/G0-target-geometry.yaml` exists and has been run on a first clip. A per-segment evaluator exists (`aircontrol.metrics.segments`, `scripts/eval_segments.py`, 7 tests): hands asked for, repetitions asked for (new spoken scripts carry the count), false pinches while an open hand was asked for, re-entry lag between trackers. A local labelling tool exists (`scripts/label_tool.py`, written by an Opus subagent; server side tested, **the browser UI has not been seen by anyone yet**). **No human labels have been produced**, so there is still no accuracy number. |
| 2 | `live` replay loses the last waiting frame, mishandles exact ties, ignores real timestamps | Correct | **Fixed** in `bench/runner.py` (arrival from recorded timestamps, newest-wins on ties, final frame drained, elapsed time and retention reported separately) with five deterministic tests. E-0002's `live` numbers were produced by the old scheduler and have not been regenerated. |
| 3 | Capture session confounds format, exposure and placement; binning not controlled | Correct | **Fixed in the protocol** (revision 2 of `docs/protocols/capture-session-01.md`): one geometry, one variable per take (light first), a script that matches the geometry, action windows timed from the end of the spoken prompt. Format selection controls binning explicitly and checks the rate; exposure, ISO and per-frame luma are logged. No take has been recorded under revision 2 yet. |
| 4 | In-capture "inference" never sees the camera frame | Correct (it was a control) | **Open.** Results now say so explicitly and count failures. The real on-device tracker in Swift is the next major piece of work. |
| 5 | Paced-timing decomposition and the "second call 0.45 ms" arithmetic are unsupported | Correct | **Partly addressed.** E-0007 tested and refuted the "cold calling core" reading; E-0009/E-0011 identified the performance controller as the lever. The ledger's E-0006 sentence subtracting medians of different cells is wrong and still needs correcting (the mean second call is about 0.52 ms). Per-tick traces, randomised order and a compute-plan check are not done. |
| 6 | Weighted NMS can loop forever on a degenerate box | Correct | **Fixed** (stops when an iteration removes nothing, as MediaPipe does; negative and non-finite boxes dropped at decode) with two tests. |
| 7 | Parity oracle is the library the port was derived from; 90-radian rotation target unverified | Partly | The 90-radian value reproduces a known quirk of Google's Tasks graph, and tracker-level agreement with Google's own runtime (0.44% of palm, E-0002; 0.18% on the target clip) is an independent check. Intermediate fixtures from the official graph are still worth adding. **Open.** |
| 8 | Continuity metrics hide single-hand loss; Vision's missing joints sit at (0,0); "36 fragments" may be a flickering extra detection | Correct | **Partly fixed.** Vision joints with confidence 0 are now NaN and track assignment, disagreement and the overlay tolerate missing joints (ledger H-1). Per-segment results count frames short of the hands asked for, which exposes single-hand loss. The E-0002 Vision rows are not regenerated and its conclusions remain weaker than written: on the signing clip Vision reported two hands on 892 of 900 frames where MediaPipe reported one. |
| 9 | Noise, bone and pinch metrics over-reach | Correct | **Open** (caveats already stated in the report; metric changes not made). |
| 10 | Converter records errors without enforcing them; `half_pixel_centers` ignored | Correct | **Open.** The measured residual against LiteRT (1e-4) shows this model is converted correctly, but nothing would stop a bad conversion. |
| 11 | Report medians hide non-zero corpus rates (for example 0.00 gaps/min where the corpus has 17 gaps) | Correct | **Open.** `make_report.py` not yet changed; E-0002's REPORT.md continuity table should be read with this in mind. |
| 12 | Timing labels and provenance; build script hid failures | Correct | Build script **fixed** (fails loudly, verifies install). Labels **open**. |

Corrections to earlier statements that the review established (all now edited into the ledger,
ADR-0001 and the synthesis, each marked as a correction): `typing-hunt-and-peck` is a high-oblique view of the backs of the hands, not a
low-oblique desk-level view (so it was weak evidence for ADR-0001 D4 — now superseded by real
footage, ledger G0-0); the E-0004 table lists the two landmark rows in reverse chronological
order; "31% at any cadence" was measured against two calls only at 120 Hz; the EgoHand
"three orders of magnitude" comparison mixed FLOPs with milliseconds (the dimensionally valid
figure is about 106 TFLOP/s for two hands at 120 Hz); `docs/research/synthesis.md` quotes 13%
bone-length variation from the smoke run where E-0002 measured 18%.
