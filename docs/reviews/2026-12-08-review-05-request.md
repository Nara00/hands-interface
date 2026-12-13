# Review 05 — request (2026-12-08)

You are an independent reviewer. You did not write this code. Be adversarial: the purpose is to find what is
wrong, unsupported or missing before a person tests it with their hands. Do not be polite about it. You
reviewed the previous state in review 04 (`docs/reviews/2026-12-08-review-04-astra-response.md`); this
request is about what was done in answer to it.

## What changed since review 04

`docs/reviews/2026-12-08-review-04-triage.md` goes through your 23 findings: what was verified, fixed,
declined and is still owed. Ledger entries R-4 and T-2 at the end of `docs/experiments/LEDGER.md` carry the
corrections to earlier entries and one new study. In code:

1. **Engine** (`swift/ACTrackingCore/Sources/ACInteraction/`): `PinchTrigger.swift` (gaps, repeated and late
   samples, gate inactive at low sample rates, arming, steadiness, dating of long doubts, `isProvisional`),
   `HandInteraction.swift` (joint identity matching with heading and size, cancelled ownership when ambiguous,
   identities under 1000, late and repeated packets, rule change, `unseen`, `pinchIsProvisional`),
   `SpatialEstimator.swift` (history span, coverage, `releaseLead`), `Filters.swift` (repeated sample, zero
   noise). Tests: `Tests/ACInteractionTests/` (68).
2. **App, the path from engine to demos** (`apps/AirControlLab/Sources/Core/`): `Pipeline.swift` (ordered
   `HandEvent` queue, source token, late packets, statistics outside the lock), `Input.swift` (`InputTracker`
   rewritten to consume the engine's edges; `Pointer.pinchIsProvisional`, `Pointer.committed`),
   `InputSelfCheck.swift` (scripted end-to-end cases), `SystemPointer.swift` (`PointerDriver` presses only
   committed pinches, owner hand, suspended under the menu), `AppModel.swift` (cancellation on screen change
   and restart), `FrameClock.swift` (`sceneTime`), `App/SelfTest.swift` (exit status, edge conservation),
   `HandSources/*.swift` (the token).
3. **Scripts**: `perception/scripts/eval_interaction.py` (`score`, `--rescore`, exclusive saves),
   `eval_throws.py`, `swift/ACTrackingCore/Sources/acwire-recv/main.swift`,
   `perception/studies/2026-12-08-pinch-and-depth/throw_window.py`, `depth_feat2.py`, `throw_size.py`.

**Not for this review**: `apps/AirControlLab/Sources/Demos/`, `Menu/`, `Audio/`, `Particles/`, `Water/`,
`Instrument/` and `Head/` are being changed by other authors while this package is made. They are included
so that you can see how they consume `Pointer` (`committed`, `cancelled`, `cancelInteraction()`), and may
be mid-edit. Do not spend the review on them; they get their own.

## Questions

A. **Were your findings fixed?** For findings 1, 2, 4 to 13, 18 and 23 of review 04: is the fix present, is
   it correct, and does the check named in the triage actually exercise it? Name every finding the triage
   marks fixed that is not, or is only partly.

B. **What did the fixes break or leave open?** Read the new code as code and find concrete sequences:
   1. `InputTracker`: an edge still lost, invented, delivered twice, attributed to the wrong hand or delayed
      without bound; the one-step-per-frame backlog; an identity that ends and is given to a new hand while
      edges of the old one are still queued (identities wrap under 1000); the edges it makes up when the
      queue is empty and the states disagree; `committed` not exactly once, or true for a cancelled pinch;
      provisional state across unseen frames and restarts; the mouse path.
   2. Identity matching in `InteractionEngine.update`: where the cost (distance from the heading, plus the
      difference in log size, a new identity costing `matchRadius`) picks wrong; the velocity it predicts
      with; false "ambiguous ownership" cancellations in ordinary two-hand use; what a false hand can still
      do to a real one.
   3. `PinchTrigger`: the two gap limits (50 ms for dwell and clearance, 100 ms for a release), the 150 ms
      back-dating limit, `lastObserved`, `isProvisional` against the fist window, anything that can now
      hold a pinch forever or end one that is held.
   4. Late packets: the 1 s window against a sender that restarts, a replay that loops, a clock that steps.
   5. `PointerDriver` and `SystemPointer`: any sequence that leaves the button down, posts two downs, an up
      without a down, or a click from a pinch that was taken back; switching clicks off or opening the menu
      mid-drag; the owner hand.
   6. `HandPipeline`: the source token, what a late packet does to freshness and statistics, the cap on the
      event queue, `drain` racing `ingest`.
   7. `FrameClock.sceneTime`: the render time when the display link starts and stops firing (target time
      against wall time): can SceneKit see time go backwards or jump?

C. **The triage and R-4.** Any statement there that the code or the stored results do not support; any
   "fixed" that should read "partly"; whether the two points I declined are defensible as argued (a release
   bridging a gap of up to 100 ms; a doubt of up to 150 ms dated at the jump), and what evidence would
   settle each.

D. **T-2.** Is "nothing adopted" what the tables support? Is the argument for the tilt-free size right (the
   larger singular value of the fitted 2x2 map as the scale), and what does it ignore (perspective, a palm
   that is not flat or rigid, a template from the same take)?

E. **First live use.** Nothing here has been tried with live hands since review 04. Rank the five most
   likely ways this build misbehaves in a person's hands in its first minutes, each with the observation
   that would confirm it.

## Format

Numbered findings, most severe first. For each: severity (blocker / major / minor), file and line, the
concrete sequence of inputs or the stored figure that shows it, and the fix. Then answers to C, D and E.
No summary of what is good.
