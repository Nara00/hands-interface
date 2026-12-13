# Review 06 — request (2026-12-08)

You are an independent reviewer. You did not write this code. Be adversarial: the purpose is to find what is
wrong, unsupported or missing before a person tests it with their hands for the first time since review 03.
Do not be polite about it. You reviewed the previous state in review 05
(`docs/reviews/2026-12-08-review-05-astra-response.md`); this request has two parts: what was done in answer
to it, and code by other authors that no reviewer has read yet.

## Part 1 — What changed since review 05

`docs/reviews/2026-12-08-review-05-triage.md` goes through your 18 findings: what was verified, fixed,
declined and is still owed. Ledger entries R-5 and T-3 at the end of `docs/experiments/LEDGER.md` carry the
corrections and one adoption. In code:

1. **Engine** (`swift/ACTrackingCore/Sources/ACInteraction/`): `HandInteraction.swift` (`pinchSerial`,
   `pinchCommitted`, `lastDisposition`, identities across `reset`, bounded `newID`, the identity cost from the
   nearer of last and predicted position), `PinchTrigger.swift` (a held pinch ignores samples whose fingertips
   are outside the image), `SpatialEstimator.swift` (four samples, no hole of more than half the window;
   `tiltFreeSize` now on), `PalmScale.swift` (new). Tests in `Tests/ACInteractionTests/` (78).
2. **App core** (`apps/AirControlLab/Sources/Core/`): `Pipeline.swift` (`HandEvent` with kind and serial,
   dispositions, staleness decided in `drain`, overflow restarts, `reset(epoch:warmUp:)`, statistics version),
   `Input.swift` (`InputTracker` rewritten again: one ordered queue, pairing by serial, delivery order,
   `dropGestures`, the mouse path), `AppModel.swift` (`route`), `SystemPointer.swift` (driver step order,
   failed posts, sink), `InputSelfCheck.swift` (20 sequences), `RoutingSelfCheck.swift` (new),
   `App/SelfTest.swift` (event-by-event comparison), `HandSources/ReplaySource.swift` (token per feeder, silent
   warm-up), `HandSources/NetworkSource.swift` (one sender at a time), `FrameClock.swift` (`sceneTime`).
3. **Scripts**: `perception/scripts/eval_interaction.py` (scoring version 3), `eval_throws.py`,
   `swift/ACTrackingCore/Sources/acrec-stats/main.swift`, `perception/studies/2026-12-08-pinch-and-depth/`
   (now in the package).

### Questions on part 1

A. **Were your findings fixed?** For each of findings 1 to 8, 10, 12, 13, 15 to 18 of review 05: is the fix
   present, is it correct, and does the check named in the triage actually exercise it? Name every finding
   the triage marks fixed that is not, or is only partly. Say whether the three declined or deferred points
   (9: the parallel-motion tie; 11: doubts; 13: the release pose) are argued soundly.

