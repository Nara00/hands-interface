# Review 08 — triage

Reviewer: GPT Astra 6.2, reasoning effort "extra high", read-only, on the sanitised package built by
`tools/make_review_package.py` from a clean checkout of commit `1247335` (no footage, no renders, no
labels, no model weights). Request: `2026-12-08-review-08-request.md`. Response, with the package's
absolute paths replaced by `<package>/` and otherwise unedited: `2026-12-08-review-08-astra-response.md`.

Triage by the project's technical owner, the same day. "Verified" means I reproduced the finding from the
code or wrote a check that fails on the code as reviewed; "accepted on reading" means I agree and have not
reproduced it; "declined" comes with the argument. Ledger R-8 carries the corrections to earlier entries.
Fixes: engine `d2bd30d`; app core, hand sources, head camera and the 2D demos `1920332`; sound, instrument,
menu and particles `75baeda`; water `4836e9d`. Six authors: the owner (engine, `Core/`, `HandSources/`,
the packager) and five delegated ones, each in its own folders; the delegated fixes were reviewed by the
owner by reading their reports and checks and by the verification below, not line by line.

## Verdict taken from the review

Three blockers, seventeen majors, one minor. Of review 07's four blockers the reviewer closed one for the
sequence reported (the commit during an unseen opening's debounce), called one partial (the blind
deadline), left one open (who owns the desktop button) and split the last (exclusive routing: closed in
steady state, open across a change of owner). The three blockers of this review are those three again,
each one step further in: the desktop forgot a press the system had not applied yet; packets without the
hand were invisible to the pinch rule, so a hand seen on every other packet was "continuously watched";
and a pinch held while the hands changed owner arrived at the new owner as a fist.

The reviewer's answer on a first session is unchanged from review 07: the demos, yes, supervised, with
desktop control off; the Mac pointer moving without clicks, conditionally (first show on the real Mac that
a slow physical takeover and Escape both stop it, across a display edge too); clicking, no, until balanced
downs and ups observed by the system have been demonstrated through delayed delivery, physical takeover,
disable and quit on a target that does not matter. Nothing in this document meets that condition: none of
it has been tried on the real desktop, with a camera, with a live hand or with a second sender.

## Where the review showed the author wrong

| What I wrote or built | What is true |
|---|---|
| Triage 07, finding 3, and R-7: a button the system does not report down 0.1 s after the press is "visible and safe" to give up on | Not safe. The reconciliation forgot the press and switched hand control off; a press that took effect a moment later was a button held down with nobody owing its release |
| R-7: "the blind deadline runs from the last watched moment", "a pinch nobody saw open never commits" | True of the samples the trigger was given. It was given only matched hands. A packet without the hand reached no trigger at all, so a hand present on alternate packets earned watched time across the holes and committed, and two closed samples with empty packets between them counted as "closed again" |
| Triage 07, finding 4: "the demo is given no hands while the desktop has the pinches" as the end of the Paint erase | In steady state. At the change of owner the hand was handed over as it was: no pinch (the hold had been dropped), fingers closed, outer fingers curled. Paint cleared its canvas half a second after clicks were switched off with the pinch still held |
| R-7: physical takeover "by the pointer's place" | The place was compared with the previous reading, so three pixels per reading added up to any distance unnoticed; and a click where the pointer already is moves nothing |
| The trigger's comment and R-7: "works down to 20 packets per second" | At exactly 20 per second nothing begins (the size history keeps two samples and needs three). 25 per second is the slowest stream tested. And the 60 ms test started slow and missed the case of a stream that slows during the opening |
| Triage 07, finding 17: `stoppedPenalty` capped "so that it never decides known-or-new" | The cap made a braking track tie with a predicted one inside the ambiguity margin, and the ambiguity test itself only compared the two tracks it had chosen: with three identities a hand between two of them inherited one by enumeration order |
| Request 08: "three blockers and fourteen other findings"; triage 07: "thirteen majors" | Review 07 has four blockers (1–4), twelve majors (5–16) and one minor (17) |
| Triage 07: the contradiction in finding 10 "exists in no commit" | The package could not show that, and neither can I after the fact. What I know is that the tree it was built from held another author's unfinished edit. The packager now names the commit it was made from and refuses tracked files that differ from it |
| Triage 07, the checks named for the delegated fixes | Several could pass with the fix removed (review 08, table C): a ten-second wait that ordinary expiry also satisfies, a counter reset together with the budget it measures, a gesture built by assuming a memory layout, two presses at the same point so that nothing says which one scored, a hand "stop" that was never followed by a stop. The authors reworked them and, for sound, instrument and MIDI, put each bug back and watched its check fail |
| R-7: Water's crossing bound of 120, "125 once in 32 runs" | One extreme value compared with a bound inside its own run-to-run spread. Replaced by per-step statistics with stated margins (finding 20) |

