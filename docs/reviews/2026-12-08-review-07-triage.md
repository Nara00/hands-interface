# Review 07 — triage

Reviewer: GPT Astra 6.2, reasoning effort "extra high", read-only, on the sanitised package built by
`tools/make_review_package.py` (no footage, no renders, no labels, no model weights). Request:
`2026-12-08-review-07-request.md`. Response, with the package's absolute paths replaced by `<package>/`
and otherwise unedited: `2026-12-08-review-07-astra-response.md`.

Triage by the project's technical owner, the same day. "Verified" means I reproduced the finding from the
code or wrote a check that fails on the code as reviewed; "accepted on reading" means I agree and have not
reproduced it; "declined" comes with the argument. Ledger R-7 carries the corrections to earlier entries.
Fixes: engine `374cd45`, app core with the head camera and the 2D demos `7158c14`, sound, instrument, menu
and particles `9fa8346`.

## Verdict taken from the review

Review 06's four blockers: two closed (the head camera's lifecycle, the menu's closing frame), two open.
The rule I wrote for fingers nobody sees still let a pinch commit and then end as "not seen", and its
deadline depended on which sample happened to arrive; and the desktop button was only as safe as the
stand-in I had tested it against. A third blocker was new: with the desktop taking the pinches, the demo
was given the hands "open", and Paint read a pinch made with curled fingers as a fist and cleared its
canvas. Thirteen majors, most of them about a second author's fix being narrower than its claim, and one
crash (a sender that restarts its numbering). The reviewer's answer on a first session: the demos, yes,
supervised; the Mac pointer moving without clicks, conditionally; clicking, no, until the two desktop
blockers are closed and a click has been demonstrated on a target that does not matter. That last
condition is not met by anything in this document: nothing here has been tried on the real desktop.

## Where the review showed the author wrong

| What I wrote or built | What is true |
|---|---|
| Triage 06, finding 3: "a pinch too briefly watched to count, last seen closed and found open after a stretch unseen, ends as not seen: it is not a click" | The 20 ms the opening is debounced for were counted as time watched, so a pinch 145 ms old committed during its own debounce and ended as not seen one sample later: a button pressed on the desktop for a pinch the engine then declared nobody saw. The test used a pinch 83 ms old, too young to reach the boundary |
| Triage 06, finding 3: "nothing is held for long by fingers nobody can see" | Only when every sample after the last usable one was unusable. A usable sample arriving after the deadline revived the pinch; one closed-looking sample every 0.29 s held it for ever; unusable samples between two usable ones were credited as time watched |
| Triage 06, finding 2 and R-6: "an up that could not be posted is owed until it can" as the answer to "the desktop can lose a mouse-up" | True of the stand-in. On the real path a post "succeeds" when the event object could be made; nobody asked the system whether the button moved. A click on the trackpad at the same place left this app believing in a button it no longer held |
| Triage 06, finding 5: "while the desktop has the pinches the demo still sees the hands, open" | Not open: `isFist` (no outer finger extended) stayed set, and so did the aperture and the pinch point. And a hovering hand is itself a gesture to three of the demos |
| Triage 06, finding 10 and R-6: "Water and Particles never wait for a drawable (a frame is skipped)" | Both asked for the drawable on the frame path. What they never waited for was a command buffer |
| Triage 06, finding 17: the one-observation ambiguity rule "ends both" as the careful choice | It ended the hand that was not even observed, on one packet, and gave both ends the velocity of a hand flying out of view: two hands held close for a two-hand gesture, one missing from one packet, lost both grabs and could throw what they held |
| Triage 06, finding 17: `stoppedPenalty` "costs 0.5 hand sizes more" | It was also added to the distance the match gate is tested on, so a hand that braked was reached from 1.0 hand sizes instead of 1.5 |
| Triage 06, finding 15, `input.overflow...`: covers the pipeline's 512-event limit | The reader's own limit of 64 hid the boundary: the check never reached event 513 at the pipeline |
| R-6, the reason for keeping the tilt-free hand size on in the lab app: "what the demos use the height for happens in the poses where it helps" | The instrument reads height before it knows the pose and the board uses it while a card is held, palm in any pose; the fit moves all three coordinates and the release velocity. What stands is narrower: it is a labelled A/B switch for the person the template was fitted on. The switch is now written into every stats file and the debug log |
| The review package itself | It was built from the working tree while another author was mid-edit in `SceneDemos.swift`: finding 10 describes a check and an implementation that contradict each other in that snapshot and in no commit. Packages are built from a commit from now on |

