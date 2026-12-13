# Review 10 — request (2026-12-08)

You are an independent reviewer. You did not write this code. Be adversarial: the purpose is to find what is
wrong, unsupported or missing before a person tests it with their hands. Do not be polite about it. You
reviewed the previous state in review 09 (`docs/reviews/2026-12-08-review-09-astra-response.md`): four
blockers, fifteen majors, one minor. This request is about what was done in answer to it.

MANIFEST.txt names the commit this package was made from; tracked files are now read from that commit's own
tree, and PACKAGE.sha256 lists the hash of every file here (your finding 20).

## What changed since review 09

`docs/reviews/2026-12-08-review-09-triage.md` goes through your 20 findings: verified, fixed, declined, not
done, with the check said to cover each. Ledger entry R-9 at the end of `docs/experiments/LEDGER.md`
carries the corrections to R-8, among them one you did not see: from `1920332` to `427a4ef` (the package
you reviewed) the 3D scenes were drawn at one pixel per point, found by a check written after your
package was built and fixed in `79135c7`. In code:

1. **Engine** (`swift/ACTrackingCore/Sources/ACInteraction/`, commit `8f5cbf2`). `HandInteraction.swift`:
   the matcher's choice (`Option` with `total` and `open`, `option(_:)`, the ceiling just under `alone`,
   `rival` and `rivals`, `contested`), `blindEnd(_:at:)` called from the expiry loop and from the loop after
   the matched hands, `HandState.observedAt`. `PinchTrigger.swift`: `belowSince` and `clearSince` reset on
   `interrupted`. Tests: `testAHandThatAppearsNextToAHeldOneDoesNotTakeItsPinch`,
   `testTwoHandsThatCouldEachBeTheOneHoldingEndTheHold`,
   `testAHoldPastItsBlindDeadlineEndsUnseenAlsoWhenItsIdentityIsGivenUpOnTheSamePacket`
   (`InteractionTests.swift`), `testAPinchDoesNotBeginAcrossPacketsWithoutTheHand` (`PinchTriggerTests.swift`).
2. **App core and sources** (`apps/AirControlLab/Sources/Core/`, `HandSources/`, commits `79135c7` and
   `d4bd63a`). `SystemPointer.swift` (`unconfirmedUp`, `confirmRelease`, `releaseForQuit`, `foreignDownAt`,
   the guard before a press, `takeoverCause`, the per-launch `tag`, the counts reset at `start`).
   `Input.swift` (`quarantined` with `over`, `stale`, `fresh`, `dropAt`, the mask as a pass over `out`,
   `neutralAperture`, `sampleTime` from `observedAt`). `Pipeline.swift` (`dwell` added to a begin's
   `captureAge`). `FrameClock.swift` (the layer's `drawableSize` set directly, `draw(in:)`, `lastFire`,
   `Ready.put` returning whether the answer was current, `SceneHostView.selfCheck`). `CameraSource.swift`
   (`ran` set at the format write). `NetworkSource.swift` (`accept`, the preview's connection check).
   `ReplaySource.swift` (`loading`). `InputSelfCheck.swift` (22 to 27), `RoutingSelfCheck.swift` (13e).
3. **Delegated screens**, each by its own author; the owner read their reports, not every line. Commit
   `626b57c`: `Head/` (the format mark recorded when the hook is called), `Demos/TargetsDemo.swift`
   (`timeBasis`, shown from the next step), `BoardDemo.swift` (`applyPair`), `PaintDemo.swift` (fading pieces
   set aside, sparks by stroke), `Audio/` (silence flag, atomic output generation), `Instrument/` (fresh
   frames only for bends, controllers and strums; MIDI deadlines). Commit `e9bcf66`: `Menu/HandMenu.swift`
   (continuity on two clocks, fresh samples through a confirmation), `Particles/` (endings consumed without
   a draw, a burst's age from its release, texture and seed generations).

`Water/` is unchanged since your review: its findings 12 to 14 and its part of 15 are with its author and in
no commit. One line is enough for anything there that the triage already lists as open.

Evidence stored: `bench/results/G0-target-geometry/*/selftest/*.{79135c7,8f5cbf2,d4bd63a,626b57c,e9bcf66}.json`
(the app's self-test on the eight streams from the clean-worktree verification of each commit), and the
interaction and throw reports `*.rerun-20261208T2207*Z.json` (engine `8f5cbf2`).

## Questions

A. **Are review 09's four blockers closed?** For each: is the fix present, is it correct, does the named
   check exercise the failing sequence, and what did the fix itself break? In particular:
   1. `SystemPointer`: `confirmRelease` against a button the user holds when the tag does not survive (five
      ups posted under their press?); against a new press by the hand inside the settle time; `owesRelease`
      now also true while an up is unconfirmed (anything that stops posting because of it); the guard that
      refuses a press when the system says down (a stale reading; a press right after the app's own up);
      `releaseForQuit` blocking the main thread at quit.
   2. `PinchTrigger`: `belowSince` reset on any unusable packet. On a healthy 240 per second stream with an
      occasional missing detection, how much later does a shallow pinch begin, and can a quick shallow click
      now be lost entirely? The same question for `clearSince`.
   3. `Input.swift`: the fence. A hand that never opens past 0.5 after the change (a relaxed half-closed
      hand): masked for how long, and what can it not do meanwhile; `stale` built from `pending` and the
      drained events (a hand that only had a click long finished); the mask and a NEW pinch by the same hand
      (`out[k].isPinching || out[k].began`); `fresh` when the host clock of the event and of `dropAt` differ
      by the lock's wait; the menu.
   4. The matcher: the ceiling and `open`; `contested` when the other hand has its own identity nearby;
      `rivals` withholding with three identities; the two-observation swap now that totals include new
      identities; anything matched correctly at `374cd45` and not now. Give geometries in hand sizes.

B. **The rest of the owner's changes**: `observedAt` and `sampleTime` on every path of the reader; the
   begin's `dwell` when the engine backdates a pinch (the doubt paths in `PinchTrigger` that date an end);
   `SceneHostView` setting `layer.drawableSize` itself next to `MTKView.drawableSize`, and `lastFire`;
   `CameraSource`'s hook now called before `startRunning`; `accept` with `handPeer = nil`.

C. **The delegated work.** For findings 8, 10, 11, 16, 17 and 18: is the fix present and correct, and can
   its check fail for the reason its name gives? Name every check added since review 09 that cannot fail,
   tests a fake instead of the thing, or passes for another reason.

D. **The triage and R-9.** Any statement the code or the stored reports do not support. The verification
   table names five commits: the reports of each are in the package; say what they do and do not show.

E. **First live use, again.** (a) the demos only, (b) the Mac pointer moving without clicks, (c) the Mac
   pointer clicking. One line each on what must be true first, and whether anything in this round changed
   your answer. Then: three reviews have each found new sequences in the same three places (the desktop
   button, what counts as watching a pinch, what crosses a change of owner). Say plainly whether another
   round of reading is still the best next step for each of the three, or whether it now needs the device,
   and what you would instrument for that session.

## Format

Numbered findings, most severe first. For each: severity (blocker / major / minor), file and line, the
concrete sequence or the stored figure that shows it, and the fix. Then answers to A to E. No summary of
what is good.