## Findings

**1. Blocker — the desktop can forget a press before macOS applies it.** Verified
(`routing.buttonLetGoBySomebodyElse` as it was expected "nothing more posted"; it now expects the release).
The reconciliation no longer forgets anything: when the system says the button is up 0.1 s after the
press, hand control ends, and its end posts the release as every end does. After a press still on its way
the release follows it; after a button already up it changes nothing; if it cannot be posted it stays
owed. A physical press during hand control is a mouse event without this app's tag and ends hand control
(finding 5). Checks: `buttonLetGoBySomebodyElse`, `aButtonThoughtUpIsStillReleased`,
`aForeignMouseEventIsATakeover`. **Not done:** an up the system accepted is still taken as delivered
(there is no acknowledgement to wait for; the state can only be read back), also at quit. **Not
exercised:** the real desktop: whether the button state settles within 0.1 s there, whether the tag
survives to the event monitors. Clicking stays off the list of things to try first.

**2. Blocker — packets without the hand counted as watching.** Verified
(`testPacketsWithoutTheHandAreNotTimeThePinchWasWatched` commits on the reviewed engine). Every identity's
trigger is now told about every packet; one without the hand (absent, rejected, or withheld as doubtful) is
passed as nil, earns nothing and breaks a run of closed samples
(`testEmptyPacketsDoNotMakeTwoClosedSamplesFingersSeenTogether`). Fixed in `d2bd30d`. The pinch records of
the eight recorded streams are unchanged (393).

**3. Blocker — a held pinch crossing a change of owner.** Verified: with the fix switched off,
`input.heldPinchIsNothingToTheNextConsumer` reports a fist on all 120 frames and
`input.heldPinchDoesNotClearPaintWhenTheHandsBecomeIts` reports the canvas cleared. Three changes. A pinch
the engine still holds when the hands change owner is quarantined in the reader until the engine sees it
end: the new owner is shown that hand with no pinch, fingers open, no fist. `isFist` now also needs the
index finger curled, so a pinch with curled outer fingers is not one. And the change of owner is noticed
before the frame's input is drained, not after the demo has acted on it (the Escape race). The second
check goes from schematic hands through the real pipeline, reader and Paint. **Not covered by a check:**
the order inside `AppModel.tick` itself (it is one call placed before the read). **By design:** the menu
still sees input first and can act for any owner.

**4. Major — `maxBlind` did not bound what a consumer sees.** Verified
(`testTheBlindDeadlineIsKeptOnPacketsWithoutTheHand`). The deadline is checked on packets without the hand
too, and ends the hold once, as not seen, with no release velocity. **Not changed:** when no packets arrive
at all the bound is the pipeline's (0.5 s after the last packet on a live source, checked when the display
reads). A paused replay holds for as long as it is paused; that is what pausing is for.