## Findings

Severity is the reviewer's. Checks named `x.y` are entries of `--selftest`'s JSON (`checks.x.y`); test
names are in `swift/ACTrackingCore/Tests/ACInteractionTests`.

| # | Finding (short) | Verdict | What was done | Check |
|---|---|---|---|---|
| 1 | **Blocker.** A pinch can commit and then end `cancelledUnseen` | Verified: the reviewer's sequence commits on frame 80 and ends unseen on frame 81 with the code as reviewed | From the sample that finds a provisional pinch open after more than `maxGap` unseen, the pinch is provisional for good (`isProvisional` includes it), through the debounce. It can only recover by being seen closed again for `hold` seconds, not for one sample | `testAPinchFoundOpenAfterAStretchUnseenNeverCommits`, `testOneClosedSampleDoesNotMakeTheUnseenOpeningSeen`, `testFingersSeenTogetherAgainForAWhileAreAPinchAgain`; on the whole engine `testAPinchNobodySawOpenNeverCommitsAndEndsCancelled` (one serial, never committed, ended unseen) |
| 2 | **Blocker.** The blind deadline and the rearming rule depend on which sample arrives next; rule 1 can be selected with desktop clicks armed | Verified (a usable sample 312 ms after the last one revived the pinch; one sample every 292 ms held it) | The deadline is tested on every sample, before anything the sample shows, and runs from the last sample that had another usable one no more than `maxGap` before it: one closed-looking sample now and then does not renew it, fingertips flickering at the edge do. Unusable samples between two usable ones break the count of time watched. Every ending nobody saw disarms: the hand must be seen open past `arm`. The app allows desktop clicks only under rule 2 (the switch is disabled and `clicksEnabled` is false otherwise) | `testTheBlindDeadlineDoesNotDependOnWhichSampleFindsIt`, `testAClosedLookingSampleNowAndThenDoesNotHoldAPinch`, `testFingertipsFlickeringAtTheEdgeKeepADragButAreNotTimeWatched`; the rearming in the first test of finding 1 |
| 3 | **Blocker for desktop clicking.** `heldAt` can disagree with the real button; false takeovers; Escape removes its own monitor; quit; the check missed `[up, down]` in one step | Accepted on reading; the same-step case verified (it passed only because ordinary frames were scripted in between) | The desk now answers "is the left button down" (`CGEventSource.buttonState`); 0.1 s after a press was posted, a button the system says is up ends hand control and leaves nothing owed. Takeover: the pointer must have MOVED since the last read to somewhere not posted in the last 0.25 s (and never fewer than the last four posts), so a late readback of the first move is not a takeover. Monitors are retired after the callback returns. NOT done: telling physical events from this app's own by a tag on the event; anything on the real event path; at quit the up is posted and nothing can check it | `routing.refusedReleaseThenPressInOneStep`, `.buttonLetGoBySomebodyElse`, `.lateReadbackIsNotATakeover` (all on the stand-in desk, which now models a late readback and the system's button) |
| 4 | **Blocker for exclusive routing.** A desktop drag can clear the Paint canvas; aperture, pinch point and landmarks leak; the menu's owned pinch keeps fist state and the two-hand gesture | Verified: `routing.aDesktopDragIsNotAFistOverTheCanvas` fails on the code as reviewed | While the desktop has the pinches the demo is given NO hands (`InputFrame.withoutHands`): a hovering hand is a gesture too (the instrument, the water). `removePinch` also clears the fist, opens the aperture and moves the pinch point to the cursor. The menu strips its own hand the same way and withholds the two-hand gesture while it owns either pinch | `routing.aDesktopDragIsNotAFistOverTheCanvas` (a real Paint demo with a stroke on it; a curled pinch dragged for 1 s on the desktop; zero hand frames reach the demo), `.aFistOverTheCanvasStillClearsIt`; `menu.noTraceAndFocusLoss` (a curled pinch confirms an item while the other hand pinches: nothing leaks in the 73 frames between the menu closing and that pinch ending) |
| 5 | **Major.** A display stall turns an old provisional press into a new desktop click; the other hand's queue delays an up | Accepted on reading | A pointer carries how old its commit is (`commitAge`) and the pinch the engine holds on its newest packet (`enginePinchSerial`). The desktop presses nothing for a commit older than 0.3 s, and lets the button go as soon as the engine no longer holds the pinch it was pressed for, whatever is still queued. The long-stall check now uses a moving hand, so the engine's release velocity is told from a substituted zero | `input.oldCommitSaysHowOldItIs`, `input.releaseOfAHeldPinchSurvivesALongStall` (speed > 0.05 m/s), `routing.oldCommitPressesNothing`, `routing.theButtonDoesNotWaitForTheQueue` |
| 6 | **Major.** Water, Particles and SceneKit can block the main thread in `nextDrawable`; a Particles counter can leak | Accepted. The triage of 06 was wrong about Water and Particles | SceneKit: the drawable is asked for on a queue of its own, one frame ahead, and a frame that finds none ready is not drawn (`sceneFramesWithoutDrawable` in the stats); the view's own drawable and pass are not used. Measured in the window, 12 s on Physics and on Object: one frame without a drawable (the first), and the same late frames as the old path (2 to 6, all in the first eight frames or at the snapshot). Particles: fixed the same way by its author. Water: OPEN (see below) | In the window only (`--stats`); no check exhausts the layer's drawables |
| 7 | **Major.** MIDI: a failed retrigger-off leaves a note sounding; a lease that expired is renewed for ever; requests dated at execution | Accepted on reading (delegated) | A failed off is a debt that starts its own retry timer; a retrigger whose off failed does not send its on; `releaseAll` and shutdown retry debts; the demo learns that its note ended (`renew` returns false) and re-attacks only on new hand data; requests are dated where they are made | `instrument.midi.timerlessPluckRefusedRetriggerOff`, `.thereminAcrossLeaseExpiry`, `.staleInputLetsLeasesLapse` |
| 8 | **Major.** At a 60 ms cadence a held pinch never commits, and can still click on opening; the 50 to 100 ms band | Verified | The rule needs usable samples no farther apart than `maxGap` (20 per second), and says so. Below that nothing steady enough to pinch is seen; a pinch begun before the stream slowed is over 0.3 s after it was last watched (finding 2), and a provisional pinch found open after more than `maxGap` (was `releaseGap`, 100 ms) ends as not seen. So a slow stream never clicks. That is the intended failure, not a supported mode | `testAStreamSlowerThanTwentyPerSecondNeverClicks`, `testAtThirtyPerSecondAPinchCommitsAndClicks` |
| 9 | **Major.** One ambiguous packet ends both sides of a two-hand gesture and can throw what they held; the penalty shrinks the match gate; the test does not tell "new" from B | Verified (`testOneDoubtfulPacketDoesNotEndWhatTwoHandsHold` fails on the code as reviewed: two cancelled ends on the doubtful packet) | One hand that could be either of two identities, one of them pinching, is given to neither on that packet; both identities stay, unseen, and end the ordinary way (cancelled) only if nothing settles it within `maxMissedSeconds`. An identity that ends in doubt, and both ends of a two-observation tie, carry no release velocity: put down, not thrown. The penalty no longer enters the gate and never lifts a cost to that of a new identity | The test above; `testOneHandThatCouldBeEitherOfTwoEndsWhatTheyHeld` (the hand seen is neither A nor B; A ends at 0.1 s without a velocity); `testAHandThatBrakedIsStillReachedFromWhereItWas` |
| 10 | **Major.** The Physics check `lostSlowDrops` contradicts the implementation | Not in any commit | The package was built while the author of the 3D scenes was mid-edit. In the tree as committed (`9b9839d`) the case is `lostSlowLeavesWithItsVelocity`, asserts the mapped vector, and the unknown-velocity and vanished cases are separate; `stage.physicsEnds` passes on the eight streams | `stage.physicsEnds` |
| 11 | **Major.** Source changes are not atomic: replay (the old take stays until the new one is installed; drift timer without a token; a feeder inside a tick; the timer starts before the seek), network (same-endpoint reconnect, late packets, an old preview) | Accepted on reading | Replay: a load revokes the old take at the request (the pipeline's epoch, the player's item, the drift timer, the packets, the clock), so a take that cannot be read leaves an empty player; the drift check carries its load's number; the feeder is positioned before its timer starts. Network: a sender that reconnects from the same endpoint takes over with its first packet; a picture decoded while another sender took over is not shown, and the old picture is cleared at the handover. DECLINED: a sender whose packets arrive late but in order keeps its place (it is still the sender; how old its hands are is shown and judged separately) | Replay in the window (it loads, seeks to 228 s and plays); no scripted check of the player or of two senders |
| 12 | **Major.** A sender that restarts its numbering crashes the loss accounting | Verified by the reviewer's arithmetic (unsigned underflow) | The remembered missing numbers are dropped when the numbering goes far back, and bounds are compared before subtracting | `input.senderNumberingRestartIsSurvived` (the reviewer's sequence) |
| 13 | **Major.** The screen fence misses an unread mouse press and the mirror's end; drops a new gesture after the switch; move-only toggling cancels demo grabs | Partly fixed | A change of screen discards presses not yet read, requires a button that is down to come up, and ends the mirror's pinch cancelled; the stand-in coming back with the button down does not press. Grabs are cancelled only when the pinches' destination really changes (looked at on every frame, since the pointer can switch itself off). DECLINED: a pinch that begins within the one display frame in which a switch is flipped is dropped with that frame's drain; it fails towards nothing happening, and the fingers open and close again | `input.unreadMousePressDoesNotCrossAScreenChange`, `input.mirrorEndsWithTheMouseOnAScreenChange` |
| 14 | **Major.** Audio: recovery can revive an old voice; a quick mute and unmute keeps ringing; the pluck budget is per 1,024 frames | Accepted on reading (delegated) | A voice target carries the time it was set and expires by it; every output restart, and a gap of more than 0.25 s between callbacks, invalidates targets; mute requests are counted until a callback has faded to silence; one pluck budget per device callback; only new hand data renews a lease | `sound.noRendersThenRecovery`, `.rapidMuteCycle`, `.largeBuffers`, `.fadeInRamp`, `.outputRecovery` (now requires sound), `.muteWhileRinging`, `.offlineProcess`, `.renderTiming` (maximum, at 128 and 2,048 frames) |
| 15 | **Major.** A target's generation is assigned at delivery; a menu confirmation survives losing focus; the settle clock | Accepted on reading (delegated) | Targets: a press counts only against the target that was showing when the step began. Menu: losing focus also cancels a mouse selection that was already confirming (nothing is performed, no sound); a sample is new when the packets' own time advances (`InputFrame.sampleTime`, added for this: the frame's time advances on every display frame), a hand held perfectly still counts, and more than 150 ms without a new sample starts the wait and the settling again | `targets2D.pressInSpawnStep_aFirst`, `_bFirst`; `menu.noTraceAndFocusLoss`, `menu.sampleClockGap` (a settling cut by repeated pauses never completes; without pauses it selects). Focus loss is tested by the direct call, not through AppKit |
| 16 | **Major.** Board and Paint mean different things by "as if never grabbed" | Accepted on reading (delegated) | Board: each grab keeps a full snapshot (place, rotation, scale, order, velocity, spin) and a fist restores it; a fist in a two-hand grab undoes that pinch's own part; a waiting pinch is for the card it was pressed on and remembers a commit. Paint: the rule is written down once (a stroke is provisional until its pinch commits; before that any cancelled end leaves nothing; after it only a fist does) and a pinch over within a frame leaves a dot | `board2D.fistRestoresMotion`, `.twoHandFistSecond`, `.twoHandFistFirst`, `.waitsForItsCard_*`; `paint2D.quickTapDot`, `.bounded` (every step, both caps, the fading copy included) |
| 17 | **Minor.** Water's crossing result is a repair plus a relaxed test; release mode per slot | Accepted; OPEN (with its author, see below) | | |

## Particles and Water (findings 6 and 17, and table A rows 11 and 20)

Particles (its author's report; the screen draws as before with the new path): the drawable is asked for on
a queue of its own and the frame never waits; a frame with none ready simulates and is not presented, and a
one-frame burst waits for a frame that is shown (0.5 s at most); the reservation counter is gone.
`particles.presentation` runs the path on a layer off screen: no drawable, an allocation failure, and a
cancellation with a burst pending. `particles.seedCoalescing` now requires exactly one buffer built for ten
requests. What is already with the GPU when a cancellation arrives cannot be withdrawn.

Water was with its author when this was written: the drawable and the picture are being moved to a render
thread so that the tick never waits, on top of the frame budget left open by triage 06 (its simulation
measured 4.4 to 5.8 ms of GPU per frame in the window after the first round of cuts, against the 8.3 ms of a
120 Hz frame). Findings 6 (the Water half) and 17 are OPEN in the tree this document is committed with; what
was done and measured afterwards is in ledger R-7 or the entry after it.

## Answers to A, C and D

**A (were review 06's findings fixed).** The reviewer's table stands as the record of what was open after
06: blockers 1 and 4 closed, 2 and 3 open; findings 8, 9 (the index bound), 12 and 15 (by inspection)
closed; the rest partial. Each "partial" row names what its check missed; those are the rows the fixes
above answer. Rows whose weakness was in the check itself and are now changed: 1 (`offAxis.headSession`
holds the queue before switching off, and requires the configure to have been entered), 6, 11, 12
(`retiredCount` is a plain read), 15 (`input.overflowBoundary`: 510, 512, 513 and 514 events at the
pipeline), 25. One camera, two users: the head camera and the hand camera now work on one queue
(`CameraSessions.queue`), sharing is decided when a session is configured, the hand source tells the head
session when it starts and stops using the device, the hand source says "Turning the camera off…" until
its stop has run, and a failure to load the hand models stops its session.

**C (the triage and R-6).** Accepted as written. Provenance of the saved results holds for what R-6
says and no further: "same pinches" means detection and timing, not release positions or velocities.
Three statements are withdrawn in R-7: that Water and Particles never wait for a drawable, that a briefly
watched pinch found open cannot click, and that a desktop release survives everything. The reason given
for the tilt-free switch is withdrawn too (see the table above); the switch stays on in the lab app as
the template owner's A/B condition, off in the engine, and is recorded with every run.

**D (first live use).** Taken as the plan for the first session, in the reviewer's order: (1) deliberate
near-touches, labelled from footage before the log is read, against committed actions; (2) palm-up
pinches, recognition apart from the menu's decision; (3) a drag to the image edge and back, once open
and once closed; (4) wrist roll at a fixed height, tilt-free on and off; (5) hands brought together
during a two-hand transform; (6) throws against video; (7) capture intervals on the real source; (8) a
GPU scene entered or uncovered during a held note. Demos: yes, supervised. The Mac pointer moving
without clicks: only after the takeover and Escape have been seen to work once on the real desktop.
Clicking: not until then, and first on a window that does not matter.

## Still open

* The real desktop, entirely: Accessibility, whether `buttonState` settles within 0.1 s of a posted
  press (if it does not, hand control ends itself on every click: visible and safe, but useless),
  Escape, the trackpad taking over, quitting with the button down. Events are not tagged as this app's
  own.
* Events are still delivered with the hover pose, one per hand per frame. The desktop no longer waits for
  them to let go and no longer acts on an old commit; the demos still can be told of an end a few frames
  late behind the other hand's queue.
* No check exhausts a layer's drawables, covers a window, or resizes one.
* An oracle for the self-test that is not the engine (review 06, 26); doubts that end as ordinary
  releases (review 05, 11); the pose at the credited release time (review 05, 13); a queue of mouse edges.
* A sender whose packets are late but ordered keeps its place; no check with two real senders.
* The scorers: an uncommitted, unseen or lost attempt still counts among `pinches`; the exporter skips
  some observed ending frames in its identity statistics; identities are not proven distinct over a
  session.
* Everything that needs the phone or a person: any live hand; both camera paths (permission, the green
  light going out after the last user stops); a real audio device and its loudness; MIDI into a DAW; two
  network senders; motion to photon.
