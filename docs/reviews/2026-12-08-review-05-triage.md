# Review 05 — triage

Reviewer: GPT Astra 6.2, reasoning effort "extra high", read-only, on the sanitised package built by
`tools/make_review_package.py` (no footage, no renders, no labels, no model weights). Request:
`2026-12-08-review-05-request.md`. Response, with the package's absolute paths replaced by `<package>/`
and otherwise unedited: `2026-12-08-review-05-astra-response.md`.

Triage by the project's technical owner, the same day. "Verified" means I reproduced the finding from
the code or the stored results, or wrote a check that fails on the code as reviewed; "accepted on
reading" means I agree and have not reproduced it; "declined" comes with the argument. The engine's
fixes are commit `8d2a83b`; the app's are in the commits that follow this document. Ledger R-5 carries
the corrections to earlier entries, T-3 the one adoption.

## Verdict taken from the review

Review 04's three blockers were repaired for the sequences I had thought of, and the repair kept the
design that made them possible: the app still inferred things the engine knew (which pinch an end
belongs to, when a pinch commits, whether the source is alive) from a hand's number and from the timing
of its own reads. The reviewer found three more blockers in exactly those inferences. The fix this time
is in the contract, not in more cases: every pinch has a number, its commit is an event of the engine,
the pipeline alone decides that a source has stopped, and the reader makes up nothing but cancellations.
Nothing in this review or its fixes has been tried with live hands.

## Where the review showed the author wrong

| What I wrote or built | What is true |
|---|---|
| Triage 04, finding 2: the Mac pointer "is suspended while the palm menu is open", so a menu choice cannot click | The menu closes on the frame it performs, and the desktop was handed the unfiltered pointer with that frame's commit: a pinch that chose a menu item pressed the Mac's button, and could score a target |
| Triage 04, finding 12: a repeated packet "is ignored and counted" | The pipeline compared the returned frame's time with the packet's, which is equal for an exact repeat: every repeat refreshed the source, so a hold could not time out, and after a timeout the engine's still-held pinch was begun and committed again |
| Triage 04, finding 1: "the reader tolerates an edge without its partner" | It repaired a missing pair with a click: after a queue overflow the end of a later pinch closed an earlier, retracted one as committed |
| `Pointer.committed`: "never true for a pinch that is cancelled" | Too broad, and it depended on when the display read: a pinch watched for 155 ms and then lost committed or not according to which packet was newest at the read |
| Triage 04, the archived rule-1 table of `demo3d-a`: "differences in 0 of 19 segments implied by its rows" | Its rows differ in 13 of 19 on each stream (every segment was compared with zero). Rescored: 9 of 19 and 8 of 19, as R-4 says |
| R-4: `--selftest` "46/46, 47/47, 52/52, 51/51" | Those runs were on the Swift tracker's stream (`track-swift-ane.acrec`), which the entry does not say; the Python stream has 45, 47, 54, 51. And two equal counts are not "every edge reaches the demos exactly once" |
| R-4, item 6: slow-move error "7.1 px with the setting chosen" | 7.06 px is the first gain (60 / 250). The shipped one (30 / 120) reads 6.54 px in P-1's four-take table |
| T-2 and triage 04: the 20 degrees against the spoken direction is "an upper bound on the estimator's error" | It is not a bound of any kind: an estimate can agree with the cue while the hand went elsewhere. It is agreement with six spoken directions, nothing finer |
| T-2: "19 throws" in every mean | 18 ended by the fingers opening; over those the means are 19.0 (Swift) and 19.4 (Python) degrees, worst 43.2 and 47.3. `eval_throws.py` now prints asked, detected, with a velocity and ended by opening |
| Comments in `PinchTrigger.swift` and `Filters.swift` | Still stated the thumb timing (0.20 to 1.3 in 25 ms), a centimetre gap, bodily sway and an unseen recovery that R-4 had withdrawn. Corrected |
| The review package | Left out `perception/studies/`, so the scripts T-2 cites could not be read. Included now |

## Findings