**5. Major — physical takeover could travel any distance.** Verified (`routing.creepingPointerIsATakeover`).
The pointer's place is compared with what this app sent in the last quarter second, not with the previous
reading. And every mouse event is watched: one without this app's tag ends hand control between two
frames (`aForeignMouseEventIsATakeover`), once a tagged event of its own has been seen come back (if tags
do not survive on this system, the place stays the only judge). **Not exercised:** a real mouse, a
trackpad, a display edge, a second display, a clamp by the system. The reviewer's opposite case (the
system puts the pointer somewhere this app did not send it, and the app stops on its own move) is
possible and would show as hand control switching itself off at a display edge.

**6. Major — a second quick click was thrown away; a click's age ignored the network.** Verified
(`routing.twoNumberedClicksInARow`, with real pinch numbers; the earlier check used number zero, which
skipped the branch). The override for "the engine no longer holds this pinch" applies only while the frame
still speaks of that pinch as held. `commitAge` and the new `beganAge` include the capture age when the
source knows it (the network path's measured clock offset, the Mac camera's frame timestamps), capped at
60 s. A replay has no such clock; its age is from arrival. No check feeds a late network packet through
the reader: the age is applied where the event is queued, and the checks that use it supply it by hand.

**7. Major — three identities defeated the ambiguity test.** Verified
(`testWithThreeIdentitiesAHandBetweenTwoOfThemIsNobodys`). The best assignment is compared with the best
one that gives the same observation another existing identity. Distance alone decides known-or-new; the
brake penalty only ranks, without a cap.

