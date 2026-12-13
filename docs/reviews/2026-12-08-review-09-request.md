# Review 09 — request (2026-12-08)

You are an independent reviewer. You did not write this code. Be adversarial: the purpose is to find what is
wrong, unsupported or missing before a person tests it with their hands. Do not be polite about it. You
reviewed the previous state in review 08 (`docs/reviews/2026-12-08-review-08-astra-response.md`): three
blockers, seventeen majors, one minor. This request is about what was done in answer to it.

MANIFEST.txt names the commit this package was made from and says whether the tracked files are exactly
that commit's (the packager now refuses otherwise; your finding 21).

## What changed since review 08

`docs/reviews/2026-12-08-review-08-triage.md` goes through your 21 findings: what was verified, fixed,
declined and is still open, with the check said to cover each, and the smaller points of your sections A
to D that were noted and not changed. Ledger entry R-8 at the end of `docs/experiments/LEDGER.md` carries
the corrections to earlier entries and the measurements. In code:

1. **Engine** (`swift/ACTrackingCore/Sources/ACInteraction/`, commit `d2bd30d`). `HandInteraction.swift`: the
   matcher (`costs(_:_:)` returning a plain and a ranked cost, `Option`, `rival`, `withheld`, the legacy
   two-observation swap); after the matched loop every unmatched track's trigger is given `nil`
   (`endedUnseen`); `HandState.isFist`. `PinchTrigger.swift`: the comment on slow streams and the release
   grace. Tests: `InteractionTests.swift` (`testPacketsWithoutTheHandAreNotTimeThePinchWasWatched`,
   `testEmptyPacketsDoNotMakeTwoClosedSamplesFingersSeenTogether`,
   `testTheBlindDeadlineIsKeptOnPacketsWithoutTheHand`, `testAFistIsAllFingersCurledNotAPinchWithCurledOuterFingers`,
   `testWithThreeIdentitiesAHandBetweenTwoOfThemIsNobodys`), `PinchTriggerTests.swift`
   (`testTheSlowestStreamThatPinches`, `testAnOpeningSeenOnBothSidesOfAShortGapIsAReleaseAlsoBeforeTheCommit`).
2. **App core** (`apps/AirControlLab/Sources/Core/`, commit `1920332`). `SystemPointer.swift` (`tag`, the two
   mouse monitors and `noteMouseEvent`, the reconciliation that now ends hand control and lets the end post
   the release, `restingAt` / `firstPostAt` and the comparison with `recentPosts`, the serial override
   narrowed to a frame that still speaks of the pressed pinch). `Input.swift` (`quarantined`,
   `Pointer.sampleTime` per hand, `beganAge`, `commitAge` with the capture age, `isFist` from the engine).
   `Pipeline.swift` (`captureAge`). `AppModel.swift` (`destinationMayHaveChanged()` before the read in
   `tick`; the launch seek). `FrameClock.swift` (`SceneHostView`: `Ready` with a generation, `discard`,
   `releaseDrawable`, a queue per view, `targets` keyed by formats and sample count, `drawFrame`, the canvas
   scale per axis). `RoutingSelfCheck.swift` (13, 13b, 13c, 13d). `InputSelfCheck.swift` (22, 22b, 23).
3. **Sources** (`HandSources/`, same commit). `CameraSource.swift` (`ran`; a start after which the session
   is not running). `ReplaySource.swift` (`installed`, `requestedStart`). `NetworkSource.swift` (`accept`:
   the handover at reconnection).
4. **Delegated screens**, each by its own author; the owner read their reports and checks, not every line.
   `Head/HeadTracker.swift`, `HeadLifecycleCheck.swift` (the hand transition re-read when it runs).
   `Demos/TargetsDemo.swift` (`targetShownAt`), `BoardDemo.swift` (`rollback`, the waiting pinch),
   `PaintDemo.swift` (`clear`, `takeBack`, what is set aside at capacity). `Audio/` and `Instrument/`
   (`OutputGeneration`, the mute ramp, `MIDIPlayer.expireDue`, `InstrumentDemo.handFresh`), commit `75baeda`
   together with `Menu/HandMenu.swift` (per-hand sample time, `resignActive`, the turn cleared at a break)
   and `Particles/` (a burst's own age, encoders required, seeds). `Water/` (commit `4836e9d`: `WaterDrawables`,
   `WaterGovernor`, the relief density, the per-step audit in `WaterSelfCheck.swift`).

