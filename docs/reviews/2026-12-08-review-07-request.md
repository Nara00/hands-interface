# Review 07 — request (2026-12-08)

You are an independent reviewer. You did not write this code. Be adversarial: the purpose is to find what is
wrong, unsupported or missing before a person tests it with their hands for the first time since review 03.
Do not be polite about it. You reviewed the previous state in review 06
(`docs/reviews/2026-12-08-review-06-astra-response.md`): four blockers and twenty-three other findings. This
request is about what was done in answer to it, by several authors in one afternoon, most of it not read by
anybody but its author.

## What changed since review 06

`docs/reviews/2026-12-08-review-06-triage.md` goes through your 27 findings: what was verified, fixed, declined
and is still open, and names the check that is said to cover each. Ledger entry R-6 at the end of
`docs/experiments/LEDGER.md` carries the corrections to earlier entries. In code:

1. **Engine** (`swift/ACTrackingCore/Sources/ACInteraction/`): `PinchTrigger.swift` (`watched`, `maxBlind`,
   `Event.unseen`, `openedUnseen`), `HandInteraction.swift` (`cancelledUnseen`, `stoppedPenalty`, the
   one-observation ambiguity branch, `sizeRatio`), `SpatialEstimator.swift` (`tiltFreeSize` off). Tests in
   `Tests/ACInteractionTests/InteractionTests.swift` (81 in the package). Exporter and scorers:
   `Sources/acrec-stats/main.swift`, `perception/scripts/eval_interaction.py` (scoring version 4),
   `eval_throws.py`, `perception/tests/test_interaction_scoring.py`, `apps/ACProbe/take.sh`.
2. **App core** (`apps/AirControlLab/Sources/Core/`, `HandSources/`, `App/`): `SystemPointer.swift` (rewritten:
   `Desk`, `heldAt`, `owesRelease`, `release()`, `disarm`), `AppModel.swift` (`route` with one destination,
   `destinationChanged`, `producer`, the mouse stand-in off under hand control, `applyFeel` at start),
   `Input.swift` (`pinchSerial` on pointers, `pinchKey`, `withoutPinches`, the stale-pinch fold, the screen-change
   fence, the mouse path), `Pipeline.swift` (`producer`, overflow, clock state, `liveStaleAfter`),
   `RoutingSelfCheck.swift` (ten cases), `InputSelfCheck.swift`, `FrameClock.swift` (`sceneTime` bounded,
   failable `SceneHostView`), `ReplaySource.swift` (load tokens, stopped feeder), `NetworkSource.swift` (sender
   by connection), `CameraSource.swift` (one session queue, request counter), `SelfTest.swift`.
3. **Delegated screens**, each by its own author: `Head/` (`HeadTracker.swift`, `HeadCoupling.swift`,
   `HeadLifecycleCheck.swift`: lifecycle and face follower), `Menu/HandMenu.swift` (ownership by pinch number,
   stand-in pointers, settle clock, focus loss), `Demos/TargetsDemo.swift`, `BoardDemo.swift`, `PaintDemo.swift`
   (presses and grabs by pinch, bounds, end rules, each with a `selfCheck`), `Demos/SceneDemos.swift`,
   `Stage3D.swift`, `HandVisual.swift`, `Procedural3D.swift`, `StageBench.swift` (GPU cost, prewarming, release
   rules of Physics and Object, the glass hand), `Particles/`, `Water/` (shader, GPU and check), `Audio/`
   (`SoundEngine.swift`, `InstrumentSynth.swift`, `SoundChecks.swift`) and `Instrument/` (`InstrumentDemo.swift`,
   `MIDIOut.swift` with `MIDIPlayer`, `InstrumentSelfCheck.swift`).

Still being changed by their author while you read (the triage lists them under "Still open"): the release
rules of Physics and 3D object in `SceneDemos.swift` (finding 18) and the glass hand's fade and shape reuse in
`HandVisual.swift` (finding 23). Read them, but a finding there that the triage already lists as open needs
one line only.

## Questions

