# Review 02 — triage

Reviewer: GPT Astra 6.2, reasoning effort "extra high", read-only, on the sanitised package built by
`tools/make_review_package.py` (no footage, no renders, no labels, no model weights). Request:
`2026-12-04-review-02-request.md`. Response, unedited: `2026-12-04-review-02-astra-response.md`.

Triage by the project's technical owner, same day. "Verified" means I reproduced the finding from the
code, the logs or the stored results; "accepted on reading" means I agree but have not reproduced it.

## Verdict taken from the review

Proceed with the Swift image path and the Mac replay; keep the pretrained model as the engineering
baseline; stop saying it is *adequate*. The two takes show where the system fails; they do not
measure click accuracy, pointing accuracy, a working distance or the effect of light.

## Findings

| # | Finding | Status | What was done / what is owed |
|---|---|---|---|
| 1 | The evaluator can credit a pinch to the wrong segment (per-slice trigger that starts open and counts a first closed sample as a press) | **Verified** (`_count_events` adds `int(st[0])`; flash `pinch_slow` count window holds a second id with 5 prominence dips) | The trigger now also exists as product code that runs **continuously** over the whole take and emits timestamped press/release per hand identity (`ACInteraction`, `acrec-stats`, `eval_interaction.py`); an event belongs to the segment in which it starts. Owed: the same continuous rule inside `segments.py`, a "held at the start" mark, and review of both sides of every counted boundary on the footage. The scoring rule was indeed changed after seeing both takes; it is frozen as of ledger I-1 and the next take is the first untouched one. |
| 2 | `take.sh` could delete the only local copy of a take on a retry | **Verified** by reading; **fixed**: every attempt lands in a staging folder, is checked (files present, frame log parses, movie not a stub) and only then renamed; nothing under `data/captures/<name>` is deleted any more | Owed: immutable acquisition id, check of decoded length against the frame log, the interruption test |
| 3 | Missing frames and track fragments can make, hide or prolong clicks | **Verified** on take `air-room`: 2 extra clicks in `pinch_slow` came from a short-lived duplicate identity born closed | Product behaviour on loss is now written down and tested in `ACInteraction`: state is held for up to 24 frames without the hand, then the pinch ends; a hand must be seen open before its first pinch (arming); a duplicate of a tracked hand is dropped. Owed: the hold in milliseconds instead of frames; the evaluator's own treatment of gaps (PTS-bounded, coverage reported); tests for a release during loss |
| 4 | Count agreement hides the failures that matter (drag dropped half-way, per-hand counts, 2D vs depth, fist) | **Accepted**; the per-hand point verified: room `two_pinch` was 6 + 11 | Fist: a curl rule is now in the product trigger (no pinch starts with no outer finger extended) and removes both false clicks on flash `fist` without losing an asked pinch on either take — in-sample. Owed: labelled contact/release times per hand; matched / missed / extra and timing error; the 2D, world-3D and curl candidates against the same labels; one version number per detector and scoring rule wherever a result is quoted |
| 5 | The presence table can read "one hand" while that hand is a phantom or the other hand; `natural` has two outputs in every flash frame | **Accepted on reading** (the 2,399/2,399 figure verified) | The labelling page now refuses input until the displayed picture is the selected frame (code read, not yet exercised in a browser). Owed: labels of visibility and intended hand around `height`, `rotate_palm`, `cross`, `natural`; store the raw left/right score and the ROI in the result files; per-hand interval labels |
| 6 | Re-entry table mixes two windows; a single tracker scores zero lag by construction | **Verified** (2,159 action frames printed beside a 3,023-frame denominator) | Owed: print window and denominator per metric; suppress lag without an independent comparator |
| 7 | Pace, hand size, script timing and order differ between the two takes: the lighting conclusions are confounded | **Accepted** (window lengths differ 11/5/10/6/6 s vs 16/7/12/8/10 s; `slow_move` speed P95 5.1 vs 2.6 hand sizes/s) | Ledger G0-3 conclusions reworded as within-take observations (see "Disposition"). Owed in protocol revision 3: one script revision, equal blocks, order counterbalanced, a go/stop cue distinct from the instruction, completion status of each prompt kept |
| 8 | The capture log overstates pose, torch and flicker | Pose **verified and worse than stated**: the 79.9° / 80.8° elevations in the ledger were a calculation error (asin of the z of a *mean* gravity vector that included the phone being turned over at the start). Per sample, after the first 2 s, both takes read 89.54°–89.74° (median 89.58° / 89.57°): the phone lay flat and did not move. Probe fixed, ledger corrected | Owed: log torch transitions and verify "off"; a static-target flicker measurement. The flicker sentence is narrowed to the statistic that was measured |
| 9 | The Swift state machine has no ownership / freshness contract for an asynchronous detector | **Accepted**; not exercised yet (the tracker is synchronous) | Recorded as a requirement for the asynchronous detector: requests tagged with frame, geometry and session generation; one in flight; expiry. Useful number from the review, verified in the stored summaries: the detector ran on 74% of flash frames and 78% of room frames (one hand in view, two allowed), so the common per-frame cost on the phone is detector + landmarks, not landmarks alone |
| 10 | Swift parity fixtures are narrower than the product path (replay fed with Python's outputs, CPU only, no batch-2, no NV12) | **Accepted** | Since the review: the Swift tracker runs **self-fed on the real frames** (CPU and Neural Engine, with the batch-2 model) under the same benchmark as the Python reference (ledger S-1). That run found a real defect the fixtures could not: on the Neural Engine every output array is row-padded and was read as dense — no hand in 6,702 frames; fixed. The zero-area defect is **fixed in both languages** (a box with zero width or height is dropped at decode, and the suppression step discards a degenerate box and goes on instead of stopping; a documented divergence from upstream, tested in both score orders). NV12 tests are being written. Owed: NaN recovery rule, threshold-edge de-duplication cases |
| 11 | Restricted benchmark reruns can leave stale comparisons and mixed provenance | **Accepted on reading** (the `22c5505` dirty vs `7e25d75` clean discrepancy verified) | Owed: per-row provenance hashes, canonical pair keys, atomic publish |
| 12 | The corrected public-corpus report drops the clip where only a false hand is possible | **Accepted on reading** | Owed: integer numerators and denominators summed independently in `make_report.py` (133/8,408 and 1,837/8,408 per the review) |
| 13 | Import trusts the container frame count; Vision rows of E-0002 predate the missing-joint fix | **Accepted on reading** | Owed: frame-to-timestamp alignment check at import; regenerate the E-0002 Vision rows |

## Numbers corrected in the ledger (all verified against the stored `segments.json`)

Flash `hover_still` / `hover_braced` index-tip spread 3.0% / 16.0% (was 2.6 / 14.8, from an older
window); `fast_move` speed P95 9.1 hand sizes/s; `pinch_drag` threshold pairs 129/264; `exit_reenter`
longest absence 2,409 ms (1,742 ms was the median); left/right flips flash → room: `two_hands` 20 → 98,
`two_pinch` 0 → 114, `cross` 6 → 39.

## Disposition of the G0-2 / G0-3 conclusions (taken as proposed by the reviewer)

| Claim as written | Now |
|---|---|
| "Fine-tuning is not justified for one-hand pointing and clicking" | Training stays deferred. **Adequacy is not claimed**: there is no labelled pointing error, click error rate or product threshold |
| "The thresholds held out of sample" | Kept in its narrow form: at 0.30 / 0.70 the second take gave 8, 10 and 4 for 8, 10 and 4 asked. Same person, changed script timing, scoring revised after both takes |
| "The shadow phantom is the LED's" | A plausible explanation of the flash `height` episodes, not established |
| "Edge-on palm is a model failure, independent of light" | An orientation-associated failure candidate; "independent of light" struck (the two takes show different outcomes at that pose) |
| "Light buys noise and the second hand" | The within-take measurements stand; the causal reading is weakened (pace, size and order also changed) |
| "Same close-up limit in both lights; no flicker" | The shared distance cut-off is struck (hand size is unknown while the hand is lost). Flicker: "no narrow spectral line above 0.08% of mean luma in the whole-frame average", nothing more |

## Not accepted

Nothing is rejected outright. Two points of emphasis differ: (a) the reviewer asks for labels before any
further evaluator work; I am doing the product-side trigger first because it is needed for the live
demo and it removes two of the evaluator's structural errors by construction — the labels still gate
every *accuracy* statement; (b) the reviewer could not see footage, so the phantom and edge-on
descriptions rest on my inspection of contact sheets and remain single-observer.
