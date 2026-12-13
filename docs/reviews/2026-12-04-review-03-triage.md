# Review 03 — triage

Reviewer: GPT Astra 6.2, reasoning effort "extra high", read-only, on the sanitised package built by
`tools/make_review_package.py` (no footage, no renders, no labels, no model weights; the Mac app was
left out because its author had not finished). Request: `2026-12-04-review-03-request.md`. Response,
unedited: `2026-12-04-review-03-astra-response.md`.

Triage by the project's technical owner, same day, in the hour after the response arrived.
"Verified" means I reproduced the finding from the code or the stored results; "accepted on reading"
means I agree and have not reproduced it. Fixes are in ledger R-3 with how each was checked.

## Verdict taken from the review

A short, instrumented phone run with an explicit address and previews off is reasonable once the
tracker can survive a failed model call (now fixed). Clicks stay inside the lab app. The pretrained
baseline stays. Nothing here measures phone throughput, click accuracy or motion-to-display latency.

## Where the review showed the author wrong

Not "fragile code": statements I wrote that the evidence did not carry.

| What I wrote | What is true |
|---|---|
| F-1: halving the frame rate "changed nothing that was counted" | Verified wrong for two hands in room light: 2 unasked click events appear under `drop` (0 at 240); `two_pinch` 17 / 16 / 15. One-hand counts do survive |
| F-1: 240 fps buys "7 ms less camera delivery" | Verified wrong: binned 120 against binned 240 is 12.3 against 11.1 ms (E-0010). The 7 ms is un-binned against binned. About 3 ms in all, not about 9. I had also written that a binned 120 fps format "was not examined"; E-0010 examined it |
| I-1: the pointer filter lags "about 5 ms" | Nothing computed a delay. Struck |
| I-1: the release hold exists because of "a 67 ms plateau at 0.74-0.78" | A 35 ms hold would release inside such a plateau. I cannot reproduce the example; the ablation that is measured is in R-3 |
| A test named "a hand leaving through the edge does not click" | Verified: it passed with the rule switched off (the hand jumped far enough to become a new, unarmed identity). Rewritten |
| Review 02 triage, finding 9: abort deferred "until the detector is asynchronous" | Too generous, as the reviewer says: the synchronous tracker already needed it (finding 1 here) |
| The documented command for take 3 "tests interaction rule v1" | Verified: it ran only the older per-segment scorer. It would not have tested the rule |
| N-1: "the colour matrix is read from each buffer" | The phone reads the first buffer's and keeps it |
| ADR-0001: "both takes match the script exactly" | True on the Python tracker's output only; said so now |

## Findings