A. **Were your findings fixed?** For each of the 27: is the fix present, is it correct, and does the check the
   triage names actually exercise the failing sequence (not a neighbouring one)? Name every finding the triage
   marks fixed that is not, or is only partly. For the four blockers say plainly whether each is closed. Say
   whether what the triage declines or leaves open (SceneKit's drawable on the main thread; ids above 1000; a
   queue of mouse edges; events delivered with the hover pose; the oracle; doubts; the release pose) is argued
   soundly, and whether any of it should block a first session with a person.

B. **What did the fixes break or leave open?** Concrete sequences, as before. In particular:
   1. `PinchTrigger`: `watched` against a 30 per second stream and against a stream with 60 ms gaps (does a
      pinch ever fail to commit that should, or stay provisional for ever?); `maxBlind` against a hand whose
      fingertips flicker in and out of view at the image edge during a real drag; `openedUnseen` set and never
      cleared, or cleared by one closed-looking sample; the blind ending and `isArmed`; any path by which a
      cancelled-unseen pinch still commits, or a pinch re-begins without the hand having been seen open.
   2. The matcher: `stoppedPenalty` against a hand that really did stop (a new identity where there was one
      before? a pinch dropped?); the one-observation ambiguity branch against two hands held close together
      for a two-hand gesture while one of them drops out for a packet; removal of the unobserved track.
   3. `SystemPointer`: any sequence that still loses or duplicates a button event, posts while an up is owed,
      or leaves `heldAt` set with the button actually up; `stop` from inside the event monitors; the takeover
      check against the class's own posts; what `Desk` hides that the real path does differently.
   4. `AppModel.route` and the destination rule: any frame on which a pinch reaches two of {menu, demo,
      desktop} or none when it should reach one; the switch flipped while a pinch is held; the stand-in mouse;
      the menu opened while the desktop holds the button; `disarm` on a change of producer.
   5. `InputTracker`: the 0.3 s fold dropping a pinch a consumer had already been shown part of; `pinchSerial`
      on forced cancellations; `withoutPinches` leaving any trace of a pinch.
   6. Sources: a replay callback that still acts after another load; the network sender rule against a phone
      that reconnects, and against a sender whose packets are all late; `CameraSource` and `HeadTracker` on the
      same physical camera; any path by which either camera is running with its switch off.
   7. Sound: can anything still exceed the ceiling, sustain with nobody driving it, or play in a self-test?
      Is the 150 ms lease too short for a 30 Hz producer under load (dropouts in a held note)? `MIDIPlayer`:
      unbalanced on/off under any ordering, its queue against the main thread, termination.
   8. The delegated demos: ownership and end rules as now coded in Board, Paint, Targets, Physics and Object
      (do they all follow the one rule the triage states?); Water's relief rule and its moved bound (is
      "crossing hands may reach 120 per cell" a fix or a relaxed test?); Particles and Water without a drawable.
   9. The checks themselves: any check in `RoutingSelfCheck`, `InputSelfCheck`, `HeadLifecycleCheck`,
      `SoundChecks`, `InstrumentSelfCheck`, the three 2D `selfCheck`s, `StageChecks` or `WaterSelfCheck` that
      cannot fail, tests a fake instead of the thing, or passes for a reason other than the one its name gives.

C. **The triage and R-6.** Any statement the code or the stored results do not support. The saved results are
   `bench/results/G0-target-geometry/*/interaction/*.rule-v2.rerun-20261208T1852*.json` and
   `throws-*.rerun-20261208T185211Z.json`; check their provenance fields against what R-6 says. Is keeping the
   tilt-free size on in the lab app while it is off in the engine defensible, as argued?

D. **First live use.** With everything together, rank again the eight most likely ways this build misbehaves
   in a person's hands in its first ten minutes, each with the observation that would confirm it, and say
   whether you would let a person use it now with (a) the demos only, (b) the Mac pointer moving without
   clicks, (c) the Mac pointer clicking. One line each on what must be true first.

## Format

Numbered findings, most severe first. For each: severity (blocker / major / minor), file and line, the concrete
sequence or the stored figure that shows it, and the fix. Then answers to A, C and D. No summary of what is
good.