Evidence stored in the package: `bench/results/G0-target-geometry/*/interaction/*.rerun-20261208T2058*Z.json`
and `throws-*.rerun-20261208T20590*Z.json` (the engine at `d2bd30d`), and, new,
`bench/results/G0-target-geometry/*/selftest/*.4836e9d.json` (the app's self-test on the eight streams, from
the clean-worktree verification of the last commit).

## Questions

A. **Are review 08's three blockers closed?** For each: is the fix present, is it correct, and does the
   named check exercise the failing sequence? Give the sequence if not.
   1. The desktop button (`SystemPointer`): any path that still forgets a press or leaves a button down with
      nobody owing its release; anything posted after `stop`; what `noteMouseEvent` does with this app's own
      events if the tag does not survive, with events that arrive before the first tagged one, with a drag
      the user makes on purpose, with the local monitor and the global one both seeing an event; the
      `restingAt` rule; whether ending hand control at 0.1 s is now too eager (a slow system: every click
      ends hand control).
   2. Packets without the hand (`HandInteraction.swift`, the loop after the matched hands): what a committed
      drag does through one or two packets without the hand (is it kept, for how long, and what do consumers
      see); what a provisional pinch does through ordinary packet loss on a healthy stream (can it still
      commit; is a click now lost to one dropped detection); `endedUnseen` against the later expiry of the
      same track (one end or two); a withheld observation; the order of `ended`, `hands` and `unseen` on the
      packet the hold ends.
   3. The change of owner (`Input.swift` `quarantined`, `AppModel.tick`): a hand that opens and pinches again
      while quarantined; a quarantine that never clears; the hand that was NOT pinching at the change; the
      mouse stand-in; the menu; the direction demo → desktop; anything a consumer can still act on (hover,
      height, velocity, the two-hand aggregate).

B. **What did these fixes break or leave open?** Concrete sequences. In particular: the matcher after its
   rewrite (two hands and two tracks, the legacy swap, a new hand appearing next to a known one, a hand that
   brakes; anything matched correctly at `374cd45` and not now); `isFist` as every consumer uses it (Paint,
   the instrument, the object and physics scenes, the fist that takes a young pinch back);
   `SceneHostView.discard` called on every tick for a hidden view, and a request that answers after it;
   `drawFrame` against whatever AppKit still calls; `ReplaySource` when a load fails or is replaced while a
   seek was remembered; `accept` giving the hands to a connection that never sends any; `CameraSource` when
   `stop` runs between the start's `startRunning` and its `ran` being set.

C. **The delegated work.** For findings 8, 9, 12 to 17 and 20: is the fix present and correct, and can its
   check fail for the reason its name gives? Name every check added since review 08 that cannot fail, tests
   a fake instead of the thing, or passes for another reason. For Water in particular: the bounds of the
   per-step audit (are 80 and 400 measurements or wishes), the governor (what a person sees when it acts;
   whether it can stick), the relief at four times rest density, the single frame in flight.

D. **The triage and R-8.** Any statement the code or the stored results do not support, including the
   verification table and the window measurements (one run per screen). Check the provenance of the stored
   reports against what R-8 says.

E. **First live use, again.** With everything together: would you now let a person use (a) the demos only,
   (b) the Mac pointer moving without clicks, (c) the Mac pointer clicking? One line each on what must be
   true first, and whether anything in this round changed your answer.

## Format

Numbered findings, most severe first. For each: severity (blocker / major / minor), file and line, the
concrete sequence or the stored figure that shows it, and the fix. Then answers to A to E. No summary of
what is good.