**8. Major — freshness credited to the wrong hand.** Accepted on reading; verified by the authors' checks.
Each pointer carries the time it was last observed (`Pointer.sampleTime`; the mouse has the frame's). The
menu's dwell and the instrument's leases use it per hand: `menu.sampleClockGap.twoHands`,
`instrument.midi.perHandFreshness`, and `instrument.midi.unseenHandThroughReader`, which sends a hand
through the real reader, lets it leave the packets and finds all 12 republished frames stale while the
other hand has 44 fresh ones.

**9. Major — menu confirmation survived lost continuity.** Accepted on reading; fixed by the menu's author.
Every deactivation is signalled, held keys or not; a break in continuity also clears the captured turn.
Checks: `menu.noTraceAndFocusLoss` (now asserting the menu reached confirming first, and with the two-hand
gesture produced by a real engine instead of an assumed memory layout), `menu.sampleClockGap.turnFrozen300ms`.
**Not exercised:** deactivation through a real window.

**10. Major — the scene's prefetched drawable had no lifecycle.** Accepted on reading. The slot has a
generation: a view hidden, taken out of its window or without size gives back what is waiting, and a
request still under way is dropped when it answers. One request queue per view. The multisample targets
are keyed by size, both formats and sample count. The canvas scale is per axis. The frame clock calls the
view's own frame method, not `MTKView.draw()`. Three requests answered with nothing are logged once.
**No check:** the reviewer asked for two hosts, exhaustion, resize and recovery in a window; none of that
is automated. What was observed is that the scenes draw and that a seek at launch lands where asked.
**Not changed:** the scene clock is one for all hosts.

**11. Major — camera notifications for an owner that has left or returned.** Accepted on reading. Hand
side: the head camera is told "the hand camera let go" only by a stop that follows a start that really
turned the camera on; a start after which the session is not running switches the source off and says
"The camera did not start." Head side (its author): the reaction to a hand transition reads the hand's use
when it runs, not the value that queued it, and reconfigures at most once
(`offAxis.headSession.staleHandStopDoesNotReconfigure`, `…handStopReconfiguresOnce`,
`…handScenarioEndsStopped`, on a recording session). **Not exercised:** `CameraSource` itself and
everything with a real capture session. No automated run starts the camera.

**12. Major — an output restart revived an unread target; rapid mute cut to zero.** Accepted on reading;
fixed by the sound's author, who put each bug back and saw its check fail. Commands carry the output
generation they were made in; a mute not yet rendered is ramped, not cut. Checks:
`sound.noRendersThenRecovery` (a 50 ms outage, shorter than every expiry that could hide the bug),
`sound.muteWhileRinging` and `sound.rapidMuteCycle` (the ramp compared sample by sample),
`sound.largeBuffers` (plucks counted monotonically). **Not exercised:** a real output device going away.

**13. Major — MIDI executed expired requests.** Accepted on reading; fixed by the same author. The queue
ends what is due before it acts on anything; a note-on or renewal whose deadline passed while it waited is
not carried out. Check: `instrument.midi.delayedQueue`, judged by the note sequence a recorder received.
**Not exercised:** a receiver outside the app.

**14. Major — Targets credited the target showing at delivery.** Accepted on reading; fixed by the demos'
author. A begin belongs to the target showing when the fingers closed (`input.time - beganAge`); one from
before the current target was first stepped counts for nothing. Checks: `targets2D.readerBacklog`, and
`pressInSpawnStep_*` with the two presses at different points so that the trial says which one scored.
**Not known to the demo:** when the display presented the target, or whether the window was visible;
"shown" is the first step that began with it.

**15. Major — Board rollback undid the other hand's finished action.** Accepted on reading; same author.
A fist undoes what that pinch contributed and nothing another pinch did; a waiting pinch must be on the
card whenever a place opens. Checks: `board2D.fistKeepsFinishedHandsResult`, `twoHandFistFirst/Second`,
`waitsForItsCard_*` (one owner leaving, hand off the card and on it), `fistRestoresMotion` (now with a
spinning card).

**16. Major — Paint rollback at clear and at capacity.** Accepted on reading; same author. Checks:
`paint2D.clearWhileProvisional`, `rollbackAtCapacity_fist`, `…_lostBeforeCommit`,
`batchedCommittedLossKeepsDot`.

**17. Major — Particles counted a burst as shown before it was drawn.** Accepted on reading; fixed by its
author. A burst has its own age on the host clock; a frame whose encoders cannot be made consumes nothing;
a display that was attached and is momentarily gone holds the burst. Checks: `particles.presentation`
(now requiring the burst to be pending before the cancel, and a failing final encoder), `seedCoalescing`
(a request overlapping an allocation). **Declined:** holding a burst until the display confirms it and
sending it again otherwise; the burst is an impulse already applied to the simulation, and sending it
again would double it. **Not exercised:** an observed presentation (the offscreen layer of the checks
reports every frame dropped).

**18. Major — stale transport and preview at a change of source.** Accepted on reading. Replay: until a
take is installed the transport starts no clock; play, pause and speed set what the take will do, and a
seek is kept as where that take starts (the launch seek is now that, not a poll). Network: a sender that
connects again from the same place is the sender at once; the old hands, clock and picture go at that
moment and anyone else waits the usual second. **No check** for either; the launch seek was observed (a
12 s run asked to start at 228 s ends at 4:00). **Not exercised:** two senders. **Not changed:** a take
chosen while another source is active forgets a start position given with it.

**19. Major — the 20 Hz boundary.** Verified on reading the size history. The claim is withdrawn; the
comment says what is tested (`testTheSlowestStreamThatPinches`, 25 per second) and describes the grace
that lets an opening span a short gap as a decision
(`testAnOpeningSeenOnBothSidesOfAShortGapIsAReleaseAlsoBeforeTheCommit`). No jitter test around the
boundary.

**20. Major — Water.** Fixed by its author. The frame path never asks for a drawable (a queue of its own
does, and the frame takes one only if it is there); a frame without one still simulates. Each pinch
generation keeps its own throw-or-drop. The flaky bound is replaced: every submitted step is audited, free
water at most 35 per cell (measured 15–20), pressed water at most 80 at the 90th percentile of a phase's
steps (measured 43–51 for crossing hands over 25 runs) and no step over 400 (measured 132–212; before the
relief rule it reached 1057 and grew), back under 35 within 2 s (measured under 0.02 s). A governor limits
the substeps of a frame; when it acts the water runs slightly slow. **Open:** the worst GPU frame is
8.8–13.6 ms against a 7 ms target (the mean is 4.1–4.4). Two hands sweeping through each other put water
inside the hands for up to two steps. None of it seen with live hands.

**21. Minor — the package and the tally.** Verified. The packager writes the commit and tree into the
manifest, refuses tracked files that differ from the commit (or lists them with `--allow-dirty`), and
lists with a hash every included file that is not in the commit. The tally is corrected above and in R-8.

## Smaller points from sections A to D

Taken: the self-test reports of the verified commit are now saved next to the interaction reports
(`bench/results/G0-target-geometry/<take>/selftest/`), since the review could not see any app-level
evidence. Noted and not changed: tips that flicker in and out of view at 60 Hz or faster keep a
provisional pinch alive without ever committing it (it is never a click, and ends when they stop); after
a deadline that fires on a wide-open sample the hand needs one more open sample to arm; the mouse stand-in
collapses several clicks between two reads into one; the menu's continuity is measured on the host clock;
`feel` records switches, not whether the pointer driver was on, and a change of the pointer or read-ahead
switch alone writes no new line; `senderNumberingRestartIsSurvived` does not check the resulting count.

## Verification

Each commit was built in a clean worktree of its parent plus the staged change: engine tests (99), the app,
and the app's self-test on the eight recorded streams.

| Commit | Parent | Self-test on the eight streams | Notes |
|---|---|---|---|
| `d2bd30d` engine | `1247335` | 8 of 8 | delivered events 130/141/157/152 (Python stream), 133/141/155/152 (Swift), as before |
| `1920332` core, sources, head, 2D demos | `d2bd30d` | 7 of 8 | `demo3d-a` (Swift stream) failed the old Water bound once (122 against 120), code this commit does not touch; the same stream three more times in a fresh worktree passed (88, 98, 95) |
| `75baeda` sound, instrument, menu, particles | `1920332` | 8 of 8 | |
| `4836e9d` water | `75baeda` | 8 of 8 | crossing hands: 90th percentile of per-step peaks 43–49, worst step 140–200 (bounds 80 and 400); free water at most 20 (bound 35) |

The eight self-test reports of the last row are saved as
`bench/results/G0-target-geometry/<take>/selftest/<stream>.4836e9d.json`. The interaction and throw
reports were saved again from the committed engine (`*.rerun-20261208T2058*Z.json`,
`throws-*.rerun-20261208T20590*Z.json`, provenance `d2bd30d`, engine and scorer paths clean): apart from
`provenance` each equals the report saved at `374cd45`.

In a window (12 s of `demo3d-a` from 228 s, about 1,400 frames at 120 Hz, built from `4836e9d`, nothing
else running): after the first second and before the closing snapshot, no late frame on 3D object,
Physics, Drag board, Targets, Particles and Water, and one each on Air paint and Instrument (16.6 ms
between two fires, with the tick at 0.1 ms and the draw at 0.0 ms: the display's own timer, not work of
the app). Water's 12 late frames are all in its first half second. One run per screen.

## What is still open

1. Everything on the real desktop: the button (finding 1), takeover (finding 5), Escape. No click has been
   posted to the real desktop by anything in this repository's automated runs.
2. Everything with a camera, a live hand, a second sender, a real audio device, a MIDI receiver.
3. The scene view's lifecycle and the two source changes (findings 10 and 18) have no automated check.
4. Water's worst frame, and what its governor and the leak through crossing hands look like in motion.
5. The first-session observations the reviewer lists in section E are the plan for the first ten minutes
   with the phone: labelled near-touches against the log; a provisional pinch and a committed drag taken
   out of view and back, once with the whole hand missing on alternate packets; and, in move-only mode, a
   slow physical takeover, a display edge and Escape.
