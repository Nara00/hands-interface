# Review 04 — triage

Reviewer: GPT Astra 6.2, reasoning effort "extra high", read-only, on the sanitised package built by
`tools/make_review_package.py` (no footage, no renders, no labels, no model weights). Request:
`2026-12-08-review-04-request.md`. Response, with the package's absolute paths replaced by `<package>/`
and otherwise unedited: `2026-12-08-review-04-astra-response.md`.

Triage by the project's technical owner, the same day. "Verified" means I reproduced the finding from
the code or the stored results, or wrote a test that failed before the fix; "accepted on reading" means I
agree and have not reproduced it; "reported by the agent" means the fix is in files a delegated agent
owns, its own scripted check passes inside `--selftest`, and I have not read the change line by line.
The engine fixes are commit `9d4b426`; the app's are in the commits that follow this document. Ledger
R-4 carries the corrections to earlier entries.

## Verdict taken from the review

The engine's pinch rule and the 3D estimate held up as designs. What did not hold was everything
around them: how the app turned the engine's events into what the demos see (it compared two display
frames, so it could lose, invent or misattribute a pinch), what was allowed to happen on a pinch the
engine might still take back, what the engine did with a stream that repeats, arrives out of order or
loses a hand for a packet, and how much the ledger claimed from four takes of one person. Three
blockers, all fixed here. Nothing in this review or its fixes has been tried with live hands.

## Where the review showed the author wrong

| What I wrote or built | What is true |
|---|---|
| A-2: release velocity is "carried through the app's pipeline even when a release falls between two display frames" | Verified wrong in three ways: a release followed by a re-grip inside one display frame produced no edge at all; a hand missing from one packet produced a cancelled release and then a new press; a release reported late had lost its velocity window (300 ms of history, a doubt can last 1 s) and the app silently used the current velocity instead |
| K-1: a real release's thumb moves "at least 0.20" hand sizes, the gate's threshold is 0.25 | Inconsistent as written, as the reviewer says. What the takes showed: the thumb of the real releases seen passed 0.25 within 29 to 96 ms of the jump; faults stayed under 0.16. And one real release was resolved by the index finger showing up apart after 113 ms, not by the thumb |
| K-1: releases are reported "21 ms" after they happen (median) | That figure is the report time minus the rule's own crossing time. It is the rule's hold, not a measurement of when the fingers opened |
| K-1, T-1, P-1 figures quoted as results | Development observations: the thresholds were chosen on the same four takes, of one person, that the figures come from |
| T-1: "19 throws, about 20 degrees mean" | 19 in-cue starts, of which one ended with the hand lost while pinching (it is in the 19 and marked in the table). And the angle is against the spoken direction, not against where the hand went: 20 degrees is agreement with what was said, not a measure of the estimator's error and not a bound on it either (this line first called it an upper bound; corrected after review 05) |
| The archived rule-1 table of `demo3d-a` | It was scored before that script's labels were in the table of expected counts, so those segments were compared with zero (its own rows differ in 13 of 19 on each stream; this line first said 0, corrected after review 05). Rescored: rule 1 differs in 9 of 19 (Python stream) and 8 of 19 (Swift stream), as the reviewer computed |
| `--selftest` "exits 0" as evidence that the checks passed | It exited 0 whenever a packet contained a hand. Now 3 when any check lacks `pass: true` |
| The joint identity matching I first wrote for finding 7 | It cost a new identity more than any pair of matches, so a small false hand beside a pinching one took its identity and a recorded throw was cut in two. Found by re-scoring the takes, not by the tests; now a test |
| The gap rule I first wrote for finding 4 (nothing seen before a gap counts) | It reported a recorded backward throw's release 133 ms late and 28 degrees off, because the hand goes unseen for 79 ms as the fingers open. A release now bridges gaps up to 100 ms; the reviewer's objection stands for those |
| L-1: timing attributions (4 ms of network and clock error, where the 100 ms tail is) | Not supported by the data kept; see R-4 |

## Findings

