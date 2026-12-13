# Review 04 — request (2026-12-08)

You are an independent reviewer. You did not write this code. Be adversarial: the purpose is to find what is
wrong, unsupported or missing before a person tests it with their hands. Do not be polite about it.

## What changed since review 03

Ledger entries L-1, G0-5, P-1, K-1, T-1, A-2 at the end of `docs/experiments/LEDGER.md` describe the work and
its evidence. In code:

1. **Pinch rule 2** — `swift/ACTrackingCore/Sources/ACInteraction/PinchTrigger.swift`, wired in
   `HandInteraction.swift` (`Config.pinchRule`), tests in `Tests/ACInteractionTests/PinchTriggerTests.swift`,
   scored by `perception/scripts/eval_interaction.py` through `Sources/acrec-stats/main.swift`. Results:
   `bench/results/G0-target-geometry/*/interaction/*.json` and `INTERACTION*.txt`.
2. **Pointer** — `Filters.swift` (`PointerFilter`, `PrecisionGain`), `HandState.advanced(by:)`,
   `perception/scripts/pointer_bench.py`.
3. **Space and throws** — `SpatialEstimator.swift`, tests in `SpatialEstimatorTests.swift`.
4. **The app's time pipeline** — `apps/AirControlLab/Sources/Core/FrameClock.swift`, `Pipeline.swift`
   (`drain(target:)`, `endedStates`), `Input.swift` (`InputTracker`, `Pointer`), `AppModel.swift` (`tick`).
5. **Delegated work, integrated but not read line by line by the integrator** —
   `apps/AirControlLab/Sources/Menu/`, `Audio/`, `Particles/`, `Demos/`.
6. **Measuring host** — `swift/ACTrackingCore/Sources/acwire-recv/main.swift` (run on loopback only).

## Questions

A. **Pinch rule 2.** Read the state machine as code. Find sequences of inputs that produce a wrong event: a
   pinch that never ends, a release that is lost, two `began` without an `ended`, an `ended` dated in the
   future or before its `began`, state left over after a cancelled pinch or a missing frame, behaviour at
   frame rates other than 240, at irregular frame times, and when the hand's identity changes mid-pinch.
   Is the unsteady-hand test sound? Is the thumb test sound when the palm's frame itself is distorted?
B. **Was the rule fitted to its own exam?** The thresholds were chosen and scored on the same four takes of
   one person. Say exactly which claims in K-1 and in the code comments this weakens, and what evaluation
   would be honest. Check that the scoring script does what the ledger says.
C. **Pointer filter and read-ahead.** Stability and correctness of the Kalman gain as written, behaviour at
   irregular sample times, the interaction of the precision gain with the read-ahead (can the pointer jump
   or move backwards?), and whether `advanced(by:)` is consistent across `cursor`, `dragCursor`,
   `pinchPoint` and `space`.
D. **SpatialEstimator.** The geometry and units; the straight-line fit; what happens with gaps, with a hand
   near the image edge, and with the release time dated before samples that were already trimmed.
E. **The frame pipeline.** Races and ordering between the network thread, the lock in `HandPipeline`, the
   frame clock and SceneKit rendering. Edges lost or duplicated between display frames (`began`, `ended`,
   `endedStates`, identities that vanish). Whether the lead computed in `drain` can be wrong after a stall, a
   clock re-estimate, or with replay sources.
F. **Delegated code.** Read `HandMenu.swift`, `SoundEngine.swift`, `Particles/`, `Stage3D.swift`,
   `SceneDemos.swift`, `BoardDemo.swift` for defects: retained state across demo switches, work on the wrong
   thread, unbounded growth, division by zero, Metal resource misuse, audio thread safety, and anything the
   self-checks claim but do not actually test.
G. **Claims.** List every statement in the new ledger entries or code comments that the package's evidence
   does not support, or that reads as measured when it was assumed.

## Form of the answer

Findings ranked by severity (blocker / major / minor), each with file and line, the input or situation that
triggers it, and the smallest fix. Then: tests that are missing. Then: the three measurements you would
make first on the real device. Do not summarise what the code does.