| # | Finding | Status | Done / owed |
|---|---|---|---|
| 1 | A throwing model call leaves the tracker unable to open the next frame | **Verified** by reading (`precondition(phase == .idle)`); **fixed** | `abortFrame()`; `process` abandons the frame and rethrows; the phone records the first error. Unit-tested; never provoked on a device |
| 2 | No bounded release across stream silence; a later hand can inherit a press | **Verified** by reading; **fixed in the engine** | Time-based expiry before matching, cancel on time reversal, `cancelAll()`, `cancelled` on ends without an observed release. The Mac app already dropped hands after 0.5 s without packets and released; that path is unchanged and unreviewed. Owed: a two-hand gesture that disappears on the first missed hand; release and re-pinch during loss |
| 3 | `session.sh` and the phone writer can still erase a take; the staging check is weak | **Verified** by reading; **partly fixed** | `session.sh` refuses an existing name and stages the pull; the phone moves an old recording aside. Owed: immutable acquisition id, decoded-length check, the interrupted-transfer test, one shared code path |
| 4 | A close second hand can take over a click (duplicate suppression before identity; greedy matching in packet order) | **Accepted on reading** | Not fixed. Needs both assignments scored with motion and scale, and cancellation of a held drag when ownership is ambiguous. This is the main reason clicks stay in the lab |
| 5 | The wire decoder checks lengths but not values | **Accepted**; the NaN part **verified and fixed** in the engine | Owed: exact sizes, reserved bits, dimension and range checks, probe matched to an outstanding ping, checked arithmetic, preview byte and pixel caps, rejection reasons |
| 6 | Each click rule has a predictable cost (curled-finger pinch refused, closed entry, edge contacts, shallow reopening merged) | **Accepted**: these are product consequences, and `pinch_curled` / `half_pinch` / `desk` in revision 3 exist to measure the first ones | The 67 ms example is withdrawn (above). Owed: a hand that arms outside the image; the release timer across a missing sample |
| 7 | The frozen result depends on the tracker; the take command scored another rule | **Verified** (Swift stream, dark take: 1 unasked and 11 / 10, 5 + 6 per hand); **fixed** for the next take | `take.sh` scores both streams and keeps the first output with provenance; per-hand and between-cue counts printed. Owed: event matching against labels, timing tolerances, held-at-boundary marks |
| 8 | Stale press point after a gap; the release frame loses the drag position; `acrec-stats` records the pinch point, not the press point | First two **fixed** and tested | Owed: `acrec-stats` to record the delivered press and release points; target-hit comparison (needs a person) |
| 9 | UDP plus a one-slot mailbox is not latest-wins: unbounded pending sends, sequence counts processed frames only, no session | **Accepted on reading** | Not fixed. Owed before any latency claim over Wi-Fi: bound pending sends, capture and packet sequences, sender session, stale cut-off, `maximumDatagramSize` for previews |
| 10 | Overload, disconnection, backgrounding | **Accepted on reading**; the torch `defer` fixed | Owed: signal on empty-to-non-empty only, synchronised stop flag, interruption and background recovery, the wrong-Mac case in Bonjour, no preview work without a consumer |
| 11 | Clock and latency reports | `connected_at_end` **verified and fixed**; comment sign fixed | Owed: recent-window offset per session, validity checks on timestamps, send time stamped at submission, drops beside percentiles |
| 12 | Tests that miss the gate; labels that cannot time events per hand | Edge test **verified and rewritten**; five new tests | Owed: per-hand interval labelling over whole event windows with an "unclear" option; cue times taken after speech is enqueued; both light orders |
| 13 | The filter study measures trajectory difference, not latency | **Accepted**; the claim struck | Owed: a real measurement (hand and display in one high-speed view); the displacement table's calculation and event rows published |
| 14 | Stride copy and NV12 fixes credible; N-1 overstates the tests | **Accepted on reading**; the matrix sentence corrected | Owed: schema and stride validation at load, the loaded variants in the run summary, one-to-one pairing in the tracker test, an independent conversion of a real phone buffer |
| 15 | F-1 changes counted outcomes and ignores a measured 120 fps mode | **Verified**; ledger corrected | Owed: a real binned 120 against binned 240 take |
| 16 | G0-4 and D-1 support narrower decisions | G0-4 timings **verified** in the stored summaries (9.49 / 9.73 ms against 3.7 / 4.3 ms) and the entry reworded; D-1 **accepted on reading** | Owed for D-1: say that 74% / 78% are of whole takes (with one hand tracked and two allowed the detector is due on every frame), time to a newly visible second hand, cost of a detector-due frame on the phone; keep the fill-interval segment files |
| 17 | Replay omits what an audit needs (raw handedness, timings, provenance; corrupt records skipped silently) | **Accepted on reading** | Owed: provenance record in `.acrec`, fail on a bad record, raw scores exported, disabled-preview branch in the sender |
| 18 | The model survey mixes checked candidates with wrong size and licence claims | **Accepted on reading**; the survey was desk research by a delegated agent and was labelled so | Owed: correct the baseline's size (2,715,680 weight elements in the local graph, so Hand5 is about 5 times, not 7), the licence statements, and "no open model" to "none identified in the survey's scope" |

## Not accepted

Nothing is rejected. One difference of emphasis: the reviewer would hold all clicks back until the
identity work (finding 4) is done; I keep the lab demos clicking — that is how the failures will be
seen with a person — and keep real clicks behind a second switch that is off by default and says why.

## What the review could not see

The Mac app (it goes into review 04 with the fixes above), any footage, and anything on a phone: no
part of the stream mode has run on the device.
