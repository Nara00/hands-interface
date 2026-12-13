# Review 08 — request (2026-12-08)

You are an independent reviewer. You did not write this code. Be adversarial: the purpose is to find what is
wrong, unsupported or missing before a person tests it with their hands. Do not be polite about it. You
reviewed the previous state in review 07 (`docs/reviews/2026-12-08-review-07-astra-response.md`): three
blockers and fourteen other findings. This request is about what was done in answer to it.

This package was built from a commit (review 07's was built from a working tree in which one author was in
the middle of an edit; its finding 10 describes that snapshot).

## What changed since review 07

`docs/reviews/2026-12-08-review-07-triage.md` goes through your 17 findings: what was verified, fixed, declined
and is still open, with the check said to cover each. Ledger entry R-7 at the end of
`docs/experiments/LEDGER.md` carries the corrections to earlier entries and the measurements. In code:

1. **Engine** (`swift/ACTrackingCore/Sources/ACInteraction/`): `PinchTrigger.swift` (`openedUnseen` now part of
   `isProvisional` and cleared only by `closedAgainSince` reaching `hold`; `lastWatched` and the deadline at the
   top of `update`; `sawUnusable`; disarming on every unseen ending), `HandInteraction.swift` (the cost
   function's gate and cap; `withheld` and `Track.doubted`; `endedState(guessed:)`). Tests:
   `Tests/ACInteractionTests/PinchTriggerTests.swift` (section "fingers nobody saw") and `InteractionTests.swift`
   (`testAPinchNobodySawOpenNeverCommitsAndEndsCancelled`, `testOneHandThatCouldBeEitherOfTwoEndsWhatTheyHeld`,
   `testOneDoubtfulPacketDoesNotEndWhatTwoHandsHold`, `testAHandThatBrakedIsStillReachedFromWhereItWas`).
2. **App core** (`apps/AirControlLab/Sources/Core/`): `SystemPointer.swift` (`Desk.buttonDown`, the reconcile
   at the top of `update`, `lastRead` and the timed `recentPosts`, `pressedSerial`, `maxCommitAge`, monitors
   retired after the callback), `Input.swift` (`Pointer.commitAge`, `enginePinchSerial`, `removePinch`,
   `InputFrame.withoutHands`, `sampleTime`, the mouse fence: `mouseWasEnabled`, `mirrorDropped`),
   `AppModel.swift` (`route` gives the demo no hands while the desktop has the pinches; `syncClicks`;
   `destinationMayHaveChanged`; `feel`), `Pipeline.swift` (sequence restart), `FrameClock.swift`
   (`SceneHostView`: `Ready`, `prefetch`, `targets`, its own render pass; `maxSceneStep`),
   `RoutingSelfCheck.swift` (cases 2c and 10 to 14; the stand-in desk's late readback and button),
   `InputSelfCheck.swift` (11c, 11e, 12b, 21, `senderNumberingRestartIsSurvived`).
3. **Sources** (`HandSources/`): `ReplaySource.swift` (`load` revokes the old take; the feeder is positioned
   before it starts), `NetworkSource.swift` (same-endpoint reconnect, preview token, picture cleared at
   handover), `CameraSource.swift` (`CameraSessions.queue` shared with `Head/`, the hook into
   `HeadCoupling.handCameraChanged`, "turning off" until stopped, model-load failure).
4. **Delegated screens**, each by its own author, not read by anybody but its author: `Head/`
   (`HeadTracker.swift`, `HeadCoupling.swift`, `HeadLifecycleCheck.swift`), `Demos/TargetsDemo.swift`,
   `BoardDemo.swift`, `PaintDemo.swift`, `Audio/` and `Instrument/` (`MIDIOut.swift`, `InstrumentDemo.swift`,
   `SoundEngine.swift`, `InstrumentSynth.swift`, `SoundChecks.swift`, `InstrumentSelfCheck.swift`),
   `Menu/HandMenu.swift`, `Particles/`.

`Water/` is still being changed by its author (the triage lists its half of finding 6, finding 17 and its frame
budget as open, and R-7 records that its committed check fails by chance in about one run in thirty): read it,
but a finding there that the triage already lists as open needs one line only.

Commits: engine `374cd45`, app core `7158c14`, delegated screens `9fa8346`.

## Questions

A. **Are review 07's three blockers closed?** For each of findings 1, 2, 3 and 4: is the fix present, is it
   correct, and does the named test exercise the failing sequence? Give the sequence if not. In particular:
   1. `PinchTrigger`: any path by which a pinch is reported committed (`HandInteraction.swift`: `isPinching &&
      !pinchIsProvisional`, or an end that is not fist or unseen) and its end is then `unseen`; any path by
      which a pinch is held longer than `maxBlind` past its last watched sample; `lastWatched` against a
      stream at 30 per second, against fingertips that alternate in and out of view, and against `requireInView`
      off; a pinch that begins on a hand whose first usable sample follows a gap; `closedAgainSince` across
      unusable samples; the deadline firing on a sample the hand is seen open on (is the next pinch possible,
      and when).
   2. The matcher: `withheld` when the doubtful observation is the only hand for longer than
      `maxMissedSeconds` (what the consumer sees, frame by frame: `hands`, `unseen`, the ends); a withheld
      observation and `duplicateIndex`; `doubted` never cleared; the capped cost against two candidates and
      three tracks; anything the cap changed for hands that were matched correctly before.
   3. `SystemPointer`: `buttonDown` read before the system has applied the posted press, or reading true for a
      physical button the user holds for their own reasons; the reconcile while an up is owed; `lastRead`
      against a pointer the system clamps at a screen edge, or moves between displays; a takeover that the
      `moved` rule now misses; `pressedSerial` 0; the stale-commit rule against a quick click (commit on the
      end) delivered late; `enginePinchSerial` for a hand in the `last` branch of `InputTracker`; anything
      posted after `stop`.
   4. `route`: any consumer that still acts while the desktop has the pinches; the frame on which the
      destination changes in either direction with a pinch held; `desktopHadThePinches` against a replay
      source; the menu while the demo gets no hands.

B. **What did these fixes break or leave open?** Concrete sequences. In particular `SceneHostView`'s prefetched
   drawable (a drawable held while the view is hidden or removed, two views, `drawableSize` changed between the
   request and the draw, the layer's timeout returning nil for ever, `targets` against a `sampleCount` or pixel
   format change, anything MTKView still does with its own drawable); the replay load (a load while a seek is
   in flight; `load` called while another source is active; the transport bar during loading); the mouse
   fence; `sampleTime` (the menu's and the instrument's use of it: is a frozen source told from a still hand
   on every path, including the read-ahead and the hand kept in `unseen`?); the camera queue shared by two
   sessions (a deadlock, a stop that waits behind a slow model load, the hook called for a session that never
   ran).

C. **The delegated work.** For each of findings 7, 14, 15 and 16 and the Particles half of 6:
   is the fix present and correct, and can its check fail? Name every check added since review 07 that cannot
   fail, tests a fake instead of the thing, or passes for a reason other than the one its name gives.

D. **The triage and R-7.** Any statement the code or the stored results do not support. The saved results are
   `bench/results/G0-target-geometry/*/interaction/*.rule-v2.rerun-20261208T2003*.json` and
   `throws-*.rerun-20261208T200349Z.json`; check their provenance against what R-7 says.

E. **First live use, again.** With everything together: would you now let a person use (a) the demos only,
   (b) the Mac pointer moving without clicks, (c) the Mac pointer clicking? One line each on what must be true
   first, and the three observations in the first ten minutes that would most quickly show this build wrong.

## Format

Numbered findings, most severe first. For each: severity (blocker / major / minor), file and line, the concrete
sequence or the stored figure that shows it, and the fix. Then answers to A to E. No summary of what is good.