B. **What did the fixes break or leave open?** Concrete sequences, as before:
   1. `InputTracker`: the delivery rule (an event waits when its hand's id is lower than one already given an
      event on this frame): can it starve, reorder within one hand, or hold a release back for many frames
      while the object visibly sticks? The forced cancellations (`cancelNow`): any case where a consumer sees
      `began` and a cancelled `ended` of two different pinches on one frame, or a pointer of the same id
      twice? `held` keyed by hand id with a serial inside: identity wrap with a pinch still held?
      `pendingLimit` 64 against a legitimate burst. The pose shown while events wait.
   2. `HandPipeline`: `drain`'s staleness against a source that legitimately sends nothing for half a second
      (does any source do that?), `expired` across `reset`, the overflow restart racing a `drain`, `missing`.
   3. Engine: `pinchCommitted` on the first in-view sample after a long absence (the test asserts it);
      a held pinch that goes out of view and never comes back in view while the palm stays tracked; the
      `min(da, db)` cost: does it now let a neighbouring hand's observation continue the wrong identity more
      easily (two hands, one unseen)?; `tiltFreeSize` feeding `SpatialEstimator` while `PinchTrigger` and the
      matcher use `palmSize`: any inconsistency a consumer can see.
   4. `AppModel.route` and `HandMenu` together: any frame on which a pinch reaches two of {menu, demo,
      desktop}, or none when it should reach one; the mouse stand-in through the same route.
   5. `SystemPointer`: with the sink path and the real path now differing (`bounds`, the takeover check), is
      anything checked only on the path that never runs for a user?
   6. `SelfTest`: can the event-by-event comparison pass with a wrong reader (both sides run the same engine
      code on the same packets, and the "silent" pinches are removed by the test's own rule)?

C. **The triage, R-5 and T-3.** Any statement the code or the stored results do not support. Is T-3's
   adoption defensible from its table (12 of 17 segments, one person, the template from the same takes,
   throws mixed), and is "on by default with a switch" the right call or should it have stayed off?

## Part 2 — Code no reviewer has read

Written by other authors under the owner's direction; each has a scripted `selfCheck` inside `--selftest`.
Read them as code a person is about to put their hands in front of.

1. **Palm-up menu** `apps/AirControlLab/Sources/Menu/` (`HandMenu.swift`, `HandMenuOverlay.swift`): the state
   machine (open, focus, settle rule for turning back, confirm by pinch with `confirmPinchLive`, undo,
   `cancelPending`, suppression of the owner's pinch), and what its self-check does not exercise.
2. **3D demos** `Sources/Demos/` (`SceneDemos.swift`, `Stage3D.swift`, `Procedural3D.swift`, `HandVisual.swift`,
   `TargetsDemo.swift`, `BoardDemo.swift`, `PaintDemo.swift`): ownership of grabbed things across cancelled
   ends, lost hands and screen changes; throws (which velocity, which frame); anything stepped twice or at
   the wrong time base; `StageChecks`.
3. **Particles** `Sources/Particles/` and **Water** `Sources/Water/` (GPU simulations): anything that can block
   the frame clock or the main thread (waits on drawables, synchronous GPU reads, shader compilation on first
   use), buffer indexing against what was uploaded, behaviour when the Metal device or a pipeline is
   unavailable, resource lifetime across screen changes, and whether the physics as coded can blow up (time
   step, clamping) with a fast hand.
4. **Air Instrument** `Sources/Instrument/`, `Sources/Audio/` (`InstrumentSynth.swift`, `SoundEngine.swift`,
   `MIDIOut.swift`): data shared between the main thread and the audio render thread (locks or allocation on
   the render thread, torn reads), loudness (can anything produce a full-scale or sustained loud signal:
   the limiter, gain staging, denormals, a stuck voice), stuck MIDI notes, and behaviour with no output device.
5. **Head-coupled perspective** `Sources/Head/` (`OffAxis.swift`, `HeadTracker.swift`, `HeadCoupling.swift`): the
   off-axis projection math, the camera's lifetime (is the Mac camera ever on when the switch is off, or left
   on?), what happens when permission is denied, and the filter's behaviour when the face is lost.

### Questions on part 2

D. Numbered findings as before: the concrete sequence of inputs or the line that shows it, and the fix.
   Prioritise, in this order: (1) anything that can hurt or startle a person (sound level), leave a system
   resource on (camera, a held mouse button, a MIDI note), or post input to the desktop unasked;
   (2) crashes, hangs and unbounded growth; (3) wrong behaviour a person would notice in the first minutes;
   (4) checks that claim more than they exercise.

E. **First live use.** With parts 1 and 2 together, rank the eight most likely ways this build misbehaves in
   a person's hands in its first ten minutes, each with the observation that would confirm it, and say which
   single measurement with the phone you would make first.

## Format

Numbered findings, most severe first, parts 1 and 2 in one list. For each: severity (blocker / major / minor),
file and line, the concrete sequence or the stored figure that shows it, and the fix. Then answers to A, C
and E. No summary of what is good.