| # | Finding | Status | Done / owed |
|---|---|---|---|
| 1 | **Blocker.** A menu confirmation can also click the Mac and score a target | **Verified** by reading; **fixed** | One function decides who gets a frame (`AppModel.route`): the menu first, then the demo and the Mac pointer both get what the menu leaves. The menu strips the commit and the provisional flag from a pinch it took, through that pinch's last frame. Targets restart a finished block on a committed pinch. `RoutingSelfCheck` runs that function with the real menu, the real `SystemPointer` posting into a list, and the real Targets demo: held and quick confirmations post nothing and score nothing; the next pinch is one down and one up; a menu opened by the other hand lets a dragged button go; a press the system refuses is not released later |
| 2 | **Blocker.** Repeating the last packet holds the button down for ever; after a timeout the same pinch presses twice | **Verified** (scripted case fails on the reviewed code's rule); **fixed** | The engine says what it did with each packet (`lastDisposition`: accepted, repeated, late); only an accepted one is the source being alive. The pipeline, not the reader, decides that a source has stopped (0.5 s of host time): it ends what the engine holds as cancelled events and forgets the hands, so a pinch has to be seen to begin again. Cases `repeatedPacketDoesNotKeepTheSourceAlive`, `noPressFromAHoldThatWasCutOff`, `pressAgainAfterOpening`, `repeatsAreCountedNotUsed` |
| 3 | **Blocker.** A discarded fist cancellation becomes a committed click; a complete click is lost when the first read comes after the source stopped | **Verified** by reading; **fixed** | Events carry the pinch's number and are paired by it. A queue that overflows is not handed out in part: the stream starts again for the reader (what it holds ends cancelled). The cancellations of a stopped source are queued after what was already recorded. The reader's only invention is a cancelled end. Cases `clickBeforeTheSourceStoppedIsAClick`, `overflowCancelsWhatWasShown`, `overflowDeliversNothingInPart` |
| 4 | A seek executes a click from before the destination; an obsolete replay resets a live source; pause | **Verified** by reading; **fixed except pause** | The warm-up runs inside the reset and reports nothing; a reset carries the caller's token and is ignored from a replaced producer; every replay feeder has its own token. Cases `seekDoesNotReplayAClick`, `resetFromAReplacedProducerIsIgnored`. Not changed: a replay paused over a held pinch ends it after 0.5 s of wall time (resuming now needs a fresh press; no begin is made up) |
| 5 | A hand's number does not identify the lifetime that owns a gesture; the search for a free number never ends | **Verified** (test); **fixed** | Pinch numbers, never reused, not reset by `reset`; identities go on counting across a reset; the search is bounded. Case `aHandRightAfterARestartIsNotTheOldOne`, tests `testEveryPinchHasItsOwnNumber…`, `testMoreHandsThanIdentities…`. Identities still wrap under 1000; nothing pairs by them any more |
| 6 | The display changes the order of events and has no bound on how late it delivers | **Verified** by reading; **fixed in part** | One ordered queue; an event is delivered on a frame only if a consumer reading the pointers by id sees it after everything before it, otherwise it and all after it wait a frame; more than 64 waiting events cancel what is held instead of growing; a screen change drops held and waiting gestures (`dropGestures`); the engine's two-hand gesture is withheld while anything waits. Cases `releaseThenPressOfALowerHandKeepsItsOrder`, `…HigherHandIsOneFrame`, `screenChangeEndsTheHoldForGood`. **Not done**: no bound in time (a click made while the display stalls is delivered when it reads again, as any event queue does); pointers do not carry capture and report times |
| 7 | Commitment depends on when the display drains; a begin and its retraction on one frame confuse the menu | **Verified** (case 16 fails by design on the old reader); **fixed** | `HandState.pinchCommitted`: one event per pinch, on the packet that decides it. A pinch that began and was cancelled before committing, all between two frames, is not delivered. Cases `commitDoesNotDependOnWhenTheDisplayReads`, `pinchTakenBackWithinAFrameNeverHappened`. **Owed** (asked of the menu's author): the menu ties a commit to the pinch that started the confirmation |
| 8 | Desktop downs and ups delayed, lost, or recorded as posted when posting failed | **Verified** by reading; **fixed** | A button that has to come up comes up before the hand is looked for; an up and the next down can share a step, in that order; a hand that is not ending cancelled can become the owner; a refused press is forgotten by the driver, a refused up is owed until posted; Escape is also caught in the app's own windows. The header no longer promises to switch off when the hand is lost: it lets go and waits. Six new driver cases (21 in all) |
| 9 | The matcher cancels ordinary parallel motion and still gives an identity to a false hand | **Partly declined, partly owed** | Changed: the cost is taken from where the identity was or where it was heading, whichever is nearer (a hand that stopped while unseen is not a new hand; test). Declined as "ordinary": the tie needs the unpredicted displacement after a gap to reach the hands' separation minus 0.1 hand sizes, and a match is only allowed within 1.5, so the palms' centres must be closer than 1.6 hand sizes and both jump by about that much; two real hands side by side are farther apart than that. Accepted and **owed**: one observation is never checked for ambiguity; a false hand 40 % the size at the predicted place continues the identity; duplicate suppression can drop the real one. That needs uncertainty, shape and handedness in the association, and recorded close and crossing hands to choose it on |
| 10 | One second of timestamp difference cannot tell reordering from a new sender or clock | **Accepted; fixed in part** | Network source: one sender's hands at a time; another connection taking over starts the stream and the clock probes again; a replaced connection's callbacks are not handled. Exporter: pinches keyed by number, end times never before start times. **Owed**: a session id and sequence epoch in the wire format (since review 03); the window itself (a sender that restarts on the same connection inside one second is dropped as late until the second has passed) |
| 11 | A doubtful release can be held for ever, or end a hold that was not let go | **Accepted, not changed** | Both follow from the gate as designed and the comment now says so. Changing it without the per-episode gate traces and adjudicated recordings the reviewer asks for would be tuning on the same four takes again |
| 12 | A finite off-screen observation can commit or release a pinch | **Verified** (test); **fixed in part** | While a pinch is held, a sample whose fingertips are outside the image decides nothing: no release, no fist retraction, no ageing toward the commit (test `testAHeldPinchIsNotDecidedByFingersOutsideTheImage`). Consequence, accepted: a hand that lingers half out of view keeps what it holds until it is seen whole or lost. Not changed: the provisional window runs from the back-dated start; dwell across two samples 40 ms apart; the size history at 20 samples per second |
| 13 | Release velocity, release position and fit availability describe different things | **Partly fixed, partly declined** | Four samples are enough (30 per second gives four or five; six never fit the window), and a hole of more than half the window gives no velocity (tests). Declined for now: taking the release pose at the credited time. A held object follows the hand until the report; launching it from where it is shown with the velocity it had at the crossing is continuous, and snapping it back ten centimetres would be seen. **Owed**: availability carried to the demos (unknown still becomes zero, a drop), a residual check, `releaseLead` in the history kept |
| 14 | Prediction mixes times; the frame clock can jump | **Fixed in part** | The scene time never goes backwards. **Owed**: fingertips are led by the palm's displacement and depth by the 2D confidence; presentation is not logged; a forward step after an outage is one large SceneKit step |
| 15 | The self-test can pass with the wrong actions | **Verified**; **fixed in part** | `--selftest` compares what the pointers said, event by event and in order, with a second engine on the same packets: hand, begin / commit / end, how it ended, press point, release velocity. Both streams of the four takes agree (130, 141, 157, 152 events on the Python stream; 133, 141, 155, 152 on the Swift one). The routing check is in it, and it reads until nothing waits. Still true, and now in the file's header: the recording loop never stalls or reorders, and runs no Physics scene, display link, presentation or desktop |
| 16 | The mouse path collapses or invents actions | **Fixed in part** | A click shorter than a frame is one click; a button held throughout is one press; switched off with the button down it ends cancelled and must come up before it presses again; its motion history is reset (case `mouseEdges`). **Not done**: a queue of mouse edges with positions (two clicks inside one frame are one) |
| 17 | Statistics can certify the wrong stream | **Fixed in part** | Missing sequence numbers are taken off the loss count once each; a statistics read finished after a reset does not overwrite the new source's; the read-ahead window is reset with the rest; `acwire-recv` counts arrivals without a kernel stamp whether or not the clocks could be related. **Owed**: previews and clock updates carry no token; separate kernel and user columns in the CSV |
| 18 | The scorer silently accepts a wrong expectation | **Verified**; **fixed** | Scoring version 3: segments that ask for no click are named; a label in neither table is flagged and not scored; a quick re-pinch needs an earlier pinch of the same hand that had ended; each row says how its pinches ended. The two archived rule-1 results are rescored again with it; the capture script no longer overwrites its text report |

## The two points declined in review 04

The reviewer finds both defensible as provisional choices and names what would settle them. Recorded
as owed, with the phone: bridge against restart on held-out takes with contact and 3D motion measured
(natural and deliberately masked 50 to 100 ms gaps); dating policies on blind glitch-then-release and
fast-release trials with the opening timed physically. The discontinuity at 150 ms (a doubt resolved at
149 ms is dated at the jump, at 151 ms at its end) is real and stays until then.

## T-2 and the tilt-free size

"Nothing adopted" stands for where the release window ends. The reviewer's reading of the size is
right and is now in `PalmScale`'s comment: the larger singular value is the scale for a rigid plane,
a correct template and a far camera, and a hand breaks all three in a fist, close up, and for another
person. Measured inside the engine since (ledger T-3), the height it gives varies less in 12 of 17
in-place segments and more in 5, and it is now the default with a switch to compare.

## First live use: what the reviewer expects to go wrong first

Kept as the checklist for the first session: (1) a near-touch activates a target (4 starts for 0 asked
in `half_pinch`); (2) a palm-up pinch fails to confirm the menu (1 of 4 counted); (3) a release feels
sticky or a held object drops near a tracking gap; (4) an object changes height during a wrist roll or
a forward throw leaves upward; (5) a two-hand manipulation loses a grab when the palms move together
or cross. Each needs the phone.
