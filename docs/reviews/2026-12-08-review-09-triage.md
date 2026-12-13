# Review 09 — triage

Reviewer: GPT Astra 6.2, reasoning effort "extra high", read-only, on the sanitised package built by
`tools/make_review_package.py` from a clean checkout of commit `427a4ef` (no footage, no renders, no
labels, no model weights). Request: `2026-12-08-review-09-request.md`. Response, with the package's
absolute paths replaced by `<package>/` and otherwise unedited: `2026-12-08-review-09-astra-response.md`.

Triage by the project's technical owner, the same day. "Verified" means I reproduced the finding from the
code or wrote a check that fails on the code as reviewed; "accepted on reading" means I agree and have not
reproduced it; "declined" comes with the argument. Ledger R-9 carries the corrections to earlier entries.
Fixes: engine `8f5cbf2`; app core and hand sources `d4bd63a`; head camera, 2D demos, sound and instrument
`626b57c`; menu and particles `e9bcf66`; water: with its author when this was written (findings 12 to 14 and Water's part of 15). Before the review came back, and found by a check of
my own, `79135c7` (the 3D scenes drawn at half resolution since `1920332`; see R-9).

## Verdict taken from the review

Four blockers, fifteen majors, one minor. Of review 08's three blockers one is closed for the sequence
reported (a hand present on alternate packets no longer commits) and two are partial (the desktop button;
the change of owner). Three of this review's four blockers are the same three places once more, and the
fourth is a regression I introduced answering review 08: the matcher, told to compare more alternatives,
was also changed to prefer the assignment that continued the most identities, and with that a hand that had
just appeared could take a held pinch.

The reviewer's answer on a first session is unchanged for the third review running: the demos, yes,
supervised, with desktop control off; the Mac pointer moving without clicks, conditionally; clicking, no.
Nothing in this document changes that: none of it has been tried on the real desktop, with a camera, with
a live hand or with a second sender.

## Where the review showed the author wrong

| What I wrote or built | What is true |
|---|---|
| `d2bd30d` and triage 08, finding 7: "the best assignment continues as many identities as can be continued" | That rule is what let a newcomer take a held pinch: with A at 0 holding, B at 1.4 not in the packet and hands at 0 and at −1.3, continuing two identities (cost 2.7) beat "A is A and the other is new" (1.5). A new identity has a cost again |
| Triage 08, finding 2: "a packet without the hand … earns nothing and breaks a run of closed samples" | It broke the run for a pinch already held. Before one began, the dwell still ran through the hole: two samples at 0.23, 25 ms apart with empty packets between them, began a pinch dated from the first |
| Triage 08, finding 3: the quarantine "until the engine sees it end" | The mask was applied on one of the reader's two paths: a hand shown from an earlier frame (its newest packet missing) went out unmasked. And "until the engine sees it end" let a provisional pinch that the engine took back as a fist hand the same fist to the new owner |
| Triage 08, finding 1: "nothing is forgotten" about the button | Nothing was forgotten about the press. The release was still taken as delivered the moment the event could be made |
| Triage 08, finding 4: the blind deadline "ends the hold once, as not seen, with no release velocity" | Not when the same packet also found the identity past its own limit: the identity was given up first, with a velocity |
| Triage 08, finding 18, and `1920332`: a reconnecting sender "is the sender at once" | That gave the hands to a connection that might never send one, and kept a working sender out for as long as the other kept reconnecting. Asked for by review 08, withdrawn by review 09; the hands are whoever's sends a hand packet first |
| R-8: "The takes contain no hand that disappears on alternate packets and no third identity" | Unsupported, and the second half is contradicted by the stored report itself: in `demo3d-a` (Python stream) three engine identities are alive within 37.5 ms of each other around 237.7 s |
| R-8, "Measured in the window": "the display's timer, not the app's work"; "GPU 0.8 and 1.3 ms a frame" | A tick of 0.1 ms and a draw of 0.0 ms before a late fire do not say what the main thread did in between. And the two GPU figures were of scenes drawn at half resolution (below) |
| R-8, "Checked by": the verification table and "tried against the code without the fix" | True, and not shown: only the last row's eight reports are stored; the earlier rows, the three retries and the mutation runs left nothing in the repository |
| Triage 08, finding 20: Water's "pressed water" bounds as physical bounds | They are bounds on what a submitted frame's end looks like, sampled in four phases; penetration was reported and not judged |
| `1920332`, finding 10: "the frame clock calls the view's own frame method, not `MTKView.draw()`" as a fix | It was also a regression: nothing passed the drawable size to the layer any more. Found by the check I then wrote for that finding, before this review returned |

## Findings

**1. Blocker — a posted up can leave the button down with nothing owed.** Verified
(`routing.anUpTheSystemLostIsPostedAgain`: the stand-in desk accepts the up and loses it). An up stays
unconfirmed until the system is read back as up; still down a settle time later, it is posted again, up to
five times, and the status says so. A press by somebody else since the up (seen as a mouse-down without
this app's tag) makes the button theirs: no more ups. A hand does not press on top of a button already
down. At quit the release is read back for 0.2 s and posted once more. **Not done, and not possible
here:** telling a physical press from a synthetic one where the tag does not survive; an OS-observed trace
of downs and ups through delayed delivery, takeover, disable and quit. That trace is the reviewer's
condition for clicking and needs the real desktop.

**2. Blocker — a missing hand earned time toward starting a click.** Verified
(`testAPinchDoesNotBeginAcrossPacketsWithoutTheHand` begins on the engine as reviewed). The dwell before a
shallow pinch, and the clear stretch that discharges a suspected false opening, start again after any
packet without the hand or with unusable fingers. The release grace (seen open on both sides of a short
gap) is unchanged and stays a separate rule. Fixed in `8f5cbf2`.

**3. Blocker — the fence republished the old fist.** Verified
(`input.theFenceHoldsUntilTheHandWasSeenOpen`, both of the reviewer's sequences; its second case failed on
my first version of the fix as well, for a third reason: a pinch that ends between the change and the next
read was never fenced at all). The mask is applied to every pointer that goes out; it covers every hand
that had a pinch from before the change, whether still held, waiting to be delivered or already over; and
it lasts until the hand has been seen open (not a fist, fingers apart past half the hand's size) or has
made a new pinch. **Not changed:** a pinch the engine never ends stays masked for as long as it is held;
that is the old pinch.

**4. Blocker — a held pinch passed to a newcomer.** Verified
(`testAHandThatAppearsNextToAHeldOneDoesNotTakeItsPinch`, both packet orders, 62 assertions failing on the
engine as reviewed). See the table. Also from the review's section B: two hands that could each be the one
holding end the hold (`testTwoHandsThatCouldEachBeTheOneHoldingEndTheHold`), and every identity within the
margin is considered, not only the closest.

**5. Major — identity expiry overtook the blind deadline.** Verified
(`testAHoldPastItsBlindDeadlineEndsUnseenAlsoWhenItsIdentityIsGivenUpOnTheSamePacket`). The earlier
deadline decides: not seen, nothing to throw, once.

**6. Major — the first read after a change of owner discarded the new owner's input.** Verified
(`input.aPinchBegunAfterTheChangeIsTheNewConsumers`). The boundary is the moment of the change; what began
after it is delivered whole, and only pinches from before it are fenced. The engine's two-hand gesture is
withheld while a hand is fenced. **Declined:** masking the fenced hand's position, height and landmarks. A
fenced hand is shown as an empty hand that is there, and an empty hand moves water, bends particles and
sets the instrument's brightness; none of those is a click, a clear or a note.

**7. Major — the takeover detector's blind interval and self-stop.** Partly done. What is known about the
tag is now known per session of hand control, the tag carries sixteen bits drawn at launch, and a hand does
not press over a button somebody holds. The status and the log say which rule stopped hand control and with
what figure, and `AIRCONTROL_POINTER_PLACE_ONLY=1` leaves events out of it (`79135c7`). **Not done:** the
interval before the first tagged event has been seen, and a tag that survives on some events and not on
others, cannot be closed without knowing how the real system treats the tag.

**8. Major — camera format ownership.** Accepted on reading. Hand side: the head camera is told from the
moment the device's format has been written until the stop that follows, started or not, and a start that
fails switches the source off. Head side (its author): the mark is recorded when the hook is called, not
when the queued reaction runs (`offAxis.headSession.handStartStopRestoresOwnFormatOnce`,
`…handCancelAfterFormatWriteRestoresOwnFormatOnce`, both seen failing without the fix). **Not exercised:**
`CameraSource` and a real device.

**9. Major — a silent reconnect excluded a working sender.** Accepted; see the table. No automated check;
not exercised with two senders.

**10. Major — Targets and the begin's real time.** Core half verified
(`input.aBeginIsDatedFromWhenTheFingersClosed`): a begin's age includes the dwell between the sample that
closed and the packet that said so. Demo half (its author): a target counts as shown from the step after
its spawn, the gap is named and kept (a press within one step of a target appearing is not a reaction to
it), and every trial carries `timeBasis: "step"`: its time is not a presentation time and not
motion-to-photon. `targets2D.shownFromNextStep`, `readerBacklog` tightened.

**11. Major — the silence flag over the mute ramp; the restart under contention.** Accepted on reading;
fixed by the sound's author, each bug put back and its check seen to fail. Silence is reported only for a
buffer of zeros; the output generation is one atomic word the render thread always reads.
`sound.muteWhileRinging` and `rapidMuteCycle` (now played the way a host honouring the flag would),
`sound.restartUnderContention`.

**12. Major — Water's governor on a 60 Hz display.** Accepted on reading. With the Water screen's author when this was written; not in any commit named here.

**13. Major — Water: a second frame admitted; a drop forgotten.** Accepted on reading. With its author, as above.

**14. Major — Water's audit.** Accepted. The published figures are what they are: per submitted
frame, in four scripted phases, with penetration reported and not judged. With its author, as above; until
that lands, R-8's Water bounds are to be read as bounds on those samples and not on the water.

**15. Major — scene drawable invalidation at every entry.** Partly done: the AppKit draw entry asks what
the frame clock asks (on screen, not already drawn for this fire), and only current answers are counted.
`79135c7` added `sceneView`, a check on views in no window (no drawable ready, release with a request under
way, recovery, a second view while the first one's layer is exhausted, a change of shape). **Not done:** a
request already blocked in the layer cannot be cancelled, so a view shown again can stay blank until that
request times out; the reviewer's window exercises (hide and show, a same-size replacement layer) are not
automated. Water's part (its drawable slot checks size only, not which layer the drawable came from): with its author.

**16. Major — Particles: a missed cancellation became a burst.** Accepted on reading; fixed by its author, each fix
reverted and its check seen to fail. A pinch's ending is consumed whether or not the frame is drawn; a
burst's age runs from the release itself; a failed first render leaves a new texture to be cleared, not
loaded; a seed that was superseded after publication is not adopted. Three further cases the reviewer asked
for pass with and without the fixes (they cover the cases and catch nothing). **Not built:** requiring the
display to confirm a frame.

**17. Major — continuity and freshness from the wrong observations.** Core half verified
(`input.aHandThatLeftSaysWhenItWasLastSeen`): `HandState.observedAt` carries when the engine last saw a
hand, and a pointer shown from an earlier frame says that time. Instrument half (its author): nothing goes
out for a stale hand, a strum needs fresh motion (`instrument.midi.staleHandSendsNoBendOrController`,
`strumNeedsFreshMotion`, `unseenHandThroughReader` rewritten to observe the receivers,
`mouseThroughReaderOverPausedSource`). Menu half: (its author) continuity is judged on two clocks, the
time between two reads and the hand's own sample time, and a confirmation by turning back needs fresh
samples of that hand through its delay (`menu.sampleClockGap`; both cases performed an item without the
fix).

**18. Major — Board and Paint rollback limits.** Accepted on reading; fixed by their author. Board: the
pair's pose on the packet where one hand lets go is applied before the other's rollback point is set
(`board2D.pairPoseOnReleasePacket`, 6.4 px off without the fix). Paint: fading pieces evicted under a
provisional stroke come back with their fade if it is taken back (`paint2D.fadingEvictedRestored`), and a
taken-back stroke's sparks go with it. **Kept by decision:** a cancelled end's pose is not trusted, and a
hand's drag from before the other joined stays.

**19. Major — what the archived reports can establish.** Accepted. The claim about the takes is withdrawn
(table). From this commit on a verification leaves its reports: every commit's eight self-test reports are
saved, not only the last one's, and the interaction and throw reports are saved from each engine commit.
**Not done:** per-packet matcher decisions in the reports; build and input hashes inside the self-test
report; traces of the window runs.

**20. Minor — failed replay loads; the manifest.** Verified on reading. A take that could not be read keeps
no seek. The packager reads tracked files from the commit's own tree, passes the request through the same
checks, stops on a git error, and writes the SHA-256 of every file of the finished package.

## Smaller points from sections A to D

Noted and not changed: at 30 packets per second one missing detection puts the neighbours 67 ms apart, and
a quick click last seen closed and found open across it is lost (by rule: nobody saw it open); `isFist` is
three curled outer fingers and a curled index, which is not a closed fist with a thumb, and an existing
pinch at an index extension of 1.20 can mute the theremin and still commit; the 3D scenes share one scene
clock; the replay self-test compares two copies of the same engine, so an error they share passes; the
headless self-test's Water runs at a fraction of real time and says nothing about a window.

## Verification

Each commit was built in a clean worktree of its parent plus the staged change: engine tests, the app, and
the app's self-test on the eight recorded streams. The eight reports of every row are saved as
`bench/results/G0-target-geometry/<take>/selftest/<stream>.<commit>.json`.

| Commit | Parent | Engine tests | Self-test on the eight streams |
|---|---|---|---|
| `79135c7` scene resolution, `sceneView` check | `427a4ef` | 99 | 8 of 8 (15 checks from here on) |
| `8f5cbf2` engine | `79135c7` | 103 | 8 of 8; delivered events 130/141/157/152 (Python stream), 133/141/155/152 (Swift) |
| `d4bd63a` core and sources | `8f5cbf2` | 103 | 8 of 8 |
| `626b57c` head, 2D demos, sound, instrument | `d4bd63a` | 103 | 8 of 8 |
| `e9bcf66` menu and particles | `626b57c` | 103 | 8 of 8 |

The interaction and throw reports were saved again from the committed engine
(`*.rerun-20261208T2207*Z.json`, provenance `8f5cbf2`, engine and scorer paths clean): apart from
`provenance` each equals the report saved at `d2bd30d`. The four new engine tests were run against
`79135c7`'s two engine sources and all four failed there; that run, like the delegated authors' own
reverted builds, left no file.

## What is still open

1. Everything on the real desktop, unchanged from review 08: no click has been posted to it by anything
   in this repository's automated runs, and the reviewer's condition for clicking is an OS-observed trace.
2. Everything with a camera, a live hand, a second sender, a real audio device, a MIDI receiver.
3. The two source changes of finding 9 and the scene view in a real window have no automated check.
4. Water: findings 12 to 14 and its part of 15 are open in the committed code (on a 60 Hz display the
   water would run at about 58 % of real time; a second frame can be admitted when the picture's command
   buffer cannot be made; a drop can be read as a throw after eight reuses of a slot before a submission;
   the audit judges no penetration), besides the worst GPU frame of R-8.
5. The first ten minutes with the phone, from the reviewer's section E, now also: a screen change with a
   hand held closed, and a missing detection during a shallow pinch.