| # | Finding | Status | Done / owed |
|---|---|---|---|
| 1 | A display frame can erase a release, invent one, or lose a click | **Verified** (scripted cases failed on the old tracker's design); **fixed** | The pipeline keeps every engine edge in order and hands each out once; `InputTracker` consumes them (one step per hand per frame, a click frame for began+ended, the rest waits its turn), takes the release pose and velocity from the engine's own ended state, keeps a hand the engine still holds where it was, and ends held pinches as cancelled on restart or a stopped source. `InputSelfCheck` (9 cases) and an edge-conservation count in `--selftest`: 46/46, 47/47, 52/52, 51/51 began and ended on the four takes |
| 2 | A pinch the engine later takes back as a fist may already have clicked the Mac, scored a target or confirmed a menu item | **Verified** by reading; **fixed** | `HandState.pinchIsProvisional`, `Pointer.pinchIsProvisional` and `Pointer.committed` (one frame per pinch that is not taken back). The Mac pointer presses only on `committed`, at the press point, never passes a drag to the other hand, and is suspended while the palm menu is open (`PointerDriver.selfCheck`, 15 cases). Targets score on `committed` (reported by the agent, check `targetsCommitted`). Cost: a desktop drag starts 150 ms after the fingers close; a quick click is posted when they open |
| 3 | The particle shader reads past the uploaded bone array with four pointers | Accepted on reading; **fixed, reported by the agent** | The count the shader loops over is what was uploaded (at most 60); no capsules on `ended` frames |
| 4 | Missing observations count toward dwell, hold and clearance; a release can be dated to an earlier fault | **Verified** (tests); **fixed, with one part declined** | Dwell and clearance do not add up across gaps over 50 ms; samples not later than the previous one are ignored; a doubt longer than 150 ms is dated when it ended. Declined: a release still bridges a gap up to 100 ms (fingers seen open before and after), because of the recorded throw above. Still true and accepted: an index-only release with a still thumb is held until the finger shows up apart or 1 s passes; a standalone trigger given no samples holds its state (the engine ends the hand after 0.1 s) |
| 5 | The gates change meaning with frame rate, pose and missing samples | **Verified** in part; **partly fixed** | The jump is read only between samples at most 10.5 ms apart, so below about 100 samples per second the hidden-index gate is inactive (tested at 30); a hand seen only at the edge does not arm; steadiness needs an unbroken history of at least three samples. Unchanged: holds are counted in whole frames (20.8 ms at 240, 33 ms at 60); peak rate and finger separation may come from different frames of one opening; the thumb's frame distorts with the knuckles |
| 6 | Event order holds only within one identity, one clock, one rule | **Verified** (tests); **fixed** | Changing the rule ends what was held; repeated, late and backwards times are handled (below); the exporter cannot write an end before its start |
| 7 | Crossing hands can transfer a gesture; real identities reach the mouse's 1000 and 1001; the mouse's estimator is deleted every frame | **Verified** (tests); **fixed** | Two hands are matched together, by distance from where each identity was heading plus difference in size; when either pairing fits within 0.2 hand sizes, what they held is cancelled; identities stay under 1000; the mouse has its own state. Not addressed: two real hands closer than half a hand size are still reduced to one (duplicate suppression) |
| 8 | The throw estimator has dropped the samples a late-reported release needs | **Verified** (the 625 ms case in the saved table); **fixed** | 1.4 s of history; no velocity from a window that is mostly empty; the app uses zero, not the current velocity, when there is none; the release pose comes with the event |
| 9 | Spatial estimate: no validity checks, division by a zero width, a wrong "3 %" comment | **Verified**; **fixed** | Guards and tests; the fit is exact on a straight path and the test now says so (1e-6) |
| 10 | A repeated timestamp resets the precision offset; zero noise divides by zero; the read-ahead is pulled back at stops | First two **verified** (test) and **fixed**; the third **owed** | Not measured yet: needs the pointer bench run on stop-and-go with the read-ahead in the loop |
| 11 | The predicted hand mixes times | Accepted on reading; **fixed** | Ended states are not read ahead; the two-hand gesture is recomputed from the hands as shown |
| 12 | A late UDP packet cancels every grab; an old source can feed the next one; statistics are sorted under the lock | **Verified** (self-check cases 7 and 8); **fixed** | Packets up to 1 s late are ignored and counted (`latePackets`); each source carries the pipeline's source token; percentiles are computed outside the lock |
| 13 | Views also tick; SceneKit is rendered at wall time; the display latency is assumed; a replay seek publishes old edges | Accepted on reading; **fixed except the latency** | Only the frame clock ticks (a 60 Hz timer when it is not firing); scenes render at the display link's target time; a restart clears the queue. **Owed**: the 8 ms display latency is still an assumption until it is filmed |
| 14 | Demo and menu ownership survive screen changes; a pending menu choice can run on another demo; the palm debounce starts at time zero; dwell advances on stale samples | Accepted on reading; **fixed** (the last, reported by the agent) | `cancelInteraction()` on every demo and `cancelPending()` on the menu, called on screen change and restart; debounce counted from the hand's first sample |
| 15 | Demos turn cancellations into releases; object roll integrated twice; the stage's height limiter | Accepted on reading; **fixed, reported by the agent** | `StageChecks`: `physicsCancels`, `objectFistCancel`, `boardFistCancel`, `paintFistCancel`, `heightLimiter`, `meshWinding`. No check exercises the two-hand roll |
| 16 | Particles block the frame clock; the mapping is unset | Accepted on reading; **mostly fixed, reported by the agent** | Seeding off the frame path, skip instead of wait, the shell sets the mapping. **Owed**: asking the layer for its next drawable can still block |
| 17 | Audio restarts race; the wire receiver writes NaN and negative loss | Audio **fixed, reported by the agent** (one queue; the self-check fails on silence). Receiver **verified** by reading; **partly fixed** | NaN is written as null, loss cannot go negative, arrivals without a kernel stamp are kept out of the kernel's statistic and counted. **Owed**: sender changes, sequence wrap-around and stale best probes still mix epochs; the CSV lacks raw timestamps |
| 18 | The scorer misses re-pinches across segments; an archived table used zero expectations; a miss and an extra cancel | **Verified**; **fixed where it can be** | Re-pinches are found per hand over the whole take; `--rescore` scores a saved result again and writes it beside the original (the two `demo3d-a` rule-1 files are rescored); results are created exclusively and carry the scoring version and hashes. That a miss and an extra cancel inside a segment cannot be fixed without labels of what the hand did; the script now says so |
| 19 | Four takes of one person cannot validate the rule or its explanations | **Accepted** | R-4 relabels the figures as development observations and corrects the two statements in the table above. **Owed**: time-coded adjudications, gate-reason traces in the export, a frozen rule tested on other people and sessions |
| 20 | P-1 cannot assign the cause of the live lag, tremble or dropped frames | **Accepted** | R-4. **Owed**: benchmark inputs and variant outputs published; the Swift filter run on the bench's trajectories; any physical claim waits for an instrumented observation |
| 21 | T-1's denominator and missing vectors | **Verified**; **fixed** | `eval_throws.py` saves every vector (written after the package was made); the lost throw is counted and marked |
| 22 | L-1's timing and causal conclusions are wider than its data | **Accepted** | R-4. **Owed**: paired per-packet data (`acwire-recv`, needs the phone) |
| 23 | A green `--selftest` certifies nothing | **Verified**; **fixed in part** | Exit 3 on any failed check; edge conservation; stage checks inside it; pins and blocks counted apart. Still true: the recording loop does not run Physics, the display link or presentation, and the menu, sound and particle checks inject prepared input |
| minor | Zero-size layouts, unbounded logs and monitors, comments beyond the implementation, torus-knot winding | **Fixed, reported by the agents** | |
| minor | Evidence files do not fully identify a run | **Partly fixed** | Exclusive creation, scoring version, script and annotation hashes. **Owed**: the exporter's censored endpoints and full configuration |

## The three device measurements the reviewer proposes

All three need the phone and are owed: motion to photon with a high-speed camera; where the 100 ms tail
of packet age occurs (per-packet arrivals with `acwire-recv`); gesture and throw accuracy on sessions
and people the rule has never seen.

## What the review did not change

Pinch rule 2 stays the default, the palm-size distance stays (ledger T-2: a tilt-invariant size was
tried and helps the distance, not the throws), and the read-ahead stays on for live sources.
